import AppKit
import SwiftUI

/// The first pane: this Mac at a glance (live CPU, memory and disk while visible) and a compact, unified
/// Tools list with truthful status and one-click actions.
struct OverviewView: View {
    @Environment(SystemStats.self) private var stats
    @Environment(JunkModel.self) private var junk
    @Environment(DuplicatesModel.self) private var duplicates
    @Environment(AppsModel.self) private var apps
    @Environment(NetworkModel.self) private var network
    @Environment(AuditModel.self) private var audit
    @Environment(AdBlockModel.self) private var adBlock
    @Environment(ExtensionsModel.self) private var extensions
    @State private var dismissedFDA = false
    @State private var fullDiskAccess = FS.hasFullDiskAccess
    let open: (Pane) -> Void

    private var scanning: Bool { junk.scanning || apps.scanning || network.mode == .snapshot || audit.scanning || extensions.scanning }

    private var hardwareSubtitle: String {
        let chip = stats.chip.isEmpty ? stats.model : stats.chip
        return "\(chip) · \(stats.cores) cores · \(Format.memory(stats.memory.total)) · up \(Format.uptime(stats.uptime))"
    }

    private func scanAll() {
        Task { await junk.scan() }
        Task { await apps.scan() }
        Task { await network.refresh() }
        Task { await audit.run() }
        Task { await extensions.scan() }
    }

    private func stopAll() {
        junk.cancelScan(); apps.cancelScan(); audit.cancel(); extensions.cancel()
        if network.mode == .snapshot { network.stop() }
    }

    var body: some View {
        PaneView(title: stats.computerName, status: hardwareSubtitle, busy: scanning, cancel: stopAll) {
            if !scanning {
                Button { scanAll() } label: { ActionLabel("Scan All", symbol: "magnifyingglass", key: "⌘R") }
                    .buttonStyle(.primary).keyboardShortcut("r")
                    .disabled(junk.busy || apps.busy || audit.busy)
            }
        } content: {
            CardColumn {
                if !adBlock.demo && !dismissedFDA && !fullDiskAccess {
                    Callout(symbol: "lock.shield", text: "Grant Full Disk Access so BigMac can inspect protected folders.",
                            actionTitle: "Open Settings", dismiss: { dismissedFDA = true }, action: openFullDiskAccessSettings)
                }
                protectionSummary
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 12) {
                            SummaryCard()
                            MemoryCard()
                            DiskCard()
                        }.frame(minWidth: 360, maxWidth: .infinity)
                        toolsCard.frame(minWidth: 380, maxWidth: .infinity)
                    }
                    VStack(spacing: 12) {
                        SummaryCard()
                        MemoryCard()
                        DiskCard()
                        toolsCard
                    }
                }
            }
        }
        .onAppear { stats.start() }
        .onDisappear { stats.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fullDiskAccess = FS.hasFullDiskAccess
        }
        .task {
            await adBlock.refresh()
            if !adBlock.demo { await network.refreshPosture() }
        }
    }

    // MARK: Truthful shared status summaries

    private var adBlockStatusLabel: String {
        guard adBlock.included else { return "Not included" }
        guard adBlock.isEnabled else { return "Off" }
        if adBlock.blockerEnabled == true && adBlock.webExtensionEnabled == true { return "On in Safari" }
        if adBlock.blockerEnabled == true || adBlock.webExtensionEnabled == true { return "Partly on in Safari" }
        return "Off in Safari"
    }

    private var adBlockStatusColor: Color {
        guard adBlock.included, adBlock.isEnabled else { return Theme.secondary }
        if adBlock.blockerEnabled == true && adBlock.webExtensionEnabled == true { return Theme.green }
        if adBlock.blockerEnabled == true || adBlock.webExtensionEnabled == true { return Theme.orange }
        return Theme.secondary
    }

    private func postureLabel(_ flag: Bool?) -> String {
        guard let flag else { return "Unknown" }
        return flag ? "On" : "Off"
    }

    private var protectionSummary: some View {
        let p = network.posture
        let liveAudit = audit.report.observations.filter { !audit.isDismissed($0) }
        let highAudit = liveAudit.filter { audit.severity($0) == .high }.count
        let medAudit = liveAudit.filter { audit.severity($0) == .medium }.count
        let fwUnknown = p.firewallEnabled == nil || p.stealthMode == nil
        let fwBothOn = p.firewallEnabled == true && p.stealthMode == true

        let headline: String
        let symbol: String
        let tint: Color
        if highAudit > 0 {
            headline = "\(highAudit) high-risk audit finding\(highAudit == 1 ? " needs" : "s need") review"
            symbol = "exclamationmark.shield.fill"
            tint = Theme.red
        } else if medAudit > 0 {
            headline = "\(medAudit) audit finding\(medAudit == 1 ? "" : "s") to check"
            symbol = "shield.lefthalf.filled"
            tint = Theme.orange
        } else if fwUnknown {
            headline = "Checking firewall posture"
            symbol = "shield"
            tint = Theme.secondary
        } else if fwBothOn {
            headline = "Firewall and Stealth Mode enabled"
            symbol = "checkmark.shield.fill"
            tint = Theme.green
        } else {
            headline = "Firewall or Stealth Mode is off"
            symbol = "shield.lefthalf.filled"
            tint = Theme.orange
        }

        return Card(nil) {
            HStack(spacing: 12) {
                CeramicBurgerReliefView(size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        StatusGlyph(symbol: symbol, tint: tint, size: 13)
                        Text(headline).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    }
                    Text("Firewall: \(postureLabel(p.firewallEnabled)) · Stealth: \(postureLabel(p.stealthMode)) · pf blocks: \(p.blockedIPs.count) · Safari blocking: \(adBlockStatusLabel)")
                        .font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if highAudit > 0 || medAudit > 0 {
                    Button("Review Security") { open(.audit) }.buttonStyle(.ghost)
                } else if p.firewallEnabled == false || p.stealthMode == false {
                    Button("Firewall Settings") { open(.network) }.buttonStyle(.ghost)
                }
            }
        }
    }

    // MARK: Unified Tools card

    private var toolsCard: some View {
        let liveAudit = audit.report.observations.filter { !audit.isDismissed($0) }
        let high = liveAudit.filter { audit.severity($0) == .high }.count
        let med = liveAudit.filter { audit.severity($0) == .medium }.count
        let auditRan = audit.lastScan != nil
        let auditHeadline = !auditRan ? "Not run" : high > 0 ? "\(high) high" : med > 0 ? "\(med) to check" : "No flagged findings"
        let auditColor = !auditRan ? Theme.secondary : high > 0 ? Theme.red : med > 0 ? Theme.orange : Theme.green
        let auditDetail = !auditRan ? "Persistence, processes, interception, remote access"
            : "\(liveAudit.count) checked" + (audit.lastScan.map { " · \($0.formatted(date: .omitted, time: .shortened))" } ?? "")

        let unusedApps = apps.apps.filter { $0.isUnused(days: apps.unusedDays) }.count
        let flaggedNet = network.rows.filter { $0.level >= .medium }.count

        let dupHeadline = !duplicates.hasScanned && duplicates.groups.isEmpty ? "Not scanned"
            : duplicates.groups.isEmpty ? "No duplicates found" : duplicates.wasted.bytes
        let dupDetail = duplicates.groups.isEmpty ? "Identical files verified by full SHA-256"
            : "\(duplicates.groups.count) group\(duplicates.groups.count == 1 ? "" : "s")"

        return Card("Tools") {
            CardRows {
                toolRow(.audit, headline: auditHeadline, headlineColor: auditColor, detail: auditDetail,
                        action: "Run audit", busy: audit.busy) { Task { await audit.run() } }
                if adBlock.included {
                    let adDetail = adBlock.hosts.installed ? "\(adBlock.hosts.entries.formatted()) hosts blocked system-wide"
                        : "\(adBlock.ruleCount.formatted()) Safari rules ready"
                    toolRow(.adBlock, headline: adBlockStatusLabel, headlineColor: adBlockStatusColor, detail: adDetail,
                            action: nil, busy: false) {}
                }
                let extHigh = extensions.extensions.filter { extensions.effectiveRisk($0) == .high }.count
                let extChanged = extensions.extensions.filter(\.hasDrift).count
                let extHeadline = extensions.lastScan == nil ? "Not scanned"
                    : extHigh > 0 ? "\(extHigh) high" : extChanged > 0 ? "\(extChanged) changed" : "\(extensions.extensions.count) checked"
                let extColor = extensions.lastScan == nil ? Theme.secondary : extHigh > 0 ? Theme.red : extChanged > 0 ? Theme.blue : Theme.green
                let extDetail = extensions.lastScan == nil ? "Analyze Chrome, Safari & Firefox extensions against common issues"
                    : "\(extensions.extensions.count) extension\(extensions.extensions.count == 1 ? "" : "s")"
                toolRow(.extensions, headline: extHeadline, headlineColor: extColor, detail: extDetail,
                        action: "Scan", busy: extensions.scanning) { Task { await extensions.scan() } }
                toolRow(.clean,
                        headline: junk.results.isEmpty ? "Not scanned" : junk.totalBytes.bytes,
                        headlineColor: junk.results.isEmpty ? Theme.secondary : Theme.text,
                        detail: junk.results.isEmpty ? "Caches, logs, developer junk, Trash, downloads" : "\(junk.itemCount) items across \(junk.results.count) categories",
                        action: "Scan", busy: junk.busy) { Task { await junk.scan() } }
                toolRow(.duplicates, headline: dupHeadline,
                        headlineColor: duplicates.groups.isEmpty ? Theme.secondary : Theme.text,
                        detail: dupDetail, action: "Scan", busy: duplicates.busy || duplicates.roots.isEmpty) { Task { await duplicates.scan() } }
                toolRow(.apps,
                        headline: apps.apps.isEmpty ? "Not scanned" : "\(unusedApps) unused",
                        headlineColor: apps.apps.isEmpty ? Theme.secondary : unusedApps > 0 ? Theme.orange : Theme.text,
                        detail: apps.apps.isEmpty ? "Last-used dates and app support files" : "\(apps.apps.count) installed apps",
                        action: "Scan", busy: apps.busy) { Task { await apps.scan() } }
                toolRow(.network,
                        headline: network.rows.isEmpty ? "No reading" : "\(network.rows.count) sockets",
                        headlineColor: network.rows.isEmpty ? Theme.secondary : flaggedNet > 0 ? Theme.orange : Theme.text,
                        detail: network.rows.isEmpty ? "Outbound and listening connections by process" : "\(flaggedNet) flagged" + (network.running ? " · live" : ""),
                        action: "Snapshot", busy: network.busy) { Task { await network.refresh() } }
            }
        }
    }

    private func toolRow(_ pane: Pane, headline: String, headlineColor: Color, detail: String,
                         action: String?, busy: Bool, perform: @escaping () -> Void) -> some View {
        Row {
            Button { open(pane) } label: {
                HStack(spacing: 10) {
                    Image(systemName: pane.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(pane.rawValue).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.text)
                            Text(headline).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(headlineColor).monospacedDigit()
                        }
                        Text(detail).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if busy {
                ScanSweepBadge(tint: Theme.secondary, size: 14)
            } else if let action {
                Button(action, action: perform).buttonStyle(.ghost)
            }
            Button { open(pane) } label: {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(pane.rawValue)")
        }
        .frame(minHeight: 50)
    }
}
