import CryptoKit
import Darwin
import Foundation
import Security

struct Connection: Identifiable, Sendable, Hashable {
    var id: String { "\(pid)|\(proto)|\(local)|\(remote)" }
    let pid: Int32
    let command: String
    let proto: String
    let local: String
    let remote: String
    let state: String
    let isListening: Bool

    init(pid: Int32, command: String, proto: String, local: String, remote: String, state: String, isListening: Bool = false) {
        self.pid = pid
        self.command = command
        self.proto = proto
        self.local = local
        self.remote = remote
        self.state = state
        self.isListening = isListening
    }

    /// Host and port of the remote end; handles `[v6]:port` and `v4:port`.
    var remoteHost: String { Self.split(remote).host }
    var remotePort: Int? { Self.split(remote).port }
    var localHost: String { Self.split(local).host }
    var localPort: Int? { Self.split(local).port }

    /// True when a listening socket binds to all interfaces (`0.0.0.0`, `::`, `*`) or a non-loopback address.
    var isExposedListener: Bool {
        guard isListening else { return false }
        let host = localHost
        return host == "*" || host == "0.0.0.0" || host == "::" || !Lsof.isLoopback(host)
    }

    static func split(_ endpoint: String) -> (host: String, port: Int?) {
        guard let colon = endpoint.lastIndex(of: ":") else { return (endpoint, nil) }
        var host = String(endpoint[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return (host, Int(endpoint[endpoint.index(after: colon)...]))
    }
}

/// Direct Darwin `libproc` socket inspection: avoids spawning `/usr/sbin/lsof` and captures both
/// outbound connections and listening sockets in a few milliseconds.
enum ProcNet {
    /// Returns active outbound sockets and (optionally) listening sockets for all accessible PIDs.
    static func sockets(includeListening: Bool = true) -> [Connection]? {
        let countGuess = proc_listallpids(nil, 0)
        guard countGuess > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(countGuess) + 128)
        // Note: proc_listallpids returns the number of PIDs written (not bytes).
        let pidCount = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        guard pidCount > 0 else { return nil }

        var seen = Set<Connection>()
        seen.reserveCapacity(512)
        var fdBuf = [proc_fdinfo]()
        var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))

        for i in 0..<pidCount {
            if ScanWork.isCancelled { return [] }
            let pid = pids[i]
            guard pid > 0 else { continue }

            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }
            let fdCap = Int(fdBytes) / MemoryLayout<proc_fdinfo>.stride + 16
            if fdBuf.count < fdCap { fdBuf = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCap) }
            let actualBytes = fdBuf.withUnsafeMutableBytes { buf in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count))
            }
            guard actualBytes > 0 else { continue }
            let fdCount = Int(actualBytes) / MemoryLayout<proc_fdinfo>.stride

            var command: String?
            for j in 0..<fdCount {
                let fd = fdBuf[j]
                guard fd.proc_fdtype == PROX_FDTYPE_SOCKET else { continue }
                var si = socket_fdinfo()
                let got = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, Int32(MemoryLayout<socket_fdinfo>.stride))
                guard got == MemoryLayout<socket_fdinfo>.stride else { continue }

                let family = si.psi.soi_family
                guard family == AF_INET || family == AF_INET6 else { continue }
                let kind = si.psi.soi_kind
                guard kind == SOCKINFO_TCP || kind == SOCKINFO_IN else { continue }

                let ini: in_sockinfo
                let proto: String
                let state: String
                let isTCP = (kind == SOCKINFO_TCP)
                if isTCP {
                    ini = si.psi.soi_proto.pri_tcp.tcpsi_ini
                    proto = "TCP"
                    state = tcpStateName(si.psi.soi_proto.pri_tcp.tcpsi_state)
                } else {
                    ini = si.psi.soi_proto.pri_in
                    proto = si.psi.soi_protocol == IPPROTO_UDP ? "UDP" : "IP"
                    state = ""
                }

                let lport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
                let fport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)))

                let localHost = formatAddr(family: family, v4: ini.insi_laddr.ina_46.i46a_addr4, v6: ini.insi_laddr.ina_6)
                let remoteHost = formatAddr(family: family, v4: ini.insi_faddr.ina_46.i46a_addr4, v6: ini.insi_faddr.ina_6)

                let isListen = (isTCP && si.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN)
                    || (!isTCP && fport == 0 && lport > 0 && isZeroAddr(remoteHost))

                if isListen {
                    guard includeListening, lport > 0 else { continue }
                    let cmd = command ?? processName(pid: pid, buf: &nameBuf)
                    command = cmd
                    let localStr = formatEndpoint(host: localHost, port: lport, ipv6: family == AF_INET6)
                    seen.insert(Connection(pid: pid, command: cmd, proto: proto, local: localStr,
                                           remote: "*:\(lport)", state: isTCP ? "LISTEN" : "BOUND", isListening: true))
                } else {
                    guard fport > 0, !isZeroAddr(remoteHost), !Lsof.isLoopback(remoteHost) else { continue }
                    let cmd = command ?? processName(pid: pid, buf: &nameBuf)
                    command = cmd
                    let localStr = formatEndpoint(host: localHost, port: lport, ipv6: family == AF_INET6)
                    let remoteStr = formatEndpoint(host: remoteHost, port: fport, ipv6: family == AF_INET6)
                    seen.insert(Connection(pid: pid, command: cmd, proto: proto, local: localStr,
                                           remote: remoteStr, state: state, isListening: false))
                }
            }
        }
        return seen.sorted { $0.command < $1.command }
    }

    private static func processName(pid: pid_t, buf: inout [CChar]) -> String {
        let len = proc_name(pid, &buf, UInt32(buf.count))
        if len > 0 {
            return String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        if let path = Lsof.executablePath(pid: pid) {
            return URL(filePath: path).lastPathComponent
        }
        return "pid \(pid)"
    }

    private static func isZeroAddr(_ host: String) -> Bool {
        host == "0.0.0.0" || host == "::" || host.isEmpty
    }

    private static func formatEndpoint(host: String, port: Int, ipv6: Bool) -> String {
        let displayHost = isZeroAddr(host) ? (ipv6 ? "::" : "0.0.0.0") : host
        return ipv6 ? "[\(displayHost)]:\(port)" : "\(displayHost):\(port)"
    }

    private static func cString(_ buf: [CChar]) -> String {
        let len = buf.firstIndex(of: 0) ?? buf.count
        return String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func formatAddr(family: Int32, v4: in_addr, v6: in6_addr) -> String {
        var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if family == AF_INET {
            var addr = v4
            guard inet_ntop(AF_INET, &addr, &out, socklen_t(out.count)) != nil else { return "0.0.0.0" }
            return cString(out)
        } else {
            var addr = v6
            guard inet_ntop(AF_INET6, &addr, &out, socklen_t(out.count)) != nil else { return "::" }
            return cString(out)
        }
    }

    private static func tcpStateName(_ s: Int32) -> String {
        switch s {
        case TSI_S_CLOSED: "CLOSED"
        case TSI_S_LISTEN: "LISTEN"
        case TSI_S_SYN_SENT: "SYN_SENT"
        case TSI_S_SYN_RECEIVED: "SYN_RCVD"
        case TSI_S_ESTABLISHED: "ESTABLISHED"
        case TSI_S__CLOSE_WAIT: "CLOSE_WAIT"
        case TSI_S_FIN_WAIT_1: "FIN_WAIT_1"
        case TSI_S_CLOSING: "CLOSING"
        case TSI_S_LAST_ACK: "LAST_ACK"
        case TSI_S_FIN_WAIT_2: "FIN_WAIT_2"
        case TSI_S_TIME_WAIT: "TIME_WAIT"
        default: ""
        }
    }
}

/// Cached, non-blocking reverse-DNS resolver (IP → PTR hostname) so users see real domains next to raw IPs.
actor HostResolver {
    private var cache: [String: String?] = [:]
    private var inflight: [String: Task<String?, Never>] = [:]

    func hostname(for ip: String) async -> String? {
        if let hit = cache[ip] { return hit }
        if let task = inflight[ip] { return await task.value }
        let task = Task.detached(priority: .utility) { Self.lookup(ip) }
        inflight[ip] = task
        let result = await task.value
        inflight[ip] = nil
        if cache.count > 2000 { cache.removeAll(keepingCapacity: true) }
        cache[ip] = result
        return result
    }

    func resolveAll(_ ips: [String]) async -> [String: String] {
        let unique = Array(Set(ips)).filter { !$0.isEmpty && $0 != "*" && !Lsof.isLoopback($0) }
        let pairs = await ScanWork.asyncMap(unique, workers: 8) { ip -> (String, String?) in
            (ip, await self.hostname(for: ip))
        }
        var out: [String: String] = [:]
        for (ip, name) in pairs { if let name { out[ip] = name } }
        return out
    }

    private nonisolated static func cString(_ buf: [CChar]) -> String {
        let len = buf.firstIndex(of: 0) ?? buf.count
        return String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private nonisolated static func lookup(_ ip: String) -> String? {
        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        var v4 = in_addr()
        if inet_pton(AF_INET, ip, &v4) == 1 {
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_addr = v4
            let rc = withUnsafePointer(to: &sa) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size),
                                &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NAMEREQD)
                }
            }
            return rc == 0 ? cString(hostBuf) : nil
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, ip, &v6) == 1 {
            var sa = sockaddr_in6()
            sa.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sa.sin6_family = sa_family_t(AF_INET6)
            sa.sin6_addr = v6
            let rc = withUnsafePointer(to: &sa) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in6>.size),
                                &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NAMEREQD)
                }
            }
            return rc == 0 ? cString(hostBuf) : nil
        }
        return nil
    }
}

enum Lsof {
    /// Current user's sockets that have a remote end. Without root, other users' processes aren't visible.
    static func connections() throws -> [Connection] {
        guard let output = Shell.run("/usr/sbin/lsof", ["-nP", "-i", "-F", "pcnPT"], anyStatus: true) else {
            throw NSError(domain: "BigMac.Lsof", code: 1, userInfo: [NSLocalizedDescriptionKey: "lsof could not complete"])
        }
        return parse(output)
    }

    /// Parses `lsof -F pcnPT` field output: p=pid, c=command, f=fd (new file), P=protocol, n=name, T=TCP info.
    static func parse(_ output: String) -> [Connection] {
        var result: [Connection] = []
        var pid: Int32 = 0
        var command = ""
        var proto = "", name = "", state = ""

        func flush() {
            defer { proto = ""; name = ""; state = "" }
            guard let arrow = name.range(of: "->") else { return }
            let local = String(name[..<arrow.lowerBound])
            let remote = String(name[arrow.upperBound...])
            let host = Connection.split(remote).host
            if isLoopback(host) { return }
            result.append(Connection(pid: pid, command: command, proto: proto, local: local, remote: remote, state: state))
        }

        for line in output.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": flush(); pid = Int32(value) ?? 0
            case "c": command = value
            case "f": flush()
            case "P": proto = value
            case "n": name = value
            case "T": if value.hasPrefix("ST=") { state = String(value.dropFirst(3)) }
            default: break
            }
        }
        flush()
        return Array(Set(result)).sorted { $0.command < $1.command }
    }

    static func isLoopback(_ host: String) -> Bool {
        host.hasPrefix("127.") || host == "::1" || host == "localhost"
    }

    static func isPrivate(_ host: String) -> Bool {
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") { return true }
        if host.hasPrefix("172."), let second = Int(host.split(separator: ".").dropFirst().first ?? ""), (16...31).contains(second) { return true }
        let lower = host.lowercased()
        return lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd")
    }

    static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }
}

enum Signer: Sendable, Hashable {
    case apple
    case developer(team: String)
    case adhoc
    case unsigned
    case invalid
    case unknown

    var label: String {
        switch self {
        case .apple: "Apple"
        case .developer(let team): "Developer (\(team))"
        case .adhoc: "Ad-hoc"
        case .unsigned: "Unsigned"
        case .invalid: "Invalid signature"
        case .unknown: "Unknown"
        }
    }
}

/// The actor owns only the cache. Expensive checks run outside it; identical requests share a task.
actor SignatureCache {
    private let checkBinary: @Sendable (String) -> Signer
    private let identifyBinary: @Sendable (String) -> String?

    init(check: @escaping @Sendable (String) -> Signer = { SignatureCache.check($0) },
         identify: @escaping @Sendable (String) -> String? = { SignatureCache.identity($0) }) {
        checkBinary = check
        identifyBinary = identify
    }

    private var cache: [String: (stamp: String?, task: Task<Signer, Never>)] = [:]

    func signer(for path: String) async -> Signer {
        guard !ScanWork.isCancelled else { return .unknown }
        let stamp = Self.stamp(path)
        let task: Task<Signer, Never>
        if let hit = cache[path], hit.stamp == stamp { task = hit.task }
        else {
            let check = checkBinary
            task = Task.detached { check(path) }
            cache[path] = (stamp, task)
        }
        let result = await task.value
        return Self.stamp(path) == stamp ? result : .unknown
    }

    private var identities: [String: (stamp: String, task: Task<String?, Never>)] = [:]

    /// Exactly which binary is at `path`: its code directory hash when signed (ad-hoc included), else a SHA-256 of
    /// the file. Cached per size and modification time, so a replaced file is noticed within a session.
    func identity(for path: String) async -> String? {
        guard !ScanWork.isCancelled, let stamp = Self.stamp(path) else { return nil }
        let task: Task<String?, Never>
        if let hit = identities[path], hit.stamp == stamp { task = hit.task }
        else {
            let identify = identifyBinary
            task = Task.detached { identify(path) }
            identities[path] = (stamp, task)
        }
        let result = await task.value
        return Self.stamp(path) == stamp ? result : nil
    }

    private static func stamp(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return "\(st.st_dev)|\(st.st_ino)|\(st.st_size)|\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)|\(st.st_ctimespec.tv_sec):\(st.st_ctimespec.tv_nsec)"
    }

    struct Resolution: Sendable {
        let signer: Signer
        let identity: String?
    }

    /// Bounded unique-path lookups, shared by the audit and network snapshot.
    nonisolated func resolve(_ paths: [String], identities: Set<String> = []) async -> [String: Resolution] {
        let pairs = await ScanWork.asyncMap(Array(Set(paths)).sorted()) { path in
            async let signer = self.signer(for: path)
            async let identity = identities.contains(path) ? self.identity(for: path) : nil
            return await (path, Resolution(signer: signer, identity: identity))
        }
        return Dictionary(uniqueKeysWithValues: pairs)
    }

    nonisolated static func identity(_ path: String) -> String? { cdhash(path) ?? fileHash(path) }

    nonisolated static func cdhash(_ path: String) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let unique = (info as NSDictionary?)?[kSecCodeInfoUnique] as? Data else { return nil }
        return "cdhash:" + unique.map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-256 of a regular file, read in chunks; files over `limit` are hashed up to it, with the size appended.
    nonisolated static func fileHash(_ path: String, limit: Int = 512 << 20) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256(), total = 0
        while total < limit, let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            total += chunk.count
        }
        return "sha256:" + hasher.finalize().map { String(format: "%02x", $0) }.joined() + (total >= limit ? "+\(stamp(path) ?? "")" : "")
    }

    static func check(_ path: String) -> Signer {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return .unknown }

        let validity = SecStaticCodeCheckValidity(code, [], nil)
        if validity == errSecCSUnsigned { return .unsigned }
        if validity != errSecSuccess { return .invalid }

        var requirement: SecRequirement?
        if SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess,
           let requirement, SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess {
            return .apple
        }

        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let dict = (info as NSDictionary?) ?? [:]
        if let team = dict[kSecCodeInfoTeamIdentifier] as? String { return .developer(team: team) }
        // Validly signed but with no team identity: ad-hoc (common for Homebrew/locally built tools).
        return .adhoc
    }
}

enum RiskSignal: String, Sendable, CaseIterable {
    case unsigned = "unsigned binary"
    case adhoc = "ad-hoc signed (no developer identity)"
    case invalidSignature = "invalid code signature"
    case tempLocation = "runs from a temp folder"
    case downloadsLocation = "runs from Downloads"
    case hiddenLocation = "runs from a hidden folder"
    case unusualPort = "uncommon remote port"
    case exposedListener = "listening on all network interfaces"
    case noExecutable = "executable path unavailable"

    var weight: Int {
        switch self {
        case .unsigned, .invalidSignature, .tempLocation: 3
        case .adhoc, .downloadsLocation, .hiddenLocation, .exposedListener: 2
        case .unusualPort, .noExecutable: 1
        }
    }

    static let commonPorts: Set<Int> = [
        20, 21, 22, 53, 80, 123, 143, 443, 465, 587, 853, 993, 995, 1194, 3478, 3479,
        5222, 5223, 5228, 5349, 8080, 8443, 9418, 19302, 19305, 4070, 51820,
    ]

    static func evaluate(_ c: Connection, exePath: String?, signer: Signer) -> [RiskSignal] {
        var signals = binary(path: exePath, signer: signer)
        if c.isListening {
            if c.isExposedListener && signer != .apple {
                signals.append(.exposedListener)
            }
            return signals
        }
        // LAN devices (Chromecast, NAS, printers) use all sorts of ports; only flag odd ports on the public internet.
        if let port = c.remotePort, !commonPorts.contains(port), c.proto == "TCP", !Lsof.isPrivate(c.remoteHost) {
            signals.append(.unusualPort)
        }
        return signals
    }

    /// Signature and location signals for an executable, shared by the network monitor and the security audit.
    static func binary(path: String?, signer: Signer) -> [RiskSignal] {
        var signals: [RiskSignal] = []
        switch signer {
        case .unsigned: signals.append(.unsigned)
        // Homebrew builds and links everything ad-hoc; that's expected there.
        case .adhoc where !(path.map { p in ["/opt/homebrew/", "/usr/local/Cellar/", "/usr/local/opt/"].contains(where: p.hasPrefix) } ?? false):
            signals.append(.adhoc)
        case .invalid: signals.append(.invalidSignature)
        default: break
        }
        guard let path else { return signals + [.noExecutable] }
        if ["/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/"].contains(where: path.hasPrefix) {
            signals.append(.tempLocation)
        }
        if path.hasPrefix(FS.home.appending(path: "Downloads").path) { signals.append(.downloadsLocation) }
        // Hidden path components, ignoring well-known dev tool homes.
        let hidden = path.split(separator: "/").dropLast().contains {
            $0.hasPrefix(".") && ![".nvm", ".cargo", ".rustup", ".pyenv", ".local", ".vscode", ".cursor", ".docker", ".bun", ".deno", ".claude"].contains(String($0))
        }
        if hidden { signals.append(.hiddenLocation) }
        return signals
    }
}

enum RiskLevel: Int, Sendable, Comparable {
    case none, low, medium, high
    static func < (a: RiskLevel, b: RiskLevel) -> Bool { a.rawValue < b.rawValue }

    init(signals: [RiskSignal]) {
        switch signals.reduce(0, { $0 + $1.weight }) {
        case 0: self = .none
        case 1...2: self = .low
        case 3...4: self = .medium
        default: self = .high
        }
    }

    var label: String { ["OK", "Low", "Medium", "High"][rawValue] }
}
