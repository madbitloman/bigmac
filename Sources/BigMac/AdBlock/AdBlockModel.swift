import AppKit
import Foundation
import SafariServices

extension AdBlockCategory {
    var title: String {
        switch self {
        case .ads: "Ads"
        case .trackers: "Trackers"
        case .popups: "Pop-ups"
        case .annoyances: "Cookie notices and overlays"
        case .social: "Social widgets"
        case .strictPopups: "Strict pop-up blocking"
        case .youtube: "YouTube ads"
        }
    }

    var detail: String {
        switch self {
        case .ads: "Ad networks and common ad slots (EasyList)"
        case .trackers: "Analytics and cross-site tracking scripts (EasyPrivacy)"
        case .popups: "Pop-up and pop-under networks, ad overlays, and tabs a site opens without your click"
        case .annoyances: "Consent banners, newsletter and survey pop-ups"
        case .social: "Embedded like and share buttons. Can break signing in with a social account."
        case .strictPopups: "Every new window opened to another site, except common sign-in and payment windows. In Safari's pop-up extension, also windows a site's own buttons open."
        case .youtube: "Skips video ads and hides ad slots on youtube.com"
        }
    }
}

/// The Ad & Pop-up Blocking pane: one set of settings for Safari (shared with both Safari extensions through
/// the app group), the state of those two extensions, the Chrome and Firefox extension, and the optional
/// system-wide hosts list.
@MainActor @Observable
final class AdBlockModel {
    private let store: SettingsStore
    /// False in an unbundled debug run: there's no app group, so Safari never sees these settings.
    let linkedToSafari: Bool
    private(set) var settings: SafariSettings {
        didSet { if oldValue != settings { ruleCount = BlockerEngine.ruleCount(for: settings, manifest: filterManifest) } }
    }
    /// The manifest of the content blocker's filter lists (empty in a build without ad blocking).
    let filterManifest: Data

    /// nil until Safari has answered (or when it can't, outside the app bundle).
    var blockerEnabled: Bool?
    var webExtensionEnabled: Bool?
    /// Pop-ups the Safari web extension has stopped (it counts them in the app group).
    var blockedPopups = 0
    /// False when BigMac was built without the YouTube ad skipper (it comes with the Chrome and Firefox extension's source).
    let youTubeSkipperBundled: Bool
    /// Shown once to someone who used the earlier three-extension layout.
    var showLayoutNotice = false

    var hosts = HostsBlocker.Status()
    var hostsDrift: StateStore.BlockingDrift?
    /// Fingerprint the hosts block would have with the current allowed sites.
    var hostsExpected: String?
    /// How many servers the hosts block would hold with the current allowed sites.
    var hostsAvailable = 0
    var hostsBusy = false
    var message: String?

    /// The Chrome and Firefox extension inside the app; nil when BigMac was built without it.
    let browserExtension = BrowserExtension.bundled()
    /// Mozilla-signed Firefox .xpi inside the app, if built with AMO signing credentials.
    let signedFirefoxXPI = BrowserExtension.bundledFirefoxXPI()
    /// Configured Chrome Web Store extension ID, if published and embedded.
    let chromeWebStoreID = BrowserExtension.chromeWebStoreID()
    /// Browsers on this Mac that can take it, by bundle identifier.
    var browsers: [BrowserExtension.Browser] = []
    /// Chromium browsers currently registered for External Extension auto-prompt.
    var registeredExternalBrowsers: Set<String> = []
    /// What the last browser extension action did.
    var browserExtensionNote: String?

    /// `store` is for tests; the app uses the shared app group, or its own defaults in a debug run.
    init(store injected: SettingsStore? = nil, preferences: UserDefaults = .standard) {
        if let injected {
            store = injected
            linkedToSafari = false
        } else if let shared = SettingsStore.shared {
            store = shared
            linkedToSafari = true
        } else {
            store = SettingsStore(defaults: .standard)
            linkedToSafari = false
        }
        let initialSettings = store.loadSettings()
        settings = initialSettings
        filterManifest = Self.loadFilterManifest()
        filterLists = BlockerEngine.filterLists(manifest: filterManifest)
        ruleCount = BlockerEngine.ruleCount(for: initialSettings, manifest: filterManifest)
        youTubeSkipperBundled = Bundle.main.builtInPlugInsURL.map {
            FileManager.default.fileExists(atPath: $0.appending(path: "BigMacPopupBlocker.appex/Contents/Resources/youtube.js").path)
        } ?? false
        self.preferences = preferences
        // Layout 2: one web extension for pop-ups and YouTube instead of two. Earlier users saved settings already.
        if BlockerEngine.included, preferences.integer(forKey: Self.layoutKey) < 2 {
            showLayoutNotice = linkedToSafari && store.hasSavedSettings
            if !showLayoutNotice { preferences.set(2, forKey: Self.layoutKey) }
        }
    }

    private let preferences: UserDefaults
    private static let layoutKey = "adBlockLayout"

    func dismissLayoutNotice() {
        showLayoutNotice = false
        preferences.set(2, forKey: Self.layoutKey)
    }

    /// The manifest of the lists inside the content blocker, or the build-time copy in a debug run.
    private static func loadFilterManifest() -> Data {
        if let plugins = Bundle.main.builtInPlugInsURL,
           let data = try? Data(contentsOf: plugins.appending(path: "BigMacContentBlocker.appex/Contents/Resources/manifest.json")),
           !BlockerEngine.filterLists(manifest: data).isEmpty {
            return data
        }
        let local = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "build/blocker/Filters/manifest.json")
        return (try? Data(contentsOf: local)) ?? Data()
    }

    /// False when BigMac was built without its blocking engine: the pane says so and shows nothing else.
    var included: Bool { BlockerEngine.included }

    /// The content blocker's filter lists, for the credits.
    let filterLists: [FilterListInfo]

    private(set) var ruleCount: Int

    var hostsUpToDate: Bool { hosts.installed && hosts.fingerprint == hostsExpected }

    /// Blocking in Safari: the master switch is on and Safari has the content blocker or the web extension on.
    var safariBlocking: Bool { settings.enabled && (blockerEnabled == true || webExtensionEnabled == true) }

    // MARK: Settings

    var isEnabled: Bool { settings.enabled }

    func setEnabled(_ on: Bool) { update { $0.enabled = on } }

    func isOn(_ category: AdBlockCategory) -> Bool { settings.enabledCategories.contains(category) }

    func set(_ category: AdBlockCategory, on: Bool) {
        update { if on { $0.enabledCategories.insert(category) } else { $0.enabledCategories.remove(category) } }
    }

    /// Adds a site to the allowed list; false when the text isn't a usable domain.
    @discardableResult
    func allow(_ text: String) -> Bool {
        guard let domain = BlockerEngine.normalize(text) else { return false }
        update { settings in
            guard !settings.allowedDomains.contains(domain) else { return }
            settings.allowedDomains.append(domain)
            settings.allowedDomains.sort()
        }
        StateStore.shared.recordBlockEvent(kind: "safari_allow", target: domain, action: "allow", succeeded: true)
        return true
    }

    func removeAllowed(_ domain: String) {
        update { $0.allowedDomains.removeAll { $0 == domain } }
        StateStore.shared.recordBlockEvent(kind: "safari_allow", target: domain, action: "unallow", succeeded: true)
    }

    /// Every change starts from what's saved now, not from this pane's copy: the Safari toolbar page changes the
    /// allowed sites through the app group while BigMac is open, and saving a stale copy would undo that.
    private func update(_ change: (inout SafariSettings) -> Void) {
        var fresh = store.loadSettings()
        change(&fresh)
        settings = fresh
        save()
    }

    /// Picks up changes made elsewhere (the Safari toolbar page) without saving anything.
    func reloadSettings() {
        let saved = store.loadSettings()
        if saved != settings { settings = saved }
    }

    private func save() {
        do {
            try store.save(settings)
        } catch {
            message = "Couldn't save the settings: \(error.localizedDescription)"
            return
        }
        Task { await reloadSafari() }
        Task { await refreshHosts() }
    }

    /// Asks Safari to rebuild the rule list from the saved settings. Fails harmlessly while the blocker is off.
    private func reloadSafari() async {
        guard linkedToSafari else { return }
        do {
            try await SFContentBlockerManager.reloadContentBlocker(withIdentifier: SettingsStore.contentBlockerIdentifier)
            message = nil
        } catch {
            if blockerEnabled == true { message = "Safari didn't reload the rules: \(error.localizedDescription)" }
        }
    }

    // MARK: State

    /// Set by `--snapshot … demo`: keep the made-up Safari state and browsers instead of asking this Mac.
    var demo = false

    func refresh() async {
        guard !demo, included else { return }
        reloadSettings()
        if linkedToSafari {
            blockerEnabled = try? await SFContentBlockerManager.stateOfContentBlocker(withIdentifier: SettingsStore.contentBlockerIdentifier).isEnabled
            webExtensionEnabled = try? await SFSafariExtensionManager.stateOfSafariExtension(withIdentifier: SettingsStore.webExtensionIdentifier).isEnabled
            blockedPopups = store.blockedPopups
        }
        browsers = BrowserExtension.installedBrowsers()
        refreshExternalRegistrations()
        await refreshHosts()
    }

    private struct HostsSnapshot: Sendable {
        let stamp: String
        let allowed: [String]
        let status: HostsBlocker.Status
        let expected: String
        let count: Int
    }
    private var hostsSnapshot: HostsSnapshot?
    private var hostsTask: (id: UUID, allowed: [String], task: Task<HostsSnapshot, Never>)?

    private func refreshHosts() async {
        let allowed = settings.allowedDomains
        let pending: (id: UUID, allowed: [String], task: Task<HostsSnapshot, Never>)
        if let existing = hostsTask, existing.allowed == allowed {
            pending = existing
        } else {
            let cached = hostsSnapshot
            pending = (UUID(), allowed, Task.detached {
                let list = HostsBlocker.bundledList?.resolvingSymlinksInPath()
                let hostsStamp = FS.stamp(URL(filePath: HostsBlocker.hostsPath))
                let stamp = (hostsStamp ?? UUID().uuidString) + "|" + (list?.path ?? "") + "|" + (list.flatMap(FS.stamp) ?? "")
                if let cached, cached.stamp == stamp, cached.allowed == allowed { return cached }
                let text = (try? String(contentsOfFile: HostsBlocker.hostsPath, encoding: .utf8)) ?? ""
                let names = HostsBlocker.names(allowed: allowed, listURL: list)
                return HostsSnapshot(stamp: stamp, allowed: allowed, status: HostsBlocker.status(of: text),
                                     expected: HostsBlocker.fingerprint(names), count: names.count)
            })
            hostsTask = pending
        }
        let snapshot = await pending.task.value
        guard hostsTask?.id == pending.id, settings.allowedDomains == allowed else { return }
        hostsTask = nil
        hostsSnapshot = snapshot
        hosts = snapshot.status
        hostsExpected = snapshot.expected
        hostsAvailable = snapshot.count
        hostsDrift = StateStore.shared.validateHostsStatus(snapshot.status)
    }

    func acceptCurrentHostsBaseline() {
        StateStore.shared.setBlockState(key: "hosts.installed", value: hosts.installed ? "1" : "0")
        StateStore.shared.setBlockState(key: "hosts.fingerprint", value: hosts.fingerprint ?? "")
        hostsDrift = nil
    }

    /// Safari's Extensions settings, showing BigMac's content blocker (Safari shows the others beside it).
    func openSafariExtensions() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: SettingsStore.contentBlockerIdentifier) { _ in }
    }

    func openSafariSettings(_ identifier: String) {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: identifier) { _ in }
    }

    // MARK: Chrome and Firefox

    /// Copies the extension to its folder in Application Support (only when it changed) and selects it in Finder.
    func showBrowserExtension() {
        guard let bundled = browserExtension else { return }
        do {
            let copied = try BrowserExtension.install(bundled)
            browserExtensionNote = copied
                ? "Copied version \(bundled.version). If a browser already has it, click Reload on its extensions page."
                : "Version \(bundled.version) is up to date in this folder."
            NSWorkspace.shared.activateFileViewerSelecting([BrowserExtension.stableFolder])
        } catch {
            message = "Couldn't copy the browser extension: \(error.localizedDescription)"
        }
    }

    func openExtensionsPage(of browser: BrowserExtension.Browser) {
        BrowserExtension.openExtensionsPage(of: browser)
    }

    func installSignedFirefoxXPI(in browser: BrowserExtension.Browser) {
        guard let signed = signedFirefoxXPI else { return }
        do {
            _ = try BrowserExtension.installFirefoxXPI(signed, in: browser)
            browserExtensionNote = "Opened the signed add-on in \(browser.name). Click Add in Firefox to install it permanently."
        } catch {
            message = "Couldn't open the signed Firefox add-on: \(error.localizedDescription)"
        }
    }

    func openChromeWebStore(in browser: BrowserExtension.Browser) {
        guard let id = chromeWebStoreID else { return }
        BrowserExtension.openChromeWebStore(id: id, in: browser)
    }

    func toggleExternalRegistration(for browser: BrowserExtension.Browser) {
        guard let id = chromeWebStoreID else { return }
        do {
            if registeredExternalBrowsers.contains(browser.id) {
                try BrowserExtension.unregisterExternalExtension(for: browser, id: id)
                browserExtensionNote = "Removed auto-install entry for \(browser.name)."
            } else {
                try BrowserExtension.registerExternalExtension(for: browser, id: id)
                browserExtensionNote = "Registered auto-install for \(browser.name). Restart \(browser.name) and approve the extension prompt."
            }
            refreshExternalRegistrations()
        } catch {
            message = "Couldn't update \(browser.name) external extension registration: \(error.localizedDescription)"
        }
    }

    private func refreshExternalRegistrations() {
        guard let id = chromeWebStoreID else { registeredExternalBrowsers = []; return }
        registeredExternalBrowsers = Set(browsers.filter {
            BrowserExtension.isExternalExtensionRegistered(for: $0, id: id)
        }.map(\.id))
    }

    // MARK: System-wide

    /// Installs (or updates) the hosts block, or removes it. One admin prompt either way.
    func setSystemWide(_ on: Bool) async {
        hostsBusy = true
        defer { hostsBusy = false }
        let allowed = settings.allowedDomains
        let names = on ? HostsBlocker.names(allowed: allowed) : []
        let expectedFP = on ? HostsBlocker.fingerprint(names) : ""
        let problem = await Task.detached {
            HostsBlocker.install(names: names)
        }.value
        if let problem {
            AppLog.error("AdBlock", "Failed to \(on ? "install" : "remove") /etc/hosts blocklist", context: problem)
            StateStore.shared.recordBlockEvent(kind: "hosts", target: "/etc/hosts", action: on ? "enable" : "disable", detail: problem, succeeded: false)
        } else {
            StateStore.shared.setBlockState(key: "hosts.installed", value: on ? "1" : "0")
            StateStore.shared.setBlockState(key: "hosts.fingerprint", value: expectedFP)
            StateStore.shared.recordBlockEvent(kind: "hosts", target: "/etc/hosts", action: on ? "enable" : "disable",
                                               detail: on ? "\(names.count) servers" : "removed", succeeded: true)
        }
        message = problem
        hostsSnapshot = nil
        hostsTask = nil
        await refreshHosts()
    }
}
