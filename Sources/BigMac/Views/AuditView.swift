import SwiftUI

struct AuditView: View {
    /// Summary-strip filters: OR within levels and within verdicts, AND between the two.
    enum Facet: Hashable { case level(RiskLevel), call(AuditVerdict.Call), dismissed }

    @Environment(AuditModel.self) private var model
    @Environment(NetworkModel.self) private var network
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var onlySuspicious = true
    @State private var facets: Set<Facet> = []
    @State private var expanded: Set<String> = []
    @State private var query = ""
    enum Confirming {
        case remove(AuditItem, RemovalPlan)
        case trash(AuditItem)
        case quit(AuditItem)
    }
    @State private var confirming: Confirming?
    @State private var message: String?
    @State private var showHistory = false

    private func startRemoval(_ o: AuditItem) {
        confirming = model.removalPlan(o).map { .remove(o, $0) } ?? .trash(o)
    }

    private var removing: Binding<RemovalRequest?> {
        Binding(get: { if case .remove(let o, let plan) = confirming { RemovalRequest(item: o, plan: plan) } else { nil } },
                set: { if $0 == nil { confirming = nil } })
    }
    private var trashTarget: AuditItem? { if case .trash(let o) = confirming { o } else { nil } }
    private var quitTarget: AuditItem? { if case .quit(let o) = confirming { o } else { nil } }
    private func dialog(_ shown: Bool) -> Binding<Bool> {
        Binding(get: { shown }, set: { if !$0 { confirming = nil } })
    }

    private var visible: [AuditItem] {
        let levels = Set(facets.compactMap { if case .level(let l) = $0 { l } else { nil } })
        let calls = Set(facets.compactMap { if case .call(let c) = $0 { c } else { nil } })
        return model.report.observations
            .filter { query.isEmpty || ($0.title + " " + $0.signals.joined(separator: " ") + " " + ($0.path?.path ?? "")).localizedCaseInsensitiveContains(query) }
            .filter { o in
                let fp = model.isDismissed(o)
                if facets.contains(.dismissed) { return fp }
                if fp { return !onlySuspicious && levels.isEmpty && calls.isEmpty }
                if !levels.isEmpty && !levels.contains(model.severity(o)) { return false }
                if !calls.isEmpty && !(model.verdicts[o.id].map { calls.contains($0.call) } ?? false) { return false }
                if levels.isEmpty && calls.isEmpty && onlySuspicious {
                    return model.severity(o) > .none || model.verdicts[o.id]?.call == .needsValidation
                }
                return true
            }
            .sorted { (model.severity($0), $1.title) > (model.severity($1), $0.title) }
    }

    /// Order finding sections by their highest visible severity so High-risk items appear first.
    private var orderedSections: [(kind: AuditItem.Kind, items: [AuditItem])] {
        AuditItem.Kind.allCases.compactMap { kind in
            let items = visible.filter { $0.kind == kind }
            return items.isEmpty ? nil : (kind, items)
        }.sorted { a, b in
            let maxA = a.items.map(model.severity).max() ?? .none
            let maxB = b.items.map(model.severity).max() ?? .none
            if maxA != maxB { return maxA > maxB }
            return a.kind.rawValue < b.kind.rawValue
        }
    }

    private func toggle(_ f: Facet) {
        if f == .dismissed || facets.contains(.dismissed) { facets = facets.contains(f) ? [] : [f]; return }
        if facets.contains(f) { facets.remove(f) } else { facets.insert(f) }
    }

    var body: some View {
        @Bindable var model = model
        PaneView(title: "Security Audit", status: model.status, busy: model.busy,
                 cancel: model.cancel) {
            Menu {
                Button("Run AI review now") { Task { await model.triage() } }
                    .disabled(model.busy || model.report.observations.isEmpty)
                Divider()
                Toggle("AI review after scan (\(model.provider.title))", isOn: $model.triageAfterScan)
            } label: {
                ActionLabel("Ask AI", symbol: "sparkle")
            }
            .buttonStyle(.ghost).fixedSize()
            .help("Send redacted flagged items to \(model.provider.title) for triage")

            if !model.auditRuns.isEmpty {
                Button {
                    model.refreshHistory()
                    showHistory = true
                } label: { ActionLabel("History (\(model.auditRuns.count))", symbol: "clock.arrow.circlepath") }
                .buttonStyle(.ghost)
                .help("View saved audit runs and review decisions in local SQLite history")
            }
            if !model.report.observations.isEmpty {
                Button {
                    copyText(model.markdownReport())
                    message = "Copied redacted Markdown audit report to clipboard."
                } label: { ActionLabel("Copy Report", symbol: "doc.on.doc") }
                .buttonStyle(.ghost)
            }
            if !model.scanning {
                Button { Task { await model.run() } } label: { ActionLabel("Run audit", key: "⌘R") }
                    .buttonStyle(.primary).keyboardShortcut("r").disabled(model.busy)
            }
        } content: {
            CardColumn {
                if let message { Callout(symbol: "info.circle", text: message, tint: Theme.blue, actionTitle: "Dismiss") { self.message = nil } }
                if model.lastScan == nil && model.report.observations.isEmpty && !model.scanning {
                    EmptyState(symbol: "shield.lefthalf.filled", title: "No audit yet",
                               message: "A read-only sweep for persistence, unsigned processes, HTTPS interception, remote-access tools, and browser or system extensions.",
                               artwork: .security) {
                        Button { Task { await model.run() } } label: { ActionLabel("Run audit", key: "⌘R") }.buttonStyle(.primary)
                    }
                } else {
                    summary
                    if !model.auditRuns.isEmpty {
                Button {
                    model.refreshHistory()
                    showHistory = true
                } label: { ActionLabel("History (\(model.auditRuns.count))", symbol: "clock.arrow.circlepath") }
                .buttonStyle(.ghost)
                .help("View saved audit runs and review decisions in local SQLite history")
            }
            if !model.report.observations.isEmpty {
                        HStack(spacing: 10) {
                            SearchField(text: $query, prompt: "Filter findings, signals or paths…")
                            OptionToggle(title: "Suspicious only", isOn: $onlySuspicious).disabled(!facets.isEmpty)
                        }
                    }
                    if visible.isEmpty {
                        EmptyState(symbol: "line.3.horizontal.decrease", title: "Nothing matches",
                                   message: "No items match the selected filters.") {
                            Button { facets = []; query = ""; onlySuspicious = false } label: { ActionLabel("Clear filters") }.buttonStyle(.ghost)
                        }
                    } else {
                        Card(nil) {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(Array(orderedSections.enumerated()), id: \.element.kind) { idx, section in
                                    if idx > 0 { Hairline() }
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Image(systemName: section.kind.symbol).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                                            Text(section.kind.rawValue).font(Theme.label).foregroundStyle(Theme.secondary).textCase(.uppercase)
                                            Text("(\(section.items.count))").font(Theme.label).foregroundStyle(Theme.tertiary)
                                        }
                                        CardRows {
                                            ForEach(section.items) { row($0) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if !model.report.notes.isEmpty {
                        Card("Not covered", symbol: "info.circle") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(model.report.notes, id: \.self) { note in
                                    HStack(spacing: 8) {
                                        Text(note).font(Theme.small).foregroundStyle(Theme.secondary).textSelection(.enabled)
                                        Spacer(minLength: 8)
                                        ForEach(["sudo profiles show", "sudo sfltool dumpbtm"].filter { note.contains($0) }, id: \.self) { command in
                                            Button("Copy command", systemImage: "doc.on.doc") { copyText(command) }
                                                .buttonStyle(.ghost).help(command)
                                        }
                                        if note.localizedCaseInsensitiveContains("Full Disk Access") {
                                            Button("Open Settings", action: openFullDiskAccessSettings).buttonStyle(.ghost)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: removing) { r in
            RemovalSheet(plan: r.plan) { selected in
                confirming = nil
                Task { message = await model.remove(r.item, plan: r.plan, selected: selected) }
            } cancel: { confirming = nil }
        }
        .confirmationDialog("Move \(trashTarget?.path?.lastPathComponent ?? "") to the Trash?", isPresented: dialog(trashTarget != nil)) {
            Button("Move to Trash", role: .destructive) {
                if let target = trashTarget { Task { message = await model.trash(target) } }
                confirming = nil
            }
        } message: {
            Text("It stays in the Trash until you empty it. Already-running copies keep running until you log out or quit them.")
        }
        .confirmationDialog("Send SIGTERM to \(quitTarget?.title ?? "") (pid \(quitTarget?.pid ?? 0))?", isPresented: dialog(quitTarget != nil)) {
            Button("Quit process", role: .destructive) { if let t = quitTarget { model.quit(t) }; confirming = nil }
        }
        .sheet(isPresented: $showHistory) {
            AuditHistorySheet(runs: model.auditRuns) { showHistory = false }
        }
    }

    /// Clearly separated Severity and AI assessment counter groups (overlapping dimensions, never additive).
    private var summary: some View {
        let live = model.report.observations.filter { !model.isDismissed($0) }
        let levels = live.map(model.severity)
        let calls = live.compactMap { model.verdicts[$0.id]?.call }
        let fp = model.report.observations.count - live.count
        return Card(nil) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Severity").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                    HStack(spacing: 4) {
                        stat("High", levels.filter { $0 == .high }.count, Theme.red, .level(.high))
                        stat("Medium", levels.filter { $0 == .medium }.count, Theme.orange, .level(.medium))
                        stat("Low", levels.filter { $0 == .low }.count, Theme.yellow, .level(.low))
                    }
                    .padding(.leading, -9)
                }
                Divider().frame(height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI assessment").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                    HStack(spacing: 4) {
                        stat("Suspicious", calls.filter { $0 == .confirmed }.count, Theme.red, .call(.confirmed))
                        stat("To check", calls.filter { $0 == .needsValidation }.count, Theme.orange, .call(.needsValidation))
                        stat("Benign", calls.filter { $0 == .benign }.count, Theme.green, .call(.benign))
                    }
                    .padding(.leading, -9)
                }
                if fp > 0 {
                    Divider().frame(height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dismissed").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                        stat("False pos.", fp, Theme.secondary, .dismissed).padding(.leading, -9)
                    }
                }
                Spacer(minLength: 0)
                if !facets.isEmpty { Button("Show all") { facets = [] }.buttonStyle(.link).font(Theme.small) }
            }
        }
    }

    private func stat(_ label: String, _ count: Int, _ tint: Color, _ facet: Facet) -> some View {
        StatTile(label: label, count: count, color: tint, isOn: facets.contains(facet)) { toggle(facet) }
    }

    private func row(_ o: AuditItem) -> some View {
        let verdict = model.verdicts[o.id]
        let open = expanded.contains(o.id)
        let fp = model.isDismissed(o)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Motion.disclosure) {
                    if open { expanded.remove(o.id) } else { expanded.insert(o.id) }
                }
            } label: {
                Row(selected: open) {
                    Pill(text: model.severity(o).label, tint: Theme.risk(model.severity(o))).frame(width: 72, alignment: .leading)
                    Text(o.title).fontWeight(.medium).lineLimit(1).foregroundStyle(fp ? Theme.secondary : Theme.text)
                    if model.isNewFinding(o) {
                        Pill(text: "New", tint: Theme.blue, dot: false)
                    }
                    Text(verdict?.rationale ?? o.signals.joined(separator: " · "))
                        .font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    if fp {
                        Pill(text: "False positive", tint: Theme.tertiary, dot: false)
                    } else if let verdict {
                        Pill(text: verdict.call.label, tint: verdict.call == .confirmed ? Theme.red : verdict.call == .benign ? Theme.green : Theme.orange)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Collapse finding details" : "Expand finding details")
            if open {
                detail(o, verdict)
                    .padding(.leading, 82).padding(.trailing, 10).padding(.vertical, 8)
            }
        }
        .contextMenu { actions(o) }
    }

    @ViewBuilder
    private func detail(_ o: AuditItem, _ verdict: AuditVerdict?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(o.evidence, id: \.self) { Text($0).monoSecondary().lineLimit(2).truncationMode(.middle).textSelection(.enabled) }
            }
            if !o.signals.isEmpty {
                Text(o.signals.joined(separator: " · ")).font(Theme.small).foregroundStyle(Theme.orange)
            }
            if let verdict {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                        Text(model.isCachedVerdict(o) ? "AI assessment (cached from history)" : "AI assessment")
                            .font(Theme.label).foregroundStyle(Theme.secondary)
                        if !verdict.atRisk.isEmpty, verdict.call != .benign {
                            Text("· at risk: \(verdict.atRisk)").font(Theme.label).foregroundStyle(Theme.secondary)
                        }
                    }
                    Text(verdict.rationale).font(Theme.body).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    Text("→ \(verdict.action)").font(Theme.body).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            if let hint = remediationHint(for: o, severity: model.severity(o)) {
                Text(hint).font(Theme.small).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                if o.id == "posture:firewall" || o.id == "posture:stealth", model.severity(o) > .none {
                    Button {
                        Task {
                            await network.applyAppFirewall(enabled: true, stealth: true)
                            message = network.filterMessage
                        }
                    } label: { ActionLabel("Enable Firewall & Stealth", symbol: "lock.shield") }
                    .buttonStyle(.ghost).disabled(network.filterBusy)
                }
                if let settingsURL = settingsDeepLink(for: o) {
                    Button { NSWorkspace.shared.open(settingsURL) } label: { ActionLabel("Open Settings", symbol: "gearshape") }
                        .buttonStyle(.ghost)
                }
                if let url = o.path { Button { revealInFinder(url) } label: { ActionLabel("Reveal", symbol: "folder") }.buttonStyle(.ghost) }
                if o.kind == .persistence, let url = o.path, url.pathExtension == "plist" {
                    Button { startRemoval(o) } label: { ActionLabel("Remove…", symbol: "trash") }.buttonStyle(.ghost).disabled(model.busy)
                }
                if let pid = o.pid, [.process, .network, .agentDefense].contains(o.kind) {
                    Button { confirming = .quit(o) } label: { ActionLabel("Quit \(pid)", symbol: "xmark.octagon") }.buttonStyle(.ghost)
                }
                Button { copy(o) } label: { ActionLabel("Copy", symbol: "doc.on.doc") }.buttonStyle(.ghost)
                Spacer()
                falsePositiveButton(o)
            }
        }
    }

    private func falsePositiveButton(_ o: AuditItem) -> some View {
        let fp = model.isDismissed(o)
        return Button { model.setDismissed(o, !fp) } label: {
            ActionLabel(fp ? "Restore" : "Mark false positive", symbol: fp ? "arrow.uturn.backward" : "hand.thumbsup")
        }
        .buttonStyle(.ghost)
        .help(fp ? "Count this item again and send it to the AI on the next triage."
                 : "Expected on this Mac. It drops to OK, stays hidden, and isn't sent to the AI again.")
    }

    @ViewBuilder
    private func actions(_ o: AuditItem) -> some View {
        if let url = o.path { Button("Reveal in Finder") { revealInFinder(url) } }
        Button("Copy evidence") { copy(o) }
        Button(model.isDismissed(o) ? "Restore (not a false positive)" : "Mark as false positive") { model.setDismissed(o, !model.isDismissed(o)) }
        if o.kind == .persistence, let url = o.path, url.pathExtension == "plist" {
            Divider()
            Button("Remove launch item and what it installed…", role: .destructive) { startRemoval(o) }
        }
        if let pid = o.pid, [.process, .network, .agentDefense].contains(o.kind) {
            Button("Quit process \(pid)…", role: .destructive) { confirming = .quit(o) }
        }
    }

    private func remediationHint(for o: AuditItem, severity: RiskLevel) -> String? {
        guard severity >= .medium else { return nil }
        switch o.kind {
        case .browser:
            if o.id.hasPrefix("browser:nativehost:") {
                return "Tip: Native messaging hosts bridge browser extensions directly to local executables. Remove the JSON manifest if you don't recognize the target binary."
            }
            return "Tip: If unexpected, remove this extension in the browser and revoke active sessions / OAuth tokens."
        case .agentDefense:
            if o.id.hasPrefix("agent:ssh:") || o.id.hasPrefix("agent:aws:") || o.id.hasPrefix("agent:plaintext:") || o.id.hasPrefix("agent:kube:") || o.id.hasPrefix("agent:docker:") {
                return "Tip: Tighten permissions (`chmod 600`), add passphrases to SSH keys, and prefer short-lived SSO or macOS Keychain credentials over static tokens on disk."
            }
            if o.id.hasPrefix("agent:mcp:") {
                return "Tip: Pin trusted MCP server packages, avoid raw shell wrappers or unencrypted remote HTTP endpoints, and verify the binary."
            }
            if o.id.hasPrefix("agent:browser-debug:") || o.id.hasPrefix("agent:exposed-port:") {
                return "Tip: Bind local dev/AI/CDP ports to 127.0.0.1 only and restart browsers without --remote-debugging-port when not actively debugging."
            }
            return nil
        default:
            return nil
        }
    }

    private func copy(_ o: AuditItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(([o.title] + o.evidence + o.signals).joined(separator: "\n"), forType: .string)
    }

    private func settingsDeepLink(for o: AuditItem) -> URL? {
        switch o.id {
        case "posture:filevault":
            URL(string: "x-apple.systempreferences:com.apple.preference.security?FDE")
        case "posture:firewall", "posture:stealth":
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Firewall")
        case "posture:com.openssh.sshd", "posture:com.apple.screensharing":
            URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")
        case "interception:proxy", "interception:dns":
            URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")
        case "interception:profiles", "interception:mdm":
            URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")
        default:
            nil
        }
    }
}

extension AuditVerdict.Call {
    var label: String {
        switch self {
        case .confirmed: "Suspicious"
        case .needsValidation: "Check"
        case .benign: "Benign"
        }
    }
}

/// Confirms a full removal: what gets stopped, what goes to the Trash, and whether macOS will ask for a password.
struct RemovalRequest: Identifiable {
    var id: String { item.id }
    let item: AuditItem
    let plan: RemovalPlan
}

struct RemovalSheet: View {
    let plan: RemovalPlan
    let confirm: (Set<String>) -> Void
    let cancel: () -> Void
    @State private var selected: Set<String>

    init(plan: RemovalPlan, confirm: @escaping (Set<String>) -> Void, cancel: @escaping () -> Void) {
        self.plan = plan
        self.confirm = confirm
        self.cancel = cancel
        _selected = State(initialValue: Set(plan.targets.filter(\.selected).map(\.id)))
    }

    private var needsAdmin: Bool {
        !plan.plist.path.hasPrefix(FS.home.path) || plan.targets.contains { selected.contains($0.id) && $0.needsAdmin }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Remove \(plan.label)").font(Theme.title).foregroundStyle(Theme.text)
                Text("Stops it now and moves these to the Trash. Nothing is deleted until you empty the Trash.")
                    .font(Theme.small).foregroundStyle(Theme.secondary)
            }
            .padding(16)
            Hairline()
            VStack(alignment: .leading, spacing: 0) {
                if let hook = plan.preflight {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle").font(.system(size: 12)).foregroundStyle(Theme.green).frame(width: 14)
                        Text("First: \(hook.why)").font(Theme.body).foregroundStyle(Theme.text)
                        if let program = plan.program {
                            Text("runs \(FS.tildePath(URL(filePath: program))) \(hook.args.joined(separator: " "))")
                                .font(Theme.mono).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .padding(.horizontal, 16).frame(height: 34)
                }
                if let program = plan.program {
                    HStack(spacing: 10) {
                        Image(systemName: "stop.circle").font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 14)
                        Text("Stops processes running \(FS.tildePath(URL(filePath: program)))").font(Theme.body).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 16).frame(height: 34)
                }
                ForEach(plan.targets) { t in
                    let binding = Binding(get: { selected.contains(t.id) }, set: { if $0 { selected.insert(t.id) } else { selected.remove(t.id) } })
                    HStack(spacing: 10) {
                        CheckBox("Remove \(FS.tildePath(t.url))", isOn: binding, disabled: t.url == plan.plist)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(FS.tildePath(t.url)).font(Theme.mono).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                            Text(t.why + (t.needsAdmin ? " · needs admin" : "")).font(Theme.small).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                }
            }
            .padding(.vertical, 6)
            Hairline()
            HStack {
                if needsAdmin {
                    Label("macOS will ask for your password", systemImage: "lock").font(Theme.small).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button { confirm(selected) } label: { ActionLabel("Remove \(selected.count)") }.buttonStyle(.danger)
            }
            .padding(12)
        }
        .frame(width: 520)
    }
}

private struct AuditHistorySheet: View {
    let runs: [StateStore.AuditRunSummary]
    let close: () -> Void
    @State private var decisions: [StateStore.ReviewDecision] = StateStore.shared.allReviewDecisions(limit: 40)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Audit & Review History").font(Theme.title).foregroundStyle(Theme.text)
                    Text("Stored locally in SQLite so rescans diff against prior baselines and reuse unchanged AI verdicts.")
                        .font(Theme.small).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Past Audit Runs (\(runs.count))").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                        if runs.isEmpty {
                            Text("No audit runs saved yet.").font(Theme.small).foregroundStyle(Theme.secondary)
                        } else {
                            ForEach(runs) { run in
                                HStack(spacing: 10) {
                                    Text(run.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(Theme.mono).foregroundStyle(Theme.text)
                                    Spacer()
                                    Text("\(run.totalCount) total").font(Theme.small).foregroundStyle(Theme.secondary)
                                    if run.highCount > 0 { Pill(text: "\(run.highCount) high", tint: Theme.red) }
                                    if run.mediumCount > 0 { Pill(text: "\(run.mediumCount) med", tint: Theme.orange) }
                                    if run.highCount == 0 && run.mediumCount == 0 { Pill(text: "clear", tint: Theme.green) }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    Hairline()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Saved Review Decisions (\(decisions.count))").font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                        if decisions.isEmpty {
                            Text("No review decisions saved yet.").font(Theme.small).foregroundStyle(Theme.secondary)
                        } else {
                            ForEach(decisions) { d in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Pill(text: d.decision, tint: d.decision == "confirmed" ? Theme.red : d.decision == "benign" || d.decision == "reviewed" || d.decision == "false_positive" ? Theme.green : Theme.orange, dot: false)
                                        Text(d.title).font(Theme.small).fontWeight(.medium).lineLimit(1)
                                        Spacer()
                                        Text(d.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(Theme.mono).foregroundStyle(Theme.tertiary)
                                    }
                                    if let r = d.rationale, !r.isEmpty {
                                        Text(r).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 600, height: 460)
    }
}
