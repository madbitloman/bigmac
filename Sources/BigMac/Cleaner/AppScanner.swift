import CoreServices
import Darwin
import Foundation

struct AppInfo: Identifiable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let bundleID: String?
    let version: String?
    let size: Int64
    /// nil means Spotlight has no record — "unknown", not "never used".
    let lastUsed: Date?
    let removable: Bool
    /// True when the bundle is owned by root or isn't directly writable by the current user (e.g. `.pkg`-installed apps like TeamViewer).
    let needsAdmin: Bool
    let leftovers: [URL]
    let leftoverSize: Int64
    /// Matching LaunchAgents, LaunchDaemons, and PrivilegedHelperTools installed alongside this app.
    let launchItems: [URL]

    init(url: URL, name: String, bundleID: String?, version: String?, size: Int64, lastUsed: Date?,
         removable: Bool, needsAdmin: Bool = false, leftovers: [URL], leftoverSize: Int64, launchItems: [URL] = []) {
        self.url = url
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.size = size
        self.lastUsed = lastUsed
        self.removable = removable
        self.needsAdmin = needsAdmin
        self.leftovers = leftovers
        self.leftoverSize = leftoverSize
        self.launchItems = launchItems
    }

    var isApple: Bool { bundleID?.hasPrefix("com.apple.") ?? false }

    func isUnused(days: Int) -> Bool {
        guard let lastUsed else { return false }
        return lastUsed < Date().addingTimeInterval(-Double(days) * 86_400)
    }
}

enum AppScanner {
    typealias Progress = @Sendable (Int, Int) -> Void
    typealias Scan = @Sendable (@escaping Progress) -> [AppInfo]
    static let roots = [URL(filePath: "/Applications"), FS.home.appending(path: "Applications")]

    static func installedBundleIDs(in roots: [URL] = roots) -> Set<String> {
        Set(discover(in: roots).compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    static func discover(in roots: [URL] = roots) -> [URL] {
        var bundles: [URL] = []
        for root in roots where FS.isRealDirectory(root) && !ScanWork.isCancelled {
            for kid in FS.children(of: root) ?? [] {
                guard !ScanWork.isCancelled, FS.isRealDirectory(kid) else { continue }
                if kid.pathExtension == "app" {
                    bundles.append(kid)
                } else if (try? kid.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    // One level of folders, e.g. /Applications/Utilities or vendor folders.
                    bundles += (FS.children(of: kid) ?? []).filter { $0.pathExtension == "app" && FS.isRealDirectory($0) }
                }
            }
        }
        return Array(Set(bundles)).sorted { $0.path < $1.path }
    }

    static func scan(progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) -> [AppInfo] {
        let bundles = discover()
        let completed = ScanCounter()
        return ScanWork.map(bundles, workers: 6) { url in
            let app = info(url)
            progress(completed.increment(), bundles.count)
            return app
        }.sorted { $0.size > $1.size }
    }

    private static func info(_ url: URL) -> AppInfo {
        let bundle = Bundle(url: url)
        let bundleID = bundle?.bundleIdentifier
        let name = (bundle?.infoDictionary?["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let leftovers = leftoverCandidates(bundleID: bundleID, name: url.deletingPathExtension().lastPathComponent)
        let launchItems = relatedLaunchItems(bundleID: bundleID)
        let isApple = bundleID?.hasPrefix("com.apple.") ?? false
        let needsAdmin = requiresAdminToRemove(url)
        let removable = !isApple && !FS.isProtected(url) && (FileManager.default.isDeletableFile(atPath: url.path) || needsAdmin)
        return AppInfo(
            url: url,
            name: name,
            bundleID: bundleID,
            version: bundle?.infoDictionary?["CFBundleShortVersionString"] as? String,
            size: FS.allocatedSize(of: url).bytes,
            lastUsed: lastUsedDate(url),
            removable: removable,
            needsAdmin: needsAdmin,
            leftovers: leftovers,
            leftoverSize: leftovers.reduce(0) { $0 + FS.allocatedSize(of: $1).bytes },
            launchItems: launchItems)
    }

    /// True when the bundle (or its Contents folder) is owned by root or not writable by the current user.
    /// `FileManager.isDeletableFile` checks `/Applications` writability and often returns true even when
    /// `trashItem` fails with EACCES on a root-owned `.app` like TeamViewer.
    static func requiresAdminToRemove(_ url: URL) -> Bool {
        var st = stat()
        if lstat(url.path, &st) == 0, st.st_uid != geteuid() { return true }
        let contents = url.appending(path: "Contents")
        if lstat(contents.path, &st) == 0, st.st_uid != geteuid() { return true }
        return !FileManager.default.isDeletableFile(atPath: url.path)
            || !FileManager.default.isWritableFile(atPath: url.path)
    }

    /// Discovers LaunchDaemons, LaunchAgents, and PrivilegedHelperTools belonging to an app's bundle ID prefix
    /// (for example `com.teamviewer.TeamViewer` -> `com.teamviewer.*`).
    static func relatedLaunchItems(bundleID: String?, home: URL = FS.home, includeSystem: Bool = true) -> [URL] {
        guard let id = bundleID?.lowercased(), !id.hasPrefix("com.apple."),
              id.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+$"#, options: .regularExpression) != nil else {
            return []
        }
        let parts = id.split(separator: ".").map(String.init)
        // Match exact bundle ID or two-segment vendor prefix (e.g. `com.teamviewer.`) when vendor isn't generic.
        let genericVendors: Set<String> = ["com.google", "com.microsoft", "com.adobe", "com.apple", "org.mozilla", "io.github", "com.github"]
        let vendorPrefix: String? = parts.count >= 2 ? "\(parts[0]).\(parts[1])." : nil
        let allowVendorPrefix = vendorPrefix.map { !genericVendors.contains(String($0.dropLast())) && parts[1].count >= 4 } ?? false

        var dirs = [home.appending(path: "Library/LaunchAgents")]
        if includeSystem {
            dirs += [
                URL(filePath: "/Library/LaunchAgents"),
                URL(filePath: "/Library/LaunchDaemons"),
                URL(filePath: "/Library/PrivilegedHelperTools"),
            ]
        }
        var found: [URL] = []
        for dir in dirs {
            for file in FS.children(of: dir) ?? [] {
                let name = file.lastPathComponent.lowercased()
                let matchesExact = name == id || name == "\(id).plist" || name.hasPrefix("\(id).")
                let matchesVendor = allowVendorPrefix && vendorPrefix.map { name.hasPrefix($0) } == true
                if matchesExact || matchesVendor {
                    found.append(file)
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    static func lastUsedDate(_ url: URL) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, url.path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Support files apps commonly leave behind in ~/Library, matched by bundle ID or exact app name.
    static func leftoverCandidates(bundleID: String?, name: String) -> [URL] {
        // Don't guess at leftovers for Apple's own apps.
        if bundleID?.hasPrefix("com.apple.") ?? false { return [] }
        let lib = FS.home.appending(path: "Library")
        // Both come from the app's own bundle: a name like ".." or an ID like "../../Documents" must not escape ~/Library.
        let safeName = !name.isEmpty && !name.contains("/") && name != "." && name != ".."
        let safeID = bundleID.map { $0.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil } ?? false
        var paths: [String] = safeName ? ["Application Support/\(name)", "Logs/\(name)"] : []
        if let id = bundleID, safeID {
            paths += [
                "Application Support/\(id)", "Caches/\(id)", "Preferences/\(id).plist",
                "Containers/\(id)", "Saved Application State/\(id).savedState",
                "HTTPStorages/\(id)", "WebKit/\(id)", "Cookies/\(id).binarycookies",
            ]
        }
        return paths.map { lib.appending(path: $0) }.filter {
            $0.standardizedFileURL.path.hasPrefix(lib.path + "/") && FileManager.default.fileExists(atPath: $0.path)
        }
    }
}
