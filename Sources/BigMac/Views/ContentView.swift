import SwiftUI

@MainActor @Observable final class AppNavigation {
    var selectedPane: Pane? = .overview
}

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case clean = "Clean"
    case duplicates = "Duplicates"
    case apps = "Apps"
    case adBlock = "Ad & Pop-up Blocking"
    case extensions = "Extensions"
    case network = "Network"
    case audit = "Security"

    var id: String { rawValue }
    var tint: Color {
        switch self {
        case .overview: Palette.ssd
        case .clean: Palette.free
        case .duplicates: Palette.user
        case .apps: Palette.ram
        case .adBlock: Palette.cpu
        case .extensions: Theme.orange
        case .network: Theme.blue
        case .audit: Theme.red
        }
    }
    /// The sidebar's narrower name.
    var shortTitle: String { self == .adBlock ? "Ads & Pop-ups" : rawValue }
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .clean: "sparkles"
        case .duplicates: "square.on.square"
        case .apps: "square.grid.2x2"
        case .adBlock: "hand.raised"
        case .extensions: "puzzlepiece.extension"
        case .network: "point.3.connected.trianglepath.dotted"
        case .audit: "shield.lefthalf.filled"
        }
    }
    var key: KeyEquivalent { KeyEquivalent(Character("\((Pane.allCases.firstIndex(of: self) ?? 0) + 1)")) }

    static let cleanup: [Pane] = [.clean, .duplicates, .apps]
    static let protection: [Pane] = [.adBlock, .extensions, .network, .audit]
}

struct PaneFocusKey: FocusedValueKey { typealias Value = Binding<Pane?> }
extension FocusedValues {
    var pane: Binding<Pane?>? {
        get { self[PaneFocusKey.self] }
        set { self[PaneFocusKey.self] = newValue }
    }
}

/// Go menu: ⌘1…⌘7 switch panes, as in Finder's sidebar shortcuts.
struct PaneCommands: Commands {
    @FocusedValue(\.pane) private var pane

    var body: some Commands {
        CommandMenu("Go") {
            ForEach(Pane.allCases) { p in
                Button(p.rawValue) { pane?.wrappedValue = p }
                    .keyboardShortcut(p.key, modifiers: .command)
                    .disabled(pane == nil)
            }
        }
    }
}

struct ContentView: View {
    @Environment(AppNavigation.self) private var navigation
    private let initial: Pane

    init(initial: Pane = .overview) { self.initial = initial }

    var body: some View {
        @Bindable var navigation = navigation
        NavigationSplitView {
            Sidebar(pane: $navigation.selectedPane)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            switch navigation.selectedPane ?? .overview {
            case .overview: OverviewView { navigation.selectedPane = $0 }
            case .clean: CleanView()
            case .duplicates: DuplicatesView()
            case .apps: AppsView()
            case .adBlock: AdBlockView()
            case .extensions: ExtensionsView()
            case .network: NetworkView()
            case .audit: AuditView()
            }
        }
        .focusedSceneValue(\.pane, $navigation.selectedPane)
        .onAppear { if initial != .overview { navigation.selectedPane = initial } }
    }
}

private struct Sidebar: View {
    @Binding var pane: Pane?
    @Environment(JunkModel.self) private var junk
    @Environment(DuplicatesModel.self) private var duplicates
    @Environment(AppsModel.self) private var apps
    @Environment(NetworkModel.self) private var network
    @Environment(AuditModel.self) private var audit
    @Environment(AdBlockModel.self) private var adBlock
    @Environment(ExtensionsModel.self) private var extensions

    var body: some View {
        List(selection: $pane) {
            item(.overview)
            Section("Cleanup") { ForEach(Pane.cleanup) { item($0) } }
            Section("Protection") { ForEach(Pane.protection) { item($0) } }
        }
        .listStyle(.sidebar)
        .toolbar(removing: .sidebarToggle)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                LogoBadge(size: 18)
                Text("Runs locally, on demand").font(.caption).foregroundStyle(.secondary)
                Spacer()
                SettingsLink { Image(systemName: "gearshape").font(.system(size: 16)) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Settings (⌘,)")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private func item(_ p: Pane) -> some View {
        let active = pane == p
        return HStack(spacing: 9) {
            Image(systemName: p.symbol)
                .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.text : Theme.secondary)
                .frame(width: 18)
            Text(p.shortTitle)
                .fontWeight(active ? .medium : .regular)
            if scanning(p) {
                Spacer(minLength: 0)
                ScanSweepBadge(tint: Theme.secondary, size: 12).accessibilityLabel("Scanning")
            } else if p == .network && network.running {
                Spacer(minLength: 0)
                LiveDot(color: Theme.green).accessibilityLabel("Watching live")
            }
        }
            .font(.system(size: 13.5))
            .badge(badge(p))
            .tag(p)
    }

    private func scanning(_ p: Pane) -> Bool {
        switch p {
        case .clean: junk.scanning
        case .duplicates: duplicates.scanning
        case .apps: apps.scanning
        case .extensions: extensions.scanning
        case .audit: audit.scanning
        default: false
        }
    }

    /// Live counters, shown as sidebar badges like Mail's unread counts.
    private func badge(_ p: Pane) -> Text? {
        switch p {
        case .clean where !junk.results.isEmpty:
            return Text(junk.allItems.reduce(0) { $0 + $1.size }.bytes)
        case .duplicates where !duplicates.groups.isEmpty:
            return Text(duplicates.wasted.bytes)
        case .apps where !apps.apps.isEmpty:
            return Text("\(apps.apps.filter { $0.isUnused(days: apps.unusedDays) }.count) unused")
        case .adBlock where adBlock.safariBlocking || adBlock.hosts.installed:
            let partly = adBlock.safariBlocking && (adBlock.blockerEnabled != true || adBlock.webExtensionEnabled != true)
            return Text(partly ? "partly" : "on").foregroundStyle(partly ? Theme.orange : Theme.green)
        case .extensions where !extensions.extensions.isEmpty:
            let high = extensions.extensions.filter { extensions.effectiveRisk($0) == .high }.count
            let changed = extensions.extensions.filter(\.hasDrift).count
            if high > 0 { return Text("\(high) high").foregroundStyle(Theme.red) }
            if changed > 0 { return Text("\(changed) changed").foregroundStyle(Theme.blue) }
            return Text("\(extensions.extensions.count)").foregroundStyle(Theme.secondary)
        case .network where network.running:
            return Text("live").foregroundStyle(Theme.green)
        case .audit where !audit.report.observations.isEmpty:
            let live = audit.report.observations.filter { !audit.isDismissed($0) }
            let high = live.filter { audit.severity($0) == .high }.count
            let medium = live.filter { audit.severity($0) == .medium }.count
            if high > 0 { return Text("\(high) high").foregroundStyle(Theme.red) }
            if medium > 0 { return Text("\(medium) review").foregroundStyle(Theme.orange) }
            return Text("clear").foregroundStyle(Theme.green)
        default:
            return nil
        }
    }
}
