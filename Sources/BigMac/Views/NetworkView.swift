import SwiftUI

struct NetworkView: View {
    enum Scope: String, CaseIterable, Identifiable {
        case outbound = "Outbound"
        case listening = "Listening"
        case closed = "Closed"
        var id: String { rawValue }
    }

    enum SortKey: String, CaseIterable, Identifiable {
        case risk = "Risk"
        case process = "Process"
        case remote = "Remote"
        case signer = "Signer"
        var id: String { rawValue }
    }

    struct ProcessGroup: Identifiable {
        var id: String { key }
        let key: String
        let name: String
        let exePath: String?
        let signer: Signer
        let rows: [ConnectionRow]
        var maxLevel: RiskLevel { rows.map(\.level).max() ?? .none }
        var totalSockets: Int { rows.reduce(0) { $0 + $1.count } }
    }

    @Environment(NetworkModel.self) private var model
    @Environment(JevSettings.self) private var jev
    @Environment(AdBlockModel.self) private var adBlock
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scope: Scope = .outbound
    @State private var sortKey: SortKey = .risk
    @State private var sortAscending = false
    @State private var groupByProcess = false
    @State private var showFirewallSettings = false
    @State private var killTarget: ConnectionRow?
    @State private var blockTarget: String?
    @State private var unblockTarget: String?
    @State private var manualBlockIP = ""
    @State private var blockInputError = false
    @State private var onlyFlagged = false
    @State private var levels: Set<RiskLevel> = []
    @State private var onlyTrusted = false
    @State private var showAll = false
    @State private var query = ""
    @State private var expanded: Set<String> = []
    private let pageSize = 100

    private var scopedRows: [ConnectionRow] {
        switch scope {
        case .outbound: model.rows.filter { !$0.connection.isListening }
        case .listening: model.rows.filter { $0.connection.isListening }
        case .closed: model.recentClosed.map(\.row)
        }
    }

    private var rows: [ConnectionRow] {
        let filtered = scopedRows.filter { row in
            let matchesQuery = query.isEmpty || [displayName(row), row.connection.remote, row.connection.local,
                row.hostname ?? "", row.exePath ?? "", row.signer.label, String(row.connection.pid)]
                .joined(separator: " ").localizedCaseInsensitiveContains(query)
            let matchesRisk = onlyTrusted ? row.trusted : !levels.isEmpty ? levels.contains(row.level)
                : !onlyFlagged || row.level >= .medium || (model.jev[row.jevKey]?.value ?? 0) >= 0.5
            return matchesQuery && matchesRisk
        }
        return filtered.sorted { a, b in
            let ordered: Bool
            switch sortKey {
            case .risk:
                if a.level != b.level { ordered = a.level > b.level }
                else {
                    let ja = model.jev[a.jevKey]?.value ?? 0, jb = model.jev[b.jevKey]?.value ?? 0
                    ordered = ja != jb ? ja > jb : displayName(a).localizedCaseInsensitiveCompare(displayName(b)) == .orderedAscending
                }
            case .process:
                let cmp = displayName(a).localizedCaseInsensitiveCompare(displayName(b))
                ordered = cmp == .orderedSame ? a.level > b.level : cmp == .orderedAscending
            case .remote:
                let ra = a.connection.isListening ? a.connection.local : (a.hostname ?? a.connection.remote)
                let rb = b.connection.isListening ? b.connection.local : (b.hostname ?? b.connection.remote)
                ordered = ra.localizedCaseInsensitiveCompare(rb) == .orderedAscending
            case .signer:
                ordered = a.signer.label.localizedCaseInsensitiveCompare(b.signer.label) == .orderedAscending
            }
            return sortAscending ? !ordered : ordered
        }
    }

    private var groupedProcesses: [ProcessGroup] {
        var buckets: [String: [ConnectionRow]] = [:]
        for r in rows {
            let key = r.exePath ?? "\(r.connection.command)#\(r.connection.pid)"
            buckets[key, default: []].append(r)
        }
        return buckets.map { key, items in
            let first = items[0]
            return ProcessGroup(key: key, name: displayName(first), exePath: first.exePath, signer: first.signer, rows: items)
        }.sorted { a, b in
            if a.maxLevel != b.maxLevel { return a.maxLevel > b.maxLevel }
            return a.totalSockets > b.totalSockets
        }
    }

    private func toggleSort(_ key: SortKey) {
        if sortKey == key {
            sortAscending.toggle()
        } else {
            sortKey = key
            sortAscending = (key == .process || key == .remote || key == .signer)
        }
    }

    /// Compact firewall status row — expands settings on demand so the connection table starts above the fold.
    private var firewallStrip: some View {
        let p = model.posture
        let fwOn = p.firewallEnabled == true
        let stealthOn = p.stealthMode == true
        let fwText = p.firewallEnabled == nil ? "Unknown" : fwOn ? "On" : "Off"
        let stealthText = p.stealthMode == nil ? "Unknown" : stealthOn ? "On" : "Off"
        return Card(nil) {
            HStack(spacing: 10) {
                StatusGlyph(symbol: fwOn && stealthOn ? "checkmark.shield.fill" : "shield.lefthalf.filled",
                            tint: p.firewallEnabled == nil ? Theme.secondary : (fwOn && stealthOn ? Theme.green : Theme.orange),
                            size: 15)
                Text("Firewall: \(fwText) · Stealth: \(stealthText) · Scrub: \(p.scrubEnabled ? "On" : "Off") · Blocked IPs: \(p.blockedIPs.count)")
                    .font(Theme.small).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 8)
                if model.filterBusy { ScanSweepBadge(tint: Theme.secondary, size: 13) }
                if p.firewallEnabled == false || p.stealthMode == false {
                    Button("Enable Firewall & Stealth") {
                        Task { await model.applyAppFirewall(enabled: true, stealth: true) }
                    }
                    .buttonStyle(.ghost).disabled(model.filterBusy)
                }
                Button(showFirewallSettings ? "Hide settings" : "Firewall settings") {
                    withAnimation(reduceMotion ? nil : Motion.disclosure) { showFirewallSettings.toggle() }
                }
                .buttonStyle(.ghost)
            }
            if showFirewallSettings {
                Hairline()
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        Fact("Application Firewall", fwText)
                        Fact("Stealth Mode", stealthOn ? "On (drops scans)" : stealthText)
                        Fact("Packet Scrub (pf)", p.scrubEnabled ? "Active" : "Off")
                        Spacer(minLength: 0)
                        Button(p.scrubEnabled ? "Disable Scrub" : "Enable Scrub") {
                            Task { await model.setPacketScrub(!p.scrubEnabled) }
                        }
                        .buttonStyle(.ghost).disabled(model.filterBusy)
                    }
                    HStack(spacing: 8) {
                        InlineTextField(text: $manualBlockIP, prompt: "Block IP or CIDR in pf (e.g. 203.0.113.45 or 198.51.100.0/24)", onSubmit: submitManualBlock)
                            .onChange(of: manualBlockIP) { blockInputError = false }
                        Button("Block IP…", action: submitManualBlock)
                            .buttonStyle(.ghost).disabled(manualBlockIP.trimmed.isEmpty || model.filterBusy)
                    }
                    if blockInputError {
                        Text("Enter a valid non-loopback IPv4, IPv6, or CIDR range (prefix /8–/32 for IPv4, /16–/128 for IPv6).")
                            .font(Theme.small).foregroundStyle(Theme.red)
                    }
                    if !p.blockedIPs.isEmpty {
                        FlowLayout(spacing: 6) {
                            ForEach(p.blockedIPs, id: \.self) { ip in
                                HStack(spacing: 4) {
                                    Text(ip).font(Theme.mono)
                                    Button { unblockTarget = ip } label: {
                                        Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                                            .frame(width: 18, height: 18)
                                    }
                                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                                    .accessibilityLabel("Unblock \(ip)")
                                    .help("Remove \(ip) from pf blocklist")
                                }
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Theme.red.opacity(0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                        }
                    }
                    if !model.blockHistory.isEmpty {
                        Hairline()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Recent Blocking & Firewall History (\(model.blockHistory.count))")
                                .font(Theme.label).foregroundStyle(Theme.tertiary).textCase(.uppercase)
                            ForEach(model.blockHistory.prefix(8)) { ev in
                                HStack(spacing: 6) {
                                    Circle().fill(ev.succeeded ? Theme.green : Theme.red).frame(width: 5, height: 5)
                                    Text(ev.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(Theme.mono).foregroundStyle(Theme.tertiary)
                                    Text("\(ev.action) \(ev.target)")
                                        .font(Theme.small).foregroundStyle(Theme.text).lineLimit(1)
                                    if let detail = ev.detail, !detail.isEmpty {
                                        Text("· \(detail)").font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func submitManualBlock() {
        let trimmed = manualBlockIP.trimmed
        guard TrafficFilter.isValidBlockTarget(trimmed) else { blockInputError = true; return }
        blockTarget = trimmed
    }

    private func displayName(_ row: ConnectionRow) -> String {
        let cmd = row.connection.command
        guard cmd.first?.isNumber == true, cmd.allSatisfy({ $0.isNumber || $0 == "." }), let path = row.exePath else { return cmd }
        let generic: Set = ["versions", "version", "bin", "MacOS", "Contents", "current", "latest"]
        let app = URL(filePath: path).deletingLastPathComponent().pathComponents.reversed().first { !generic.contains($0) }
        return app.map { "\($0) \(cmd)" } ?? cmd
    }

    var body: some View {
        @Bindable var model = model
        PaneView(title: "Network", status: model.status, busy: model.mode == .snapshot) {
            if let client = jev.client {
                Button { Task { await model.askJev(client) } } label: { ActionLabel("Ask Jev", symbol: "brain") }
                    .buttonStyle(.ghost).disabled(model.rows.isEmpty)
            }
            Button { Task { await model.refresh() } } label: { ActionLabel("Snapshot", key: "⌘R") }
                .buttonStyle(.ghost).keyboardShortcut("r").disabled(model.busy)
            Menu {
                ForEach([2.0, 5.0, 10.0], id: \.self) { sec in
                    Button { model.interval = sec } label: {
                        if model.interval == sec { Label("\(Int(sec))s interval", systemImage: "checkmark") }
                        else { Text("\(Int(sec))s interval") }
                    }
                }
                if jev.client != nil {
                    Divider()
                    Toggle("Auto-Jev new endpoints", isOn: $model.autoJev)
                }
            } label: {
                ActionLabel("\(Int(model.interval))s", symbol: "clock")
            }
            .buttonStyle(.ghost).fixedSize()
            .help("Watch polling interval")
            Button { model.running ? model.stop() : model.start(jev: jev) } label: {
                ActionLabel(model.running ? "Stop" : "Watch", symbol: model.running ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.primary)
        } content: {
            CardColumn {
                if let msg = model.filterMessage {
                    Callout(symbol: "shield", text: msg, tint: Theme.blue, actionTitle: "Dismiss") { model.filterMessage = nil }
                }
                if !model.postureDrifts.isEmpty {
                    let driftSummary = model.postureDrifts.map(\.summary).joined(separator: " ")
                    let hasPFDrift = model.postureDrifts.contains { $0.kind.hasPrefix("pf.") }
                    Callout(
                        symbol: "exclamationmark.shield",
                        text: driftSummary,
                        tint: Theme.orange,
                        actionTitle: hasPFDrift ? "Re-apply pf rules" : "Accept current",
                        dismiss: { model.acceptCurrentPostureAsBaseline() },
                        action: {
                            if hasPFDrift {
                                Task { await model.reapplySavedBlockRules() }
                            } else {
                                model.acceptCurrentPostureAsBaseline()
                            }
                        }
                    )
                }
                firewallStrip
                if model.rows.isEmpty {
                    EmptyState(symbol: "point.3.connected.trianglepath.dotted", title: "No reading yet",
                               message: "Snapshot lists outbound and listening sockets via Darwin libproc. Watch tracks live changes and keeps recently closed connections.",
                               artwork: .network) {
                        Button { Task { await model.refresh() } } label: { ActionLabel("Snapshot", key: "⌘R") }.buttonStyle(.primary)
                    }
                } else {
                    filterAndCountsBar
                    Card(nil) {
                        CardRows {
                            tableHeader
                            if rows.isEmpty {
                                Text(scope == .closed && model.recentClosed.isEmpty
                                     ? "No closed connections recorded yet. Start Watch to capture short-lived connections."
                                     : "Nothing matches these filters.")
                                    .font(Theme.small).foregroundStyle(Theme.secondary).padding(10)
                            } else if groupByProcess {
                                ForEach(groupedProcesses) { processGroupRow($0) }
                            } else {
                                let shown = showAll ? rows : Array(rows.prefix(pageSize))
                                ForEach(shown) { row($0) }
                                if rows.count > shown.count {
                                    ShowMore(hidden: rows.count - shown.count) { showAll = true }.padding(.horizontal, 10)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { if !adBlock.demo { await model.refreshPosture() } }
        .confirmationDialog("Send SIGTERM to \(killTarget?.connection.command ?? "") (pid \(killTarget?.connection.pid ?? 0))?",
                            isPresented: Binding(get: { killTarget != nil }, set: { if !$0 { killTarget = nil } })) {
            Button("Quit process", role: .destructive) { if let t = killTarget { model.kill(t) }; killTarget = nil }
        }
        .confirmationDialog("Block \(blockTarget ?? "") in macOS Packet Filter (pf)?",
                            isPresented: Binding(get: { blockTarget != nil }, set: { if !$0 { blockTarget = nil } })) {
            Button("Block IP", role: .destructive) {
                if let ip = blockTarget {
                    manualBlockIP = ""
                    Task { await model.blockRemoteIP(ip) }
                }
                blockTarget = nil
            }
        } message: {
            Text("Drops all inbound and outbound traffic to \(blockTarget ?? "") in BigMac's pf anchor. macOS will ask for your password.")
        }
        .confirmationDialog("Unblock \(unblockTarget ?? "")?",
                            isPresented: Binding(get: { unblockTarget != nil }, set: { if !$0 { unblockTarget = nil } })) {
            Button("Unblock IP") {
                if let ip = unblockTarget { Task { await model.unblockRemoteIP(ip) } }
                unblockTarget = nil
            }
        } message: {
            Text("Removes \(unblockTarget ?? "") from BigMac's pf blocklist. macOS will ask for your password.")
        }
    }

    private var filterAndCountsBar: some View {
        let outCount = model.rows.filter { !$0.connection.isListening }.count
        let lisCount = model.rows.count - outCount
        let base = scopedRows
        let count = { (l: RiskLevel) in base.filter { $0.level == l }.count }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Scope", selection: $scope) {
                    Text("Outbound (\(outCount))").tag(Scope.outbound)
                    Text("Listening (\(lisCount))").tag(Scope.listening)
                    Text("Closed (\(model.recentClosed.count))").tag(Scope.closed)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                SearchField(text: $query, prompt: "Filter by process, hostname, IP, port or signer…")
                OptionToggle(title: "Group by process", isOn: $groupByProcess)
                OptionToggle(title: "Flagged only", isOn: $onlyFlagged).disabled(!levels.isEmpty || onlyTrusted)
            }
            HStack(spacing: 6) {
                ForEach([RiskLevel.high, .medium, .low, .none], id: \.self) { l in
                    StatTile(label: l.label, count: count(l), color: Theme.risk(l), isOn: levels.contains(l)) {
                        onlyTrusted = false
                        if levels.contains(l) { levels.remove(l) } else { levels.insert(l) }
                    }
                }
                if !levels.isEmpty || onlyTrusted {
                    Button("Show all") { levels = []; onlyTrusted = false }.buttonStyle(.link).font(Theme.small)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var tableHeader: some View {
        HStack(spacing: 10) {
            sortHeader("Risk", key: .risk).frame(width: 78, alignment: .leading)
            sortHeader("Process", key: .process).frame(maxWidth: .infinity, alignment: .leading)
            sortHeader(scope == .listening ? "Bound" : "Remote", key: .remote).frame(width: 220, alignment: .leading)
            sortHeader("Signer", key: .signer).frame(width: 150, alignment: .leading)
            Color.clear.frame(width: 12)
        }
        .padding(.horizontal, 10).padding(.bottom, 5)
    }

    private func sortHeader(_ title: String, key: SortKey) -> some View {
        Button { toggleSort(key) } label: {
            HStack(spacing: 4) {
                Text(title)
                if sortKey == key {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .font(Theme.label)
            .foregroundStyle(sortKey == key ? Theme.text : Theme.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func processGroupRow(_ group: ProcessGroup) -> some View {
        let key = "grp:\(group.key)"
        let open = expanded.contains(key)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Motion.disclosure) {
                    if open { expanded.remove(key) } else { expanded.insert(key) }
                }
            } label: {
                Row(selected: open) {
                    riskCell(group.maxLevel).frame(width: 78, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text("\(group.rows.count) endpoint(s) · \(group.totalSockets) socket(s)")
                            .font(Theme.small).foregroundStyle(Theme.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(group.rows.first.map { $0.hostname ?? ($0.connection.isListening ? $0.connection.local : $0.connection.remote) } ?? "")
                        .font(Theme.mono).lineLimit(1).truncationMode(.middle).frame(width: 220, alignment: .leading)
                    Text(group.signer.label).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                        .frame(width: 150, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiary).frame(width: 12)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(group.rows) { row($0) }
                }
                .padding(.leading, 16)
            }
        }
    }

    @ViewBuilder
    private func riskCell(_ level: RiskLevel) -> some View {
        if level == .none {
            Text("OK").font(Theme.label).foregroundStyle(Theme.tertiary)
        } else {
            Pill(text: level.label, tint: Theme.risk(level))
        }
    }

    private func row(_ row: ConnectionRow) -> some View {
        let open = expanded.contains(row.id)
        let remoteIP = row.connection.remoteHost
        let blocked = !row.connection.isListening && model.isBlocked(remoteIP)
        let canBlock = !row.connection.isListening && TrafficFilter.isValidBlockTarget(remoteIP)
        let endpointPrimary = row.connection.isListening ? row.connection.local : (row.hostname ?? row.connection.remote)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Motion.disclosure) {
                    if open { expanded.remove(row.id) } else { expanded.insert(row.id) }
                }
            } label: {
                Row(selected: open) {
                    riskCell(row.level).frame(width: 78, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(displayName(row)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Text("PID \(row.connection.pid)").font(Theme.label).foregroundStyle(Theme.tertiary)
                            if row.count > 1 { Text("×\(row.count)").font(Theme.label).foregroundStyle(Theme.secondary) }
                            if row.connection.isListening {
                                Text(row.connection.isExposedListener ? "LISTEN (all)" : "LISTEN (local)")
                                    .font(Theme.label)
                                    .foregroundStyle(row.connection.isExposedListener ? Theme.orange : Theme.secondary)
                            }
                            if blocked { Text("Blocked").font(Theme.label).foregroundStyle(Theme.red) }
                            if row.trusted { Text("Trusted").font(Theme.label).foregroundStyle(Theme.green) }
                            else if model.isNew(row) { Text("New").font(Theme.label).foregroundStyle(Theme.blue) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(endpointPrimary).font(row.hostname != nil && !row.connection.isListening ? Theme.small : Theme.mono)
                            .lineLimit(1).truncationMode(.middle)
                        if let host = row.hostname, !row.connection.isListening, host != row.connection.remote {
                            Text(row.connection.remote).font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(width: 220, alignment: .leading)
                    .help(row.connection.isListening ? row.connection.local : "\(row.hostname ?? "") \(row.connection.remote)".trimmed)
                    Text(row.signer.label).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                        .frame(width: 150, alignment: .leading).help(row.signer.label)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiary).frame(width: 12)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Collapse connection details" : "Expand connection details")
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.exePath ?? "Executable path unavailable").font(Theme.mono).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(row.signer.label) · \(row.connection.proto) · \(row.connection.state) · \(row.count) socket(s)")
                        .font(Theme.small).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    Text(row.connection.isListening ? "Listening on \(row.connection.local)" : "\(row.connection.local) → \(row.connection.remote)")
                        .font(Theme.mono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let host = row.hostname {
                        Text("Reverse DNS: \(host)").font(Theme.small).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    }
                    if let verdict = model.jev[row.jevKey] {
                        Text("Jev risk estimate: \(Int(verdict.value * 100))% (optional AI judgment)").font(Theme.small)
                    }
                    if row.signals.isEmpty { Text("No risk signals in this snapshot.").font(Theme.small).foregroundStyle(Theme.secondary) }
                    ForEach(row.signals, id: \.rawValue) { signal in
                        Label(signal.rawValue, systemImage: "exclamationmark.circle").font(Theme.small)
                            .foregroundStyle(Theme.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    FlowLayout {
                        if let path = row.exePath {
                            Button("Reveal binary", systemImage: "folder") { revealInFinder(URL(filePath: path)) }
                        }
                        Button("Copy address", systemImage: "doc.on.doc") {
                            copyText(row.connection.isListening ? row.connection.local : row.connection.remote)
                        }
                        if canBlock {
                            if blocked {
                                Button("Unblock \(remoteIP)…", systemImage: "shield.slash") { unblockTarget = remoteIP }
                            } else {
                                Button("Block \(remoteIP)…", systemImage: "hand.raised.fill") { blockTarget = remoteIP }
                            }
                        }
                        if row.exePath != nil {
                            Button(row.trusted ? "Stop trusting" : "Trust") { model.setTrusted(row, !row.trusted) }
                        }
                        Button("Quit process…", role: .destructive) { killTarget = row }
                    }.buttonStyle(.ghost)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .contextMenu {
            if let path = row.exePath { Button("Reveal binary in Finder") { revealInFinder(URL(filePath: path)) } }
            Button("Copy address") { copyText(row.connection.isListening ? row.connection.local : row.connection.remote) }
            if canBlock {
                Button(blocked ? "Unblock \(remoteIP) in pf…" : "Block \(remoteIP) in pf…") {
                    if blocked { unblockTarget = remoteIP } else { blockTarget = remoteIP }
                }
            }
            if row.exePath != nil {
                Button(row.trusted ? "Stop trusting this binary" : "Trust this binary (false positive)") { model.setTrusted(row, !row.trusted) }
            }
            Divider()
            Button("Quit process \(row.connection.command)…", role: .destructive) { killTarget = row }
        }
    }
}
