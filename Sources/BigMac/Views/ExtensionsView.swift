import AppKit
import Foundation
import Observation
import SwiftUI

// MARK: - Extensions Model

@MainActor @Observable
final class ExtensionsModel {
    var extensions: [BrowserExtensionAudit.ExtensionRecord] = []
    var policiesAndHosts: [AuditItem] = []
    private(set) var reviewed: [String: StateStore.ReviewDecision] = [:]
    var lastScan: Date?
    private(set) var scanning = false
    var status = "Click Scan to analyze installed browser extensions against common security issues."
    var lastError: String?

    private let store: StateStore
    private var scanTask: Task<BrowserExtensionAudit.DetailedScanResult, Never>?
    private var scanToken: ScanCancellation?
    private var scanID = UUID()

    init(store: StateStore = .shared) {
        self.store = store
        reloadReviews()
    }

    func reloadReviews() {
        let decisions = store.allReviewDecisions(kind: "browser_extension")
        reviewed = Dictionary(uniqueKeysWithValues: decisions.map { ($0.itemID, $0) })
    }

    /// True only while the extension's version, permissions, hosts, and issues match what the user reviewed.
    /// If an extension updates and gains new permissions, the review automatically invalidates.
    func isReviewed(_ ext: BrowserExtensionAudit.ExtensionRecord) -> Bool {
        guard let decision = reviewed[ext.id] else { return false }
        return decision.decision == "reviewed" && decision.contentHash == ext.contentHash
    }

    func setReviewed(_ ext: BrowserExtensionAudit.ExtensionRecord, _ on: Bool) {
        if on {
            store.saveReviewDecision(
                itemID: ext.id,
                kind: "browser_extension",
                title: "\(ext.name) (\(ext.browser))",
                decision: "reviewed",
                contentHash: ext.contentHash,
                rationale: "Marked reviewed by user (v\(ext.version))",
                severity: ext.risk.rawValue
            )
            store.recordBlockEvent(
                kind: "extension_review",
                target: "\(ext.name) (\(ext.browser))",
                action: "reviewed",
                detail: "v\(ext.version) · \(ext.permissions.count) permission(s)",
                succeeded: true
            )
        } else {
            store.removeReviewDecision(itemID: ext.id)
        }
        reloadReviews()
    }

    func effectiveRisk(_ ext: BrowserExtensionAudit.ExtensionRecord) -> RiskLevel {
        isReviewed(ext) ? .none : ext.risk
    }

    func history(for ext: BrowserExtensionAudit.ExtensionRecord) -> [StateStore.ExtensionSnapshot] {
        store.extensionHistory(browser: ext.browser, profile: ext.profile, extID: ext.extID, limit: 15)
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        lastError = nil
        let id = UUID(), token = ScanCancellation()
        scanID = id
        scanToken = token
        status = "Scanning Chrome, Safari, Firefox and Chromium browsers…"
        let store = self.store
        let task = Task.detached {
            await ScanWork.$cancellation.withValue(token) {
                await BrowserExtensionAudit.scanDetailed(signatures: SignatureCache(), store: store, recordSnapshots: true)
            }
        }
        scanTask = task
        let result = await ScanWork.value(of: task, token: token)
        guard scanID == id else { return }
        scanTask = nil
        scanToken = nil
        scanning = false
        guard !token.isCancelled, !Task.isCancelled else {
            status = "Scan cancelled"
            return
        }
        extensions = result.extensions
        policiesAndHosts = result.policiesAndHosts
        lastScan = Date()
        reloadReviews()
        let high = extensions.filter { effectiveRisk($0) == .high }.count
        let med = extensions.filter { effectiveRisk($0) == .medium }.count
        let changed = extensions.filter(\.hasDrift).count
        var parts = ["\(extensions.count) extension\(extensions.count == 1 ? "" : "s")"]
        if high > 0 { parts.append("\(high) high") }
        if med > 0 { parts.append("\(med) medium") }
        if changed > 0 { parts.append("\(changed) changed") }
        if !policiesAndHosts.isEmpty { parts.append("\(policiesAndHosts.count) policy/native host\(policiesAndHosts.count == 1 ? "" : "s")") }
        status = parts.joined(separator: " · ")
    }

    func cancel() {
        guard scanning else { return }
        scanToken?.cancel()
        scanTask?.cancel()
        scanID = UUID()
        scanTask = nil
        scanToken = nil
        scanning = false
        status = "Scan cancelled"
    }

    func openBrowserExtensions(for ext: BrowserExtensionAudit.ExtensionRecord) {
        if let bundleID = ext.browserBundleID,
           let known = BrowserExtension.knownBrowsers.first(where: { $0.id == bundleID }) {
            BrowserExtension.openExtensionsPage(of: known)
        } else if ext.browser == "Safari" {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Safari-Settings.extension")
                                    ?? URL(filePath: "/Applications/Safari.app"))
        } else if let bundleID = ext.browserBundleID,
                  let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

// MARK: - Extensions View

struct ExtensionsView: View {
    enum Facet: Hashable {
        case high, medium, low, changed, sideloaded, reviewed
    }

    @Environment(ExtensionsModel.self) private var model
    @Environment(AdBlockModel.self) private var adBlock
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var selectedBrowser: String? = nil
    @State private var onlyFlagged = false
    @State private var facets: Set<Facet> = []
    @State private var expanded: Set<String> = []
    @State private var notice: String?

    private var browsers: [String] {
        Array(Set(model.extensions.map(\.browser))).sorted()
    }

    private var visible: [BrowserExtensionAudit.ExtensionRecord] {
        model.extensions.filter { ext in
            if let b = selectedBrowser, ext.browser != b { return false }
            if !query.isEmpty {
                let haystack = ([ext.name, ext.extID, ext.browser, ext.profile]
                                + ext.permissions + ext.hostPermissions + ext.issues.map(\.title))
                    .joined(separator: " ")
                if !haystack.localizedCaseInsensitiveContains(query) { return false }
            }
            let rev = model.isReviewed(ext)
            if facets.contains(.reviewed) { return rev }
            if !facets.isEmpty {
                let eff = model.effectiveRisk(ext)
                let matchHigh = facets.contains(.high) && eff == .high
                let matchMed = facets.contains(.medium) && eff == .medium
                let matchLow = facets.contains(.low) && eff == .low
                let matchChanged = facets.contains(.changed) && ext.hasDrift
                let matchSideload = facets.contains(.sideloaded) && ext.isSideloaded
                return matchHigh || matchMed || matchLow || matchChanged || matchSideload
            }
            if onlyFlagged {
                return model.effectiveRisk(ext) >= .medium || ext.hasDrift
            }
            return true
        }
    }

    private func toggleFacet(_ f: Facet) {
        if f == .reviewed || facets.contains(.reviewed) {
            facets = facets.contains(f) ? [] : [f]
            return
        }
        if facets.contains(f) { facets.remove(f) } else { facets.insert(f) }
    }

    var body: some View {
        PaneView(title: "Browser Extensions", status: model.status, busy: model.scanning, cancel: model.cancel) {
            if !model.extensions.isEmpty {
                Button {
                    copyText(markdownSummary())
                    notice = "Copied browser extension analysis report to clipboard."
                } label: { ActionLabel("Copy Report", symbol: "doc.on.doc") }
                .buttonStyle(.ghost)
            }
            if !model.scanning {
                Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }
                    .buttonStyle(.primary).keyboardShortcut("r")
            }
        } content: {
            CardColumn {
                if let err = model.lastError {
                    Callout(symbol: "exclamationmark.triangle.fill", text: err, tint: Theme.red, dismiss: { model.lastError = nil })
                }
                if let notice {
                    Callout(symbol: "info.circle", text: notice, tint: Theme.blue, dismiss: { self.notice = nil })
                }
                if adBlock.included,
                   (adBlock.chromeWebStoreID != nil || adBlock.signedFirefoxXPI != nil),
                   !adBlock.browsers.isEmpty,
                   model.lastScan != nil,
                   !model.extensions.contains(where: \.isFirstParty) {
                    Callout(
                        symbol: "hand.raised",
                        text: "BigMac's own ad, tracker & pop-up blocker is ready for 1-click install in your browsers.",
                        tint: Theme.blue,
                        actionTitle: "Set up blocker",
                        action: { navigation.selectedPane = .adBlock }
                    )
                }

                if model.lastScan == nil && model.extensions.isEmpty && !model.scanning {
                    EmptyState(
                        symbol: "puzzlepiece.extension",
                        title: "No extensions scanned yet",
                        message: "Inspects installed extensions across Chrome, Safari, Firefox, Brave, Edge, Arc, Vivaldi, Opera and Zen against common security issues, risky permissions, static script patterns, and changes over time."
                    ) {
                        Button { Task { await model.scan() } } label: { ActionLabel("Scan Extensions", key: "⌘R") }
                            .buttonStyle(.primary)
                    }
                } else {
                    summaryCard
                    filterBar
                    if visible.isEmpty {
                        EmptyState(symbol: "line.3.horizontal.decrease", title: "Nothing matches",
                                   message: "No extensions match your current filters.") {
                            Button { facets = []; query = ""; selectedBrowser = nil; onlyFlagged = false } label: {
                                ActionLabel("Clear filters")
                            }.buttonStyle(.ghost)
                        }
                    } else {
                        Card("Installed Extensions", trailing: "\(visible.count)") {
                            CardRows {
                                ForEach(visible) { ext in
                                    extensionRow(ext)
                                }
                            }
                        }
                    }
                    if !model.policiesAndHosts.isEmpty {
                        Card("Policies & Native Messaging Hosts", symbol: "terminal", trailing: "\(model.policiesAndHosts.count)") {
                            CardRows {
                                ForEach(model.policiesAndHosts) { item in
                                    policyOrHostRow(item)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var summaryCard: some View {
        let all = model.extensions
        let high = all.filter { model.effectiveRisk($0) == .high }.count
        let med = all.filter { model.effectiveRisk($0) == .medium }.count
        let low = all.filter { model.effectiveRisk($0) == .low }.count
        let changed = all.filter(\.hasDrift).count
        let sideloaded = all.filter(\.isSideloaded).count
        let rev = all.filter { model.isReviewed($0) }.count

        return Card(nil) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Risk").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                    HStack(spacing: 4) {
                        StatTile(label: "High", count: high, color: Theme.red, isOn: facets.contains(.high)) { toggleFacet(.high) }
                        StatTile(label: "Medium", count: med, color: Theme.orange, isOn: facets.contains(.medium)) { toggleFacet(.medium) }
                        StatTile(label: "Low", count: low, color: Theme.yellow, isOn: facets.contains(.low)) { toggleFacet(.low) }
                    }
                    .padding(.leading, -9)
                }
                Divider().frame(height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Changes & Source").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                    HStack(spacing: 4) {
                        StatTile(label: "Changed", count: changed, color: Theme.blue, isOn: facets.contains(.changed)) { toggleFacet(.changed) }
                        StatTile(label: "Sideloaded", count: sideloaded, color: Theme.orange, isOn: facets.contains(.sideloaded)) { toggleFacet(.sideloaded) }
                        StatTile(label: "Reviewed", count: rev, color: Theme.green, isOn: facets.contains(.reviewed)) { toggleFacet(.reviewed) }
                    }
                    .padding(.leading, -9)
                }
                Spacer(minLength: 0)
                if !facets.isEmpty {
                    Button("Show all") { facets = [] }.buttonStyle(.link).font(Theme.small)
                }
            }
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            SearchField(text: $query, prompt: "Search name, ID, permission or issue…")
            if browsers.count > 1 {
                Menu {
                    Button { selectedBrowser = nil } label: {
                        if selectedBrowser == nil { Label("All browsers", systemImage: "checkmark") } else { Text("All browsers") }
                    }
                    Divider()
                    ForEach(browsers, id: \.self) { b in
                        Button { selectedBrowser = b } label: {
                            if selectedBrowser == b { Label(b, systemImage: "checkmark") } else { Text(b) }
                        }
                    }
                } label: { ActionLabel(selectedBrowser ?? "All browsers", symbol: "globe") }
                .buttonStyle(.ghost).fixedSize()
            }
            OptionToggle(title: "Flagged only", isOn: $onlyFlagged).disabled(!facets.isEmpty)
        }
    }

    private func extensionRow(_ ext: BrowserExtensionAudit.ExtensionRecord) -> some View {
        let open = expanded.contains(ext.id)
        let eff = model.effectiveRisk(ext)
        let rev = model.isReviewed(ext)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Motion.disclosure) {
                    if open { expanded.remove(ext.id) } else { expanded.insert(ext.id) }
                }
            } label: {
                Row(selected: open) {
                    Pill(text: eff.label, tint: Theme.risk(eff)).frame(width: 68, alignment: .leading)
                    if let bid = ext.browserBundleID {
                        BrowserAppIcon(bundleID: bid, size: 18)
                    } else {
                        Image(systemName: "puzzlepiece.extension").font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 18)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(ext.name).fontWeight(.medium).foregroundStyle(rev ? Theme.secondary : Theme.text).lineLimit(1)
                            Text("v\(ext.version)").font(Theme.label).foregroundStyle(Theme.tertiary)
                            if let mv = ext.manifestVersion {
                                Text("MV\(mv)").font(Theme.label).foregroundStyle(mv < 3 && ext.browser != "Firefox" && ext.browser != "Safari" ? Theme.orange : Theme.tertiary)
                            }
                            if ext.isFirstParty {
                                Pill(text: "BigMac", tint: Theme.blue, dot: false)
                            }
                            if !ext.enabled {
                                Pill(text: "Disabled", tint: Theme.tertiary, dot: false)
                            }
                            if ext.hasDrift {
                                Pill(text: ext.drift.contains(where: { $0.contains("Permission") || $0.contains("Expanded") }) ? "Permissions changed" : "Changed",
                                     tint: Theme.blue, dot: false)
                            }
                        }
                        Text("\(ext.browser) · \(ext.profile) · \(ext.installSource.rawValue)" + (ext.issues.isEmpty ? "" : " · \(ext.issues[0].title)"))
                            .font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if rev {
                        Pill(text: "Reviewed", tint: Theme.green, dot: false)
                    } else if !ext.issues.isEmpty {
                        Text("\(ext.issues.count) issue\(ext.issues.count == 1 ? "" : "s")")
                            .font(Theme.label).foregroundStyle(Theme.secondary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
            }
            .buttonStyle(.plain)

            if open {
                extensionDetails(ext)
                    .padding(.leading, 78).padding(.trailing, 12).padding(.vertical, 8)
            }
        }
        .contextMenu {
            if let path = ext.path { Button("Reveal in Finder") { revealInFinder(path) } }
            Button("Open \(ext.browser) Extensions") { model.openBrowserExtensions(for: ext) }
            Button("Copy ID (\(ext.extID))") { copyText(ext.extID) }
            Divider()
            Button(rev ? "Clear Reviewed Mark" : "Mark as Reviewed") { model.setReviewed(ext, !rev) }
        }
    }

    @ViewBuilder
    private func extensionDetails(_ ext: BrowserExtensionAudit.ExtensionRecord) -> some View {
        let rev = model.isReviewed(ext)
        let hist = model.history(for: ext)
        VStack(alignment: .leading, spacing: 10) {
            // Metadata
            VStack(alignment: .leading, spacing: 3) {
                Text("ID: \(ext.extID) · Version \(ext.version)\(ext.manifestVersion.map { " (MV\($0))" } ?? "") · \(ext.enabled ? "Enabled" : "Disabled")")
                    .monoSecondary().textSelection(.enabled)
                Text("Source: \(ext.installSource.rawValue)\(ext.updateURL.map { " · \($0)" } ?? "")")
                    .monoSecondary().lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                if let path = ext.path {
                    Text("Path: \(FS.tildePath(path))").monoSecondary().lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }

            // Drift notices from SQLite history
            if !ext.drift.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Changes since previous scan").font(Theme.label).foregroundStyle(Theme.blue).textCase(.uppercase)
                    ForEach(ext.drift, id: \.self) { change in
                        Text("• \(change)").font(Theme.small).foregroundStyle(Theme.text)
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            // Common Issues
            if !ext.issues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Detected Issues (\(ext.issues.count))").font(Theme.label).foregroundStyle(Theme.secondary).textCase(.uppercase)
                    ForEach(ext.issues) { issue in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Pill(text: issue.severity.label, tint: Theme.risk(issue.severity))
                                Text(issue.title).font(Theme.small).fontWeight(.medium).foregroundStyle(Theme.text)
                            }
                            Text(issue.detail).font(Theme.small).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                            Text("→ \(issue.remediation)").font(Theme.small).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            } else {
                Text("No common security or privacy issues detected in manifest or scripts.")
                    .font(Theme.small).foregroundStyle(Theme.green)
            }

            // Permissions & Hosts
            if !ext.permissions.isEmpty || !ext.hostPermissions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    if !ext.permissions.isEmpty {
                        Text("Permissions (\(ext.permissions.count))").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                        FlowLayout(spacing: 5) {
                            ForEach(ext.permissions, id: \.self) { perm in
                                let tint: Color = BrowserExtensionAudit.criticalPermissions.contains(perm) ? Theme.red
                                    : BrowserExtensionAudit.powerfulPermissions.contains(perm) ? Theme.orange : Theme.secondary
                                Pill(text: perm, tint: tint, dot: false)
                            }
                        }
                    }
                    if !ext.hostPermissions.isEmpty {
                        Text("Host Access (\(ext.hostPermissions.count))").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                            .padding(.top, 2)
                        FlowLayout(spacing: 5) {
                            ForEach(ext.hostPermissions.prefix(12), id: \.self) { host in
                                let broad = BrowserExtensionAudit.hasBroadHosts([host])
                                Pill(text: host, tint: broad ? Theme.orange : Theme.secondary, dot: false)
                            }
                            if ext.hostPermissions.count > 12 {
                                Pill(text: "+\(ext.hostPermissions.count - 12) more", tint: Theme.tertiary, dot: false)
                            }
                        }
                    }
                }
            }

            // SQLite Snapshot History
            if hist.count > 1 {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Scan History (\(hist.count) snapshots)").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                    ForEach(hist.prefix(5)) { snap in
                        Text("\(snap.scannedAt.formatted(date: .abbreviated, time: .shortened)) · v\(snap.version) · \(snap.permissions.count) perms · \(snap.issues.count) issue(s)")
                            .font(Theme.mono).foregroundStyle(Theme.secondary)
                    }
                }
            }

            // Actions
            HStack(spacing: 6) {
                Button { model.openBrowserExtensions(for: ext) } label: {
                    ActionLabel("Open in \(ext.browser)", symbol: "arrow.up.right.square")
                }.buttonStyle(.ghost)
                if let path = ext.path {
                    Button { revealInFinder(path) } label: { ActionLabel("Reveal", symbol: "folder") }.buttonStyle(.ghost)
                }
                Button { copyText(ext.extID); notice = "Copied extension ID \(ext.extID)." } label: {
                    ActionLabel("Copy ID", symbol: "doc.on.doc")
                }.buttonStyle(.ghost)
                Spacer()
                Button { model.setReviewed(ext, !rev) } label: {
                    ActionLabel(rev ? "Clear review" : "Mark reviewed", symbol: rev ? "arrow.uturn.backward" : "checkmark.circle")
                }
                .buttonStyle(.ghost)
                .help(rev ? "Show this extension's risk level again."
                          : "Mark this version and its current permissions as reviewed. Automatically resets if permissions or version change.")
            }
        }
    }

    private func policyOrHostRow(_ item: AuditItem) -> some View {
        Row {
            Pill(text: item.severity.label, tint: Theme.risk(item.severity)).frame(width: 68, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).fontWeight(.medium).lineLimit(1)
                Text((item.signals.isEmpty ? item.evidence : item.signals).joined(separator: " · "))
                    .font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let path = item.path {
                Button { revealInFinder(path) } label: { ActionLabel("Reveal", symbol: "folder") }.buttonStyle(.ghost)
            }
        }
    }

    private func markdownSummary() -> String {
        var lines = [
            "# BigMac Browser Extension Analysis",
            "",
            "- Scanned: \(model.lastScan?.formatted(date: .abbreviated, time: .shortened) ?? "Not run")",
            "- Summary: \(model.status)",
            "",
        ]
        for ext in model.extensions where ext.risk > .none || ext.hasDrift {
            lines.append("- **[\(ext.risk.label)]** `\(ext.name)` v\(ext.version) (\(ext.browser), \(ext.installSource.rawValue))")
            for issue in ext.issues { lines.append("  - \(issue.title)") }
            for change in ext.drift { lines.append("  - Change: \(change)") }
        }
        return lines.map { Redact.scrub($0, limit: 2000) }.joined(separator: "\n")
    }
}
