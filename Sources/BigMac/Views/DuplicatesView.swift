import SwiftUI

struct DuplicatesView: View {
    @Environment(DuplicatesModel.self) private var model
    @State private var confirm = false

    var body: some View {
        PaneView(title: "Duplicates", status: model.status, busy: model.scanning, cancel: model.cancelScan) {
            toolbarActions
        } content: {
            CardColumn {
                if let err = model.lastError {
                    Callout(symbol: "exclamationmark.triangle.fill", text: err, tint: Theme.red,
                            dismiss: { model.lastError = nil })
                }
                if let summary = model.lastPurgedSummary {
                    PurgeSweepBanner(summary: summary) { model.lastPurgedSummary = nil }
                }
                foldersCard
                if model.groups.isEmpty && !model.scanning {
                    emptyStateCard
                } else if !model.groups.isEmpty {
                    summaryCard
                    ForEach(model.groups) { group in
                        groupCard(group)
                    }
                }
            }
        }
        .confirmationDialog("Move \(model.selected.count) duplicate files to the Trash?", isPresented: $confirm) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("At least one copy of every group is always kept.")
        }
    }

    @ViewBuilder private var toolbarActions: some View {
        Menu {
            Button("Keep oldest", action: model.selectAllButOldest)
            Button("Keep newest", action: model.selectAllButNewest)
            Button("Keep shortest path", action: model.selectAllButShortestPath)
            Divider()
            Button("Clear selection") { model.selected = [] }
        } label: { ActionLabel("Auto-select", symbol: "checklist") }
        .buttonStyle(.ghost).fixedSize().disabled(model.groups.isEmpty || model.busy)

        if !model.scanning {
            Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }
                .buttonStyle(ScanButtonStyle(primary: model.selected.isEmpty))
                .keyboardShortcut("r")
                .disabled(model.busy || model.roots.isEmpty)
        }
        if !model.selected.isEmpty {
            Button { confirm = true } label: { ActionLabel("Trash \(model.selected.count) · \(selectedBytes.bytes)", symbol: "trash") }
                .buttonStyle(.danger).disabled(model.busy)
        }
    }

    private var foldersCard: some View {
        Card("Folders", symbol: "folder") {
            FlowLayout(spacing: 6) {
                ForEach(model.roots, id: \.self) { root in
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        Text(root.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button { model.roots.removeAll { $0 == root } } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                        .accessibilityLabel("Remove \(root.lastPathComponent) from scan")
                    }
                    .font(Theme.small).foregroundStyle(Theme.text)
                    .padding(.leading, 9).padding(.trailing, 3).frame(height: 26)
                    .background(Theme.text.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    .help(FS.tildePath(root))
                }
                Button { addFolder() } label: { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.ghost).help("Add folder").accessibilityLabel("Add folder to scan")
                Menu {
                    ForEach([0.1, 1.0, 10.0, 100.0], id: \.self) { mb in
                        Button { model.minSizeMB = mb } label: {
                            let label = String(format: "%g MB", mb)
                            if model.minSizeMB == mb { Label("Min \(label)", systemImage: "checkmark") }
                            else { Text("Min \(label)") }
                        }
                    }
                } label: { ActionLabel("Min \(String(format: "%g MB", model.minSizeMB))", symbol: "line.3.horizontal.decrease") }
                .buttonStyle(.ghost).fixedSize()
            }
        }
    }

    @ViewBuilder private var emptyStateCard: some View {
        if model.hasScanned {
            EmptyState(symbol: "checkmark.circle", title: "No duplicates found",
                       message: "No byte-identical files larger than \(String(format: "%g MB", model.minSizeMB)) were found in the selected folders.",
                       artwork: .duplicates) {
                Button { Task { await model.scan() } } label: { ActionLabel("Scan again", key: "⌘R") }.buttonStyle(.ghost)
            }
        } else {
            EmptyState(symbol: "square.on.square", title: "No duplicates scanned yet",
                       message: "Files are compared by size, sampled at the beginning, middle and end, then verified by full SHA-256. Hardlinks are collapsed.",
                       artwork: .duplicates) {
                Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }.buttonStyle(.primary)
            }
        }
    }

    private var summaryCard: some View {
        Card(nil) {
            HStack(spacing: 28) {
                BigStat("Reclaimable", model.wasted.bytes, Theme.text, dot: Palette.free)
                BigStat("Groups", "\(model.groups.count)", Theme.text)
                BigStat("Selected", "\(model.selected.count)",
                        model.selected.isEmpty ? Theme.secondary : Theme.text,
                        dot: model.selected.isEmpty ? nil : Theme.accent)
                Spacer(minLength: 0)
            }
        }
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        let title = group.files.first?.lastPathComponent ?? "\(group.files.count) copies"
        return Card(title, trailing: "\(group.files.count) copies · \(group.size.bytes) each · \(group.wasted.bytes) reclaimable") {
            CardRows {
                ForEach(group.files, id: \.self) { file in
                    fileRow(file, in: group)
                }
            }
        }
    }

    private func fileRow(_ file: URL, in group: DuplicateGroup) -> some View {
        let selected = model.selected.contains(file)
        let kept = group.files.filter { !model.selected.contains($0) }.count
        return Row(selected: selected) {
            CheckBox("Select \(file.lastPathComponent) in \(FS.tildePath(file.deletingLastPathComponent())) for Trash",
                     isOn: Binding(
                        get: { model.selected.contains(file) },
                        set: { on in if on && kept > 1 { model.selected.insert(file) } else { model.selected.remove(file) } }
                     ),
                     disabled: model.busy || (!selected && kept <= 1))
            Image(nsImage: FileIconCache.icon(for: file)).resizable().frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(FS.tildePath(file.deletingLastPathComponent())).monoSecondary().lineLimit(1).truncationMode(.middle)
                if let dates = group.dates[file], let date = dates.modification ?? dates.creation {
                    Text("\(dates.modification != nil ? "Modified" : "Created") \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(Theme.label).foregroundStyle(Theme.tertiary)
                }
            }
            Spacer()
            if !selected && kept < group.files.count {
                Pill(text: "Keep", tint: Theme.green).help(kept == 1 ? "This last copy is protected" : "This copy stays")
            }
            HoverActions {
                Button { NSWorkspace.shared.open(file) } label: {
                    Image(systemName: "arrow.up.right.square").frame(width: 24, height: 24)
                }
                .help("Open file")
                .accessibilityLabel("Open \(file.lastPathComponent)")
                Button { revealInFinder(file) } label: {
                    Image(systemName: "folder").frame(width: 24, height: 24)
                }
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal \(file.lastPathComponent) in Finder")
            }
        }
        .contextMenu {
            Button("Open file") { NSWorkspace.shared.open(file) }
            Button("Reveal in Finder") { revealInFinder(file) }
        }
    }

    private var selectedBytes: Int64 {
        model.groups.reduce(0) { $0 + $1.size * Int64(min($1.files.count - 1, $1.files.filter { model.selected.contains($0) }.count)) }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls where !model.roots.contains(url) { model.roots.append(url) }
        }
    }
}
