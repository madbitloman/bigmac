import Darwin
import Foundation

/// Defensive audit against ARTEX-class autonomous AI red-team agents and the infostealer-to-agent pipeline.
///
/// Strictly read-only and privacy-preserving: NEVER reads, stores, or outputs secret/credential values.
/// Evaluates four structural defense surfaces:
///   1. Credential & "access debt" posture (unencrypted SSH keys, loose file modes, static plaintext cloud/git/npm/docker tokens)
///   2. AI / MCP agent tool configuration hygiene (shell-injecting MCP commands, raw-IP remote MCP servers, untrusted binaries)
///   3. Live browser-debugging hijack & offensive/agentic process detection (`--remote-debugging-port`, C2/red-team/tunnel tools,
///      live keychain/browser-DB harvesting commands)
///   4. Exposed local dev/AI/CDP daemon ports listening on all interfaces (`0.0.0.0` / `::` instead of loopback).
enum AgentDefenseAudit {

    /// Known autonomous red-team, offensive scanning, C2, and reverse-tunnel binaries.
    static let offensiveTools: [(needle: String, category: String)] = [
        ("artex", "autonomous red-team agent framework"),
        ("cyberstrike", "autonomous AI offensive framework"),
        ("pentagi", "autonomous pentesting agent framework"),
        ("sliver", "C2 implant/server framework"),
        ("msfconsole", "Metasploit exploitation framework"),
        ("nuclei", "automated vulnerability scanner"),
        ("masscan", "high-speed network port scanner"),
        ("chisel", "TCP/UDP reverse tunnel"),
        ("frpc", "Fast Reverse Proxy client tunnel"),
        ("frps", "Fast Reverse Proxy server"),
        ("ngrok", "internet reverse tunnel"),
        ("mitmproxy", "interactive HTTPS interception proxy"),
        ("mitmdump", "headless HTTPS interception proxy"),
        ("bettercap", "network attack & MITM framework"),
        ("sqlmap", "automated SQL injection tool"),
        ("hydra", "network credential brute-forcer"),
    ]

    /// Sensitive local ports that should normally bind only to 127.0.0.1 / ::1.
    static let sensitiveLocalPorts: [Int: String] = [
        2375: "Unencrypted Docker daemon API",
        2376: "Docker daemon API",
        5432: "PostgreSQL database",
        6379: "Redis server",
        8888: "Jupyter Notebook / Lab",
        9222: "Chrome/Chromium DevTools Protocol (CDP)",
        9229: "Node.js V8 Inspector debugger",
        11434: "Ollama local LLM API",
        27017: "MongoDB database",
    ]

    // MARK: Entry point

    static func scan(
        signatures: SignatureCache,
        home: URL = FS.home,
        commandLines: [(pid: Int32, ppid: Int32, user: String, args: String)]? = nil,
        listeningSockets: [Connection]? = nil
    ) async -> [AuditItem] {
        var out: [AuditItem] = []
        out += scanAccessDebt(home: home)
        out += await scanMCPConfigs(signatures: signatures, home: home)
        let procs = commandLines ?? readCommandLines()
        out += scanLiveAgenticActivity(commandLines: procs)
        let sockets = listeningSockets ?? (ProcNet.sockets(includeListening: true) ?? []).filter(\.isListening)
        out += scanExposedLocalServices(sockets: sockets)
        return out
    }

    // MARK: 1. Credential & Access-Debt Hygiene (never prints secret values)

    static func scanAccessDebt(home: URL = FS.home) -> [AuditItem] {
        var out: [AuditItem] = []

        // A. ~/.ssh permissions and unencrypted private keys
        let sshDir = home.appending(path: ".ssh")
        if let dirMode = posixMode(sshDir) {
            if (dirMode & 0o077) != 0 {
                out.append(AuditItem(
                    id: "agent:ssh:dir-perms",
                    kind: .agentDefense,
                    title: "~/.ssh has overly broad permissions",
                    evidence: ["path: \(FS.tildePath(sshDir))", String(format: "mode: %04o (expected 0700)", dirMode)],
                    signals: ["other local accounts or processes may read SSH keys and config"],
                    severity: .medium,
                    path: sshDir
                ))
            }
            for file in FS.children(of: sshDir) ?? [] {
                if ScanWork.isCancelled { return [] }
                let name = file.lastPathComponent
                guard !name.hasSuffix(".pub"),
                      !["config", "known_hosts", "known_hosts.old", "authorized_keys", "environment"].contains(name),
                      let mode = posixMode(file),
                      looksLikePrivateKeyHeader(file) else { continue }
                var signals: [String] = []
                if (mode & 0o077) != 0 {
                    signals.append("private key is readable by group/others (expected chmod 600)")
                }
                if isUnencryptedPrivateKey(file) {
                    signals.append("private SSH key has no passphrase — any infostealer or agent can reuse it immediately")
                }
                if !signals.isEmpty {
                    out.append(AuditItem(
                        id: "agent:ssh:key:\(name)",
                        kind: .agentDefense,
                        title: "SSH private key: ~/.ssh/\(name)",
                        evidence: ["path: \(FS.tildePath(file))", String(format: "mode: %04o", mode)],
                        signals: signals,
                        severity: (mode & 0o077) != 0 ? .high : .low,
                        path: file
                    ))
                }
            }
        }

        // B. ~/.aws/credentials static long-lived keys (AKIA...) & file permissions
        let awsCreds = home.appending(path: ".aws/credentials")
        if let mode = posixMode(awsCreds), let text = readPrefix(awsCreds, maxBytes: 64 * 1024) {
            var signals: [String] = []
            var evidence = ["path: \(FS.tildePath(awsCreds))", String(format: "mode: %04o", mode)]
            if (mode & 0o077) != 0 {
                signals.append("AWS credentials file is readable by group/others (expected chmod 600)")
            }
            let hasStaticKey = text.range(of: #"\bAKIA[0-9A-Z]{16}\b"#, options: .regularExpression) != nil
            if hasStaticKey {
                signals.append("contains long-lived static AWS access keys (high-value target for infostealer-to-agent cloud takeover; prefer AWS SSO / short-lived tokens)")
                evidence.append("finding: static AKIA key prefix detected (value never read or exported)")
            }
            if !signals.isEmpty {
                out.append(AuditItem(
                    id: "agent:aws:credentials",
                    kind: .agentDefense,
                    title: "Static AWS credentials on disk",
                    evidence: evidence,
                    signals: signals,
                    severity: (mode & 0o077) != 0 ? .high : .medium,
                    path: awsCreds
                ))
            }
        }

        // C. Plaintext credential files (~/.netrc, ~/.git-credentials, ~/.pypirc)
        let plaintextFiles: [(rel: String, label: String)] = [
            (".netrc", "Plaintext ~/.netrc credentials"),
            (".git-credentials", "Plaintext ~/.git-credentials tokens"),
            (".pypirc", "Plaintext ~/.pypirc package registry tokens"),
        ]
        for entry in plaintextFiles {
            let url = home.appending(path: entry.rel)
            guard let mode = posixMode(url), let size = fileSize(url), size > 0 else { continue }
            let loose = (mode & 0o077) != 0
            out.append(AuditItem(
                id: "agent:plaintext:\(entry.rel)",
                kind: .agentDefense,
                title: entry.label,
                evidence: ["path: \(FS.tildePath(url))", String(format: "mode: %04o", mode), "size: \(size) bytes"],
                signals: ["plaintext credentials on disk can be harvested immediately by infostealers or automated agents"]
                    + (loose ? ["file is readable by group/others (expected chmod 600)"] : []),
                severity: loose ? .high : .low,
                path: url
            ))
        }

        // D. ~/.npmrc plaintext _authToken
        let npmrc = home.appending(path: ".npmrc")
        if let mode = posixMode(npmrc), let text = readPrefix(npmrc, maxBytes: 32 * 1024),
           text.contains("_authToken=") {
            let loose = (mode & 0o077) != 0
            out.append(AuditItem(
                id: "agent:plaintext:npmrc",
                kind: .agentDefense,
                title: "Plaintext npm registry token (~/.npmrc)",
                evidence: ["path: \(FS.tildePath(npmrc))", String(format: "mode: %04o", mode)],
                signals: ["npm _authToken stored in plaintext on disk (supply-chain takeover target)"]
                    + (loose ? ["file is readable by group/others"] : []),
                severity: loose ? .high : .low,
                path: npmrc
            ))
        }

        // E. ~/.docker/config.json raw base64 auth without osxkeychain credsStore
        let dockerCfg = home.appending(path: ".docker/config.json")
        if let data = try? Data(contentsOf: dockerCfg),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let credsStore = json["credsStore"] as? String
            let auths = json["auths"] as? [String: Any] ?? [:]
            let rawAuthRegistries = auths.compactMap { registry, val -> String? in
                guard let dict = val as? [String: Any],
                      let auth = dict["auth"] as? String, !auth.isEmpty else { return nil }
                return registry
            }
            if !rawAuthRegistries.isEmpty && (credsStore == nil || credsStore!.isEmpty) {
                out.append(AuditItem(
                    id: "agent:docker:raw-auth",
                    kind: .agentDefense,
                    title: "Unencrypted Docker registry credentials",
                    evidence: ["path: \(FS.tildePath(dockerCfg))", "registries: \(rawAuthRegistries.sorted().prefix(6).joined(separator: ", "))"],
                    signals: ["base64-encoded registry passwords stored in ~/.docker/config.json instead of macOS Keychain (credsStore: osxkeychain)"],
                    severity: .medium,
                    path: dockerCfg
                ))
            }
        }

        // F. ~/.kube/config loose permissions
        let kubeCfg = home.appending(path: ".kube/config")
        if let mode = posixMode(kubeCfg), (mode & 0o077) != 0 {
            out.append(AuditItem(
                id: "agent:kube:perms",
                kind: .agentDefense,
                title: "~/.kube/config has overly broad permissions",
                evidence: ["path: \(FS.tildePath(kubeCfg))", String(format: "mode: %04o (expected 0600)", mode)],
                signals: ["Kubernetes cluster credentials are readable by group/others"],
                severity: .medium,
                path: kubeCfg
            ))
        }

        return out
    }

    // MARK: 2. AI / MCP Agent Configuration Audit

    static func mcpConfigLocations(home: URL = FS.home) -> [(app: String, url: URL)] {
        [
            ("Claude Code", home.appending(path: ".claude.json")),
            ("Claude Desktop", home.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")),
            ("Cursor", home.appending(path: ".cursor/mcp.json")),
            ("Windsurf", home.appending(path: ".codeium/windsurf/mcp_config.json")),
            ("Gemini CLI", home.appending(path: ".gemini/settings.json")),
            ("Codex", home.appending(path: ".codex/config.toml")),
        ]
    }

    static func scanMCPConfigs(signatures: SignatureCache, home: URL = FS.home) async -> [AuditItem] {
        var out: [AuditItem] = []
        for entry in mcpConfigLocations(home: home) {
            if ScanWork.isCancelled { return [] }
            guard FileManager.default.isReadableFile(atPath: entry.url.path) else { continue }
            if entry.url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: entry.url),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let servers = (json["mcpServers"] as? [String: Any]) ?? [:]
                for (name, raw) in servers {
                    guard let cfg = raw as? [String: Any] else { continue }
                    if let item = await auditMCPServer(app: entry.app, name: name, cfg: cfg, configURL: entry.url, signatures: signatures) {
                        out.append(item)
                    }
                }
            } else if entry.url.pathExtension == "toml",
                      let text = readPrefix(entry.url, maxBytes: 128 * 1024) {
                for server in parseTomlMCPServers(text) {
                    if let item = await auditMCPServer(app: entry.app, name: server.name, cfg: server.cfg, configURL: entry.url, signatures: signatures) {
                        out.append(item)
                    }
                }
            }
        }
        return out
    }

    private static func auditMCPServer(
        app: String,
        name: String,
        cfg: [String: Any],
        configURL: URL,
        signatures: SignatureCache
    ) async -> AuditItem? {
        let command = cfg["command"] as? String
        let args = cfg["args"] as? [String] ?? []
        let remoteURL = (cfg["url"] as? String) ?? (cfg["serverUrl"] as? String)

        var signals: [String] = []
        var evidence = ["config: \(FS.tildePath(configURL))", "server: \(name)"]

        if let command, !command.isEmpty {
            let fullCmd = ([command] + args).joined(separator: " ")
            evidence.append("command: \(Redact.scrub(fullCmd, limit: 240))")
            signals += HostAudit.commandSignals(fullCmd)

            if command.hasPrefix("/") {
                let isTempOrHidden = ["/tmp/", "/private/tmp/", "/Users/Shared/", "/var/folders/"].contains(where: command.hasPrefix)
                    || command.contains("/.")
                if isTempOrHidden {
                    signals.append("MCP server executes a binary from a temporary or hidden folder")
                }
                if FileManager.default.isReadableFile(atPath: command), HostAudit.isMachO(command) {
                    let signer = await signatures.signer(for: command)
                    if signer == .unsigned || signer == .invalid {
                        signals.append("MCP server executable is \(signer.label)")
                    }
                }
            }
            // Detect direct shell execution wrapping downloaded/obfuscated content
            let base = URL(filePath: command).lastPathComponent.lowercased()
            if ["sh", "bash", "zsh"].contains(base), args.contains("-c") {
                signals.append("MCP server invokes a raw shell command")
            }
        }

        if let remoteURL, !remoteURL.isEmpty {
            evidence.append("endpoint: \(Redact.scrub(remoteURL, limit: 200))")
            if let parsed = URL(string: remoteURL), let host = parsed.host?.lowercased() {
                let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
                if parsed.scheme?.lowercased() == "http" && !isLocal {
                    signals.append("remote MCP server uses unencrypted HTTP")
                }
                if host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil && !isLocal {
                    signals.append("remote MCP server connects to a raw public IP address")
                }
            }
        }

        guard !signals.isEmpty else { return nil }
        let uniqueSignals = Array(NSOrderedSet(array: signals).compactMap { $0 as? String })
        let high = uniqueSignals.contains {
            $0.contains("pipes a download") || $0.contains("base64") || $0.contains("reverse shell")
                || $0.contains("raw IP") || $0.contains("temporary or hidden") || $0.contains("unencrypted HTTP")
        }
        return AuditItem(
            id: "agent:mcp:\(app):\(name)",
            kind: .agentDefense,
            title: "MCP server “\(name)” (\(app))",
            evidence: evidence,
            signals: uniqueSignals,
            severity: high ? .high : .medium,
            path: configURL
        )
    }

    /// Strips trailing TOML `#` comments outside quoted strings.
    private static func stripTomlComment(_ s: String) -> String {
        var inDouble = false, inSingle = false, escaped = false
        var out = ""
        for ch in s {
            if escaped { out.append(ch); escaped = false; continue }
            if ch == "\\" && inDouble { out.append(ch); escaped = true; continue }
            if ch == "\"" && !inSingle { inDouble.toggle(); out.append(ch); continue }
            if ch == "'" && !inDouble { inSingle.toggle(); out.append(ch); continue }
            if ch == "#" && !inDouble && !inSingle { break }
            out.append(ch)
        }
        return out.trimmed
    }

    /// Splits a TOML dotted table path while respecting quoted segments (e.g. `mcp_servers."my.server".env`).
    private static func splitTomlPath(_ header: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var quote: Character? = nil
        for ch in header {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "." {
                if !cur.trimmed.isEmpty { parts.append(cur.trimmed) }
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        if !cur.trimmed.isEmpty { parts.append(cur.trimmed) }
        return parts
    }

    /// Minimal, safe parser for `[mcp_servers.<name>]` sections in TOML configs (never reads `[...env]` values).
    static func parseTomlMCPServers(_ text: String) -> [(name: String, cfg: [String: Any])] {
        var result: [String: [String: Any]] = [:]
        var currentServer: String?
        var inEnvSubtable = false
        for raw in text.split(separator: "\n") {
            let line = stripTomlComment(String(raw))
            if line.isEmpty { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let header = String(line.dropFirst().dropLast()).trimmed
                let parts = splitTomlPath(header)
                if parts.first == "mcp_servers", parts.count >= 2 {
                    currentServer = parts[1]
                    inEnvSubtable = parts.count > 2 && parts[2] == "env"
                } else {
                    currentServer = nil
                    inEnvSubtable = false
                }
                continue
            }
            guard let server = currentServer, !inEnvSubtable else { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmed
            let val = String(line[line.index(after: eq)...]).trimmed
            if key == "command" || key == "url" {
                let clean = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                result[server, default: [:]][key] = clean
            } else if key == "args", val.hasPrefix("["), val.hasSuffix("]") {
                let inner = String(val.dropFirst().dropLast())
                let items = inner.split(separator: ",").map {
                    String($0).trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }.filter { !$0.isEmpty }
                result[server, default: [:]]["args"] = items
            }
        }
        return result.keys.sorted().map { ($0, result[$0] ?? [:]) }
    }

    // MARK: 3. Live Agentic / Browser-Hijack / Credential-Harvesting Process Inspection

    static func readCommandLines() -> [(pid: Int32, ppid: Int32, user: String, args: String)] {
        guard let raw = Shell.run("ps", ["-axo", "pid=,ppid=,user=,args="]) else { return [] }
        return raw.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
            return (pid: pid, ppid: ppid, user: String(parts[2]), args: String(parts[3]))
        }
    }

    static func scanLiveAgenticActivity(commandLines: [(pid: Int32, ppid: Int32, user: String, args: String)]) -> [AuditItem] {
        var out: [AuditItem] = []
        let myPID = getpid()

        for proc in commandLines where proc.pid != myPID {
            if ScanWork.isCancelled { return [] }
            let args = proc.args
            let lower = args.lowercased()
            let firstToken = args.split(separator: " ", maxSplits: 1).first.map(String.init) ?? args
            let binName = URL(filePath: firstToken).lastPathComponent.lowercased()

            // A. Real browser launched with TCP remote debugging / disabled web security / forced --load-extension
            // (`--remote-debugging-pipe` is an anonymous inherited FD used internally by Electron/IDEs, not reachable externally.)
            let browserBins: Set<String> = [
                "google chrome", "chrome", "brave browser", "microsoft edge", "arc", "dia",
                "vivaldi", "opera", "chromium", "firefox", "zen", "librewolf", "floorp", "waterfox",
            ]
            let isRealBrowser = browserBins.contains(binName) || lower.contains(".app/contents/macos/google chrome")
                || lower.contains(".app/contents/macos/brave browser") || lower.contains(".app/contents/macos/microsoft edge")
                || lower.contains(".app/contents/macos/firefox") || lower.contains(".app/contents/macos/arc")
            let externalBind = lower.contains("--remote-debugging-address=0.0.0.0") || lower.contains("--remote-debugging-address=::")
            let hasDebugPort = lower.contains("--remote-debugging-port")
            let hasDisableSec = lower.contains("--disable-web-security")
            let hasLoadExt = lower.contains("--load-extension=")
            let isBrowserDebug = (isRealBrowser && (hasDebugPort || hasDisableSec || hasLoadExt)) || externalBind
            if isBrowserDebug {
                var signals: [String] = []
                if hasDebugPort {
                    signals.append("browser DevTools Protocol (CDP) debugging port is open — any local process or agent can read cookies and control sessions")
                }
                if hasDisableSec {
                    signals.append("browser Same-Origin Policy is disabled (--disable-web-security)")
                }
                if hasLoadExt {
                    signals.append("browser force-loaded an unpacked extension from the command line")
                }
                if externalBind {
                    signals.append("browser debugging port is exposed to the network (0.0.0.0)")
                }
                let sev: RiskLevel = (externalBind || hasDisableSec || hasLoadExt) ? .high : .medium
                out.append(AuditItem(
                    id: "agent:browser-debug:\(proc.pid)",
                    kind: .agentDefense,
                    title: "Browser debug / override flags (\(binName))",
                    evidence: [
                        "pid: \(proc.pid) (user \(proc.user), parent \(proc.ppid))",
                        "command: \(Redact.scrub(args, limit: 280))",
                    ],
                    signals: signals,
                    severity: sev,
                    pid: proc.pid
                ))
                continue
            }

            // B. Active offensive / autonomous red-team / reverse-tunnel tooling
            if let hit = offensiveTools.first(where: { binName == $0.needle || binName.hasPrefix($0.needle + "-") }) {
                out.append(AuditItem(
                    id: "agent:offensive-tool:\(hit.needle):\(proc.pid)",
                    kind: .agentDefense,
                    title: "Active offensive/tunnel tool: \(binName)",
                    evidence: [
                        "pid: \(proc.pid) (user \(proc.user), parent \(proc.ppid))",
                        "tool class: \(hit.category)",
                        "command: \(Redact.scrub(args, limit: 240))",
                    ],
                    signals: ["running \(hit.category) (\(hit.needle))"],
                    severity: .high,
                    pid: proc.pid
                ))
                continue
            }

            // C. Live credential-harvesting / fake-password-prompt / browser-DB copy commands
            var harvestSignals: [String] = []
            if lower.range(of: #"security\s+(dump-keychain|find-(generic|internet)-password\s+.*-g)"#, options: .regularExpression) != nil {
                harvestSignals.append("command-line Keychain credential dump in progress")
            }
            if lower.contains("osascript") && lower.contains("display dialog") && (lower.contains("password") || lower.contains("hidden answer")) {
                harvestSignals.append("AppleScript password prompt (AMOS/Atomic stealer phishing technique)")
            }
            if (lower.contains("login data") || lower.contains("cookies.sqlite") || lower.contains("key4.db"))
                && (binName == "cp" || binName == "tar" || binName == "zip" || binName == "curl" || binName == "python3" || binName == "sqlite3") {
                harvestSignals.append("process is accessing browser credential or cookie database outside the browser")
            }
            if !harvestSignals.isEmpty {
                out.append(AuditItem(
                    id: "agent:cred-harvest:\(proc.pid)",
                    kind: .agentDefense,
                    title: "Suspicious credential access (\(binName))",
                    evidence: [
                        "pid: \(proc.pid) (user \(proc.user), parent \(proc.ppid))",
                        "command: \(Redact.scrub(args, limit: 240))",
                    ],
                    signals: harvestSignals,
                    severity: .high,
                    pid: proc.pid
                ))
            }
        }
        return out
    }

    // MARK: 4. Exposed Local AI / Dev / CDP Services on Non-Loopback Interfaces

    static func scanExposedLocalServices(sockets: [Connection]) -> [AuditItem] {
        var out: [AuditItem] = []
        var seen: Set<String> = []
        for s in sockets where s.isListening {
            guard s.local.hasPrefix("*:") || s.local.hasPrefix("0.0.0.0:") || s.local.hasPrefix("[::]:") else { continue }
            guard let colon = s.local.lastIndex(of: ":"),
                  let port = Int(s.local[s.local.index(after: colon)...]),
                  let serviceDesc = sensitiveLocalPorts[port] else { continue }
            let key = "\(s.command):\(port)"
            guard seen.insert(key).inserted else { continue }
            let high = port == 2375 || port == 9222 || port == 9229
            out.append(AuditItem(
                id: "agent:exposed-port:\(port):\(s.command)",
                kind: .agentDefense,
                title: "Exposed \(serviceDesc) (port \(port))",
                evidence: [
                    "process: \(s.command) (pid \(s.pid))",
                    "bound: \(s.local) (accessible on LAN instead of 127.0.0.1)",
                ],
                signals: ["sensitive local service listens on all network interfaces — autonomous network scanners can reach it directly"],
                severity: high ? .high : .medium,
                pid: s.pid
            ))
        }
        return out
    }

    // MARK: File metadata helpers (never return secret contents)

    private static func posixMode(_ url: URL) -> UInt16? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return UInt16(st.st_mode & 0o7777)
    }

    private static func fileSize(_ url: URL) -> Int64? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return st.st_size
    }

    private static func readPrefix(_ url: URL, maxBytes: Int) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func looksLikePrivateKeyHeader(_ url: URL) -> Bool {
        guard let head = readPrefix(url, maxBytes: 96) else { return false }
        return head.contains("-----BEGIN") && head.contains("PRIVATE KEY-----")
    }

    /// Detects unencrypted PEM or OpenSSH private keys from header/cipher-name metadata ONLY (never reads key material).
    static func isUnencryptedPrivateKey(_ url: URL) -> Bool {
        guard let head = readPrefix(url, maxBytes: 512) else { return false }
        if head.contains("-----BEGIN ENCRYPTED PRIVATE KEY-----") { return false }
        if head.contains("Proc-Type: 4,ENCRYPTED") { return false }
        if head.contains("-----BEGIN OPENSSH PRIVATE KEY-----") {
            let b64 = head.split(separator: "\n")
                .filter { !$0.hasPrefix("-----") }
                .joined()
            guard let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return false }
            // OpenSSH format: "openssh-key-v1\0" (15 bytes) + uint32 len + ciphername ("none" when unencrypted)
            let magic = Data("openssh-key-v1\0".utf8)
            guard decoded.count >= magic.count + 8, decoded.prefix(magic.count) == magic else { return false }
            let offset = magic.count
            let len = Int(decoded[offset]) << 24 | Int(decoded[offset + 1]) << 16 | Int(decoded[offset + 2]) << 8 | Int(decoded[offset + 3])
            guard len > 0, len <= 32, decoded.count >= offset + 4 + len else { return false }
            let cipher = String(data: decoded[(offset + 4)..<(offset + 4 + len)], encoding: .utf8)
            return cipher == "none"
        }
        // Classic PEM (BEGIN RSA/EC/DSA PRIVATE KEY) without Proc-Type: 4,ENCRYPTED is unencrypted.
        return head.contains("PRIVATE KEY-----")
    }
}
