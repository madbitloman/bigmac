import Foundation
import Darwin

/// Filesystem helpers shared by the scanners. Everything here is read-only except `trash`.
enum FS {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Nanosecond metadata stamp also notices atomic replacement and permission changes.
    static func stamp(_ url: URL) -> String? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec):\(st.st_ctimespec.tv_sec):\(st.st_ctimespec.tv_nsec)"
    }

    /// Paths we never touch, no matter what a scanner or the user selects.
    private static let protectedPrefixes = [
        "/System", "/usr", "/bin", "/sbin", "/private/var/db", "/Library/Apple",
        "/Library/Extensions", "/Library/Frameworks",
    ]

    static func isProtected(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path == "/" || path == home.path { return true }
        if protectedPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        // Never delete something *inside* an app bundle or a photo/mail library.
        for marker in [".app/", ".photoslibrary/", "/Library/Mail/"] where path.contains(marker) {
            return true
        }
        return false
    }

    /// True when no folder above `url` is a symlink, so the path is what it looks like.
    /// macOS's own top-level links (/tmp, /var, /etc → /private/…) count as real.
    static func parentIsReal(_ url: URL) -> Bool {
        let lexical = url.standardizedFileURL.deletingLastPathComponent().path
        let real = url.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
        return real == lexical || real == "/private" + lexical || "/private" + real == lexical
    }

    /// A folder that is really there: not itself a symlink, and not reached through one.
    /// Scanners only list what's inside such folders, so a planted link can't make them list somewhere else.
    static func isRealDirectory(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              v.isSymbolicLink != true, v.isDirectory == true else { return false }
        return parentIsReal(url)
    }

    /// Allocated size on disk, plus whether any part of the tree was unreadable.
    static func allocatedSize(of url: URL) -> (bytes: Int64, denied: Bool) {
        let result = sizeAndLastWrite(of: url, maxEntriesForDate: 0)
        return (result.bytes, result.denied)
    }

    /// Physical allocation (including directory blocks), never logical length or symlink targets.
    /// Date sampling is bounded independently of sizing: the complete tree still contributes bytes.
    static func sizeAndLastWrite(of url: URL, maxEntriesForDate: Int = 50_000) -> (bytes: Int64, lastWrite: Date?, denied: Bool) {
        guard !ScanWork.isCancelled else { return (0, nil, false) }
        var root = stat()
        guard lstat(url.path, &root) == 0 else { return (0, nil, true) }
        guard root.st_mode & S_IFMT != S_IFLNK else { return (0, nil, false) }
        func modified(_ st: stat) -> Date {
            Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        }
        var newest: Date? = modified(root)
        guard root.st_mode & S_IFMT == S_IFDIR else {
            return (Int64(root.st_blocks) * 512, newest, access(url.path, R_OK) != 0)
        }
        var bytes: Int64 = 0, seen = 0
        let denied = walk(url) { entry, _ in
            let e = entry.pointee
            if [FTS_DP, FTS_SL, FTS_SLNONE, FTS_DNR, FTS_ERR, FTS_NS].contains(Int32(e.fts_info)) { return }
            guard let st = e.fts_statp?.pointee else { return }
            bytes += Int64(st.st_blocks) * 512
            if seen < maxEntriesForDate {
                let date = modified(st)
                if date > (newest ?? .distantPast) { newest = date }
            }
            seen += 1
        }
        return (bytes, newest, denied)
    }

    /// Callbacks must not retain the entry: fts owns its lifetime. No process-wide chdir, no link following.
    @discardableResult
    static func walk(_ url: URL, visit: (UnsafeMutablePointer<FTSENT>, UnsafeMutablePointer<FTS>) -> Void) -> Bool {
        guard !ScanWork.isCancelled else { return false }
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return true }
        guard st.st_mode & S_IFMT != S_IFLNK else { return false }
        guard let path = strdup(url.path) else { return true }
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = paths.withUnsafeMutableBufferPointer({ fts_open($0.baseAddress!, FTS_PHYSICAL | FTS_NOCHDIR, nil) }) else { return true }
        defer { fts_close(tree) }
        var denied = false
        while !ScanWork.isCancelled {
            errno = 0
            guard let entry = fts_read(tree) else { if errno != 0 { denied = true }; break }
            if [FTS_DNR, FTS_ERR, FTS_NS].contains(Int32(entry.pointee.fts_info)) { denied = true }
            visit(entry, tree)
        }
        return denied
    }

    /// Direct children, or nil if the directory exists but can't be read (usually missing Full Disk Access).
    static func children(of url: URL, keys: [URLResourceKey] = []) -> [URL]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [])
    }

    struct TrashResult: Sendable {
        var freed: Int64 = 0
        var trashed: [URL] = []
        var failures: [(URL, String)] = []
    }

    static let trashDir = home.appending(path: ".Trash")

    static func isInTrash(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(trashDir.path + "/") }

    /// Moves items to the Trash (recoverable). Items already in the Trash are deleted permanently,
    /// since "trashing" them again would free nothing. Protected paths are refused.
    static func trash(_ items: [(url: URL, size: Int64)]) -> TrashResult {
        var result = TrashResult()
        for item in items {
            if isProtected(item.url) {
                result.failures.append((item.url, "protected path"))
                continue
            }
            // Never act through a symlinked folder: the item would really be somewhere other than where it was shown.
            if !parentIsReal(item.url) {
                result.failures.append((item.url, "skipped: a folder above it is a symlink"))
                continue
            }
            do {
                if isInTrash(item.url) {
                    try FileManager.default.removeItem(at: item.url)
                } else {
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                }
                result.freed += item.size
                result.trashed.append(item.url)
            } catch {
                result.failures.append((item.url, error.localizedDescription))
            }
        }
        return result
    }

    static func tildePath(_ url: URL) -> String {
        let path = url.path
        return path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
    }
}

extension Int64 {
    var bytes: String { ByteFormats.shared.file(self) }
}

/// Foundation formatters are mutable: serialize their reuse across scan workers and the UI.
final class ByteFormats: @unchecked Sendable {
    static let shared = ByteFormats()
    private let lock = NSLock()
    private let formatter = ByteCountFormatter()
    private init() { formatter.countStyle = .file }
    func file(_ bytes: Int64) -> String { lock.withLock { formatter.string(fromByteCount: bytes) } }
}
