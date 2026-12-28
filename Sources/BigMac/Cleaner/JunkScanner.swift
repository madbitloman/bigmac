import Foundation
import Darwin

enum JunkCategory: String, CaseIterable, Sendable, Identifiable {
    case userCaches, logs, developer, packageCaches, docker, trash, screenshots, orphanedAppData, localDatabases, oldDownloads, largeFiles

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userCaches: "App caches"
        case .logs: "Logs & crash reports"
        case .developer: "Xcode & simulator junk"
        case .packageCaches: "Package manager caches"
        case .docker: "Docker (unused)"
        case .trash: "Trash"
        case .screenshots: "Screenshots & recordings"
        case .orphanedAppData: "Leftovers of removed apps"
        case .localDatabases: "Local databases"
        case .oldDownloads: "Old downloads (90+ days)"
        case .largeFiles: "Large files (500 MB+)"
        }
    }

    var symbol: String {
        switch self {
        case .userCaches: "archivebox"
        case .logs: "doc.text"
        case .developer: "hammer"
        case .packageCaches: "shippingbox"
        case .docker: "cube.box"
        case .trash: "trash"
        case .screenshots: "camera.viewfinder"
        case .orphanedAppData: "questionmark.folder"
        case .localDatabases: "cylinder.split.1x2"
        case .oldDownloads: "arrow.down.circle"
        case .largeFiles: "externaldrive"
        }
    }

    /// Regenerable data is safe to clean; these hold user files or state and need a human look.
    var isUserData: Bool { [.screenshots, .orphanedAppData, .localDatabases, .oldDownloads, .largeFiles].contains(self) }
}

struct JunkItem: Identifiable, Sendable, Hashable {
    var id: URL { url }
    let url: URL
    let category: JunkCategory
    let size: Int64
    var detail: String? = nil
    var date: Date? = nil
    /// Set when the item must not be removed right now (e.g. a running database).
    var blocked: String? = nil
    /// Per-item "needs a human look", on top of the category default.
    var review = false
    var docker: DockerRef? = nil

    var needsReview: Bool { review || category.isUserData }
    var displayPath: String { docker != nil ? url.path.removingPercentEncoding ?? url.path : FS.tildePath(url) }
}

struct CategoryResult: Sendable {
    var items: [JunkItem] = []
    var denied = false
    var note: String? = nil
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

enum JunkScanner {
    private static let home = FS.home

    static func scan(_ category: JunkCategory) -> CategoryResult {
        guard !ScanWork.isCancelled else { return CategoryResult() }
        switch category {
        case .userCaches:
            return childrenOf([home.appending(path: "Library/Caches")], category)
        case .logs:
            return childrenOf([
                home.appending(path: "Library/Logs"),
                home.appending(path: "Library/Logs/DiagnosticReports"),
            ], category)
        case .developer:
            return childrenOf([
                home.appending(path: "Library/Developer/Xcode/DerivedData"),
                home.appending(path: "Library/Developer/Xcode/iOS DeviceSupport"),
                home.appending(path: "Library/Developer/Xcode/watchOS DeviceSupport"),
                home.appending(path: "Library/Developer/CoreSimulator/Caches"),
            ], category)
        case .packageCaches:
            return wholeDirs([
                home.appending(path: ".npm/_cacache"),
                home.appending(path: ".yarn/berry/cache"),
                home.appending(path: ".pnpm-store"),
                home.appending(path: ".gradle/caches"),
                home.appending(path: ".cache/pip"),
                home.appending(path: ".cocoapods/repos"),
                home.appending(path: "Library/Caches/CocoaPods"),
            ], category)
        case .docker:
            return DockerScanner.scan()
        case .trash:
            return childrenOf([home.appending(path: ".Trash")], category)
        case .screenshots:
            return ScreenshotScanner.scan()
        case .orphanedAppData:
            return OrphanScanner.scan()
        case .localDatabases:
            return DatabaseScanner.scan()
        case .oldDownloads:
            return oldDownloads()
        case .largeFiles:
            return largeFiles(minBytes: 500 * 1024 * 1024)
        }
    }

    /// Each child of the given folders becomes one cleanable item.
    private static func childrenOf(_ dirs: [URL], _ category: JunkCategory) -> CategoryResult {
        var result = CategoryResult()
        var seen = Set<String>()
        let scannedDirs = Set(dirs.map(FS.key))
        // A cache folder replaced by a symlink is skipped: its "children" would be whatever folder it points at.
        var candidates: [URL] = []
        for dir in dirs where FS.isRealDirectory(dir) && !ScanWork.isCancelled {
            guard let kids = FS.children(of: dir) else { result.denied = true; continue }
            for kid in kids where seen.insert(FS.key(kid)).inserted {
                if !scannedDirs.contains(FS.key(kid)) { candidates.append(kid) }
            }
        }
        let sized = size(candidates, category)
        result.items = sized.items
        result.denied = result.denied || sized.denied
        return result
    }

    private static func wholeDirs(_ dirs: [URL], _ category: JunkCategory) -> CategoryResult {
        size(dirs.filter(FS.isRealDirectory), category)
    }

    private static func size(_ urls: [URL], _ category: JunkCategory) -> CategoryResult {
        let entries = ScanWork.map(urls) { url in (url, FS.allocatedSize(of: url)) }
        return CategoryResult(items: entries.compactMap { url, value in
            value.bytes > 0 ? JunkItem(url: url, category: category, size: value.bytes) : nil
        }.sorted { $0.size > $1.size }, denied: entries.contains { $0.1.denied })
    }

    private static func oldDownloads(olderThanDays days: Int = 90) -> CategoryResult {
        var result = CategoryResult()
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey]
        // Listed at its real location, so a Downloads folder kept elsewhere via a symlink still shows (and trashes) correctly.
        guard let kids = FS.children(of: home.appending(path: "Downloads").resolvingSymlinksInPath(), keys: keys) else {
            result.denied = true
            return result
        }
        for kid in kids where !kid.lastPathComponent.hasPrefix(".") {
            if ScanWork.isCancelled { break }
            let v = try? kid.resourceValues(forKeys: Set(keys))
            let date = v?.addedToDirectoryDate ?? v?.contentModificationDate ?? .distantFuture
            guard date < cutoff else { continue }
            let (size, _) = FS.allocatedSize(of: kid)
            result.items.append(JunkItem(url: kid, category: .oldDownloads, size: size))
        }
        result.items.sort { $0.size > $1.size }
        return result
    }

    /// Big files in the home folder, outside ~/Library and app/photo packages.
    static func largeFiles(minBytes: Int64, root: URL = home) -> CategoryResult {
        var result = CategoryResult()
        let packages: Set<String> = ["app", "photoslibrary", "photolibrary", "bundle", "framework", "xcodeproj",
                                     "xcworkspace", "playground", "rtfd", "plugin", "appex", "pkg", "pages", "numbers", "key"]
        result.denied = FS.walk(root) { entry, tree in
            let e = entry.pointee
            guard e.fts_level > 0 else { return }
            let name = withUnsafePointer(to: &entry.pointee.fts_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.fts_namelen) + 1) { String(cString: $0) }
            }
            let hidden = name.hasPrefix(".")
            if e.fts_info == FTS_D {
                let ext = name.split(separator: ".").last.map(String.init)?.lowercased() ?? ""
                if hidden || (e.fts_level == 1 && name == "Library") || packages.contains(ext) {
                    fts_set(tree, entry, FTS_SKIP)
                }
                return
            }
            guard !hidden, e.fts_info == FTS_F, let st = e.fts_statp?.pointee else { return }
            let bytes = Int64(st.st_blocks) * 512
            if bytes >= minBytes {
                result.items.append(JunkItem(url: URL(filePath: String(cString: e.fts_path)), category: .largeFiles, size: bytes))
            }
        }
        result.items.sort { $0.size > $1.size }
        return result
    }
}
