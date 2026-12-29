import SwiftUI

/// Menu bar popover: compact metric strip + clean one-click tool rows inside one stable scrolling container.
struct MenuBarPanel: View {
    @Environment(JunkModel.self) private var junk
    @Environment(DuplicatesModel.self) private var duplicates
    @Environment(NetworkModel.self) private var network
    @Environment(AuditModel.self) private var audit
    @Environment(SystemStats.self) private var stats
    @Environment(AppNavigation.self) private var navigation
    @Environment(AdBlockModel.self) private var adBlock
    @Environment(\.openWindow) private var openWindow
    @State private var showDetails = false

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                SummaryCard()
                actionsCard
                DisclosureGroup("Memory & Storage", isExpanded: $showDetails) {
                    VStack(spacing: 10) { MemoryCard(); DiskCard() }.padding(.top, 8)
                }
                .font(Theme.small).padding(.horizontal, 4)
                footer
            }
            .padding(12)
        }
        .frame(width: 400)
        .frame(maxHeight: showDetails ? 680 : 460)
        .environment(\.cardStyle, .panel)
        .onAppear { stats.start() }
        .onDisappear { stats.stop() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            LogoBadge(size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(stats.chip.isEmpty ? stats.model : stats.chip).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
                Text("\(stats.model) · up \(Format.uptime(stats.uptime))").font(Theme.small).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Button { openMain() } label: { ActionLabel("Open", key: "⌘O") }
                .buttonStyle(.ghost).keyboardShortcut("o")
        }
        .padding(.horizontal, 4)
    }

    // MARK: Actions

    private var actionsCard: some View {
        Card(nil) {
            CardRows {
                row(.audit, auditSummary, busy: audit.busy, action: "Run") { Task { await audit.run() } }
                row(.clean, junkSummary, busy: junk.busy, action: "Scan") { Task { await junk.scan() } }
                if adBlock.included {
                    row(.adBlock, adBlockSummary, busy: false, action: "Open") { openMain(.adBlock) }
                }
                row(.network, networkSummary, busy: network.mode == .snapshot,
                    action: network.running ? "Stop" : "Snapshot") {
                    if network.running { network.stop() } else { Task { await network.refresh() } }
                }
                row(.duplicates, duplicatesSummary, busy: duplicates.busy, action: "Scan") { Task { await duplicates.scan() } }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("Scans run only when you ask").font(Theme.label).foregroundStyle(Theme.tertiary)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain).font(Theme.small).foregroundStyle(Theme.secondary).keyboardShortcut("q")
        }
        .padding(.horizontal, 4)
    }

    private var auditSummary: (String, Color) {
        guard audit.lastScan != nil || !audit.report.observations.isEmpty else { return ("Not run yet", Theme.tertiary) }
        let live = audit.report.observations.filter { !audit.isDismissed($0) }
        let high = live.filter { audit.severity($0) == .high }.count
        let medium = live.filter { audit.severity($0) == .medium }.count
        if high > 0 { return ("\(high) high · \(medium) medium", Theme.red) }
        if medium > 0 { return ("\(medium) medium", Theme.orange) }
        return ("No flagged findings", Theme.green)
    }

    private var junkSummary: (String, Color) {
        junk.results.isEmpty ? ("Not scanned", Theme.tertiary) : ("\(junk.totalBytes.bytes) found", Theme.secondary)
    }

    private var duplicatesSummary: (String, Color) {
        if !duplicates.hasScanned && duplicates.groups.isEmpty { return ("Not scanned", Theme.tertiary) }
        if duplicates.groups.isEmpty { return ("No duplicates found", Theme.green) }
        return ("\(duplicates.wasted.bytes) reclaimable", Theme.secondary)
    }

    private var networkSummary: (String, Color) {
        guard !network.rows.isEmpty else { return (network.running ? "Watching…" : "No reading", Theme.tertiary) }
        let flagged = network.rows.filter { $0.level >= .medium }.count
        return ("\(network.rows.count) sockets · \(flagged) flagged\(network.running ? " · live" : "")",
                flagged > 0 ? Theme.orange : Theme.secondary)
    }

    private var adBlockSummary: (String, Color) {
        if adBlock.isEnabled && adBlock.blockerEnabled == true && adBlock.webExtensionEnabled == true {
            return ("On in Safari · \(adBlock.blockedPopups.formatted()) pop-ups stopped", Theme.green)
        }
        if adBlock.isEnabled && (adBlock.blockerEnabled == true || adBlock.webExtensionEnabled == true) { return ("Partly on in Safari", Theme.orange) }
        return ("Off in Safari", Theme.secondary)
    }

    private func row(_ pane: Pane, _ summary: (String, Color), busy: Bool,
                     action: String, perform: @escaping () -> Void) -> some View {
        Row {
            Button { openMain(pane) } label: {
                HStack(spacing: 10) {
                    Image(systemName: pane.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pane == .adBlock ? "Ad Blocking" : pane.rawValue).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.text)
                        Text(summary.0).font(Theme.small).foregroundStyle(summary.1).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if busy { ScanSweepBadge(tint: Theme.secondary, size: 14) }
            else { Button(action: perform) { ActionLabel(action) }.buttonStyle(.ghost) }
        }
        .frame(height: 42)
    }

    private func openMain(_ pane: Pane? = nil) {
        if let pane { navigation.selectedPane = pane }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Menu bar glyph; shows a count when the last audit found non-dismissed high-severity items.
struct MenuBarLabel: View {
    @Environment(AuditModel.self) private var audit

    var body: some View {
        let high = audit.report.observations.filter { !audit.isDismissed($0) && audit.severity($0) == .high }.count
        HStack(spacing: 3) {
            Image(nsImage: Logo.menuBarImage)
            if high > 0 { Text("\(high)") }
        }
    }
}
