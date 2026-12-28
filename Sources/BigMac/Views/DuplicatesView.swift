import SwiftUI

struct DuplicatesView: View {
    @Environment(DuplicatesModel.self) private var model
    @State private var confirm = false

    var body: some View {
        @Bindable var model = model
        PaneView(title: "Duplicates", status: model.status, busy: model.scanning) {
            Menu("Auto-select") {
                Button("Keep oldest", action: model.selectAllButOldest)
                Button("Keep newest", action: model.selectAllButNewest)
                Button("Keep shortest path", action: model.selectAllButShortestPath)
                Divider()
                Button("Clear selection") { model.selected = [] }
            }.fixedSize().disabled(model.groups.isEmpty || model.busy)
            if model.scanning {
                Button("Cancel") { model.cancelScan() }.buttonStyle(.ghost)
            }
            Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }
                .buttonStyle(ScanButtonStyle(primary: model.selected.isEmpty)).keyboardShortcut("r").disabled(model.busy || model.roots.isEmpty)
            if !model.selected.isEmpty {
                Button { confirm = true } label: { ActionLabel("Trash \(model.selected.count) · \(selectedBytes.bytes)", symbol: "trash") }
                    .buttonStyle(.danger).disabled(model.busy)
            }
        } content: {
            CardColumn {
                Card("Folders", symbol: "folder") {
                    FlowLayout(spacing: 6) {
                        ForEach(model.roots, id: \.self) { root in
                            HStack(spacing: 5) {
                                Image(systemName: "folder").font(.system(size: 11))
                                Text(root.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Button { model.roots.removeAll { $0 == root } } label: {
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                }
                                .buttonStyle(.plain).foregroundStyle(Theme.tertiary)
                            }
                            .font(Theme.small).foregroundStyle(Theme.text)
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(Theme.border.opacity(0.5), in: Capsule())
                            .help(FS.tildePath(root))
                        }
                        Button { addFolder() } label: { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                            .buttonStyle(.ghost).help("Add folder")
                        Text("Min size").font(Theme.small).foregroundStyle(Theme.secondary)
                        Picker("", selection: $model.minSizeMB) {
                            ForEach([0.1, 1, 10, 100], id: \.self) { Text("\($0, specifier: "%g") MB").tag($0) }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                }
                if model.groups.isEmpty && !model.scanning {
                    EmptyState(symbol: "square.on.square", title: "No duplicates listed",
                               message: "Files are compared by size, sampled at the beginning, middle and end, then checked by full SHA-256. Hardlinks are collapsed; APFS clones may free less than shown.") {
                        Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }.buttonStyle(.primary)
                    }
                } else {
                    Card("Found") {
                        HStack(spacing: 28) {
                            BigStat("Reclaimable", model.wasted.bytes, Palette.free)
                            BigStat("Groups", "\(model.groups.count)", Theme.text)
                            BigStat("Selected", "\(model.selected.count)", model.selected.isEmpty ? Theme.tertiary : Theme.accent)
                            Spacer(minLength: 0)
                        }
                    }
                    ForEach(model.groups) { group in
                        Card("\(group.files.count) copies", trailing: "\(group.size.bytes) each · \(group.wasted.bytes) reclaimable") {
                            CardRows {
                                ForEach(group.files, id: \.self) { file in
                                    let selected = model.selected.contains(file)
                                    let kept = group.files.filter { !model.selected.contains($0) }.count
                                    Row(selected: model.selected.contains(file)) {
                                        CheckBox(isOn: Binding(
                                            get: { model.selected.contains(file) },
                                            set: { on in if on && kept > 1 { model.selected.insert(file) } else { model.selected.remove(file) } }
                                        ), disabled: model.busy || !selected && kept <= 1)
                                        Image(nsImage: FileIconCache.icon(for: file)).resizable().frame(width: 18, height: 18)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(file.lastPathComponent).fontWeight(.medium).lineLimit(1)
                                            Text(FS.tildePath(file.deletingLastPathComponent())).monoSecondary().lineLimit(1).truncationMode(.middle)
                                            if let dates = group.dates[file], let date = dates.modification ?? dates.creation {
                                                Text("\(dates.modification != nil ? "Modified" : "Created") \(date.formatted(date: .abbreviated, time: .shortened))")
                                                    .font(Theme.small).foregroundStyle(Theme.secondary)
                                            }
                                        }
                                        Spacer()
                                        if !selected && kept < group.files.count {
                                            Pill(text: "Keep", tint: Theme.green).help(kept == 1 ? "This last copy is protected" : "This copy stays")
                                        }
                                        HoverActions {
                                            Button { NSWorkspace.shared.open(file) } label: { Image(systemName: "eye") }.help("Open file")
                                            Button { revealInFinder(file) } label: { Image(systemName: "folder") }.help("Reveal in Finder")
                                        }
                                    }
                                    .contextMenu { Button("Reveal in Finder") { revealInFinder(file) } }
                                }
                            }
                        }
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
