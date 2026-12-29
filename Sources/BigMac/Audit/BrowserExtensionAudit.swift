import Foundation

/// Deep, read-only security scanner for browser extensions and Native Messaging hosts across
/// Chrome, Firefox, Safari, Brave, Edge, Arc, Vivaldi, Opera, Zen, LibreWolf, Floorp, Waterfox,
/// Dia, and Chromium.
///
/// Covers five real-world attack surfaces:
///   1. Store & sideloaded extensions (Chromium `Extensions/` + Firefox `extensions.json` / `.xpi` + Safari `pluginkit`)
///   2. Unpacked developer-mode extensions registered in Chromium `Preferences` outside `Extensions/`
///   3. Enterprise / policy force-installed extensions (`ExtensionInstallForcelist`, Firefox `policies.json`)
///   4. Native Messaging hosts (`NativeMessagingHosts/*.json`) — browser-to-OS command escape bridges
///   5. Bounded static inspection of manifest & declared background/content scripts for session theft,
///      remote-code evaluation, raw-IP C2, clipboard draining, and JS obfuscation.
enum BrowserExtensionAudit {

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

    static let firefoxBrowsers: [(name: String, relPath: String)] = [
        ("Firefox", "Firefox/Profiles"),
        ("Zen", "zen/Profiles"),
        ("LibreWolf", "LibreWolf/Profiles"),
        ("Floorp", "Floorp/Profiles"),
        ("Waterfox", "Waterfox/Profiles"),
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

    private static let trustedStoreHosts = [
        "clients2.google.com",
        "edge.microsoft.com",
        "autoupdate.opera.com",
        "addons.mozilla.org",
    ]

    /// Bounded static patterns scanned in declared extension scripts (never executed).
    static let suspiciousScriptPatterns: [(pattern: String, label: String)] = [
        (#"\b(eval|Function)\s*\(\s*(atob|decodeURIComponent|String\.fromCharCode)"#, "decodes and dynamically executes obfuscated JavaScript"),
        (#"chrome\.cookies\.getAll|browser\.cookies\.getAll"#, "reads all browser cookies via extension API"),
        (#"chrome\.debugger\.attach|browser\.debugger\.attach"#, "attaches browser DevTools debugger to tabs"),
        (#"chrome\.proxy\.settings\.set|browser\.proxy\.settings\.set"#, "modifies browser proxy routing programmatically"),
        (#"navigator\.clipboard\.readText"#, "reads system clipboard contents"),
        (#"(wss?|https?)://\d{1,3}(\.\d{1,3}){3}(:\d+)?/"#, "connects directly to a raw IP address"),
        (#"importScripts\s*\(\s*['\"]https?://"#, "loads remote scripts into service worker"),
        (#"(_0x[0-9a-f]{4,}[\s\S]{0,120}){4,}"#, "heavily obfuscated JavaScript (hex identifier array)"),
    ]

    private static let maxScriptFileBytes = 256 * 1024
    private static let maxScriptScanBytesPerExtension = 512 * 1024

    // MARK: Entry point

    static func scan(signatures: SignatureCache, home: URL = FS.home) async -> [AuditItem] {
        var out: [AuditItem] = []
        out += scanChromiumExtensions(home: home)
        out += scanFirefoxExtensions(home: home)
        out += await scanSafariExtensions(signatures: signatures)
        out += scanBrowserPolicies(home: home)
        out += await scanNativeMessagingHosts(signatures: signatures, home: home)
        return out
    }

    // MARK: 1. Chromium-family (store + unpacked developer-mode)

    static func scanChromiumExtensions(home: URL = FS.home) -> [AuditItem] {
        var out: [AuditItem] = []
        let support = home.appending(path: "Library/Application Support")
        for browser in chromiumBrowsers {
            let root = support.appending(path: browser.relPath)
            guard FileManager.default.fileExists(atPath: root.path) else { continue }

            // Opera places Extensions directly under its root directory as well as profile directories.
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

                // A. Standard Extensions/<id>/<version>/manifest.json
                for extDir in FS.children(of: profile.appending(path: "Extensions")) ?? [] {
                    if ScanWork.isCancelled { return [] }
                    let extID = extDir.lastPathComponent
                    guard extID != "Temp",
                          let versionDir = FS.children(of: extDir)?.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first,
                          let manifest = loadJSON(versionDir.appending(path: "manifest.json")) else { continue }
                    seenIDs.insert(extID)
                    out.append(evaluateChromiumManifest(
                        manifest, id: extID, browser: browser.name, profile: profileName,
                        dir: versionDir, unpackedDevMode: false
                    ))
                }

                // B. Unpacked / developer-mode extensions registered in Preferences outside Extensions/
                for prefName in ["Preferences", "Secure Preferences"] {
                    let prefURL = profile.appending(path: prefName)
                    guard let prefs = loadJSON(prefURL),
                          let extensions = prefs["extensions"] as? [String: Any],
                          let settings = extensions["settings"] as? [String: Any] else { continue }
                    for (extID, rawEntry) in settings {
                        if ScanWork.isCancelled { return [] }
                        guard !seenIDs.contains(extID),
                              let entry = rawEntry as? [String: Any] else { continue }
                        let location = entry["location"] as? Int ?? 0
                        // Chromium ExtensionLocation::kUnpacked == 4, kCommandLine == 5
                        guard location == 4 || location == 5,
                              let pathStr = entry["path"] as? String, !pathStr.isEmpty else { continue }
                        let extPath = URL(filePath: pathStr)
                        let manifest = loadJSON(extPath.appending(path: "manifest.json"))
                            ?? (entry["manifest"] as? [String: Any])
                        guard let manifest else { continue }
                        seenIDs.insert(extID)
                        out.append(evaluateChromiumManifest(
                            manifest, id: extID, browser: browser.name, profile: profileName,
                            dir: extPath, unpackedDevMode: true
                        ))
                    }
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
        let title = HostAudit.extensionName(manifest, dir: dir)
        let mv = manifest["manifest_version"] as? Int ?? 2
        let version = manifest["version"] as? String ?? "?"
        let update = manifest["update_url"] as? String
        let sideloaded = unpackedDevMode || update == nil || !trustedStoreHosts.contains { update!.contains($0) }

        let analysis = analyzeManifestAndScripts(manifest: manifest, dir: dir, sideloaded: sideloaded, unpackedDevMode: unpackedDevMode)
        var evidence = [
            "id: \(id), version \(version) (MV\(mv)), profile \(profile)",
            "source: \(unpackedDevMode ? "unpacked developer-mode (\(FS.tildePath(dir)))" : (update ?? "none (sideloaded)"))",
        ]
        evidence += analysis.extraEvidence
        return AuditItem(
            id: "browser:\(browser):\(profile):\(id)",
            kind: .browser,
            title: "\(title) (\(browser))",
            evidence: evidence,
            signals: analysis.signals,
            severity: analysis.severity,
            path: dir,
            routine: analysis.severity == .none
        )
    }

    // MARK: 2. Firefox & Gecko-family (`extensions.json` + `.xpi` inspection)

    static func scanFirefoxExtensions(home: URL = FS.home) -> [AuditItem] {
        var out: [AuditItem] = []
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
                    // Skip Mozilla built-in system addons (WebCompat, Picture-in-Picture, Form Autofill, etc.)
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

                    // Inspect manifest from unpacked dir or .xpi archive (read-only)
                    var manifest: [String: Any]?
                    var scriptHits: [String] = []
                    if let url = addonURL {
                        var isDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                            if isDir.boolValue {
                                manifest = loadJSON(url.appending(path: "manifest.json"))
                                if let manifest { scriptHits = scanDirectoryScripts(manifest: manifest, dir: url) }
                            } else if url.pathExtension.lowercased() == "xpi" {
                                let xpi = inspectXPI(url)
                                manifest = xpi.manifest
                                scriptHits = xpi.scriptHits
                            }
                        }
                    }

                    // Merge permissions from extensions.json userPermissions + manifest.json
                    let userPerms = addon["userPermissions"] as? [String: Any]
                    var perms = (userPerms?["permissions"] as? [String]) ?? []
                    var origins = (userPerms?["origins"] as? [String]) ?? []
                    if let manifest {
                        perms += (manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
                        origins += (manifest["host_permissions"] as? [String]) ?? []
                        origins += ((manifest["content_scripts"] as? [[String: Any]])?.flatMap { $0["matches"] as? [String] ?? [] } ?? [])
                    }
                    let uniquePerms = Array(Set(perms)).sorted()
                    let uniqueOrigins = Array(Set(origins + uniquePerms.filter { $0.contains("://") || $0 == "<all_urls>" }))

                    let broad = hasBroadHosts(uniqueOrigins)
                    let powerful = uniquePerms.filter(powerfulPermissions.contains)
                    let critical = uniquePerms.filter(criticalPermissions.contains)
                    let isTemporary = location == "app-temporary"
                    let unsigned = (signedState != nil && signedState! <= 0) || isTemporary
                    let nonAMO = sourceURI == nil || !sourceURI!.contains("addons.mozilla.org")

                    var signals: [String] = []
                    if broad { signals.append("can read and change data on all websites") }
                    if !powerful.isEmpty { signals.append("powerful permissions: \(powerful.joined(separator: ", "))") }
                    if broad && uniquePerms.contains("cookies") {
                        signals.append("combines all-sites access with cookies API (session hijacking capability)")
                    }
                    if unsigned { signals.append(isTemporary ? "loaded as an unsigned temporary add-on" : "add-on is unsigned or failed Mozilla signature check") }
                    else if nonAMO { signals.append("not installed from Mozilla Add-ons (AMO)") }
                    if let manifest {
                        signals += manifestWeaknessSignals(manifest)
                    }
                    signals += scriptHits

                    let severity: RiskLevel
                    if !scriptHits.isEmpty || (unsigned && (broad || !critical.isEmpty)) || (broad && uniquePerms.contains("debugger")) || (broad && uniquePerms.contains("nativeMessaging")) {
                        severity = .high
                    } else if (broad && !powerful.isEmpty) || !critical.isEmpty || (unsigned && active) {
                        severity = .medium
                    } else if !signals.isEmpty {
                        severity = .low
                    } else {
                        severity = .none
                    }

                    let mv = (manifest?["manifest_version"] as? Int).map { " (MV\($0))" } ?? ""
                    var evidence = [
                        "id: \(id), version \(version)\(mv), profile \(profileName), \(active ? "enabled" : "disabled")",
                        "location: \(location), signedState: \(signedState.map(String.init) ?? "unknown")",
                        "source: \(sourceURI ?? (pathStr.map { FS.tildePath(URL(filePath: $0)) } ?? "local"))",
                    ]
                    if !uniquePerms.isEmpty {
                        evidence.append("permissions: \(uniquePerms.prefix(14).joined(separator: ", "))")
                    }

                    out.append(AuditItem(
                        id: "browser:\(browser.name):\(profileName):\(id)",
                        kind: .browser,
                        title: "\(name) (\(browser.name))",
                        evidence: evidence,
                        signals: signals,
                        severity: severity,
                        path: addonURL,
                        routine: severity == .none
                    ))
                }
            }
        }
        return out
    }

    /// Reads `manifest.json` and bounded declared JS files inside a Firefox `.xpi` archive without extracting to disk.
    static func inspectXPI(_ url: URL) -> (manifest: [String: Any]?, scriptHits: [String]) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64, size <= 15 * 1024 * 1024 else {
            return (nil, [])
        }
        guard let manifestText = Shell.run("/usr/bin/unzip", ["-p", url.path, "manifest.json"], timeout: 5),
              let data = manifestText.data(using: .utf8),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, [])
        }
        let scriptPaths = declaredScriptPaths(manifest)
        var hits: [String] = []
        var budget = maxScriptScanBytesPerExtension
        for rel in scriptPaths.prefix(8) {
            guard budget > 0, !rel.contains(".."), !rel.hasPrefix("/") else { continue }
            guard let js = Shell.run("/usr/bin/unzip", ["-p", url.path, rel], timeout: 4), !js.isEmpty else { continue }
            let slice = String(js.prefix(min(maxScriptFileBytes, budget)))
            budget -= slice.utf8.count
            for hit in scanScriptSource(slice) where !hits.contains(hit) {
                hits.append(hit)
            }
        }
        return (manifest, hits)
    }

    // MARK: 3. Safari Web & App Extensions (`pluginkit`)

    static func scanSafariExtensions(signatures: SignatureCache) async -> [AuditItem] {
        let outputs = Shell.batch([
            .init(tool: "/usr/bin/pluginkit", args: ["-m", "-v", "-p", "com.apple.Safari.web-extension"], anyStatus: true),
            .init(tool: "/usr/bin/pluginkit", args: ["-m", "-v", "-p", "com.apple.Safari.extension"], anyStatus: true),
        ])
        struct Entry {
            let bundleID: String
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
                // Format: `+    com.example.ext(1.0)    UUID    timestamp    /Applications/Foo.app/Contents/PlugIns/Bar.appex`
                let body = s.drop(while: { $0 == "+" || $0 == "-" || $0 == "!" || $0 == " " || $0 == "\t" })
                let cols = body.split(separator: "\t", omittingEmptySubsequences: true).map { String($0).trimmed }
                guard cols.count >= 2 else { continue }
                let idToken = cols[0].split(separator: "(").first.map(String.init) ?? cols[0]
                guard !idToken.hasPrefix("com.apple."), !idToken.hasPrefix("com.bigmac.app."), !seen.contains(idToken) else { continue }
                guard let path = cols.last, path.hasPrefix("/") else { continue }
                seen.insert(idToken)
                entries.append(Entry(bundleID: idToken, enabled: enabled, path: path))
            }
        }
        guard !entries.isEmpty else { return [] }
        let paths = entries.map(\.path)
        let resolved = await signatures.resolve(paths, identities: Set(paths))

        var out: [AuditItem] = []
        for e in entries {
            if ScanWork.isCancelled { return [] }
            let appexURL = URL(filePath: e.path)
            let resDir = appexURL.appending(path: "Contents/Resources")
            let signer = resolved[e.path]?.signer ?? .unknown
            if signer == .apple { continue }

            var signals: [String] = []
            var evidence = [
                "bundle: \(e.bundleID), \(e.enabled ? "enabled" : "installed")",
                "path: \(FS.tildePath(appexURL))",
                "signer: \(signer.label)",
            ]
            if signer == .unsigned || signer == .adhoc || signer == .invalid {
                signals.append("Safari extension is \(signer.label)")
            }
            var severity: RiskLevel = (signer == .unsigned || signer == .invalid) ? .high : .none

            if let manifest = loadJSON(resDir.appending(path: "manifest.json")) {
                let isSignedSafariAppex: Bool = {
                    if case .developer = signer { return true }
                    return false
                }()
                let analysis = analyzeManifestAndScripts(
                    manifest: manifest, dir: resDir, sideloaded: false, unpackedDevMode: false,
                    isSafariSignedAppex: isSignedSafariAppex
                )
                signals += analysis.signals
                evidence += analysis.extraEvidence
                severity = max(severity, analysis.severity)
            }

            let displayName = appexURL.deletingPathExtension().lastPathComponent
            out.append(AuditItem(
                id: "browser:Safari:\(e.bundleID)",
                kind: .browser,
                title: "\(displayName) (Safari)",
                evidence: evidence,
                signals: signals,
                severity: severity,
                path: appexURL,
                routine: severity == .none,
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
                // Scripts aren't Mach-O binaries; flag unsigned Mach-O OR temp/hidden/user-writable system host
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

    // MARK: Static manifest + script analysis helpers

    static func hasBroadHosts(_ hosts: [String]) -> Bool {
        hosts.contains { ["<all_urls>", "*://*/*", "http://*/*", "https://*/*"].contains($0) }
    }

    static func manifestWeaknessSignals(_ manifest: [String: Any]) -> [String] {
        var signals: [String] = []
        if let ec = manifest["externally_connectable"] as? [String: Any],
           let matches = ec["matches"] as? [String],
           hasBroadHosts(matches) {
            signals.append("externally_connectable allows any website to message this extension")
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
                signals.append("relaxed Content Security Policy allows unsafe-eval")
            }
            if cspStr.range(of: #"script-src[^;]*https?://"#, options: .regularExpression) != nil {
                signals.append("Content Security Policy permits loading remote scripts")
            }
        }
        return signals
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
        suspiciousScriptPatterns.compactMap { pattern, label in
            source.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil ? label : nil
        }
    }

    static func scanDirectoryScripts(manifest: [String: Any], dir: URL) -> [String] {
        let scripts = declaredScriptPaths(manifest)
        var hits: [String] = []
        var budget = maxScriptScanBytesPerExtension
        for rel in scripts.prefix(8) {
            guard budget > 0, !rel.contains(".."), !rel.hasPrefix("/") else { continue }
            let fileURL = dir.appending(path: rel)
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: min(maxScriptFileBytes, budget)), !data.isEmpty,
                  let text = String(data: data, encoding: .utf8) else { continue }
            budget -= data.count
            for hit in scanScriptSource(text) where !hits.contains(hit) {
                hits.append(hit)
            }
        }
        return hits
    }

    private static func analyzeManifestAndScripts(
        manifest: [String: Any],
        dir: URL,
        sideloaded: Bool,
        unpackedDevMode: Bool,
        isSafariSignedAppex: Bool = false
    ) -> (signals: [String], extraEvidence: [String], severity: RiskLevel) {
        let perms = (manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        let hosts = (manifest["host_permissions"] as? [String] ?? [])
            + ((manifest["content_scripts"] as? [[String: Any]])?.flatMap { $0["matches"] as? [String] ?? [] } ?? [])
            + perms.filter { $0.contains("://") || $0 == "<all_urls>" }
        let broad = hasBroadHosts(hosts)
        let powerful = perms.filter(powerfulPermissions.contains)
        // Safari Web Extensions use sandboxed `nativeMessaging` solely to talk to their signed host app.
        let effectiveCritical = perms.filter {
            criticalPermissions.contains($0) && !(isSafariSignedAppex && $0 == "nativeMessaging")
        }

        var signals: [String] = []
        if broad { signals.append("can read and change data on all websites") }
        if !powerful.isEmpty { signals.append("powerful permissions: \(powerful.joined(separator: ", "))") }
        if broad && perms.contains("cookies") {
            signals.append("combines all-sites access with cookies API (session hijacking capability)")
        }
        if unpackedDevMode {
            signals.append("loaded unpacked in developer mode outside the browser store")
        } else if sideloaded {
            signals.append("not installed from the browser's web store")
        }
        signals += manifestWeaknessSignals(manifest)

        let scriptHits = scanDirectoryScripts(manifest: manifest, dir: dir)
        signals += scriptHits

        let severity: RiskLevel
        if (broad && unpackedDevMode) || (broad && sideloaded && !effectiveCritical.isEmpty)
            || !scriptHits.isEmpty
            || (broad && perms.contains("debugger"))
            || (broad && !isSafariSignedAppex && perms.contains("nativeMessaging")) {
            severity = .high
        } else if (broad && !powerful.isEmpty) || !effectiveCritical.isEmpty || unpackedDevMode || (broad && sideloaded) {
            severity = .medium
        } else if !signals.isEmpty {
            severity = .low
        } else {
            severity = .none
        }

        var extraEvidence: [String] = []
        if !perms.isEmpty {
            extraEvidence.append("permissions: \(perms.prefix(14).joined(separator: ", "))")
        }
        return (signals, extraEvidence, severity)
    }

    private static func loadJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }
}
