import AppKit
import CryptoKit
import Foundation

/// The Chrome and Firefox extension inside BigMac.app (Contents/Resources/BrowserExtension, copied in by
/// scripts/bundle-browser-extension.sh with a SHA-256 list beside it), optional signed Firefox XPI,
/// optional Chrome Web Store ID (for 1-click install & macOS External Extension auto-prompt), and
/// the browsers installed on this Mac.
enum BrowserExtension {
    enum Engine: Sendable { case chromium, firefox }

    struct Browser: Identifiable, Sendable, Equatable {
        let id: String          // bundle identifier
        let name: String
        let engine: Engine
        /// The browser's extensions page; only the browser itself can open it.
        let extensionsPage: String
        /// Relative folder under ~/Library/Application Support for Chromium External Extensions JSON descriptors.
        let externalExtensionsRelPath: String?

        init(id: String, name: String, engine: Engine, extensionsPage: String, externalExtensionsRelPath: String? = nil) {
            self.id = id
            self.name = name
            self.engine = engine
            self.extensionsPage = extensionsPage
            self.externalExtensionsRelPath = externalExtensionsRelPath
        }
    }

    /// Browsers BigMac knows how to guide, by bundle identifier.
    static let knownBrowsers: [Browser] = [
        Browser(id: "com.google.Chrome", name: "Google Chrome", engine: .chromium,
                extensionsPage: "chrome://extensions", externalExtensionsRelPath: "Google/Chrome/External Extensions"),
        Browser(id: "com.google.Chrome.canary", name: "Chrome Canary", engine: .chromium,
                extensionsPage: "chrome://extensions", externalExtensionsRelPath: "Google/Chrome Canary/External Extensions"),
        Browser(id: "com.brave.Browser", name: "Brave", engine: .chromium,
                extensionsPage: "brave://extensions", externalExtensionsRelPath: "BraveSoftware/Brave-Browser/External Extensions"),
        Browser(id: "com.microsoft.edgemac", name: "Microsoft Edge", engine: .chromium,
                extensionsPage: "edge://extensions", externalExtensionsRelPath: "Microsoft Edge/External Extensions"),
        Browser(id: "company.thebrowser.Browser", name: "Arc", engine: .chromium,
                extensionsPage: "arc://extensions", externalExtensionsRelPath: "Arc/User Data/External Extensions"),
        Browser(id: "com.vivaldi.Vivaldi", name: "Vivaldi", engine: .chromium,
                extensionsPage: "vivaldi://extensions", externalExtensionsRelPath: "Vivaldi/External Extensions"),
        Browser(id: "com.operasoftware.Opera", name: "Opera", engine: .chromium,
                extensionsPage: "opera://extensions", externalExtensionsRelPath: nil),
        Browser(id: "org.mozilla.firefox", name: "Firefox", engine: .firefox,
                extensionsPage: "about:debugging#/runtime/this-firefox"),
        Browser(id: "org.mozilla.firefoxdeveloperedition", name: "Firefox Developer Edition", engine: .firefox,
                extensionsPage: "about:debugging#/runtime/this-firefox"),
        Browser(id: "org.mozilla.nightly", name: "Firefox Nightly", engine: .firefox,
                extensionsPage: "about:debugging#/runtime/this-firefox"),
    ]

    static func installedBrowsers() -> [Browser] {
        knownBrowsers.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
    }

    // MARK: The bundled copy

    struct Bundled: Sendable, Equatable {
        let folder: URL
        let sums: URL
        let name: String
        let version: String
        let geckoID: String?
    }

    struct SignedFirefoxXPI: Sendable, Equatable {
        let file: URL
        let sums: URL
    }

    /// The copy inside the app, or build/BrowserExtension in a development run; nil when the app was built without it.
    static func bundled(resources: URL? = Bundle.main.resourceURL) -> Bundled? {
        var candidates: [URL] = []
        if let resources { candidates.append(resources) }
        candidates.append(URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "build"))
        for base in candidates {
            let folder = base.appending(path: "BrowserExtension"), sums = base.appending(path: "BrowserExtension.sha256")
            guard FileManager.default.fileExists(atPath: sums.path),
                  let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            let geckoID = ((manifest["browser_specific_settings"] as? [String: Any])?["gecko"] as? [String: Any])?["id"] as? String
            return Bundled(folder: folder, sums: sums,
                           name: manifest["name"] as? String ?? "Browser extension",
                           version: manifest["version"] as? String ?? "",
                           geckoID: geckoID)
        }
        return nil
    }

    /// Mozilla-signed Firefox .xpi bundled alongside the unpacked extension (when signed via AMO).
    static func bundledFirefoxXPI(resources: URL? = Bundle.main.resourceURL) -> SignedFirefoxXPI? {
        var candidates: [URL] = []
        if let resources { candidates.append(resources) }
        candidates.append(URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "build"))
        for base in candidates {
            let xpi = base.appending(path: "BrowserExtension.xpi")
            let sums = base.appending(path: "BrowserExtension.xpi.sha256")
            guard FileManager.default.fileExists(atPath: xpi.path),
                  FileManager.default.fileExists(atPath: sums.path) else { continue }
            return SignedFirefoxXPI(file: xpi, sums: sums)
        }
        return nil
    }

    /// Verifies a signed Firefox .xpi against its companion SHA-256 file.
    static func verifyXPI(_ signed: SignedFirefoxXPI) -> Bool {
        guard let text = try? String(contentsOf: signed.sums, encoding: .utf8),
              let entry = parseSums(text).first,
              let data = try? Data(contentsOf: signed.file) else { return false }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual == entry.hash
    }

    /// Copies the verified signed `.xpi` into Application Support and opens it directly in Firefox for a permanent 1-click install.
    @discardableResult
    static func installFirefoxXPI(_ signed: SignedFirefoxXPI, in browser: Browser,
                                  destination: URL = stableXPIFile) throws -> URL {
        guard verifyXPI(signed) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Signed Firefox add-on failed SHA-256 verification."])
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.copyItem(at: signed.file, to: destination)
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) {
            NSWorkspace.shared.open([destination], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
        return destination
    }

    static var stableXPIFile: URL {
        URL.applicationSupportDirectory.appending(path: "BigMac/BigMac-Firefox-Extension.xpi")
    }

    // MARK: Chrome Web Store 1-click & macOS External Extension registration

    static let chromeUpdateURL = "https://clients2.google.com/service/update2/crx"

    /// A Chrome Web Store extension ID is exactly 32 lowercase letters in a–p (base16 shifted by 'a').
    static func isValidChromeExtensionID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "p") }
    }

    /// Configured Chrome Web Store ID from Info.plist (`BigMacChromeWebStoreID`) or UserDefaults (`chromeWebStoreID`).
    static func chromeWebStoreID(bundle: Bundle = .main, defaults: UserDefaults = .standard) -> String? {
        let candidates = [
            defaults.string(forKey: "chromeWebStoreID"),
            bundle.object(forInfoDictionaryKey: "BigMacChromeWebStoreID") as? String,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: isValidChromeExtensionID)
    }

    static func chromeWebStoreURL(id: String) -> URL? {
        guard isValidChromeExtensionID(id) else { return nil }
        return URL(string: "https://chromewebstore.google.com/detail/\(id)")
    }

    static func openChromeWebStore(id: String, in browser: Browser) {
        guard let url = chromeWebStoreURL(id: id) else { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    static func externalExtensionDescriptorURL(for browser: Browser, id: String,
                                               appSupport: URL = URL.applicationSupportDirectory) -> URL? {
        guard browser.engine == .chromium,
              let rel = browser.externalExtensionsRelPath,
              isValidChromeExtensionID(id) else { return nil }
        return appSupport.appending(path: rel).appending(path: "\(id).json")
    }

    static func isExternalExtensionRegistered(for browser: Browser, id: String,
                                              appSupport: URL = URL.applicationSupportDirectory) -> Bool {
        guard let url = externalExtensionDescriptorURL(for: browser, id: id, appSupport: appSupport) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Registers a Chromium External Extensions JSON descriptor so the browser offers to enable the Store extension on next launch.
    static func registerExternalExtension(for browser: Browser, id: String,
                                          appSupport: URL = URL.applicationSupportDirectory) throws {
        guard let url = externalExtensionDescriptorURL(for: browser, id: id, appSupport: appSupport) else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "Invalid Chrome Web Store ID or unsupported browser."])
        }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = "{\"external_update_url\": \"\(chromeUpdateURL)\"}\n"
        try Data(payload.utf8).write(to: url, options: .atomic)
    }

    static func unregisterExternalExtension(for browser: Browser, id: String,
                                            appSupport: URL = URL.applicationSupportDirectory) throws {
        guard let url = externalExtensionDescriptorURL(for: browser, id: id, appSupport: appSupport) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The SHA-256 list as (path, hash) pairs, from `shasum -a 256` output.
    static func parseSums(_ text: String) -> [(path: String, hash: String)] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0].count == 64 else { return nil }
            return (String(parts[1]).trimmingCharacters(in: .whitespaces), String(parts[0]))
        }
    }

    /// Problems with `folder` against the SHA-256 list: missing, changed or unlisted files. Empty when it matches.
    static func verify(folder: URL, sums: URL) -> [String] {
        guard let text = try? String(contentsOf: sums, encoding: .utf8) else { return ["no file list"] }
        let listed = parseSums(text)
        guard !listed.isEmpty else { return ["empty file list"] }
        var problems: [String] = []
        for (path, hash) in listed {
            guard !path.contains(".."), let data = try? Data(contentsOf: folder.appending(path: path)) else {
                problems.append("missing \(path)"); continue
            }
            if SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() != hash { problems.append("changed \(path)") }
        }
        let names = Set(listed.map(\.path))
        let present = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { String($0.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)) }
        // Chrome writes its indexed rules into the folder it loads, under _metadata (names starting with "_" are its own).
        problems += present.filter { !names.contains($0) && !$0.hasPrefix("_") }.sorted().map { "unlisted \($0)" }
        return problems
    }

    /// Every file a WebExtension manifest names: icons, the toolbar page, scripts, stylesheets and rule sets.
    static func referencedFiles(manifest: [String: Any]) -> [String] {
        var files: [String] = []
        func strings(_ value: Any?) -> [String] {
            switch value {
            case let text as String: [text]
            case let list as [Any]: list.flatMap { strings($0) }
            case let map as [String: Any]: map.keys.sorted().flatMap { strings(map[$0]) }
            default: []
            }
        }
        files += strings(manifest["icons"])
        if let action = manifest["action"] as? [String: Any] {
            files += strings(action["default_popup"]) + strings(action["default_icon"])
        }
        if let background = manifest["background"] as? [String: Any] {
            files += strings(background["service_worker"]) + strings(background["scripts"]) + strings(background["page"])
        }
        for script in manifest["content_scripts"] as? [[String: Any]] ?? [] {
            files += strings(script["js"]) + strings(script["css"])
        }
        let rules = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]] ?? []
        files += rules.flatMap { strings($0["path"]) }
        var seen = Set<String>()
        return files.filter { seen.insert($0).inserted }
    }

    // MARK: The folder the browsers load

    /// ~/Library/Application Support/BigMac/BrowserExtension: the same path after every BigMac update, since Chrome
    /// keys an unpacked extension (and its settings) to its folder.
    static var stableFolder: URL {
        URL.applicationSupportDirectory.appending(path: "BigMac/BrowserExtension")
    }

    /// Copies the bundled extension to `destination` unless an identical copy is already there, then checks it.
    /// Returns true when it copied (the browser needs a Reload to pick up the new version).
    @discardableResult
    static func install(_ bundled: Bundled, to destination: URL = stableFolder) throws -> Bool {
        let fm = FileManager.default
        let sums = destination.deletingLastPathComponent().appending(path: "BrowserExtension.sha256")
        let wanted = try Data(contentsOf: bundled.sums)
        if (try? Data(contentsOf: sums)) == wanted, verify(folder: destination, sums: sums).isEmpty { return false }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try? fm.removeItem(at: sums)
        try fm.copyItem(at: bundled.folder, to: destination)
        try wanted.write(to: sums)
        let problems = verify(folder: destination, sums: sums)
        guard problems.isEmpty else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The copied extension doesn't match: \(problems.prefix(3).joined(separator: ", "))"])
        }
        return true
    }

    /// Opens the browser's extensions page in that browser, and puts its address on the clipboard in case the
    /// browser ignores addresses handed to it from outside.
    static func openExtensionsPage(of browser: Browser) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(browser.extensionsPage, forType: .string)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id),
              let url = URL(string: browser.extensionsPage) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
