import SwiftUI

struct CleanView: View {
    enum CleanFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case recommended = "Recommended"
        case review = "Review"
        case selected = "Selected"
        var id: String { rawValue }
    }

    @Environment(JunkModel.self) private var model
    @Environment(JevSettings.self) private var jev
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirm = false
    @State private var collapsed: Set<JunkCategory> = []
    @State private var showAll: Set<JunkCategory> = []
    @State private var showBreakdown = false
    @State private var query = ""
    @State private var filter: CleanFilter = .all
    private let pageSize = 50

    private var disposalSummary: (reversibleCount: Int, reversibleBytes: Int64, permanentCount: Int, permanentBytes: Int64) {
        let chosen = model.allItems.filter { model.selected.contains($0.url) && $0.blocked == nil }
        var revC = 0, permC = 0
        var revB: Int64 = 0, permB: Int64 = 0
        for item in chosen {
            if item.docker != nil || FS.isInTrash(item.url) {
                permC += 1; permB += item.size
            } else {
                revC += 1; revB += item.size
            }
        }
        return (revC, revB, permC, permB)
    }

    private var actionButtonTitle: String {
        let d = disposalSummary
        if d.permanentCount > 0 && d.reversibleCount == 0 { return "Delete \(model.selectedBytes.bytes)…" }
        if d.permanentCount > 0 { return "Remove \(model.selectedBytes.bytes)…" }
        return "Trash \(model.selectedBytes.bytes)…"
    }

    private var confirmTitle: String {
        let d = disposalSummary
        if d.permanentCount > 0 && d.reversibleCount == 0 {
            return "Delete \(d.permanentCount) item\(d.permanentCount == 1 ? "" : "s") (\(d.permanentBytes.bytes)) permanently?"
        }
        if d.permanentCount > 0 {
            return "Remove \(d.reversibleCount + d.permanentCount) selected items (\(model.selectedBytes.bytes))?"
        }
        return "Move \(d.reversibleCount) item\(d.reversibleCount == 1 ? "" : "s") (\(d.reversibleBytes.bytes)) to the Trash?"
    }

    private var confirmActionLabel: String {
        let d = disposalSummary
        if d.permanentCount > 0 && d.reversibleCount == 0 { return "Delete Permanently" }
        if d.permanentCount > 0 { return "Remove Selected Items" }
        return "Move to Trash"
    }

    var body: some View {
        PaneView(title: "Smart Clean", status: model.status, busy: model.scanning,
                 progress: Double(model.completedCategories) / Double(max(1, model.totalCategories)), cancel: model.cancelScan) {
            if let client = jev.client {
                Button { Task { await model.askJev(client) } } label: { ActionLabel("Ask Jev", symbol: "brain") }
                    .buttonStyle(.ghost)
                    .disabled(jev.client == nil || model.allItems.isEmpty || model.busy)
                    .help("Sends item paths to TypeSafe Jev to judge which caches are safe to remove")
            }
            Button { model.selectRecommended() } label: { ActionLabel("Select Recommended") }
                .buttonStyle(.ghost).disabled(model.allItems.isEmpty || model.busy)
            Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }
                .buttonStyle(ScanButtonStyle(primary: model.selected.isEmpty)).keyboardShortcut("r").disabled(model.busy)
            if !model.selected.isEmpty {
                Button { confirm = true } label: { ActionLabel(actionButtonTitle, symbol: "trash") }
                    .buttonStyle(.danger).disabled(model.busy)
            }
        } content: {
            CardColumn {
                if let err = model.lastError {
                    Callout(symbol: "exclamationmark.triangle.fill", text: err, tint: Theme.red,
                            dismiss: { model.lastError = nil })
                }
                if let summary = model.lastCleanedSummary {
                    PurgeSweepBanner(summary: summary) { model.lastCleanedSummary = nil }
                }
                if model.anyDenied { FDACallout() }
                if model.results.isEmpty && !model.scanning {
                    EmptyState(symbol: "sparkles", title: "Nothing scanned yet",
                               message: "Caches, logs, developer junk, Docker, Trash, screenshots, orphaned app data, local databases, old downloads and large files.",
                               artwork: .clean) {
                        Button { Task { await model.scan() } } label: { ActionLabel("Scan", key: "⌘R") }.buttonStyle(.primary)
                    }
                } else {
                    summaryCard
                    filterBar
                    if !model.allItems.isEmpty && !model.allItems.contains(where: matches) {
                        Callout(symbol: "line.3.horizontal.decrease.circle", text: "No items match these filters.", tint: Theme.secondary,
                                actionTitle: "Clear filters") { query = ""; filter = .all }
                    }
                    ForEach(JunkCategory.allCases) { category in
                        if let result = model.results[category], result.items.contains(where: matches) || result.note != nil && query.isEmpty && filter == .all {
                            card(category, result)
                        }
                    }
                }
            }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirm) {
            Button(confirmActionLabel, role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text(confirmMessage)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            Picker("Filter", selection: $filter) {
                ForEach(CleanFilter.allCases) { f in Text(f.rawValue).tag(f) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            SearchField(text: $query, prompt: "Filter items or paths…")
            if model.results.count > 1 {
                Button(collapsed.isEmpty ? "Collapse all" : "Expand all") {
                    withAnimation(reduceMotion ? nil : Motion.disclosure) {
                        collapsed = collapsed.isEmpty ? Set(JunkCategory.allCases) : []
                    }
                }.buttonStyle(.ghost)
            }
        }
    }

    private func isRecommended(_ item: JunkItem) -> Bool {
        !item.needsReview && item.blocked == nil && (model.jev[item.url]?.value ?? 1) >= 0.5
    }

    private func matches(_ item: JunkItem) -> Bool {
        let matchesQuery = query.isEmpty || (item.displayPath + " " + (item.detail ?? "")).localizedCaseInsensitiveContains(query)
        return matchesQuery && (filter == .all || filter == .recommended && isRecommended(item) || filter == .review && item.needsReview
                               || filter == .selected && model.selected.contains(item.url))
    }

    private func toggle(_ item: JunkItem) {
        guard item.blocked == nil, !model.busy else { return }
        if model.selected.contains(item.url) { model.selected.remove(item.url) } else { model.selected.insert(item.url) }
    }

    private var found: [(JunkCategory, Int64)] {
        JunkCategory.allCases.compactMap { c in model.results[c].flatMap { $0.total > 0 ? (c, $0.total) : nil } }
    }

    /// Compact totals bar so file rows appear immediately above the fold; category chart expands on demand.
    private var summaryCard: some View {
        let total = model.totalBytes
        let recommendedBytes = model.allItems.filter(isRecommended).reduce(Int64(0)) { $0 + $1.size }
        return Card(nil) {
            HStack(spacing: 28) {
                BigStat("Found", total.bytes, Theme.text)
                BigStat("Recommended", recommendedBytes.bytes, Theme.text, dot: Palette.free)
                BigStat("Selected", model.selected.isEmpty ? "–" : model.selectedBytes.bytes,
                        model.selected.isEmpty ? Theme.secondary : Theme.text,
                        dot: model.selected.isEmpty ? nil : Theme.accent,
                        numeric: !model.selected.isEmpty)
                Spacer(minLength: 0)
            }
            DisclosureGroup("Breakdown by category", isExpanded: $showBreakdown) {
                VStack(alignment: .leading, spacing: 10) {
                    StackedBar(parts: found.map { (Double($0.1), Palette.color(for: $0.0)) }, total: Double(max(total, 1)))
                    LegendGrid(columns: 4) {
                        ForEach(found, id: \.0) { Legend(Palette.color(for: $0.0), $0.0.title, $0.1.bytes, stacked: true) }
                    }
                }
                .padding(.top, 8)
            }
            .font(Theme.small).foregroundStyle(Theme.secondary)
        }
    }

    private func card(_ category: JunkCategory, _ result: CategoryResult) -> some View {
        let open = !collapsed.contains(category)
        let matching = result.items.filter(matches)
        return Card(category.title, symbol: category.symbol,
                    trailing: "\(matching.count) items · \(matching.reduce(0) { $0 + $1.size }.bytes)") {
            if !result.items.isEmpty {
                Button(allSelected(result) ? "Deselect" : "Select all") { toggleAll(result) }.buttonStyle(.link).disabled(model.busy)
            }
            Button {
                withAnimation(reduceMotion ? nil : Motion.disclosure) {
                    if open { collapsed.insert(category) } else { collapsed.remove(category) }
                }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless).foregroundStyle(Theme.secondary)
            .help(open ? "Collapse" : "Expand")
            .accessibilityLabel("\(open ? "Collapse" : "Expand") \(category.title)")
        } content: {
            if let note = result.note { Text(note).font(Theme.small).foregroundStyle(Theme.secondary) }
            if open, !result.items.isEmpty { CardRows { rows(category, result) } }
        }
    }

    @ViewBuilder
    private func rows(_ category: JunkCategory, _ result: CategoryResult) -> some View {
        let filtered = result.items.filter(matches)
        let shown = showAll.contains(category) ? filtered : Array(filtered.prefix(pageSize))
        ForEach(shown) { item in
            let itemName = item.docker == nil ? item.url.lastPathComponent : item.displayPath
            Row(selected: model.selected.contains(item.url)) {
                CheckBox("Select \(itemName) for removal", isOn: Binding(
                    get: { model.selected.contains(item.url) },
                    set: { on in if on { model.selected.insert(item.url) } else { model.selected.remove(item.url) } }
                ), disabled: item.blocked != nil || model.busy)
                .help(item.blocked ?? "")
                Button { toggle(item) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            if item.docker == nil {
                                Text(item.url.lastPathComponent).fontWeight(.medium).lineLimit(1)
                                Text(FS.tildePath(item.url.deletingLastPathComponent())).monoSecondary().lineLimit(1).truncationMode(.middle)
                            } else {
                                Text(item.displayPath).lineLimit(1).truncationMode(.middle)
                            }
                            if let detail = item.detail {
                                Text(detail).font(Theme.small).foregroundStyle(item.blocked != nil ? Theme.orange : Theme.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 12)
                        if item.needsReview { Pill(text: "Review", tint: Theme.blue, dot: false) }
                        if item.blocked != nil { Pill(text: "In use", tint: Theme.orange) }
                        if let v = model.jev[item.url] {
                            let pct = Int((v.value >= 0.5 ? v.value : (1 - v.value)) * 100)
                            if v.value >= 0.5 {
                                Pill(text: "AI: recommended", tint: Theme.green)
                                    .help("Jev confidence: \(pct)% safe to regenerate")
                            } else {
                                Pill(text: "AI: review", tint: Theme.red)
                                    .help("Jev flagged (\(pct)%): check before deleting")
                            }
                        }
                        Text(item.size.bytes).monoSecondary().frame(width: 72, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.docker == nil {
                    HoverActions {
                        Button { revealInFinder(item.url) } label: {
                            Image(systemName: "folder").frame(width: 24, height: 24)
                        }
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal \(itemName) in Finder")
                    }
                }
            }
            .contextMenu { if item.docker == nil { Button("Reveal in Finder") { revealInFinder(item.url) } } }
        }
        if filtered.count > shown.count {
            HStack(spacing: 8) {
                ShowMore(hidden: filtered.count - shown.count) { showAll.insert(category) }
                Text("Select all covers matching items").font(Theme.small).foregroundStyle(Theme.tertiary).padding(.top, 6)
            }
            .padding(.horizontal, 10)
        }
    }

    private func allSelected(_ r: CategoryResult) -> Bool { r.items.filter(matches).allSatisfy { $0.blocked != nil || model.selected.contains($0.url) } }

    private func toggleAll(_ r: CategoryResult) {
        let urls = Set(r.items.filter { $0.blocked == nil && matches($0) }.map(\.url))
        if allSelected(r) { model.selected.subtract(urls) } else { model.selected.formUnion(urls) }
    }

    private var confirmMessage: String {
        let d = disposalSummary
        if d.permanentCount > 0 && d.reversibleCount == 0 {
            return "Items already in the Trash and Docker images/volumes are deleted immediately and cannot be restored."
        }
        if d.permanentCount > 0 {
            return "\(d.reversibleCount) item\(d.reversibleCount == 1 ? "" : "s") (\(d.reversibleBytes.bytes)) will move to the Trash (restorable). \(d.permanentCount) item\(d.permanentCount == 1 ? "" : "s") (\(d.permanentBytes.bytes)) in Trash or Docker will be deleted permanently."
        }
        return "Items move to the Trash and can be restored until you empty it."
    }
}
