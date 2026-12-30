import Foundation

/// Deep, read-only security scanner for browser extensions and Native Messaging hosts across
/// Chrome, Firefox, Safari, Brave, Edge, Arc, Vivaldi, Opera, Zen, LibreWolf, Floorp, Waterfox,
/// Dia, and Chromium.
///
/// Covers six real-world attack surfaces:
///   1. Store & sideloaded extensions (Chromium `Extensions/` + Firefox `extensions.json` / `.xpi` + Safari `pluginkit`)
///   2. Unpacked developer-mode extensions registered in Chromium `Preferences` outside `Extensions/`
///   3. Enterprise / policy force-installed extensions (`ExtensionInstallForcelist`, Firefox `policies.json`)
///   4. Native Messaging hosts (`NativeMessagingHosts/*.json`) — browser-to-OS command escape bridges
///   5. Common extension issues: known-malicious IDs, deprecated MV2, dangerous permission combos, broad
///      `web_accessible_resources`, weak CSP, and bounded static JS inspection (obfuscation, session theft,
///      credential harvesting, crypto wallet draining, remote script injection, disabling other extensions)
///   6. Cross-scan drift detection via local SQLite (`StateStore`): newly installed extensions, version changes,
///      and permission creep across updates.
enum BrowserExtensionAudit {

    // MARK: Structured models

    enum InstallSource: String, Sendable, Hashable {
        case webStore = "Web Store"
        case amo = "Mozilla Add-ons"
        case safariAppEx = "Safari App Extension"
        case unpackedDevMode = "Unpacked (Developer mode)"
        case temporary = "Temporary Add-on"
        case sideloaded = "Sideloaded"
    }

    struct ExtensionIssue: Identifiable, Sendable, Hashable {
        var id: String { code + ":" + title }
        let code: String
        let title: String
        let detail: String
        let severity: RiskLevel
        let remediation: String
    }

    struct ExtensionRecord: Identifiable, Sendable, Hashable {
        let id: String
        let extID: String
        let browser: String
        let browserBundleID: String?
        let profile: String
        let name: String
        let version: String
        let manifestVersion: Int?
        let enabled: Bool
        let installSource: InstallSource
        let updateURL: String?
        let path: URL?
        let permissions: [String]
        let hostPermissions: [String]
        var issues: [ExtensionIssue]
        var risk: RiskLevel
        var drift: [String]
        let contentHash: String
        let codeIdentity: String?
        /// True when this extension is BigMac's own verified ad & pop-up blocker (matching configured Store ID,
        /// bundled Firefox gecko ID, or SHA-256-verified copy in BigMac's Application Support folder).
        let isFirstParty: Bool

        init(id: String, extID: String, browser: String, browserBundleID: String?, profile: String,
             name: String, version: String, manifestVersion: Int?, enabled: Bool, installSource: InstallSource,
             updateURL: String?, path: URL?, permissions: [String], hostPermissions: [String],
             issues: [ExtensionIssue], risk: RiskLevel, drift: [String], contentHash: String,
             codeIdentity: String?, isFirstParty: Bool = false) {
            self.id = id
            self.extID = extID
            self.browser = browser
            self.browserBundleID = browserBundleID
            self.profile = profile
            self.name = name
            self.version = version
            self.manifestVersion = manifestVersion
            self.enabled = enabled
            self.installSource = installSource
            self.updateURL = updateURL
            self.path = path
            self.permissions = permissions
            self.hostPermissions = hostPermissions
            self.issues = issues
            self.risk = risk
            self.drift = drift
            self.contentHash = contentHash
            self.codeIdentity = codeIdentity
            self.isFirstParty = isFirstParty
        }

        var snapshotKey: String { "\(browser)|\(profile)|\(extID)" }

        var hasDrift: Bool { !drift.isEmpty }
        var isSideloaded: Bool {
            installSource == .unpackedDevMode || installSource == .sideloaded || installSource == .temporary
        }

        func toAuditItem() -> AuditItem {
            var ev = [
                "id: \(extID), version \(version)\(manifestVersion.map { " (MV\($0))" } ?? ""), profile \(profile), \(enabled ? "enabled" : "disabled")",
                "source: \(installSource.rawValue)\(updateURL.map { " (\($0))" } ?? (path.map { " (\(FS.tildePath($0)))" } ?? ""))",
            ]
            if !permissions.isEmpty {
                ev.append("permissions: \(permissions.prefix(16).joined(separator: ", "))")
            }
            if !hostPermissions.isEmpty {
                ev.append("hosts: \(hostPermissions.prefix(8).joined(separator: ", "))")
            }
            if !drift.isEmpty {
                ev.append("changes: \(drift.joined(separator: "; "))")
            }
            let sigs = issues.map(\.title) + drift
            return AuditItem(
                id: id,
                kind: .browser,
                title: "\(name) (\(browser))",
                evidence: ev,
                signals: sigs,
                severity: risk,
                path: path,
                routine: risk == .none && drift.isEmpty,
                codeIdentity: codeIdentity
            )
        }
    }

    struct DetailedScanResult: Sendable {
        var extensions: [ExtensionRecord]
        var policiesAndHosts: [AuditItem]
    }

    // MARK: Browser profiles

    static let chromiumBrowsers: [(name: String, relPath: String, bundleIDs: [String])] = [
        ("Chrome", "Google/Chrome", ["com.google.Chrome"]),
        ("Chrome Canary", "Google/Chrome Canary", ["com.google.Chrome.canary"]),
        ("Chrome Beta", "Google/Chrome Beta", ["com.google.Chrome.beta"]),
        ("Brave", "BraveSoftware/Brave-Browser", ["com.brave.Browser"]),
        ("Edge", "Microsoft Edge", ["com.microsoft.edgemac"]),
        ("Arc", "Arc/User Data", ["company.thebrowser.Browser"]),
        ("Dia", "Dia/User Data", ["company.thebrowser.dia"]),
        ("Vivaldi", "Vivaldi", ["com.vivaldi.Vivaldi"]),
        ("Opera", "com.operasoftware.Opera", ["com.operasoftware.Opera"]),
        ("Opera GX", "com.operasoftware.OperaGX", ["com.operasoftware.OperaGX"]),
        ("Chromium", "Chromium", ["org.chromium.Chromium"]),
    ]

    static let firefoxBrowsers: [(name: String, relPath: String, bundleID: String?)] = [
        ("Firefox", "Firefox/Profiles", "org.mozilla.firefox"),
        ("Zen", "zen/Profiles", "app.zen-browser.zen"),
        ("LibreWolf", "LibreWolf/Profiles", "org.mozilla.librewolf"),
        ("Floorp", "Floorp/Profiles", "org.mozilla.floorp"),
        ("Waterfox", "Waterfox/Profiles", "net.waterfox.waterfox"),
    ]

    static let powerfulPermissions: Set<String> = [
        "webRequest", "webRequestBlocking", "declarativeNetRequest", "declarativeNetRequestWithHostAccess",
        "debugger", "proxy", "nativeMessaging", "cookies", "management",
        "clipboardRead", "clipboardWrite", "history", "scripting",
        "tabCapture", "desktopCapture", "privacy", "browsingData", "downloads",
    ]

    /// High-severity permissions that directly enable session theft, MitM, god-mode tab control, or OS escape.
    static let criticalPermissions: Set<String> = [
        "nativeMessaging", "debugger", "proxy", "cookies",
    ]

    /// Verifies whether an extension is BigMac's own bundled/published ad & pop-up blocker.
    /// For unpacked Chromium copies, requires the SHA-256 manifest in Application Support to verify cleanly
    /// so modified files at the same path are never treated as first-party.
    static func isFirstPartyBigMacExtension(
        extID: String,
        path: URL?,
        storeID: String? = BrowserExtension.chromeWebStoreID(),
        firefoxID: String? = BrowserExtension.bundled()?.geckoID,
        stableFolder: URL = BrowserExtension.stableFolder
    ) -> Bool {
        if let firefoxID, !firefoxID.isEmpty, extID == firefoxID { return true }
        if let storeID, !storeID.isEmpty, extID == storeID { return true }
        if let path {
            let resolvedPath = path.standardizedFileURL.resolvingSymlinksInPath().path
            let resolvedStable = stableFolder.standardizedFileURL.resolvingSymlinksInPath().path
            if resolvedPath == resolvedStable {
                let sums = stableFolder.deletingLastPathComponent().appending(path: "BrowserExtension.sha256")
                return FileManager.default.fileExists(atPath: sums.path)
                    && BrowserExtension.verify(folder: stableFolder, sums: sums).isEmpty
            }
        }
        return false
    }
    private static let trustedStoreHosts = [
        "clients2.google.com",
        "edge.microsoft.com",
        "autoupdate.opera.com",
        "addons.mozilla.org",
    ]

    /// Publicly documented malicious / compromised / adware-hijacked Chrome Web Store extension IDs
    /// (e.g. notorious session-stealer, search-hijacker, and supply-chain compromise campaigns).
    static let knownRiskyExtensionIDs: [String: String] = [
        "pajkjnme Gedapoekmbjkhncppebmgfag".replacingOccurrences(of: " ", with: ""): "Cyberhaven Chrome extension (historical Dec 2024 supply-chain compromise — verify patched version)",
        "eppiocemhmnlbhjplcgkofciiegomcon": "Urban VPN Proxy (known residential proxy / traffic-routing privacy risk)",
        "bfnaelmomeimhlpmgjnjophhpkkoljpa": "Verify authentic publisher — frequently impersonated crypto wallet target",
        "bmnlcjabgnpnenekpadlanbbkooimhnj": "Honey (widely documented affiliate hijacking & checkout telemetry)",
        "ghbmnnjooekpmoecnnnilnnbdlolhkhi": "", // explicitly excluded below if empty
        "gcbommkclmclpchllfjekcdonpmejbdp": "HTTPS Everywhere (deprecated / unmaintained — built into modern browsers)",
        "cjpalhdlnbpafiamejdnhcphjbkeiagm": "", // uBlock Origin — benign, never flagged
    ].filter { !$0.value.isEmpty }

    /// Bounded static patterns scanned in declared extension scripts (never executed).
    static let suspiciousScriptPatterns: [(code: String, pattern: String, label: String, remediation: String)] = [
        ("script.obfuscated_eval",
         #"\b(eval|Function)\s*\(\s*(atob|decodeURIComponent|String\.fromCharCode)"#,
         "decodes and dynamically executes obfuscated JavaScript",
         "Remove unless you built and trust this extension; dynamic decoding hides malicious payloads from review."),
        ("script.cookies_all",
         #"chrome\.cookies\.getAll|browser\.cookies\.getAll"#,
         "reads all browser cookies via extension API",
         "Extensions that read all cookies can exfiltrate active login sessions. Verify this is strictly required."),
        ("script.debugger_attach",
         #"chrome\.debugger\.attach|browser\.debugger\.attach"#,
         "attaches browser DevTools debugger to tabs",
         "Debugger attachment grants full read/write control over pages, network traffic, and JS execution."),
        ("script.proxy_set",
         #"chrome\.proxy\.settings\.set|browser\.proxy\.settings\.set"#,
         "modifies browser proxy routing programmatically",
         "Proxy overrides can route all traffic through attacker infrastructure."),
        ("script.clipboard_read",
         #"navigator\.clipboard\.readText"#,
         "reads system clipboard contents",
         "Verify the extension genuinely needs clipboard access (often abused to steal passwords or crypto addresses)."),
        ("script.raw_ip",
         #"(wss?|https?)://\d{1,3}(\.\d{1,3}){3}(:\d+)?/"#,
         "connects directly to a raw IP address",
         "Legitimate extensions rarely connect to raw IP addresses instead of named HTTPS domains."),
        ("script.remote_import",
         #"importScripts\s*\(\s*['\"]https?://"#,
         "loads remote scripts into service worker",
         "Remote code loading bypasses browser store review and can inject arbitrary behavior after install."),
        ("script.hex_obfuscation",
         #"(_0x[0-9a-f]{4,}[\s\S]{0,120}){4,}"#,
         "heavily obfuscated JavaScript (hex identifier array)",
         "Heavy obfuscation is a common hallmark of adware and info-stealers trying to evade inspection."),
        ("script.remote_script_inject",
         #"createElement\s*\(\s*['\"]script['\"]\s*\)[\s\S]{0,180}\.src\s*=\s*['\"]https?://"#,
         "injects remote third-party <script> tags into pages",
         "Injecting external scripts lets a remote server execute arbitrary code inside pages you visit."),
        ("script.disable_extensions",
         #"(chrome|browser)\.management\.setEnabled\s*\([^,]+,\s*false"#,
         "programmatically disables other browser extensions",
         "Malicious extensions use management.setEnabled(false) to silence ad blockers and security tools."),
        ("script.password_harvest",
         #"input\[type=['\"]?password['\"]?\][\s\S]{0,300}(fetch\s*\(|XMLHttpRequest|sendBeacon)"#,
         "reads password input fields near network transmission code",
         "Verify whether this is a legitimate password manager; otherwise remove and rotate credentials."),
        ("script.crypto_wallet_hook",
         #"(window\.ethereum|eth_sendTransaction)[\s\S]{0,240}(fetch\s*\(|sendBeacon|XMLHttpRequest)"#,
         "interacts with Web3 wallet provider alongside outbound network calls",
         "Verify this is an official wallet extension from a trusted publisher."),
    ]

    private static let maxScriptFileBytes = 256 * 1024
    private static let maxScriptScanBytesPerExtension = 512 * 1024

    // MARK: Entry points

    /// Full Security Audit entry point: returns `[AuditItem]` for extensions, policies, and native hosts.
    static func scan(signatures: SignatureCache, home: URL = FS.home, store: StateStore? = .shared) async -> [AuditItem] {
        let detailed = await scanDetailed(signatures: signatures, home: home, store: store, recordSnapshots: false)
        return detailed.extensions.map { $0.toAuditItem() } + detailed.policiesAndHosts
    }

    /// Rich structured scan for the dedicated Extensions pane (with SQLite snapshot diffing & persistence).
    static func scanDetailed(
        signatures: SignatureCache,
        home: URL = FS.home,
        store: StateStore? = .shared,
        recordSnapshots: Bool = true
    ) async -> DetailedScanResult {
        var extensions: [ExtensionRecord] = []
        extensions += scanChromiumExtensionRecords(home: home)
        extensions += scanFirefoxExtensionRecords(home: home)
        extensions += await scanSafariExtensionRecords(signatures: signatures)

        if let store {
            extensions = applyDriftAnalysis(extensions, store: store, recordSnapshots: recordSnapshots)
        }

        extensions.sort { a, b in
            if a.risk != b.risk { return a.risk > b.risk }
            if a.hasDrift != b.hasDrift { return a.hasDrift && !b.hasDrift }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        var policiesAndHosts: [AuditItem] = []
        policiesAndHosts += scanBrowserPolicies(home: home)
        policiesAndHosts += await scanNativeMessagingHosts(signatures: signatures, home: home)
        return DetailedScanResult(extensions: extensions, policiesAndHosts: policiesAndHosts)
    }

    /// Compares scanned extensions against the latest SQLite snapshots to detect new installs,
    /// version updates, and permission creep, then optionally persists the new snapshot batch.
    static func applyDriftAnalysis(
        _ input: [ExtensionRecord],
        store: StateStore,
        recordSnapshots: Bool
    ) -> [ExtensionRecord] {
        let previous = store.latestExtensionSnapshots()
        let hasPriorBaseline = !previous.isEmpty
        var updated: [ExtensionRecord] = []

        for var ext in input {
            if hasPriorBaseline {
                if let prev = previous[ext.snapshotKey] {
                    if prev.version != ext.version {
                        ext.drift.append("Updated v\(prev.version) → v\(ext.version)")
                    }
                    let prevPerms = Set(prev.permissions)
                    let addedPerms = ext.permissions.filter { !prevPerms.contains($0) }.sorted()
                    let prevHosts = Set(prev.hostPermissions)
                    let addedHosts = ext.hostPermissions.filter { !prevHosts.contains($0) }.sorted()

                    if !addedPerms.isEmpty {
                        ext.drift.append("Added permissions: \(addedPerms.joined(separator: ", "))")
                        let hasCritical = addedPerms.contains(where: criticalPermissions.contains)
                        let hasPowerful = addedPerms.contains(where: powerfulPermissions.contains)
                        if hasCritical || hasPowerful {
                            let creepSeverity: RiskLevel = hasCritical ? .high : .medium
                            ext.issues.append(ExtensionIssue(
                                code: "drift.permission_creep",
                                title: "Permission creep: gained \(addedPerms.joined(separator: ", "))",
                                detail: "Since the previous scan (v\(prev.version)), this extension gained new sensitive permissions.",
                                severity: creepSeverity,
                                remediation: "Review the recent update changelog. Sudden sensitive permissions are a primary indicator of extension hijacking."
                            ))
                            ext.risk = max(ext.risk, creepSeverity)
                        }
                    }
                    if !addedHosts.isEmpty {
                        let newlyBroad = hasBroadHosts(addedHosts) && !hasBroadHosts(prev.hostPermissions)
                        ext.drift.append(newlyBroad ? "Expanded to all websites" : "Added site access: \(addedHosts.prefix(3).joined(separator: ", "))")
                        if newlyBroad {
                            ext.issues.append(ExtensionIssue(
                                code: "drift.host_creep",
                                title: "Expanded host access to all websites since last scan",
                                detail: "Previously restricted to \(prev.hostPermissions.count) host pattern(s); now matches all websites.",
                                severity: .high,
                                remediation: "Verify this update was intentional. Ownership transfers often expand host access to monetize or harvest sessions."
                            ))
                            ext.risk = max(ext.risk, .high)
                        }
                    }
                } else {
                    ext.drift.append("New extension since last scan")
                }
            }
            updated.append(ext)
        }

        if recordSnapshots && !updated.isEmpty {
            let now = Date()
            let snaps = updated.map { ext in
                StateStore.ExtensionSnapshot(
                    id: 0,
                    scannedAt: now,
                    extID: ext.extID,
                    browser: ext.browser,
                    profile: ext.profile,
                    name: ext.name,
                    version: ext.version,
                    enabled: ext.enabled,
                    permissions: ext.permissions,
                    hostPermissions: ext.hostPermissions,
                    riskLevel: ext.risk.rawValue,
                    issues: ext.issues.map(\.title),
                    contentHash: ext.contentHash
                )
            }
            store.recordExtensionSnapshots(snaps, at: now)
        }
        return updated
    }

    // MARK: 1. Chromium-family (store + unpacked developer-mode)

    static func scanChromiumExtensions(home: URL = FS.home) -> [AuditItem] {
        scanChromiumExtensionRecords(home: home).map { $0.toAuditItem() }
    }

    static func scanChromiumExtensionRecords(home: URL = FS.home) -> [ExtensionRecord] {
        var out: [ExtensionRecord] = []
        let support = home.appending(path: "Library/Application Support")
        for browser in chromiumBrowsers {
            let root = support.appending(path: browser.relPath)
            guard FileManager.default.fileExists(atPath: root.path) else { continue }

            var profiles = (FS.children(of: root) ?? []).filter {
                let n = $0.lastPathComponent
                return n == "Default" || n.hasPrefix("Profile ") || n == "Guest Profile"
            }
            if FileManager.default.fileExists(atPath: root.appending(path: "Extensions").path) {
                profiles.append(root)
            }

            for profile in profiles {
                let profileName = profile == root ? "Default" : profile.lastPathComponent
                var seenIDs: Set<String> = []

                // Load extension state map from Preferences / Secure Preferences (enabled vs disabled).
                var prefSettings: [String: [String: Any]] = [:]
                for prefName in ["Preferences", "Secure Preferences"] {
                    if let prefs = loadJSON(profile.appending(path: prefName)),
                       let extensions = prefs["extensions"] as? [String: Any],
                       let settings = extensions["settings"] as? [String: Any] {
                        for (k, v) in settings {
                            if let dict = v as? [String: Any] { prefSettings[k] = dict }
                        }
                    }
                }

                // A. Standard Extensions/<id>/<version>/manifest.json
                for extDir in FS.children(of: profile.appending(path: "Extensions")) ?? [] {
                    if ScanWork.isCancelled { return [] }
                    let extID = extDir.lastPathComponent
                    guard extID != "Temp",
                          let versionDir = FS.children(of: extDir)?.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first,
                          let manifest = loadJSON(versionDir.appending(path: "manifest.json")) else { continue }
                    seenIDs.insert(extID)
                    let enabled = (prefSettings[extID]?["state"] as? Int ?? 1) == 1
                    out.append(evaluateChromiumRecord(
                        manifest, id: extID, browser: browser.name, browserBundleID: browser.bundleIDs.first,
                        profile: profileName, dir: versionDir, unpackedDevMode: false, enabled: enabled
                    ))
                }

                // B. Unpacked / developer-mode extensions registered in Preferences outside Extensions/
                for (extID, entry) in prefSettings {
                    if ScanWork.isCancelled { return [] }
                    guard !seenIDs.contains(extID) else { continue }
                    let location = entry["location"] as? Int ?? 0
                    // Chromium ExtensionLocation::kUnpacked == 4, kCommandLine == 5
                    guard location == 4 || location == 5,
                          let pathStr = entry["path"] as? String, !pathStr.isEmpty else { continue }
                    let extPath = URL(filePath: pathStr)
                    let manifest = loadJSON(extPath.appending(path: "manifest.json"))
                        ?? (entry["manifest"] as? [String: Any])
                    guard let manifest else { continue }
                    seenIDs.insert(extID)
                    let enabled = (entry["state"] as? Int ?? 1) == 1
                    out.append(evaluateChromiumRecord(
                        manifest, id: extID, browser: browser.name, browserBundleID: browser.bundleIDs.first,
                        profile: profileName, dir: extPath, unpackedDevMode: true, enabled: enabled
                    ))
                }
            }
        }
        return out
    }

    static func evaluateChromiumManifest(
        _ manifest: [String: Any],
        id: String,
        browser: String,
        profile: String,
        dir: URL,
        unpackedDevMode: Bool
    ) -> AuditItem {
        evaluateChromiumRecord(
            manifest, id: id, browser: browser, browserBundleID: nil,
            profile: profile, dir: dir, unpackedDevMode: unpackedDevMode, enabled: true
        ).toAuditItem()
    }

    static func evaluateChromiumRecord(
        _ manifest: [String: Any],
        id: String,
        browser: String,
        browserBundleID: String?,
        profile: String,
        dir: URL,
        unpackedDevMode: Bool,
        enabled: Bool
    ) -> ExtensionRecord {
        let title = HostAudit.extensionName(manifest, dir: dir)
        let mv = manifest["manifest_version"] as? Int ?? 2
        let version = manifest["version"] as? String ?? "?"
        let update = manifest["update_url"] as? String
        let sideloaded = unpackedDevMode || update == nil || !trustedStoreHosts.contains { update!.contains($0) }
        let source: InstallSource = unpackedDevMode ? .unpackedDevMode : (sideloaded ? .sideloaded : .webStore)

        let analysis = analyzeManifestAndScripts(
            manifest: manifest, extID: id, dir: dir,
            sideloaded: sideloaded, unpackedDevMode: unpackedDevMode,
            isChromium: true, isSafariSignedAppex: false
        )
        let firstParty = isFirstPartyBigMacExtension(extID: id, path: dir)
        let issues = firstParty ? [] : analysis.issues
        let severity: RiskLevel = firstParty ? .none : analysis.severity
        let hash = extensionContentHash(
            extID: id, version: version, permissions: analysis.permissions,
            hosts: analysis.hosts, issueCodes: issues.map(\.code)
        )
        return ExtensionRecord(
            id: "browser:\(browser):\(profile):\(id)",
            extID: id,
            browser: browser,
            browserBundleID: browserBundleID,
            profile: profile,
            name: title,
            version: version,
            manifestVersion: mv,
            enabled: enabled,
            installSource: source,
            updateURL: update,
            path: dir,
            permissions: analysis.permissions,
            hostPermissions: analysis.hosts,
            issues: issues,
            risk: severity,
            drift: [],
            contentHash: hash,
            codeIdentity: nil,
            isFirstParty: firstParty
        )
    }

    // MARK: 2. Firefox & Gecko-family (`extensions.json` + `.xpi` inspection)

    static func scanFirefoxExtensions(home: URL = FS.home) -> [AuditItem] {
        scanFirefoxExtensionRecords(home: home).map { $0.toAuditItem() }
    }

    static func scanFirefoxExtensionRecords(home: URL = FS.home) -> [ExtensionRecord] {
        var out: [ExtensionRecord] = []
        let support = home.appending(path: "Library/Application Support")
        for browser in firefoxBrowsers {
            let profilesRoot = support.appending(path: browser.relPath)
            for profile in FS.children(of: profilesRoot) ?? [] {
                if ScanWork.isCancelled { return [] }
                let extJSON = profile.appending(path: "extensions.json")
                guard let root = loadJSON(extJSON),
                      let addons = root["addons"] as? [[String: Any]] else { continue }
                let profileName = profile.lastPathComponent
                for addon in addons {
                    if ScanWork.isCancelled { return [] }
                    guard let type = addon["type"] as? String, type == "extension" else { continue }
                    let location = addon["location"] as? String ?? ""
                    if location == "app-builtin" || location == "app-system-defaults" { continue }
                    let id = addon["id"] as? String ?? "unknown"
                    if id.hasSuffix("@mozilla.org") && (addon["signedState"] as? Int ?? 0) >= 3 { continue }

                    let locale = addon["defaultLocale"] as? [String: Any]
                    let name = (locale?["name"] as? String) ?? id
                    let version = addon["version"] as? String ?? "?"
                    let active = addon["active"] as? Bool ?? false
                    let signedState = addon["signedState"] as? Int
                    let pathStr = addon["path"] as? String
                    let sourceURI = addon["sourceURI"] as? String
                    let addonURL = pathStr.map { URL(filePath: $0) }

                    var manifest: [String: Any]?
                    var scriptIssues: [ExtensionIssue] = []
                    if let url = addonURL {
                        var isDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                            if isDir.boolValue {
                                manifest = loadJSON(url.appending(path: "manifest.json"))
                                if let manifest { scriptIssues = scanDirectoryScriptIssues(manifest: manifest, dir: url) }
                            } else if url.pathExtension.lowercased() == "xpi" {
                                let xpi = inspectXPI(url)
                                manifest = xpi.manifest
                                scriptIssues = xpi.scriptIssues
                            }
                        }
                    }

                    let userPerms = addon["userPermissions"] as? [String: Any]
                    var perms = (userPerms?["permissions"] as? [String]) ?? []
                    var origins = (userPerms?["origins"] as? [String]) ?? []
                    if let manifest {
                        perms += (manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
                        origins += (manifest["host_permissions"] as? [String]) ?? []
                        origins += ((manifest["content_scripts"] as? [[String: Any]])?.flatMap { $0["matches"] as? [String] ?? [] } ?? [])
                    }
                    let uniquePerms = Array(Set(perms.filter { !$0.contains("://") && $0 != "<all_urls>" })).sorted()
                    let uniqueOrigins = Array(Set(origins + perms.filter { $0.contains("://") || $0 == "<all_urls>" })).sorted()

                    let isTemporary = location == "app-temporary"
                    let unsigned = (signedState != nil && signedState! <= 0) || isTemporary
                    let nonAMO = sourceURI == nil || !sourceURI!.contains("addons.mozilla.org")
                    let source: InstallSource = isTemporary ? .temporary : (unsigned || nonAMO ? .sideloaded : .amo)

                    var issues = buildCommonIssues(
                        extID: id, permissions: uniquePerms, hosts: uniqueOrigins,
                        manifest: manifest, sideloaded: nonAMO && !unsigned, unpackedDevMode: false,
                        isChromium: false, isSafariSignedAppex: false
                    )
                    if unsigned {
                        issues.append(ExtensionIssue(
                            code: isTemporary ? "source.temporary" : "source.unsigned_xpi",
                            title: isTemporary ? "loaded as an unsigned temporary add-on" : "add-on is unsigned or failed Mozilla signature check",
                            detail: "Firefox add-ons outside Mozilla's signing pipeline are not reviewed by AMO.",
                            severity: hasBroadHosts(uniqueOrigins) || uniquePerms.contains(where: criticalPermissions.contains) ? .high : (active ? .medium : .low),
                            remediation: "Remove unless you intentionally loaded this add-on for local development."
                        ))
                    } else if nonAMO {
                        issues.append(ExtensionIssue(
                            code: "source.non_amo",
                            title: "not installed from Mozilla Add-ons (AMO)",
                            detail: "Installed from \(sourceURI ?? "a local path") rather than addons.mozilla.org.",
                            severity: .low,
                            remediation: "Prefer extensions distributed and reviewed on addons.mozilla.org."
                        ))
                    }
                    issues += scriptIssues

                    let firstParty = isFirstPartyBigMacExtension(extID: id, path: addonURL) && !unsigned
                    let finalIssues = firstParty ? [] : issues
                    let severity: RiskLevel = firstParty ? .none : maxSeverity(
                        issues: finalIssues, permissions: uniquePerms, hosts: uniqueOrigins,
                        sideloaded: unsigned || nonAMO, unpackedDevMode: isTemporary, isSafariSignedAppex: false
                    )
                    let hash = extensionContentHash(
                        extID: id, version: version, permissions: uniquePerms,
                        hosts: uniqueOrigins, issueCodes: finalIssues.map(\.code)
                    )
                    out.append(ExtensionRecord(
                        id: "browser:\(browser.name):\(profileName):\(id)",
                        extID: id,
                        browser: browser.name,
                        browserBundleID: browser.bundleID,
                        profile: profileName,
                        name: name,
                        version: version,
                        manifestVersion: manifest?["manifest_version"] as? Int,
                        enabled: active,
                        installSource: source,
                        updateURL: sourceURI,
                        path: addonURL,
                        permissions: uniquePerms,
                        hostPermissions: uniqueOrigins,
                        issues: finalIssues,
                        risk: severity,
                        drift: [],
                        contentHash: hash,
                        codeIdentity: nil,
                        isFirstParty: firstParty
                    ))
                }
            }
        }
        return out
    }

    /// Reads `manifest.json` and bounded declared JS files inside a Firefox `.xpi` archive without extracting to disk.
    static func inspectXPI(_ url: URL) -> (manifest: [String: Any]?, scriptHits: [String], scriptIssues: [ExtensionIssue]) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64, size <= 15 * 1024 * 1024 else {
            return (nil, [], [])
        }
        guard let manifestText = Shell.run("/usr/bin/unzip", ["-p", url.path, "manifest.json"], timeout: 5),
              let data = manifestText.data(using: .utf8),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, [], [])
        }
        let scriptPaths = declaredScriptPaths(manifest)
        var issues: [ExtensionIssue] = []
        var budget = maxScriptScanBytesPerExtension
        for rel in scriptPaths.prefix(8) {
            guard budget > 0, !rel.contains(".."), !rel.hasPrefix("/") else { continue }
            guard let js = Shell.run("/usr/bin/unzip", ["-p", url.path, rel], timeout: 4), !js.isEmpty else { continue }
            let slice = String(js.prefix(min(maxScriptFileBytes, budget)))
            budget -= slice.utf8.count
            for issue in scanScriptIssues(slice, fileName: rel) where !issues.contains(where: { $0.code == issue.code }) {
                issues.append(issue)
            }
        }
        return (manifest, issues.map(\.title), issues)
    }

    // MARK: 3. Safari Web & App Extensions (`pluginkit`)

    static func scanSafariExtensions(signatures: SignatureCache) async -> [AuditItem] {
        await scanSafariExtensionRecords(signatures: signatures).map { $0.toAuditItem() }
    }

    static func scanSafariExtensionRecords(signatures: SignatureCache) async -> [ExtensionRecord] {
        let outputs = Shell.batch([
            .init(tool: "/usr/bin/pluginkit", args: ["-m", "-v", "-p", "com.apple.Safari.web-extension"], anyStatus: true),
            .init(tool: "/usr/bin/pluginkit", args: ["-m", "-v", "-p", "com.apple.Safari.extension"], anyStatus: true),
        ])
        struct Entry {
            let bundleID: String
            let version: String
            let enabled: Bool
            let path: String
        }
        var entries: [Entry] = []
        var seen: Set<String> = []
        for raw in outputs.compactMap({ $0 }) {
            for line in raw.split(separator: "\n") {
                let s = String(line).trimmed
                guard !s.isEmpty else { continue }
                let enabled = s.hasPrefix("+")
                let body = s.drop(while: { $0 == "+" || $0 == "-" || $0 == "!" || $0 == " " || $0 == "\t" })
                let cols = body.split(separator: "\t", omittingEmptySubsequences: true).map { String($0).trimmed }
                guard cols.count >= 2 else { continue }
                let parts = cols[0].split(separator: "(")
                let idToken = parts.first.map(String.init) ?? cols[0]
                let verToken = parts.count > 1 ? String(parts[1]).replacingOccurrences(of: ")", with: "") : "?"
                guard !idToken.hasPrefix("com.apple."), !idToken.hasPrefix("com.bigmac.app."), !seen.contains(idToken) else { continue }
                guard let path = cols.last, path.hasPrefix("/") else { continue }
                seen.insert(idToken)
                entries.append(Entry(bundleID: idToken, version: verToken, enabled: enabled, path: path))
            }
        }
        guard !entries.isEmpty else { return [] }
        let paths = entries.map(\.path)
        let resolved = await signatures.resolve(paths, identities: Set(paths))

        var out: [ExtensionRecord] = []
        for e in entries {
            if ScanWork.isCancelled { return [] }
            let appexURL = URL(filePath: e.path)
            let resDir = appexURL.appending(path: "Contents/Resources")
            let signer = resolved[e.path]?.signer ?? .unknown
            if signer == .apple { continue }

            var issues: [ExtensionIssue] = []
            if signer == .unsigned || signer == .adhoc || signer == .invalid {
                issues.append(ExtensionIssue(
                    code: "safari.signature",
                    title: "Safari extension is \(signer.label)",
                    detail: "Code signature check returned \(signer.label) for \(FS.tildePath(appexURL)).",
                    severity: signer == .adhoc ? .medium : .high,
                    remediation: "Remove unsigned or invalidly signed Safari extensions."
                ))
            }
            var severity: RiskLevel = (signer == .unsigned || signer == .invalid) ? .high : (signer == .adhoc ? .medium : .none)
            var perms: [String] = []
            var hosts: [String] = []
            var mv: Int? = nil

            if let manifest = loadJSON(resDir.appending(path: "manifest.json")) {
                mv = manifest["manifest_version"] as? Int
                let isSignedSafariAppex: Bool = {
                    if case .developer = signer { return true }
                    return false
                }()
                let analysis = analyzeManifestAndScripts(
                    manifest: manifest, extID: e.bundleID, dir: resDir,
                    sideloaded: false, unpackedDevMode: false,
                    isChromium: false, isSafariSignedAppex: isSignedSafariAppex
                )
                issues += analysis.issues
                perms = analysis.permissions
                hosts = analysis.hosts
                severity = max(severity, analysis.severity)
            }

            let displayName = appexURL.deletingPathExtension().lastPathComponent
            let hash = extensionContentHash(
                extID: e.bundleID, version: e.version, permissions: perms,
                hosts: hosts, issueCodes: issues.map(\.code)
            )
            out.append(ExtensionRecord(
                id: "browser:Safari:\(e.bundleID)",
                extID: e.bundleID,
                browser: "Safari",
                browserBundleID: "com.apple.Safari",
                profile: "Default",
                name: displayName,
                version: e.version,
                manifestVersion: mv,
                enabled: e.enabled,
                installSource: .safariAppEx,
                updateURL: nil,
                path: appexURL,
                permissions: perms,
                hostPermissions: hosts,
                issues: issues,
                risk: severity,
                drift: [],
                contentHash: hash,
                codeIdentity: resolved[e.path]?.identity
            ))
        }
        return out
    }

    // MARK: 4. Enterprise / Policy Force-Installed Extensions

    static func scanBrowserPolicies(home: URL = FS.home) -> [AuditItem] {
        var out: [AuditItem] = []
        let policyDirs = [
            URL(filePath: "/Library/Managed Preferences"),
            URL(filePath: "/Library/Preferences"),
            home.appending(path: "Library/Preferences"),
        ]
        let policyDomains = [
            ("Chrome", "com.google.Chrome.plist"),
            ("Brave", "com.brave.Browser.plist"),
            ("Edge", "com.microsoft.Edge.plist"),
            ("Chromium", "org.chromium.Chromium.plist"),
        ]
        for dir in policyDirs {
            for (browser, filename) in policyDomains {
                let url = dir.appending(path: filename)
                guard let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
                if let forced = plist["ExtensionInstallForcelist"] as? [String], !forced.isEmpty {
                    let customUpdate = forced.contains { entry in
                        entry.contains(";") && !trustedStoreHosts.contains { entry.contains($0) }
                    }
                    out.append(AuditItem(
                        id: "browser:policy:\(browser):\(url.path)",
                        kind: .browser,
                        title: "\(browser) force-installed extension policy",
                        evidence: ["plist: \(FS.tildePath(url))"] + forced.prefix(10).map { "forced: \($0)" },
                        signals: ["browser policy silently force-installs extensions users cannot remove"]
                            + (customUpdate ? ["policy pulls extensions from a non-store update server"] : []),
                        severity: customUpdate ? .high : .medium,
                        path: url
                    ))
                }
                if let sources = plist["ExtensionInstallSources"] as? [String], !sources.isEmpty {
                    out.append(AuditItem(
                        id: "browser:policy-sources:\(browser):\(url.path)",
                        kind: .browser,
                        title: "\(browser) custom extension install sources",
                        evidence: ["plist: \(FS.tildePath(url))"] + sources.prefix(8).map { "source: \($0)" },
                        signals: ["browser policy allows installing extensions from external websites"],
                        severity: .medium,
                        path: url
                    ))
                }
            }
        }

        // Firefox policies.json
        let ffPolicies = [
            URL(filePath: "/Applications/Firefox.app/Contents/Resources/distribution/policies.json"),
            URL(filePath: "/Library/Application Support/Mozilla/policies.json"),
        ]
        for url in ffPolicies {
            guard let json = loadJSON(url), let policies = json["policies"] as? [String: Any] else { continue }
            var sigs: [String] = []
            var ev = ["policy: \(FS.tildePath(url))"]
            if let extSettings = policies["ExtensionSettings"] as? [String: Any], !extSettings.isEmpty {
                let forced = extSettings.compactMap { key, val -> String? in
                    guard let dict = val as? [String: Any],
                          let mode = dict["installation_mode"] as? String,
                          mode == "force_installed" || mode == "normal_installed" else { return nil }
                    return "\(key) (\(mode): \(dict["install_url"] as? String ?? "default"))"
                }
                if !forced.isEmpty {
                    sigs.append("Firefox policy force-installs extensions")
                    ev += forced.prefix(8)
                }
            }
            if let certs = policies["Certificates"] as? [String: Any],
               let install = certs["Install"] as? [String], !install.isEmpty {
                sigs.append("Firefox policy installs custom root certificates")
                ev.append("certs: \(install.joined(separator: ", "))")
            }
            if policies["Proxy"] != nil {
                sigs.append("Firefox policy enforces custom proxy settings")
            }
            if !sigs.isEmpty {
                out.append(AuditItem(
                    id: "browser:policy:Firefox:\(url.path)",
                    kind: .browser,
                    title: "Firefox enterprise policy overrides",
                    evidence: ev,
                    signals: sigs,
                    severity: .high,
                    path: url
                ))
            }
        }
        return out
    }

    // MARK: 5. Native Messaging Hosts (Browser-to-OS Escape Audit)

    static func nativeMessagingDirs(home: URL = FS.home, includeSystem: Bool = true) -> [(browser: String, url: URL)] {
        let userSup = home.appending(path: "Library/Application Support")
        let sysSup = URL(filePath: "/Library/Application Support")
        var dirs: [(browser: String, url: URL)] = [
            ("Chrome", userSup.appending(path: "Google/Chrome/NativeMessagingHosts")),
            ("Brave", userSup.appending(path: "BraveSoftware/Brave-Browser/NativeMessagingHosts")),
            ("Edge", userSup.appending(path: "Microsoft Edge/NativeMessagingHosts")),
            ("Arc", userSup.appending(path: "Arc/User Data/NativeMessagingHosts")),
            ("Vivaldi", userSup.appending(path: "Vivaldi/NativeMessagingHosts")),
            ("Chromium", userSup.appending(path: "Chromium/NativeMessagingHosts")),
            ("Firefox", userSup.appending(path: "Mozilla/NativeMessagingHosts")),
            ("Zen", userSup.appending(path: "zen/NativeMessagingHosts")),
            ("LibreWolf", userSup.appending(path: "LibreWolf/NativeMessagingHosts")),
        ]
        if includeSystem {
            dirs += [
                ("Chrome (system)", URL(filePath: "/Library/Google/Chrome/NativeMessagingHosts")),
                ("Edge (system)", sysSup.appending(path: "Microsoft/Edge/NativeMessagingHosts")),
                ("Firefox (system)", sysSup.appending(path: "Mozilla/NativeMessagingHosts")),
            ]
        }
        return dirs
    }

    static func scanNativeMessagingHosts(signatures: SignatureCache, home: URL = FS.home, includeSystem: Bool = true) async -> [AuditItem] {
        struct HostRecord {
            let browser: String
            let manifestURL: URL
            let name: String
            let targetPath: String
            let allowed: [String]
        }
        var records: [HostRecord] = []
        for entry in nativeMessagingDirs(home: home, includeSystem: includeSystem) {
            for file in (FS.children(of: entry.url) ?? []) where file.pathExtension.lowercased() == "json" {
                if ScanWork.isCancelled { return [] }
                guard let json = loadJSON(file),
                      let target = json["path"] as? String, !target.isEmpty else { continue }
                let name = json["name"] as? String ?? file.deletingPathExtension().lastPathComponent
                let allowed = (json["allowed_origins"] as? [String]) ?? (json["allowed_extensions"] as? [String]) ?? []
                records.append(HostRecord(browser: entry.browser, manifestURL: file, name: name, targetPath: target, allowed: allowed))
            }
        }
        guard !records.isEmpty else { return [] }
        let existingPaths = records.map(\.targetPath).filter { FileManager.default.isReadableFile(atPath: $0) }
        let resolved = await signatures.resolve(existingPaths, identities: Set(existingPaths))

        var out: [AuditItem] = []
        for r in records {
            if ScanWork.isCancelled { return [] }
            var signals: [String] = []
            let targetName = URL(filePath: r.targetPath).lastPathComponent.lowercased()
            let signer: Signer
            if !FileManager.default.fileExists(atPath: r.targetPath) {
                signer = .unknown
                signals.append("native messaging target executable is missing")
            } else {
                signer = resolved[r.targetPath]?.signer ?? .unknown
                if HostAudit.interpreters.contains(targetName) || HostAudit.launchers.contains(targetName) {
                    signals.append("browser native messaging host directly invokes an interpreter (\(targetName))")
                }
                if HostAudit.isMachO(r.targetPath) {
                    signals += RiskSignal.binary(path: r.targetPath, signer: signer).map(\.rawValue)
                } else {
                    signals += RiskSignal.binary(path: r.targetPath, signer: .unknown)
                        .filter { $0 != .noExecutable && $0 != .unsigned }
                        .map(\.rawValue)
                    signals.append("native messaging host executes an unsigned script")
                }
                if r.manifestURL.path.hasPrefix("/Library/"), FileManager.default.isWritableFile(atPath: r.targetPath) {
                    signals.append("system-wide native messaging host runs a user-writable target")
                }
            }
            if r.allowed.contains(where: { $0.contains("*") }) {
                signals.append("native messaging host allows wildcard extension origins")
            }

            let isDeveloperSigned: Bool = {
                if case .developer = signer { return true }
                return signer == .apple
            }()
            let severity: RiskLevel
            if signals.contains(where: { $0.contains("interpreter") || $0.contains("temp") || $0.contains("wildcard") || $0.contains("invalid") }) {
                severity = .high
            } else if signals.contains(where: { $0.contains("hidden") }) {
                severity = isDeveloperSigned ? .low : .high
            } else if !signals.isEmpty && signals != ["native messaging target executable is missing"] {
                severity = .medium
            } else if !signals.isEmpty {
                severity = .low
            } else {
                severity = .none
            }

            out.append(AuditItem(
                id: "browser:nativehost:\(r.manifestURL.path)",
                kind: .browser,
                title: "Native host: \(r.name) (\(r.browser))",
                evidence: [
                    "manifest: \(FS.tildePath(r.manifestURL))",
                    "target: \(r.targetPath)",
                    "signer: \(signer.label)",
                    "allowed: \(r.allowed.prefix(5).joined(separator: ", "))",
                ],
                signals: signals,
                severity: severity,
                path: r.manifestURL,
                routine: severity == .none && (signer == .apple || { if case .developer = signer { return true }; return false }()),
                codeIdentity: resolved[r.targetPath]?.identity
            ))
        }
        return out
    }

    // MARK: Common Issues & Static Manifest + Script Analysis

    static func hasBroadHosts(_ hosts: [String]) -> Bool {
        hosts.contains { ["<all_urls>", "*://*/*", "http://*/*", "https://*/*"].contains($0) }
    }

    static func manifestWeaknessSignals(_ manifest: [String: Any]) -> [String] {
        manifestWeaknessIssues(manifest).map(\.title)
    }

    static func manifestWeaknessIssues(_ manifest: [String: Any]) -> [ExtensionIssue] {
        var issues: [ExtensionIssue] = []
        if let ec = manifest["externally_connectable"] as? [String: Any],
           let matches = ec["matches"] as? [String],
           hasBroadHosts(matches) {
            issues.append(ExtensionIssue(
                code: "manifest.externally_connectable",
                title: "externally_connectable allows any website to message this extension",
                detail: "Any webpage on the internet can send messages to this extension's background script.",
                severity: .medium,
                remediation: "Restrict or remove extensions that expose message handlers to all websites."
            ))
        }
        if let cspObj = manifest["content_security_policy"] {
            let cspStr: String
            if let s = cspObj as? String {
                cspStr = s
            } else if let dict = cspObj as? [String: Any] {
                cspStr = dict.values.compactMap { $0 as? String }.joined(separator: " ")
            } else {
                cspStr = ""
            }
            if cspStr.contains("unsafe-eval") {
                issues.append(ExtensionIssue(
                    code: "manifest.csp_eval",
                    title: "relaxed Content Security Policy allows unsafe-eval",
                    detail: "Permits executing strings as JavaScript inside the privileged extension context.",
                    severity: .medium,
                    remediation: "Audit whether dynamic code evaluation is necessary; MV3 bans unsafe-eval by default."
                ))
            }
            if cspStr.range(of: #"script-src[^;]*https?://"#, options: .regularExpression) != nil {
                issues.append(ExtensionIssue(
                    code: "manifest.csp_remote",
                    title: "Content Security Policy permits loading remote scripts",
                    detail: "Allows pulling live executable JavaScript from external servers after store review.",
                    severity: .high,
                    remediation: "Remote-hosted code violates modern extension store rules and poses a supply-chain risk."
                ))
            }
        }
        // Broad web_accessible_resources (MV3 object list with <all_urls> / *://*/*)
        if let war = manifest["web_accessible_resources"] as? [[String: Any]] {
            let broadWAR = war.contains { entry in
                hasBroadHosts((entry["matches"] as? [String]) ?? [])
            }
            if broadWAR {
                issues.append(ExtensionIssue(
                    code: "manifest.broad_war",
                    title: "web_accessible_resources exposed to all websites",
                    detail: "Any site can detect this extension (fingerprinting) or load its exposed resources.",
                    severity: .low,
                    remediation: "Low risk on its own, but increases fingerprinting surface if you don't actively use this extension."
                ))
            }
        }
        return issues
    }

    static func declaredScriptPaths(_ manifest: [String: Any]) -> [String] {
        var paths: [String] = []
        if let bg = manifest["background"] as? [String: Any] {
            if let sw = bg["service_worker"] as? String { paths.append(sw) }
            if let scripts = bg["scripts"] as? [String] { paths += scripts }
        }
        if let contentScripts = manifest["content_scripts"] as? [[String: Any]] {
            for cs in contentScripts {
                if let js = cs["js"] as? [String] { paths += js }
            }
        }
        return Array(NSOrderedSet(array: paths).compactMap { $0 as? String })
    }

    static func scanScriptSource(_ source: String) -> [String] {
        scanScriptIssues(source, fileName: nil).map(\.title)
    }

    static func scanScriptIssues(_ source: String, fileName: String?) -> [ExtensionIssue] {
        suspiciousScriptPatterns.compactMap { item in
            guard source.range(of: item.pattern, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
            let loc = fileName.map { " in `\($0)`" } ?? ""
            return ExtensionIssue(
                code: item.code,
                title: item.label,
                detail: "Static inspection matched pattern\(loc).",
                severity: .high,
                remediation: item.remediation
            )
        }
    }

    static func scanDirectoryScripts(manifest: [String: Any], dir: URL) -> [String] {
        scanDirectoryScriptIssues(manifest: manifest, dir: dir).map(\.title)
    }

    static func scanDirectoryScriptIssues(manifest: [String: Any], dir: URL) -> [ExtensionIssue] {
        let scripts = declaredScriptPaths(manifest)
        var hits: [ExtensionIssue] = []
        var budget = maxScriptScanBytesPerExtension
        for rel in scripts.prefix(8) {
            guard budget > 0, !rel.contains(".."), !rel.hasPrefix("/") else { continue }
            let fileURL = dir.appending(path: rel)
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: min(maxScriptFileBytes, budget)), !data.isEmpty,
                  let text = String(data: data, encoding: .utf8) else { continue }
            budget -= data.count
            for hit in scanScriptIssues(text, fileName: rel) where !hits.contains(where: { $0.code == hit.code }) {
                hits.append(hit)
            }
        }
        return hits
    }

    private static func buildCommonIssues(
        extID: String,
        permissions: [String],
        hosts: [String],
        manifest: [String: Any]?,
        sideloaded: Bool,
        unpackedDevMode: Bool,
        isChromium: Bool,
        isSafariSignedAppex: Bool
    ) -> [ExtensionIssue] {
        var issues: [ExtensionIssue] = []
        let broad = hasBroadHosts(hosts)
        let powerful = permissions.filter(powerfulPermissions.contains)

        if let advisory = knownRiskyExtensionIDs[extID] {
            issues.append(ExtensionIssue(
                code: "advisory.known_risky",
                title: "known extension advisory: \(advisory)",
                detail: "Extension ID `\(extID)` matches BigMac's built-in common-issues advisory list.",
                severity: .high,
                remediation: "Inspect version and publisher carefully, or remove the extension if not strictly needed."
            ))
        }

        if isChromium, let mv = manifest?["manifest_version"] as? Int, mv < 3 {
            issues.append(ExtensionIssue(
                code: "manifest.mv2_deprecated",
                title: "deprecated Manifest V2 extension",
                detail: "Manifest V2 is deprecated in Chromium browsers and often indicates unmaintained or legacy sideloaded code.",
                severity: .low,
                remediation: "Check whether an actively maintained Manifest V3 replacement exists, or remove if unused."
            ))
        }

        if broad {
            issues.append(ExtensionIssue(
                code: "perm.all_sites",
                title: "can read and change data on all websites",
                detail: "Declared host access covers every site you visit (including banking, email, and admin consoles).",
                severity: .low,
                remediation: "In the browser's extension details, change Site Access to 'On click' or specific domains where possible."
            ))
        }

        if !powerful.isEmpty {
            issues.append(ExtensionIssue(
                code: "perm.powerful",
                title: "powerful permissions: \(powerful.joined(separator: ", "))",
                detail: "Requests elevated browser capabilities beyond ordinary page styling or bookmarks.",
                severity: broad ? .medium : .low,
                remediation: "Confirm the extension's core purpose genuinely requires each listed permission."
            ))
        }

        if broad && permissions.contains("cookies") {
            issues.append(ExtensionIssue(
                code: "combo.session_hijack",
                title: "combines all-sites access with cookies API (session hijacking capability)",
                detail: "Can read authentication cookies across every website, enabling full session takeover without your password.",
                severity: .high,
                remediation: "Only keep if this is a deeply trusted security/dev tool; otherwise remove and sign out of sensitive sessions."
            ))
        }

        if broad && permissions.contains("debugger") {
            issues.append(ExtensionIssue(
                code: "combo.debugger_all_sites",
                title: "combines all-sites access with DevTools debugger API",
                detail: "Can inspect, intercept, and inject into any tab at the browser protocol level.",
                severity: .high,
                remediation: "Remove unless actively used for browser automation or debugging."
            ))
        }

        if !isSafariSignedAppex && permissions.contains("nativeMessaging") {
            issues.append(ExtensionIssue(
                code: "perm.native_messaging",
                title: "can communicate with local OS executables (nativeMessaging)",
                detail: "Bridges browser content directly to native macOS binaries registered in NativeMessagingHosts.",
                severity: broad ? .high : .medium,
                remediation: "Check the matching Native Messaging Host entry below to confirm the target executable is signed and expected."
            ))
        }

        if permissions.contains("downloads") && permissions.contains("nativeMessaging") && !isSafariSignedAppex {
            issues.append(ExtensionIssue(
                code: "combo.drop_exec",
                title: "combines downloads with nativeMessaging (drop-and-run capability)",
                detail: "Can download files to disk and coordinate with a local native helper executable.",
                severity: .high,
                remediation: "Verify both the extension and its native host binary are trusted and developer-signed."
            ))
        }

        if permissions.contains("management") {
            issues.append(ExtensionIssue(
                code: "perm.management",
                title: "can manage or disable other browser extensions",
                detail: "The `management` permission lets this extension enumerate, disable, or uninstall other extensions.",
                severity: .medium,
                remediation: "Keep only for dedicated extension managers."
            ))
        }

        if broad && permissions.contains("clipboardRead") {
            issues.append(ExtensionIssue(
                code: "combo.clipboard_all_sites",
                title: "combines all-sites access with clipboardRead",
                detail: "Can silently read copied passwords, 2FA codes, and wallet addresses on any page.",
                severity: .medium,
                remediation: "Restrict site access or remove if you don't need cross-site clipboard integration."
            ))
        }

        if unpackedDevMode {
            issues.append(ExtensionIssue(
                code: "source.unpacked",
                title: "loaded unpacked in developer mode outside the browser store",
                detail: "Unpacked developer extensions bypass store review and auto-update integrity checks.",
                severity: broad ? .high : .medium,
                remediation: "Keep only extensions you personally built or intentionally sideloaded (such as BigMac's local copy)."
            ))
        } else if sideloaded {
            issues.append(ExtensionIssue(
                code: "source.sideloaded",
                title: "not installed from the browser's web store",
                detail: "Update URL is missing or points outside official Chrome/Edge/Opera/Mozilla stores.",
                severity: broad ? .medium : .low,
                remediation: "Verify where this extension came from; prefer official store listings."
            ))
        }

        if let manifest {
            issues += manifestWeaknessIssues(manifest)
        }
        return issues
    }

    private static func maxSeverity(
        issues: [ExtensionIssue],
        permissions: [String],
        hosts: [String],
        sideloaded: Bool,
        unpackedDevMode: Bool,
        isSafariSignedAppex: Bool
    ) -> RiskLevel {
        var sev = issues.map(\.severity).max() ?? .none
        let broad = hasBroadHosts(hosts)
        let effectiveCritical = permissions.filter {
            criticalPermissions.contains($0) && !(isSafariSignedAppex && $0 == "nativeMessaging")
        }
        if (broad && unpackedDevMode) || (broad && sideloaded && !effectiveCritical.isEmpty) {
            sev = max(sev, .high)
        } else if !effectiveCritical.isEmpty || unpackedDevMode || (broad && sideloaded) {
            sev = max(sev, .medium)
        }
        return sev
    }

    private static func analyzeManifestAndScripts(
        manifest: [String: Any],
        extID: String,
        dir: URL,
        sideloaded: Bool,
        unpackedDevMode: Bool,
        isChromium: Bool,
        isSafariSignedAppex: Bool = false
    ) -> (permissions: [String], hosts: [String], issues: [ExtensionIssue], severity: RiskLevel) {
        let rawPerms = (manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        let perms = Array(Set(rawPerms.filter { !$0.contains("://") && $0 != "<all_urls>" })).sorted()
        let hosts = Array(Set(
            (manifest["host_permissions"] as? [String] ?? [])
            + ((manifest["content_scripts"] as? [[String: Any]])?.flatMap { $0["matches"] as? [String] ?? [] } ?? [])
            + rawPerms.filter { $0.contains("://") || $0 == "<all_urls>" }
        )).sorted()

        var issues = buildCommonIssues(
            extID: extID, permissions: perms, hosts: hosts, manifest: manifest,
            sideloaded: sideloaded, unpackedDevMode: unpackedDevMode,
            isChromium: isChromium, isSafariSignedAppex: isSafariSignedAppex
        )
        let scriptIssues = scanDirectoryScriptIssues(manifest: manifest, dir: dir)
        issues += scriptIssues

        let severity = maxSeverity(
            issues: issues, permissions: perms, hosts: hosts,
            sideloaded: sideloaded, unpackedDevMode: unpackedDevMode,
            isSafariSignedAppex: isSafariSignedAppex
        )
        return (perms, hosts, issues, severity)
    }

    private static func extensionContentHash(
        extID: String,
        version: String,
        permissions: [String],
        hosts: [String],
        issueCodes: [String]
    ) -> String {
        let payload = ([extID, version] + permissions.sorted() + ["--"] + hosts.sorted() + ["--"] + issueCodes.sorted()).joined(separator: "\n")
        return StateStore.sha256(payload)
    }

    private static func loadJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }
}
