import CryptoKit
import Foundation

/// System-wide blocking through /etc/hosts: every app that resolves names through macOS gets "no such server"
/// for ad and tracker hosts. It blocks whole servers only; page elements are the Safari blocker's job.
///
/// BigMac only ever touches its own block between the BEGIN and END markers, and only writes `0.0.0.0 <name>`
/// lines for names that pass `isServerName`, so nothing it installs can redirect a name elsewhere.
enum HostsBlocker {
    static let hostsPath = "/private/etc/hosts"
    static let beginPrefix = "# BEGIN BigMac ad blocking"
    static let endLine = "# END BigMac ad blocking"

    enum HostsError: LocalizedError {
        case malformed
        var errorDescription: String? {
            "/etc/hosts has a damaged BigMac block (a BEGIN or END line is missing or repeated). Fix it by hand first."
        }
    }

    struct Status: Equatable, Sendable {
        var installed = false
        var entries = 0
        /// Fingerprint of the installed names, to tell whether the block matches the current settings.
        var fingerprint: String?
        var malformed = false
    }

    // MARK: Names

    /// The bundled StevenBlack list plus the built-in ad, tracker, pop-up and cookie-notice servers, minus the
    /// allowed sites and their subdomains. Every name is re-validated here, whatever the file says.
    static func names(allowed: [String], listURL: URL? = bundledList) -> [String] {
        let names = baseCache.names(listURL: listURL)
        let allowed = allowed.map { $0.lowercased() }.filter(isServerName)
        guard !allowed.isEmpty else { return names }
        return names.filter { name in !allowed.contains { name == $0 || name.hasSuffix("." + $0) } }
    }

    private static let baseCache = BaseCache()

    private final class BaseCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (stamp: String?, names: [String])] = [:]

        func names(listURL: URL?) -> [String] {
            let url = listURL?.resolvingSymlinksInPath().standardizedFileURL
            let key = url?.path ?? "<built-in>"
            let stamp = url.flatMap(FS.stamp)
            return lock.withLock {
                if let hit = entries[key], hit.stamp == stamp { return hit.names }
                let names = HostsBlocker.loadBase(url)
                if entries.count >= 8 { entries.removeAll() }
                entries[key] = (stamp, names)
                return names
            }
        }
    }

    private static func loadBase(_ listURL: URL?) -> [String] {
        var names = Set<String>()
        if let listURL, let text = try? String(contentsOf: listURL, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                names.insert(String(line).trimmingCharacters(in: .whitespaces).lowercased())
            }
        }
        for name in BlockerEngine.hostsDomains {
            names.insert(name.lowercased())
        }
        return names.filter(isServerName).sorted()
    }

    /// A name that may go after `0.0.0.0` in /etc/hosts: at most 253 characters, two or more labels separated by
    /// dots, each 1 to 63 of a-z, 0-9 and hyphens (never first or last), and a letter in the last label, so it's
    /// never an address. Anything else (spaces, newlines, upper case, a trailing dot) is refused.
    /// Zero-allocation single-pass UTF-8 byte scan (motivated by the Blood vs Swift benchmark).
    static func isServerName(_ name: String) -> Bool {
        let utf8 = name.utf8
        let count = utf8.count
        guard count > 0, count <= 253 else { return false }
        var labels = 0
        var labelLen = 0
        var curHasAlpha = false
        var prev: UInt8 = 0
        for b in utf8 {
            if b == 46 { // '.'
                guard labelLen > 0, labelLen <= 63, prev != 45 else { return false }
                labels += 1
                labelLen = 0
                curHasAlpha = false
            } else {
                if labelLen == 0, b == 45 { return false } // leading '-'
                let isLower = b >= 97 && b <= 122
                let isDigit = b >= 48 && b <= 57
                guard isLower || isDigit || b == 45 else { return false }
                if isLower { curHasAlpha = true }
                labelLen += 1
            }
            prev = b
        }
        guard labelLen > 0, labelLen <= 63, prev != 45 else { return false }
        labels += 1
        return labels >= 2 && curHasAlpha
    }

    /// Resources/hosts-blocklist.txt in the app bundle, or in the checkout for unbundled debug runs.
    static var bundledList: URL? {
        let candidates = [Bundle.main.resourceURL?.appending(path: "hosts-blocklist.txt"),
                          URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Resources/hosts-blocklist.txt")]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func fingerprint(_ names: [String]) -> String {
        SHA256.hash(data: Data(names.joined(separator: "\n").utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The block BigMac appends, markers included; empty for no valid names.
    static func block(for names: [String]) -> String {
        let safe = names.filter(isServerName)
        guard !safe.isEmpty else { return "" }
        return "\(beginPrefix) (\(fingerprint(safe))): managed by BigMac, turn it off in BigMac > Ad Blocking\n"
            + safe.map { "0.0.0.0 \($0)\n" }.joined() + endLine + "\n"
    }

    // MARK: Reading and splicing (pure, so the self-test can check them)

    static func status(of hosts: String) -> Status {
        let lines = hosts.split(separator: "\n", omittingEmptySubsequences: false)
        let beginIndices = lines.indices.filter { lines[$0].hasPrefix(beginPrefix) }
        let endIndices = lines.indices.filter { lines[$0] == endLine }
        guard beginIndices.count == endIndices.count, beginIndices.count <= 1 else { return Status(malformed: true) }
        guard let bIdx = beginIndices.first, let eIdx = endIndices.first else { return Status() }
        guard bIdx < eIdx else { return Status(malformed: true) }
        let begin = lines[bIdx]
        let inside = managedLines(hosts)
        let fingerprint = begin.firstRange(of: /\(([0-9a-f]{12})\)/).map { String(begin[$0].dropFirst().dropLast()) }
        return Status(installed: true, entries: inside.count, fingerprint: fingerprint)
    }

    /// `hosts` without BigMac's block, then `block` (which may be empty, to turn blocking off).
    /// Mirrors the awk that root runs, so the self-test can check that applying twice changes nothing.
    static func splice(_ hosts: String, block: String) throws -> String {
        guard !status(of: hosts).malformed else { throw HostsError.malformed }
        var kept: [Substring] = []
        var skipping = false
        var lines = hosts.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        for line in lines {
            if line.hasPrefix(beginPrefix) { skipping = true }
            if !skipping { kept.append(line) }
            if line == endLine { skipping = false }
        }
        return kept.map { $0 + "\n" }.joined() + block
    }

    /// The `0.0.0.0 <name>` lines inside BigMac's block: the only lines the Security audit leaves out, so
    /// anything else slipped between the markers is still reported.
    static func managedLines(_ hosts: String) -> Set<String> {
        var out = Set<String>()
        var inside = false
        for line in hosts.split(separator: "\n") {
            if line.hasPrefix(beginPrefix) { inside = true; continue }
            if line == endLine { inside = false; continue }
            if inside, line.hasPrefix("0.0.0.0 "), isServerName(String(line.dropFirst(8))) {
                out.insert(String(line))
            }
        }
        return out
    }

    // MARK: Installing

    /// The AppleScript that runs `rootScript`, with or without the admin prompt. The self-test runs it without,
    /// against a fixture file, so the exact command string that root runs is exercised.
    static func appleScript(blockFile: String, hash: String, hosts: String = hostsPath, flush: Bool = true, admin: Bool) -> String {
        let shell = rootScript(blockFile: blockFile, hash: hash, hosts: hosts, flush: flush).joined(separator: "\n")
        return "do shell script \"\(Removal.appleScriptEscape(shell))\"" + (admin ? " with administrator privileges" : "")
    }

    /// Root's half: copy the block into a fresh folder only root can write, check its SHA-256 against what BigMac
    /// wrote, refuse a damaged section, then splice. Each check exits on its own, since set -e doesn't stop on a
    /// failed test inside an && list.
    static func rootScript(blockFile: String, hash: String, hosts: String, flush: Bool) -> [String] {
        let q = Removal.q
        let h = q(hosts)
        return [
            "set -e",
            "S=$(/usr/bin/mktemp -d /private/var/tmp/bigmac-hosts.XXXXXX)",
            "T=$(/usr/bin/mktemp \"$(/usr/bin/dirname \(h))/.bigmac-hosts.XXXXXX\")",
            "trap '/bin/rm -rf \"$S\" \"$T\"' EXIT",
            "[ ! -L \(h) ] || exit 1",
            "/bin/cat < \(q(blockFile)) > \"$S/block\"",
            "[ \"$(/usr/bin/shasum -a 256 \"$S/block\" | /usr/bin/cut -d ' ' -f 1)\" = \(q(hash)) ] || exit 1",
            "B=$(/usr/bin/grep -c \(q("^" + beginPrefix)) \(h) || true)",
            "E=$(/usr/bin/grep -cx \(q(endLine)) \(h) || true)",
            "[ \"$B\" = \"$E\" ] || exit 1",
            "[ \"$B\" -le 1 ] || exit 1",
            "if [ \"$B\" -eq 1 ]; then BL=$(/usr/bin/grep -n \(q("^" + beginPrefix)) \(h) | /usr/bin/cut -d: -f1); EL=$(/usr/bin/grep -nx \(q(endLine)) \(h) | /usr/bin/cut -d: -f1); [ \"$BL\" -lt \"$EL\" ] || exit 1; fi",
            "/usr/bin/awk \(q(awkProgram)) \(h) > \"$T\"",
            "/bin/cat \"$S/block\" >> \"$T\"",
            "/bin/chmod 0644 \"$T\"",
            // Atomic rename on the same filesystem avoids exposing a half-written /etc/hosts to resolvers.
            "/bin/mv -f \"$T\" \(h)",
        ] + (flush ? ["/usr/bin/dscacheutil -flushcache", "/usr/bin/killall -HUP mDNSResponder || true"] : [])
    }

    /// What root runs to drop the old block; the self-test checks it against `splice`.
    static let awkProgram = "index($0, \"\(beginPrefix)\") == 1 {s=1} !s {print} $0 == \"\(endLine)\" {s=0}"

    /// Replaces BigMac's block in /etc/hosts with one for `names` (none removes it), behind one admin prompt.
    /// Root copies the block into a folder only it can write, checks its SHA-256 against what BigMac wrote, and
    /// only then splices it in, so another process running as the user can't swap in its own entries.
    /// Blocks while the prompt is open: call off the main actor. Returns nil on success, else what went wrong.
    static func install(names: [String]) -> String? {
        let current = (try? String(contentsOfFile: hostsPath, encoding: .utf8)) ?? ""
        if status(of: current).malformed { return HostsError.malformed.errorDescription }
        let block = block(for: names)
        let dir = FileManager.default.temporaryDirectory.appending(path: "BigMac hosts \(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return error.localizedDescription }
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "block")
        do { try Data(block.utf8).write(to: file) } catch { return error.localizedDescription }
        let hash = SHA256.hash(data: Data(block.utf8)).map { String(format: "%02x", $0) }.joined()

        // Same 5-minute allowance as Removal: the clock runs while the password prompt is open.
        if Shell.run("/usr/bin/osascript", ["-e", appleScript(blockFile: file.path, hash: hash, admin: true)], timeout: 300) == nil {
            let now = (try? String(contentsOfFile: hostsPath, encoding: .utf8)) ?? ""
            return now == current ? "Cancelled, or the admin script failed; /etc/hosts is unchanged." : nil
        }
        return nil
    }
}
