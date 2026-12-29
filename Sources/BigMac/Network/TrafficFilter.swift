import CryptoKit
import Darwin
import Foundation

/// Active macOS traffic filtering & attack-defense controls built on native kernel mechanisms:
///   1. Application Firewall (`socketfilterfw`): global enable, Stealth Mode (drops port-scan / ICMP probes),
///      and Block-All-Incoming mode.
///   2. Packet Filter (`pf`) scoped anchor (`com.bigmac`): kernel-level IP/CIDR block table for blocking
///      malicious remotes, C2 servers, or suspicious peers directly from the Network pane, plus packet scrubbing.
///
/// Follows BigMac's privileged-write discipline: every IP/CIDR is strictly validated, only BigMac's marked
/// anchor reference in `/etc/pf.conf` is ever touched, and root verifies the SHA-256 of every staged file
/// before installing atomically.
enum TrafficFilter {
    static let pfConfPath = "/private/etc/pf.conf"
    static let anchorName = "com.bigmac"
    static let anchorPath = "/private/etc/pf.anchors/com.bigmac"
    static let beginMarker = "# BEGIN BigMac traffic filter"
    static let endMarker = "# END BigMac traffic filter"
    private static let socketFilterFW = "/usr/libexec/ApplicationFirewall/socketfilterfw"

    struct FirewallPosture: Equatable, Sendable {
        var firewallEnabled: Bool?
        var stealthMode: Bool?
        var blockAllIncoming: Bool?
        var pfEnabled: Bool?
        var blockedIPs: [String] = []
        var scrubEnabled: Bool = false
    }

    // MARK: Validation (pure)

    /// Accepts a single IPv4, IPv6, or CIDR address (e.g. `203.0.113.45`, `198.51.100.0/24`, `2001:db8::1/64`).
    /// Rejects loopback, unspecified (`0.0.0.0` / `::`), whitespace, comments, or any pf metacharacters.
    static func isValidBlockTarget(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s == raw, s.count <= 64 else { return false }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return false }
        let addrStr = String(parts[0])

        var v4 = in_addr()
        if inet_pton(AF_INET, addrStr, &v4) == 1 {
            // Refuse loopback (127.0.0.0/8) and unspecified (0.0.0.0) so a user can't lock out localhost.
            let hostOrder = UInt32(bigEndian: v4.s_addr)
            if hostOrder == 0 || (hostOrder >> 24) == 127 { return false }
            if parts.count == 2 {
                guard let prefix = Int(parts[1]), (8...32).contains(prefix) else { return false }
            }
            return true
        }

        var v6 = in6_addr()
        if inet_pton(AF_INET6, addrStr, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            let isAllZero = bytes.allSatisfy { $0 == 0 }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
            if isAllZero || isLoopback { return false }
            if parts.count == 2 {
                guard let prefix = Int(parts[1]), (16...128).contains(prefix) else { return false }
            }
            return true
        }

        return false
    }

    /// Normalizes a list of targets: validates, deduplicates, and sorts canonically.
    static func normalizedTargets(_ raw: [String]) -> [String] {
        Array(Set(raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter(isValidBlockTarget))).sorted()
    }

    /// Generates the contents of `/etc/pf.anchors/com.bigmac`.
    static func anchorRules(blocked: [String], scrub: Bool) -> String {
        let targets = normalizedTargets(blocked)
        var lines = [
            "# Managed by BigMac — kernel packet filter rules for blocked IPs and traffic scrubbing.",
        ]
        if scrub {
            // Normalizes fragmented/malformed packets and drops invalid TCP flag combos (Xmas/Null scans).
            lines.append("scrub in all")
        }
        if !targets.isEmpty {
            lines.append("table <bigmac_blocked> persist { \(targets.joined(separator: ", ")) }")
            lines.append("block drop in quick from <bigmac_blocked> to any")
            lines.append("block drop out quick from any to <bigmac_blocked>")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Extracts blocked IPs currently persisted in an anchor file's contents.
    static func parseAnchor(_ contents: String) -> (blocked: [String], scrub: Bool) {
        var blocked: [String] = []
        var scrub = false
        for line in contents.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == "scrub in all" { scrub = true }
            if t.hasPrefix("table <bigmac_blocked>"),
               let open = t.firstIndex(of: "{"),
               let close = t.lastIndex(of: "}"),
               open < close {
                let inner = t[t.index(after: open)..<close]
                for token in inner.split(separator: ",") {
                    let candidate = token.trimmingCharacters(in: .whitespaces)
                    if isValidBlockTarget(candidate) { blocked.append(candidate) }
                }
            }
        }
        return (normalizedTargets(blocked), scrub)
    }

    /// The marked snippet appended to `/etc/pf.conf` to load BigMac's anchor.
    static func pfConfBlock(active: Bool) -> String {
        guard active else { return "" }
        return """
        \(beginMarker)
        anchor "\(anchorName)"
        load anchor "\(anchorName)" from "\(anchorPath)"
        \(endMarker)

        """
    }

    /// Pure splice for `/etc/pf.conf` (mirrors the awk root executes).
    static func splicePfConf(_ current: String, active: Bool) -> String? {
        let lines = current.split(separator: "\n", omittingEmptySubsequences: false)
        let beginIndices = lines.indices.filter { lines[$0] == beginMarker }
        let endIndices = lines.indices.filter { lines[$0] == endMarker }
        guard beginIndices.count == endIndices.count, beginIndices.count <= 1 else { return nil }
        if let b = beginIndices.first, let e = endIndices.first, b >= e { return nil }
        var kept: [Substring] = []
        var skipping = false
        var list = lines
        if list.last == "" { list.removeLast() }
        for line in list {
            if line == beginMarker { skipping = true }
            if !skipping { kept.append(line) }
            if line == endMarker { skipping = false }
        }
        return kept.map { $0 + "\n" }.joined() + pfConfBlock(active: active)
    }

    // MARK: Reading status (read-only, no admin required)

    static func readPosture() -> FirewallPosture {
        let out = Shell.batch([
            .init(tool: socketFilterFW, args: ["--getglobalstate"], anyStatus: true),
            .init(tool: socketFilterFW, args: ["--getstealthmode"], anyStatus: true),
            .init(tool: socketFilterFW, args: ["--getblockall"], anyStatus: true),
        ])
        var p = FirewallPosture()
        if let s = out[0] { p.firewallEnabled = s.localizedCaseInsensitiveContains("enabled") && !s.localizedCaseInsensitiveContains("disabled") }
        if let s = out[1] { p.stealthMode = s.localizedCaseInsensitiveContains("enabled") || s.localizedCaseInsensitiveContains("mode is on") }
        if let s = out[2] { p.blockAllIncoming = s.localizedCaseInsensitiveContains("enabled") || s.localizedCaseInsensitiveContains("mode is on") }
        if let anchorText = try? String(contentsOfFile: anchorPath, encoding: .utf8) {
            let parsed = parseAnchor(anchorText)
            p.blockedIPs = parsed.blocked
            p.scrubEnabled = parsed.scrub
            p.pfEnabled = !parsed.blocked.isEmpty || parsed.scrub
        } else {
            p.pfEnabled = false
        }
        return p
    }

    // MARK: Applying changes (one admin prompt, SHA-256 verified)

    /// Enables or updates macOS Application Firewall and Stealth Mode (drops unsolicited scans/ICMP probes).
    static func applyAppFirewall(enabled: Bool, stealth: Bool) -> String? {
        let fwFlag = enabled ? "on" : "off"
        let stealthFlag = stealth ? "on" : "off"
        let script = [
            "set -e",
            "\(Removal.q(socketFilterFW)) --setglobalstate \(fwFlag)",
            "\(Removal.q(socketFilterFW)) --setstealthmode \(stealthFlag)",
        ].joined(separator: "\n")
        let appleScript = "do shell script \"\(Removal.appleScriptEscape(script))\" with administrator privileges"
        if Shell.run("/usr/bin/osascript", ["-e", appleScript], timeout: 300) == nil {
            return "Cancelled or failed to update macOS Application Firewall."
        }
        return nil
    }

    /// Writes `/etc/pf.anchors/com.bigmac`, splices the anchor into `/etc/pf.conf`, and reloads `pfctl`.
    /// When `blocked` is empty and `scrub` is false, removes BigMac's anchor cleanly.
    static func applyPacketFilter(blocked: [String], scrub: Bool) -> String? {
        let targets = normalizedTargets(blocked)
        let active = !targets.isEmpty || scrub
        let anchorBody = active ? anchorRules(blocked: targets, scrub: scrub) : ""
        let pfSnippet = pfConfBlock(active: active)

        let dir = FileManager.default.temporaryDirectory.appending(path: "BigMac pf \(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return error.localizedDescription }
        defer { try? FileManager.default.removeItem(at: dir) }

        let anchorFile = dir.appending(path: "anchor")
        let snippetFile = dir.appending(path: "snippet")
        do {
            try Data(anchorBody.utf8).write(to: anchorFile)
            try Data(pfSnippet.utf8).write(to: snippetFile)
        } catch { return error.localizedDescription }

        let anchorHash = SHA256.hash(data: Data(anchorBody.utf8)).map { String(format: "%02x", $0) }.joined()
        let snippetHash = SHA256.hash(data: Data(pfSnippet.utf8)).map { String(format: "%02x", $0) }.joined()

        let script = rootPfScript(anchorFile: anchorFile.path, anchorHash: anchorHash,
                                  snippetFile: snippetFile.path, snippetHash: snippetHash,
                                  active: active).joined(separator: "\n")
        let appleScript = "do shell script \"\(Removal.appleScriptEscape(script))\" with administrator privileges"
        if Shell.run("/usr/bin/osascript", ["-e", appleScript], timeout: 300) == nil {
            return "Cancelled or failed to update macOS Packet Filter (pf)."
        }
        return nil
    }

    static let pfAwkProgram = "$0 == \"\(beginMarker)\" {s=1} !s {print} $0 == \"\(endMarker)\" {s=0}"

    static func rootPfScript(anchorFile: String, anchorHash: String,
                             snippetFile: String, snippetHash: String,
                             pfConf: String = pfConfPath, anchorDest: String = anchorPath,
                             active: Bool, reload: Bool = true) -> [String] {
        let q = Removal.q
        var lines = [
            "set -e",
            "S=$(/usr/bin/mktemp -d /private/var/tmp/bigmac-pf.XXXXXX)",
            "trap '/bin/rm -rf \"$S\"' EXIT",
            "[ ! -L \(q(pfConf)) ] || exit 1",
            "[ ! -L \(q(anchorDest)) ] || exit 1",
            "/bin/cat < \(q(anchorFile)) > \"$S/anchor\"",
            "[ \"$(/usr/bin/shasum -a 256 \"$S/anchor\" | /usr/bin/cut -d ' ' -f 1)\" = \(q(anchorHash)) ] || exit 1",
            "/bin/cat < \(q(snippetFile)) > \"$S/snippet\"",
            "[ \"$(/usr/bin/shasum -a 256 \"$S/snippet\" | /usr/bin/cut -d ' ' -f 1)\" = \(q(snippetHash)) ] || exit 1",
            "B=$(/usr/bin/grep -cx \(q(beginMarker)) \(q(pfConf)) || true)",
            "E=$(/usr/bin/grep -cx \(q(endMarker)) \(q(pfConf)) || true)",
            "[ \"$B\" = \"$E\" ] || exit 1",
            "[ \"$B\" -le 1 ] || exit 1",
            "if [ \"$B\" -eq 1 ]; then BL=$(/usr/bin/grep -nx \(q(beginMarker)) \(q(pfConf)) | /usr/bin/cut -d: -f1); EL=$(/usr/bin/grep -nx \(q(endMarker)) \(q(pfConf)) | /usr/bin/cut -d: -f1); [ \"$BL\" -lt \"$EL\" ] || exit 1; fi",
            "/usr/bin/awk \(q(pfAwkProgram)) \(q(pfConf)) > \"$S/pf.conf\"",
            "/bin/cat \"$S/snippet\" >> \"$S/pf.conf\"",
            "/bin/chmod 0644 \"$S/pf.conf\" \"$S/anchor\"",
        ]
        if active {
            lines.append("/usr/bin/install -m 0644 \"$S/anchor\" \(q(anchorDest))")
        } else {
            lines.append("/bin/rm -f \(q(anchorDest))")
        }
        lines.append("/bin/mv -f \"$S/pf.conf\" \(q(pfConf))")
        if reload {
            lines.append("/sbin/pfctl -f \(q(pfConf)) >/dev/null 2>&1")
            if active {
                lines.append("/sbin/pfctl -e >/dev/null 2>&1 || true")
            }
        }
        return lines
    }
}
