import CryptoKit
import Darwin
import Foundation

// Exact Swift counterpart of benchmarks/blood-vs-swift/blood/main.blood
// Built with `swiftc -O` for an apples-to-apples release comparison.

func isServerName(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    guard bytes.count <= 253 else { return false }
    let labels = bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
    guard labels.count >= 2, let last = labels.last,
          last.contains(where: { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) })
    else { return false }
    return labels.allSatisfy { label in
        (1...63).contains(label.count)
            && label.first != UInt8(ascii: "-") && label.last != UInt8(ascii: "-")
            && label.allSatisfy {
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || $0 == UInt8(ascii: "-")
            }
    }
}

func nowNS() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

func benchHosts(path: String, iters: Int) throws {
    let raw = try String(contentsOfFile: path, encoding: .utf8)
    let allowed = ["doubleclick.net", "googleadservices.com", "example.com"]
    var bestNS = UInt64.max
    var lastCount = 0
    var lastFP = ""
    var lastBytes = 0

    for _ in 0..<iters {
        let t0 = nowNS()
        var seen = Set<String>()
        seen.reserveCapacity(80_000)
        var names: [String] = []
        names.reserveCapacity(80_000)
        for line in raw.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let cleaned = String(line).trimmingCharacters(in: .whitespaces).lowercased()
            if isServerName(cleaned),
               !allowed.contains(where: { cleaned == $0 || cleaned.hasSuffix("." + $0) }),
               seen.insert(cleaned).inserted {
                names.append(cleaned)
            }
        }
        names.sort()
        var hasher = SHA256()
        var block = Data()
        block.reserveCapacity(names.count * 28)
        let prefix = Array("0.0.0.0 ".utf8)
        let nl = UInt8(ascii: "\n")
        for (i, nm) in names.enumerated() {
            if i > 0 { hasher.update(data: Data([nl])) }
            hasher.update(data: Data(nm.utf8))
            block.append(contentsOf: prefix)
            block.append(contentsOf: nm.utf8)
            block.append(nl)
        }
        let fp = hasher.finalize().prefix(6).map { String(format: "%02x", $0) }.joined()
        let dt = nowNS() - t0
        if dt < bestNS { bestNS = dt }
        lastCount = names.count
        lastFP = fp
        lastBytes = block.count
    }
    print(String(format: "hosts|swift|%.2f|count=%d|fp=%@|bytes=%d", Double(bestNS) / 1e6, lastCount, lastFP, lastBytes))
}

func splitHost(_ endpoint: Substring) -> Substring {
    guard let colon = endpoint.lastIndex(of: ":") else { return endpoint }
    var host = endpoint[..<colon]
    if host.hasPrefix("["), host.hasSuffix("]") { host = host.dropFirst().dropLast() }
    return host
}

func isLoopback(_ host: Substring) -> Bool {
    host.hasPrefix("127.") || host == "::1" || host == "localhost"
}

func benchLsof(path: String, iters: Int) throws {
    let raw = try String(contentsOfFile: path, encoding: .utf8)
    var bestNS = UInt64.max
    var lastCount = 0

    for _ in 0..<iters {
        let t0 = nowNS()
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(4096)
        var pid = "", cmd = "", proto = "", name = "", state = ""

        func flush() {
            defer { proto = ""; name = ""; state = "" }
            guard let arrow = name.range(of: "->") else { return }
            let local = name[..<arrow.lowerBound]
            let remote = name[arrow.upperBound...]
            let host = splitHost(remote)
            if isLoopback(host) { return }
            let key = "\(pid)|\(proto)|\(local)|\(remote)"
            if seen.insert(key).inserted {
                out.append("\(cmd)|\(pid)|\(remote)|\(state)")
            }
        }

        for line in raw.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let val = String(line.dropFirst())
            switch tag {
            case "p": flush(); pid = val
            case "c": cmd = val
            case "f": flush()
            case "P": proto = val
            case "n": name = val
            case "T": if val.hasPrefix("ST=") { state = String(val.dropFirst(3)) }
            default: break
            }
        }
        flush()
        out.sort()
        let dt = nowNS() - t0
        if dt < bestNS { bestNS = dt }
        lastCount = out.count
    }
    print(String(format: "lsof|swift|%.2f|count=%d", Double(bestNS) / 1e6, lastCount))
}

struct FileEntry {
    let path: String
    let size: Int64
    let dev: Int32
    let ino: UInt64
}

func walkFiles(dir: URL, minSize: Int64, out: inout [FileEntry]) {
    let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    let enumerator = FileManager.default.enumerator(
        at: dir, includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
    while let url = enumerator?.nextObject() as? URL {
        var st = stat()
        guard lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) >= minSize else { continue }
        out.append(FileEntry(path: url.path, size: Int64(st.st_size), dev: st.st_dev, ino: st.st_ino))
    }
}

func hex32(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
}

func hashFull(_ path: String) -> String? {
    guard let data = try? Data(contentsOf: URL(filePath: path)) else { return nil }
    return hex32(SHA256.hash(data: data))
}

func hashSampled(_ path: String, size: Int64) -> String? {
    if size <= 196_608 { return hashFull(path) }
    guard let data = try? Data(contentsOf: URL(filePath: path)), data.count >= 196_608 else { return nil }
    var h = SHA256()
    let mid = (data.count - 65_536) / 2
    let end = data.count - 65_536
    h.update(data: data[0..<65_536])
    h.update(data: data[mid..<(mid + 65_536)])
    h.update(data: data[end..<(end + 65_536)])
    return hex32(h.finalize())
}

func benchDupes(root: String, iters: Int) {
    let rootURL = URL(filePath: root)
    var bestNS = UInt64.max
    var lastGroups = 0
    var lastWasted: Int64 = 0

    for _ in 0..<iters {
        let t0 = nowNS()
        var files: [FileEntry] = []
        files.reserveCapacity(512)
        walkFiles(dir: rootURL, minSize: 1024, out: &files)

        var bySize: [Int64: [Int]] = [:]
        for (idx, f) in files.enumerated() {
            bySize[f.size, default: []].append(idx)
        }

        var groups = 0
        var wasted: Int64 = 0
        for (sz, idxs) in bySize where idxs.count >= 2 {
            var seenIno = Set<String>()
            let unique = idxs.filter { seenIno.insert("\(files[$0].dev):\(files[$0].ino)").inserted }
            guard unique.count >= 2 else { continue }
            var bySample: [String: [Int]] = [:]
            for fi in unique {
                guard let dig = hashSampled(files[fi].path, size: sz) else { continue }
                bySample[dig, default: []].append(fi)
            }
            for (sdig, sidxs) in bySample where sidxs.count >= 2 {
                var byFull: [String: Int] = [:]
                for fi in sidxs {
                    guard let fdig = sz <= 196_608 ? sdig : hashFull(files[fi].path) else { continue }
                    byFull[fdig, default: 0] += 1
                }
                for (_, c) in byFull where c > 1 {
                    groups += 1
                    wasted += sz * Int64(c - 1)
                }
            }
        }
        let dt = nowNS() - t0
        if dt < bestNS { bestNS = dt }
        lastGroups = groups
        lastWasted = wasted
    }
    print(String(format: "dupes|swift|%.2f|groups=%d|wasted=%lld", Double(bestNS) / 1e6, lastGroups, lastWasted))
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3 else {
    fputs("usage: swift_bench <hosts-file> <lsof-file> <dupes-dir> [iters]\n", stderr)
    exit(2)
}
let iters = args.count >= 4 ? (Int(args[3]) ?? 5) : 5
try benchHosts(path: args[0], iters: iters)
try benchLsof(path: args[1], iters: iters)
benchDupes(root: args[2], iters: iters)
