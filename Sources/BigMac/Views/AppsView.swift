import SwiftUI

struct AppsView: View {
    @Environment(AppsModel.self) private var model
    @Environment(JevSettings.self) private var jev
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pending: AppInfo?
    @State private var includeSupportFiles = false
    @State private var includeLaunchItems = false
    @State private var showAll = false
    @State private var query = ""
    @State private var sort = "Largest"
    @State private var expanded: Set<URL> = []
    private let pageSize = 80

    var body: some View {
        @Bindable var model = model
        PaneView(title: "Applications", status: model.status, busy: model.scanning,
                 progress: Double(model.completedApps) / Double(max(1, model.totalApps)), cancel: model.cancelScan) {
            if let client = jev.client {
                Button { Task { await model.askJev(client) } } label: { ActionLabel("Ask Jev", symbol: "brain") }
                    .buttonStyle(.ghost).disabled(jev.client == nil || model.apps.isEmpty || model.busy)
                    .help("Ask Jev which apps look like drivers or security tools other things depend on")
            }
            if !model.scanning {
                Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }
                    .buttonStyle(.primary).keyboardShortcut("r").disabled(model.busy)
            }
        } content: {
            CardColumn {
                if let err = model.lastError {
                    Callout(
                        symbol: "exclamationmark.triangle.fill",
                        text: err,
                        tint: Theme.red,
                        actionTitle: model.lastErrorDetails != nil ? "Copy Error" : nil,
                        dismiss: { model.lastError = nil; model.lastErrorDetails = nil },
                        action: {
                            if let details = model.lastErrorDetails { copyText(details) }
                        }
                    )
                }
                if let summary = model.lastUninstalledSummary {
                    PurgeSweepBanner(summary: summary) { model.lastUninstalledSummary = nil }
                }
                if model.apps.isEmpty && !model.scanning {
                    EmptyState(symbol: "square.grid.2x2", title: "No apps scanned",
                               message: "Lists apps in /Applications and ~/Applications with Spotlight last-used dates and support files.") {
                        Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }.buttonStyle(.primary)
                    }
                } else {
                    let unused = model.apps.filter { $0.isUnused(days: model.unusedDays) }
                    let totalAppBytes = model.apps.reduce(Int64(0)) { $0 + $1.size }
                    let totalSupportBytes = model.apps.reduce(Int64(0)) { $0 + $1.leftoverSize }
                    Card(nil) {
                        HStack(spacing: 28) {
                            BigStat("Apps", "\(model.apps.count)", Theme.text)
                            BigStat("Unused \(model.unusedDays)+ days", "\(unused.count)",
                                    unused.isEmpty ? Theme.secondary : Theme.text,
                                    dot: unused.isEmpty ? nil : Theme.orange)
                            BigStat("App size", totalAppBytes.bytes, Theme.text)
                            BigStat("Support data", totalSupportBytes.bytes, Theme.secondary)
                            Spacer(minLength: 0)
                        }
                    }
                    HStack(spacing: 10) {
                        SearchField(text: $query, prompt: "Search apps or bundle IDs…")
                        OptionToggle(title: "Unused only", isOn: $model.onlyUnused)
                        Menu {
                            ForEach([30, 90, 180, 365], id: \.self) { days in
                                Button { model.unusedDays = days } label: {
                                    if model.unusedDays == days { Label("\(days)+ days", systemImage: "checkmark") }
                                    else { Text("\(days)+ days") }
                                }
                            }
                        } label: { ActionLabel("\(model.unusedDays)+ days", symbol: "calendar") }
                        .buttonStyle(.ghost).fixedSize()
                        Menu {
                            ForEach(["Largest", "Least recently used", "Name", "Most support data"], id: \.self) { s in
                                Button { sort = s } label: {
                                    if sort == s { Label(s, systemImage: "checkmark") }
                                    else { Text(s) }
                                }
                            }
                        } label: { ActionLabel(sort, symbol: "arrow.up.arrow.down") }
                        .buttonStyle(.ghost).fixedSize()
                    }
                    let shown = showAll ? visible : Array(visible.prefix(pageSize))
                    Card(model.onlyUnused ? "Unused" : "Applications", trailing: "\(visible.count)") {
                        CardRows {
                            if shown.isEmpty { Text("No apps match these filters.").font(Theme.small).foregroundStyle(Theme.secondary).padding(10) }
                            ForEach(shown) { app in
                                appRow(app)
                            }
                            if visible.count > shown.count {
                                ShowMore(hidden: visible.count - shown.count) { showAll = true }.padding(.horizontal, 10)
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: $pending) { app in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(nsImage: FileIconCache.icon(for: app.url)).resizable().frame(width: 32, height: 32)
                    Text("Uninstall \(app.name)?").font(Theme.title)
                }
                if let r = model.jevRisk[app.url], r.value >= 0.5 {
                    Callout(symbol: "exclamationmark.triangle",
                            text: "Jev flagged this app as a possible driver or dependency. Check before removing.")
                }
                if app.needsAdmin || (includeLaunchItems && !app.launchItems.isEmpty) {
                    Callout(symbol: "lock",
                            text: "Owned by root or includes system launch items — macOS will ask for your administrator password, then move everything reversibly to Trash.",
                            tint: Theme.blue)
                }
                if AppUninstaller.isRunning(bundleID: app.bundleID) {
                    Callout(symbol: "app.badge.checkmark",
                            text: "\(app.name) is currently running and will be quit before removal.",
                            tint: Theme.orange)
                }
                Toggle("Also move \(app.leftovers.count) support file\(app.leftovers.count == 1 ? "" : "s") (\(app.leftoverSize.bytes)) to Trash",
                       isOn: $includeSupportFiles)
                    .toggleStyle(.checkbox).disabled(app.leftovers.isEmpty)
                if !app.leftovers.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(app.leftovers, id: \.self) { Text(FS.tildePath($0)).monoSecondary().textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                    }.frame(maxHeight: 130)
                }
                if !app.launchItems.isEmpty {
                    Toggle("Also stop & move \(app.launchItems.count) background launch item\(app.launchItems.count == 1 ? "" : "s") / helper\(app.launchItems.count == 1 ? "" : "s") to Trash",
                           isOn: $includeLaunchItems)
                        .toggleStyle(.checkbox)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(app.launchItems, id: \.self) { Text(FS.tildePath($0)).monoSecondary().textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                    }.frame(maxHeight: 100)
                }
                Text("Everything moves to the Trash and can be restored.").font(Theme.small).foregroundStyle(Theme.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { pending = nil }.keyboardShortcut(.cancelAction)
                    Button {
                        let target = app
                        let removeSupport = includeSupportFiles
                        let removeLaunch = includeLaunchItems
                        pending = nil
                        Task { await model.uninstall(target, includeLeftovers: removeSupport, includeLaunchItems: removeLaunch) }
                    } label: { ActionLabel("Move to Trash (\((app.size + (includeSupportFiles ? app.leftoverSize : 0)).bytes))") }
                    .buttonStyle(.danger).keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 480)
        }
    }

    private func appRow(_ app: AppInfo) -> some View {
        let open = expanded.contains(app.url)
        return VStack(alignment: .leading, spacing: 0) {
            Row(selected: open) {
                Button {
                    if !app.leftovers.isEmpty { toggle(app) }
                } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: FileIconCache.icon(for: app.url)).resizable().frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(app.name).fontWeight(.medium)
                                if let v = app.version { Text(v).font(Theme.label).foregroundStyle(Theme.tertiary) }
                            }
                            HStack(spacing: 8) {
                                Text(lastUsed(app)).font(Theme.small)
                                    .foregroundStyle(app.isUnused(days: model.unusedDays) ? Theme.orange : Theme.secondary)
                                if !app.leftovers.isEmpty {
                                    Text("· \(app.leftovers.count) support file\(app.leftovers.count == 1 ? "" : "s") (\(app.leftoverSize.bytes))")
                                        .font(Theme.small).foregroundStyle(Theme.tertiary)
                                }
                            }
                        }
                        Spacer(minLength: 10)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if app.isApple { Pill(text: "Apple", tint: Theme.tertiary, dot: false) }
                if let r = model.jevRisk[app.url], r.value >= 0.5 {
                    Pill(text: "Possible dependency", tint: Theme.orange)
                        .help("Jev risk score: \(Int(r.value * 100))%")
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text(app.size.bytes).monospacedDigit()
                    if app.leftoverSize > 0 { Text("+\(app.leftoverSize.bytes)").font(Theme.label).foregroundStyle(Theme.tertiary) }
                }
                .frame(width: 82, alignment: .trailing)

                HoverActions {
                    Button { revealInFinder(app.url) } label: {
                        Image(systemName: "folder").frame(width: 24, height: 24)
                    }
                    .help("Reveal in Finder")
                    .accessibilityLabel("Reveal \(app.name) in Finder")
                    if app.removable {
                        Button {
                            includeSupportFiles = false
                            includeLaunchItems = !app.launchItems.isEmpty
                            pending = app
                        } label: {
                            Image(systemName: "trash").frame(width: 24, height: 24)
                        }
                        .help(app.needsAdmin ? "Uninstall \(app.name) (needs admin password)…" : "Uninstall \(app.name)…")
                        .accessibilityLabel("Uninstall \(app.name)")
                        .disabled(model.busy)
                    }
                }
            }
            .contextMenu {
                Button("Reveal in Finder") { revealInFinder(app.url) }
                if app.removable {
                    Divider()
                    Button("Uninstall \(app.name)…", role: .destructive) {
                        includeSupportFiles = false
                        includeLaunchItems = !app.launchItems.isEmpty
                        pending = app
                    }
                }
            }

            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(app.leftovers, id: \.self) { path in
                        HStack {
                            Text(FS.tildePath(path)).monoSecondary().textSelection(.enabled)
                                .lineLimit(2).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button { revealInFinder(path) } label: {
                                Image(systemName: "folder").frame(width: 24, height: 24)
                            }
                            .buttonStyle(.borderless).foregroundStyle(Theme.secondary)
                            .help("Reveal in Finder")
                            .accessibilityLabel("Reveal \(path.lastPathComponent) in Finder")
                        }
                    }
                }
                .padding(.leading, 46).padding(.trailing, 10).padding(.vertical, 6)
            }
        }
    }

    private func toggle(_ app: AppInfo) {
        withAnimation(reduceMotion ? nil : Motion.disclosure) {
            if expanded.contains(app.url) { expanded.remove(app.url) } else { expanded.insert(app.url) }
        }
    }

    private var visible: [AppInfo] {
        model.visible.filter { query.isEmpty || ($0.name + " " + ($0.bundleID ?? "")).localizedCaseInsensitiveContains(query) }
            .sorted {
                switch sort {
                case "Name": return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                case "Least recently used": return ($0.lastUsed ?? .distantFuture, $0.name) < ($1.lastUsed ?? .distantFuture, $0.name)
                case "Most support data": return ($0.leftoverSize, $0.leftovers.count, $0.name) > ($1.leftoverSize, $1.leftovers.count, $0.name)
                default: return ($0.size + $0.leftoverSize, $0.name) > ($1.size + $1.leftoverSize, $1.name)
                }
            }
    }

    private func lastUsed(_ app: AppInfo) -> String {
        guard let date = app.lastUsed else { return "Last used unknown" }
        return "Used " + date.formatted(.relative(presentation: .named))
    }
}
