import CryptoKit
import Foundation

struct DuplicateGroup: Identifiable, Sendable {
    let id: String  // full-content SHA256
    let size: Int64
    let files: [URL]
    var dates: [URL: FileDates] = [:]
    var wasted: Int64 { size * Int64(files.count - 1) }

    struct FileDates: Sendable {
        let creation: Date?
        let modification: Date?
    }
}

/// Finds byte-identical files: size → distinct inodes → sampled SHA256 → full SHA256.
/// Hardlinks (same inode) are collapsed so they don't count as reclaimable space.
enum DuplicateFinder {
    typealias Progress = @Sendable (String) -> Void
    typealias Scan = @Sendable ([URL], Int64, @escaping Progress) -> [DuplicateGroup]
    static func find(roots: [URL], minSize: Int64 = 1024 * 1024, progress: @escaping @Sendable (String) -> Void = { _ in }) -> [DuplicateGroup] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var bySize: [Int64: [URL]] = [:]
        var scanned = 0
        progress("Indexing…")

        // Resolve each root once, so every path found is the file's real location (trash refuses symlinked folders).
        for root in roots.map({ $0.resolvingSymlinksInPath() }) {
            if ScanWork.isCancelled { return [] }
            let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true })
            while let url = enumerator?.nextObject() as? URL {
                if ScanWork.isCancelled { return [] }
                guard let v = try? url.resourceValues(forKeys: keys),
                      v.isRegularFile == true, v.isSymbolicLink != true,
                      let size = v.fileSize, Int64(size) >= minSize else { continue }
                bySize[Int64(size), default: []].append(url)
                scanned += 1
                if scanned % 500 == 0 { progress("Indexed \(scanned) files…") }
            }
        }

        let candidates = bySize.filter { $0.value.count > 1 }.map { ($0.key, uniqueInodes($0.value)) }.filter { $0.1.count > 1 }
        let count = candidates.reduce(0) { $0 + $1.1.count }
        let completed = ScanCounter()
        progress("Comparing \(count) candidate files…")
        let sampled = ScanWork.map(candidates) { size, unique -> [SampleGroup] in
            var byPartial: [String: [SampledFile]] = [:]
            for url in unique {
                guard !ScanWork.isCancelled else { return [] }
                if let stamp = FS.stamp(url), let digest = sampledHash(url, size: size), FS.stamp(url) == stamp {
                    byPartial[digest, default: []].append(SampledFile(url: url, stamp: stamp))
                }
                let done = completed.increment()
                if done.isMultiple(of: 16) || done == count { progress("Sampling \(done)/\(count)…") }
            }
            return byPartial.compactMap { digest, files in
                files.count > 1 ? SampleGroup(size: size, digest: digest, files: files) : nil
            }
        }.flatMap { $0 }
        let fullCount = sampled.reduce(0) { $0 + $1.files.count }
        let fullCompleted = ScanCounter()
        progress("Comparing \(fullCount) candidate files…")
        let groups = ScanWork.map(sampled) { sample -> [DuplicateGroup] in
            var byFull: [String: [URL]] = [:]
            for file in sample.files {
                guard !ScanWork.isCancelled else { return [] }
                // Small files were fully hashed during sampling; all files must still match their snapshot.
                if FS.stamp(file.url) == file.stamp,
                   let digest = sample.size <= 192 * 1024 ? sample.digest : hash(file.url, limit: nil),
                   FS.stamp(file.url) == file.stamp {
                    byFull[digest, default: []].append(file.url)
                }
                let done = fullCompleted.increment()
                progress("Hashing \(done)/\(fullCount)…")
            }
            return byFull.compactMap { digest, same in
                guard same.count > 1 else { return nil }
                let dates = Dictionary(uniqueKeysWithValues: same.map { url in
                    let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                    return (url, DuplicateGroup.FileDates(creation: v?.creationDate, modification: v?.contentModificationDate))
                })
                return DuplicateGroup(id: digest, size: sample.size, files: same.sorted { $0.path < $1.path }, dates: dates)
            }
        }.flatMap { $0 }
        guard !ScanWork.isCancelled else { return [] }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    private struct SampledFile: Sendable {
        let url: URL
        let stamp: String
    }

    private struct SampleGroup: Sendable {
        let size: Int64
        let digest: String
        let files: [SampledFile]
    }

    private static func uniqueInodes(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { url in
            guard !ScanWork.isCancelled else { return false }
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return false }
            return seen.insert("\(st.st_dev):\(st.st_ino)").inserted
        }
    }

    /// O_NOFOLLOW also refuses a symlink substituted after enumeration.
    private static func openRegular(_ url: URL) -> FileHandle? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { close(fd); return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func sampledHash(_ url: URL, size: Int64) -> String? {
        if size <= 192 * 1024 { return hash(url, limit: nil) }
        guard !ScanWork.isCancelled, let handle = openRegular(url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            for offset in [Int64(0), (size - 64 * 1024) / 2, size - 64 * 1024] {
                guard !ScanWork.isCancelled else { return nil }
                try handle.seek(toOffset: UInt64(offset))
                guard let data = try handle.read(upToCount: 64 * 1024), data.count == 64 * 1024 else { return nil }
                hasher.update(data: data)
            }
        } catch { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// SHA256 of the first `limit` bytes (or the whole file), streamed in 1 MB chunks.
    static func hash(_ url: URL, limit: Int?) -> String? {
        guard !ScanWork.isCancelled, let handle = openRegular(url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = limit ?? Int.max
        while remaining > 0 {
            guard !ScanWork.isCancelled else { return nil }
            let chunk = min(remaining, 1024 * 1024)
            let data: Data
            do { data = try handle.read(upToCount: chunk) ?? Data() } catch { return nil }
            if data.isEmpty { break }
            hasher.update(data: data)
            remaining -= data.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
