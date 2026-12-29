import AppKit
import SwiftUI

/// The first pane: this Mac at a glance (live CPU, memory and disk), then where each of BigMac's tools stands,
/// with its one-click action. Readings update every 2 s only while this pane is on screen.
struct OverviewView: View {
    @Environment(SystemStats.self) private var stats
    @Environment(JunkModel.self) private var junk
    @Environment(DuplicatesModel.self) private var duplicates
    @Environment(AppsModel.self) private var apps
    @Environment(NetworkModel.self) private var network
    @Environment(AuditModel.self) private var audit
    @Environment(AdBlockModel.self) private var adBlock
    @State private var dismissedFDA = false
    @State private var fullDiskAccess = FS.hasFullDiskAccess
    let open: (Pane) -> Void

    private var scanning: Bool { junk.scanning || apps.scanning || network.mode == .snapshot || audit.scanning }

    private func scanAll() {
        Task { await junk.scan() }
        Task { await apps.scan() }
        Task { await network.refresh() }
        Task { await audit.run() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                OverviewHeader()
                if scanning {
                    Button("Stop", systemImage: "stop.fill") {
                        junk.cancelScan(); apps.cancelScan(); audit.cancel()
                        if network.mode == .snapshot { network.stop() }
                    }.buttonStyle(.ghost)
                } else {
                    Button("Scan All", systemImage: "sparkle.magnifyingglass", action: scanAll)
                        .buttonStyle(.primary).disabled(junk.busy || apps.busy || audit.busy)
                }
            }.padding(.trailing, Theme.gutter)
            Divider()
            ScrollView {
                if !adBlock.demo && !dismissedFDA && !fullDiskAccess {
                    Callout(symbol: "lock.shield", text: "Ready for a fuller scan? Full Disk Access lets BigMac inspect protected folders.",
                            actionTitle: "Open Settings", dismiss: { dismissedFDA = true }, action: openFullDiskAccessSettings)
                        .padding(.horizontal, Theme.gutter).padding(.top, 12)
                }
                protectionBanner
                    .padding(.horizontal, Theme.gutter).padding(.top, 14)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 16) {
                            SummaryCard()
                            MemoryCard()
                            DiskCard()
                        }.frame(minWidth: 380, maxWidth: .infinity)
                        VStack(spacing: 10) {
                            securityCard
                            adBlockCard
                            cleanCard
                            duplicatesCard
                            appsCard
                            networkCard
                        }.frame(minWidth: 380, maxWidth: .infinity)
                    }
                    VStack(spacing: 14) {
                        SummaryCard()
                        MemoryCard()
                        DiskCard()
                        securityCard
                        adBlockCard
                        cleanCard
                        duplicatesCard
                        appsCard
                        networkCard
                    }
                }
                .padding(Theme.gutter)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle("Overview")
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

    private var protectionBanner: some View {
        let p = network.posture
        let fwOn = p.firewallEnabled == true
        let stealthOn = p.stealthMode == true
        let highAudit = audit.report.observations.filter { !audit.isDismissed($0) && audit.severity($0) == .high }.count
        return Card(nil) {
            HStack(spacing: 14) {
                ShieldPulseIcon(
                    symbol: highAudit > 0 ? "exclamationmark.shield.fill" : (fwOn && stealthOn ? "checkmark.shield.fill" : "shield.lefthalf.filled"),
                    tint: highAudit > 0 ? Theme.red : (fwOn && stealthOn ? Theme.green : Theme.orange),
                    size: 19,
                    active: highAudit > 0 || network.running || scanning
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(highAudit > 0 ? "\(highAudit) high-risk audit finding\(highAudit == 1 ? " needs" : "s need") review"
                         : fwOn && stealthOn ? "Mac protection active"
                         : "Firewall or Stealth Mode is off")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Firewall: \(p.firewallEnabled == nil ? "…" : fwOn ? "On" : "Off") · Stealth: \(p.stealthMode == nil ? "…" : stealthOn ? "On" : "Off") · pf blocks: \(p.blockedIPs.count) · Ad blocker: \(adBlock.isEnabled ? "On" : "Off")")
                        .font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if highAudit > 0 {
                    Button("Review Security") { open(.audit) }.buttonStyle(.ghost)
                } else if p.firewallEnabled == false || p.stealthMode == false {
                    Button("Open Network Shield") { open(.network) }.buttonStyle(.ghost)
                }
            }
        }
    }

    // MARK: BigMac's tools

    private var securityCard: some View {
        let levels = audit.report.observations.filter { !audit.isDismissed($0) }.map(audit.severity)
        let high = levels.filter { $0 == .high }.count, medium = levels.filter { $0 == .medium }.count
        let ran = audit.lastScan != nil
        return ToolCard(pane: .audit, open: open,
                        value: !ran ? "Not run" : high > 0 ? "\(high) high" : medium > 0 ? "\(medium) medium" : "All clear",
                        color: !ran ? Theme.tertiary : high > 0 ? Theme.red : medium > 0 ? Theme.orange : Theme.green,
                        detail: ran ? audit.status : "Persistence, unsigned processes, interception, remote access",
                        action: "Run audit", busy: audit.busy) { Task { await audit.run() } }
    }

    private var cleanCard: some View {
        let found = junk.totalBytes
        return ToolCard(pane: .clean, open: open,
                        value: junk.results.isEmpty ? "Not scanned" : found.bytes,
                        color: junk.results.isEmpty ? Theme.tertiary : Palette.free,
                        detail: junk.results.isEmpty ? "Caches, logs, developer junk, Trash, old downloads" : junk.status,
                        action: "Scan", busy: junk.busy) { Task { await junk.scan() } }
    }

    private var duplicatesCard: some View {
        ToolCard(pane: .duplicates, open: open,
                 value: duplicates.groups.isEmpty ? "Not scanned" : duplicates.wasted.bytes,
                 color: duplicates.groups.isEmpty ? Theme.tertiary : Palette.free,
                 detail: duplicates.groups.isEmpty ? "Identical files, checked by full hash" : duplicates.status,
                 action: "Scan", busy: duplicates.busy || duplicates.roots.isEmpty) { Task { await duplicates.scan() } }
    }

    private var appsCard: some View {
        let unused = apps.apps.filter { $0.isUnused(days: apps.unusedDays) }.count
        return ToolCard(pane: .apps, open: open,
                        value: apps.apps.isEmpty ? "Not scanned" : "\(unused) unused",
                        color: apps.apps.isEmpty ? Theme.tertiary : unused > 0 ? Theme.orange : Theme.text,
                        detail: apps.apps.isEmpty ? "Last-used dates and leftover support files" : apps.status,
                        action: "Scan", busy: apps.busy) { Task { await apps.scan() } }
    }

    private var networkCard: some View {
        let flagged = network.rows.filter { $0.level >= .medium }.count
        return ToolCard(pane: .network, open: open,
                        value: network.rows.isEmpty ? "No reading" : "\(network.rows.count) open",
                        color: network.rows.isEmpty ? Theme.tertiary : flagged > 0 ? Theme.orange : Theme.text,
                        detail: network.rows.isEmpty ? "Open connections by process, with risk" : "\(flagged) flagged" + (network.running ? " · live" : ""),
                        action: "Snapshot", busy: network.busy) { Task { await network.refresh() } }
    }

    @ViewBuilder private var adBlockCard: some View {
        let on = adBlock.isEnabled && adBlock.blockerEnabled == true && adBlock.webExtensionEnabled == true
        let partly = adBlock.safariBlocking && !on
        if !adBlock.included {
            ToolCard(pane: .adBlock, open: open, value: "Not included", color: Theme.tertiary,
                     detail: "Not part of this build", action: nil, busy: false) {}
        } else {
            ToolCard(pane: .adBlock, open: open,
                     value: on ? "On in Safari" : partly ? "Partly on in Safari" : "Off in Safari",
                     color: on ? Theme.green : partly ? Theme.orange : Theme.tertiary,
                     detail: adBlock.hosts.installed ? "\(adBlock.hosts.entries.formatted()) servers blocked system-wide"
                                                     : "\(adBlock.ruleCount.formatted()) rules ready",
                     action: nil, busy: false) {}
        }
    }
}

/// Only this header and the system cards observe the live samples.
private struct OverviewHeader: View {
    @Environment(SystemStats.self) private var stats
    // MARK: Header

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Image(nsImage: NSImage(named: NSImage.computerName) ?? NSImage()).resizable().frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(stats.computerName).font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
                Text("Uptime: \(Format.uptime(stats.uptime))").font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(stats.chip.isEmpty ? stats.model : stats.chip).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                Text("\(stats.model) · \(stats.cores) cores · \(Format.memory(stats.memory.total))")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, Theme.gutter).padding(.top, 4).padding(.bottom, 20)
    }

}

/// One tool on the Overview: its headline number, a grey line of detail, and its main action.
private struct ToolCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let pane: Pane
    let open: (Pane) -> Void
    let value: String
    let color: Color
    let detail: String
    let action: String?
    let busy: Bool
    let perform: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                PaneIconBadge(pane: pane, size: 24, active: hovered || busy)
                Text(pane.rawValue).font(.system(size: 15, weight: .semibold))
                if busy { ScanSweepBadge(tint: pane.tint, size: 13) }
                Spacer(minLength: 4)
                Button { open(pane) } label: { Label("Open", systemImage: "chevron.right").font(Theme.small) }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
            }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(color)
                        .animatedDigits(value: value).lineLimit(1).minimumScaleFactor(0.7)
                    Text(detail).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1).help(detail)
                }
                Spacer(minLength: 8)
                if let action {
                    Button(action, action: perform).buttonStyle(.ghost).disabled(busy)
                }
            }
        }
        .padding(13)
        .background(hovered ? Theme.text.opacity(0.04) : Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(hovered ? pane.tint.opacity(0.35) : Theme.border.opacity(0.65)))
        .scaleEffect(hovered && !reduceMotion ? 1.006 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture { open(pane) }
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : Motion.micro, value: hovered)
    }
}
