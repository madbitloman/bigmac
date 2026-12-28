import SwiftUI

/// Menu bar popover: a glanceable Mac summary on cards, then BigMac's one-click scans.
/// System readings refresh every 2 s only while the popover is open; scans still run only when a button is pressed.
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
        Group {
            if showDetails { ScrollView { panelContent }.frame(maxHeight: 780) }
            else { panelContent }
        }
        .frame(width: 400)
        .environment(\.cardStyle, .panel)
        .onAppear { stats.start() }
        .onDisappear { stats.stop() }
    }

    private var panelContent: some View {
        VStack(spacing: 10) {
            header
            SummaryCard()
            actionsCard
            DisclosureGroup("Memory & Storage", isExpanded: $showDetails) {
                VStack(spacing: 10) { MemoryCard(); DiskCard() }.padding(.top, 8)
            }.font(Theme.small).padding(.horizontal, 4)
            footer
        }
        .padding(12)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            LogoBadge(size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(stats.chip.isEmpty ? stats.model : stats.chip).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                Text("\(stats.model) · up \(Format.uptime(stats.uptime))").font(Font.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Button { openMain() } label: { ActionLabel("Open", key: "⌘O") }
                .buttonStyle(.ghost).keyboardShortcut("o")
        }
        .padding(.horizontal, 4)
    }

    // MARK: BigMac

    private var actionsCard: some View {
        Card(nil) {
            VStack(spacing: 2) {
                row(.audit, auditSummary, busy: audit.busy, action: "Run") { Task { await audit.run() } }
                row(.clean, junkSummary, busy: junk.busy, action: "Scan") { Task { await junk.scan() } }
                if adBlock.included {
                    row(.adBlock, adBlockSummary, busy: false, action: "Open") { openMain(.adBlock) }
                }
                row(.network, networkSummary, busy: network.mode == .snapshot,
                    action: network.running ? "Stop" : "Snapshot") {
                    if network.running { network.stop() } else { Task { await network.refresh() } }
                }
                row(.duplicates,
                    duplicates.groups.isEmpty ? ("Not scanned", Theme.tertiary) : ("\(duplicates.wasted.bytes) reclaimable", Theme.secondary),
                    busy: duplicates.busy, action: "Scan") { Task { await duplicates.scan() } }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("Scans run only when you ask").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain).font(Font.system(size: 13)).foregroundStyle(Theme.secondary).keyboardShortcut("q")
        }
        .padding(.horizontal, 4)
    }

    private var auditSummary: (String, Color) {
        guard !audit.report.observations.isEmpty else { return ("Not run yet", Theme.tertiary) }
        let levels = audit.report.observations.map(audit.severity)
        let high = levels.filter { $0 == .high }.count, medium = levels.filter { $0 == .medium }.count
        if high > 0 { return ("\(high) high · \(medium) medium", Theme.red) }
        if medium > 0 { return ("\(medium) medium", Theme.orange) }
        return ("Nothing suspicious", Theme.green)
    }

    private var junkSummary: (String, Color) {
        junk.results.isEmpty ? ("Not scanned", Theme.tertiary) : ("\(junk.allItems.reduce(0) { $0 + $1.size }.bytes) found", Theme.secondary)
    }

    private var networkSummary: (String, Color) {
        guard !network.rows.isEmpty else { return (network.running ? "Watching…" : "No reading", Theme.tertiary) }
        let flagged = network.rows.filter { $0.level >= .medium }.count
        return ("\(network.rows.count) connections · \(flagged) flagged\(network.running ? " · live" : "")",
                flagged > 0 ? Theme.orange : Theme.secondary)
    }

    private var adBlockSummary: (String, Color) {
        if adBlock.isEnabled && adBlock.blockerEnabled == true && adBlock.webExtensionEnabled == true {
            return ("On · \(adBlock.blockedPopups.formatted()) pop-ups stopped", Theme.green)
        }
        if adBlock.isEnabled && (adBlock.blockerEnabled == true || adBlock.webExtensionEnabled == true) { return ("Partly on", Theme.orange) }
        return ("Off", Theme.secondary)
    }

    private func row(_ pane: Pane, _ summary: (String, Color), busy: Bool,
                     action: String, perform: @escaping () -> Void) -> some View {
        Row {
            Image(systemName: pane.symbol).font(.system(size: 16)).foregroundStyle(pane.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(pane == .adBlock ? "Ad Blocking" : pane.rawValue).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                Text(summary.0).font(Font.system(size: 13)).foregroundStyle(summary.1).lineLimit(1)
            }
            Spacer(minLength: 8)
            if busy { ProgressView().controlSize(.small) } else { Button(action: perform) { ActionLabel(action) }.buttonStyle(.ghost) }
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .onTapGesture { openMain(pane) }
    }

    private func openMain(_ pane: Pane? = nil) {
        if let pane { navigation.selectedPane = pane }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Menu bar glyph; shows a count when the last audit found high-severity items.
struct MenuBarLabel: View {
    @Environment(AuditModel.self) private var audit

    var body: some View {
        let high = audit.report.observations.filter { audit.severity($0) == .high }.count
        HStack(spacing: 3) {
            Image(nsImage: Logo.menuBarImage)
            if high > 0 { Text("\(high)") }
        }
    }
}
