import AppKit
import Foundation
import Observation

// MARK: - Jev settings

@MainActor @Observable
final class JevSettings {
    /// A failed fetch keeps whatever key was already working, so the status can't claim one thing while the client does another.
    enum State {
        case notConfigured
        case fetching(previous: TypeSafeClient?)
        case connected(TypeSafeClient, source: String)
        case failed(String, previous: TypeSafeClient?)
    }
    private(set) var state = State.notConfigured

    var client: TypeSafeClient? {
        switch state {
        case .notConfigured: nil
        case .fetching(let c), .failed(_, let c): c
        case .connected(let c, _): c
        }
    }
    var status: String {
        switch state {
        case .notConfigured: "Not configured"
        case .fetching: "Fetching from AWS…"
        case .connected(_, let source): "Connected (\(source))"
        case .failed(let message, _): message
        }
    }
    var busy: Bool { if case .fetching = state { true } else { false } }

    init(useKeychain: Bool = true) {
        if let key = TypeSafeKey.resolveLocal(useKeychain: useKeychain) { connect(key, source: "local") }
    }

    func connect(_ key: String, source: String) {
        state = .connected(TypeSafeClient(apiKey: key), source: source)
    }

    func fetchFromAWS() async {
        guard !busy else { return }
        let previous = client
        state = .fetching(previous: previous)
        do {
            let key = try await Task.detached { try TypeSafeKey.fetchFromAWS() }.value
            TypeSafeKey.keychainSave(key)
            connect(key, source: "AWS \(TypeSafeKey.awsProfile) → Keychain")
        } catch {
            state = .failed(error.localizedDescription, previous: previous)
        }
    }

    func disconnect() {
        TypeSafeKey.keychainDelete()
        state = .notConfigured
    }
}

/// What a model is doing right now. One action at a time per pane: a second click while one runs is ignored,
/// so a rescan can't clear results under a running trash, or overwrite them with a half-finished pass.
enum Activity: Equatable {
    case idle, scanning, askingJev, trashing
}

// MARK: - Smart clean

@MainActor @Observable
final class JunkModel {
    var results: [JunkCategory: CategoryResult] = [:] { didSet { rebuildTotals() } }
    var selected: Set<URL> = [] { didSet { selectedBytes = selected.reduce(0) { $0 + (sizes[$1] ?? 0) } } }
    var jev: [URL: JevJudgments.Verdict] = [:]
    private(set) var activity = Activity.idle
    var status = ""
    var lastCleanedSummary: String?
    var lastError: String?

    var scanning: Bool { activity == .scanning }
    var busy: Bool { activity != .idle }

    private func begin(_ a: Activity) -> Bool {
        guard activity == .idle else { return false }
        activity = a
        return true
    }

    private(set) var allItems: [JunkItem] = []
    private(set) var totalBytes: Int64 = 0
    private(set) var selectedBytes: Int64 = 0
    var itemCount: Int { allItems.count }
    private var sizes: [URL: Int64] = [:]
    private(set) var completedCategories = 0
    let totalCategories = JunkCategory.allCases.count
    private(set) var currentCategory: JunkCategory?
    private var scanTask: Task<Void, Never>?
    private var scanToken: ScanCancellation?
    private var scanID = UUID()

    private func rebuildTotals() {
        allItems = JunkCategory.allCases.flatMap { results[$0]?.items ?? [] }
        totalBytes = allItems.reduce(0) { $0 + $1.size }
        sizes = Dictionary(allItems.map { ($0.url, $0.size) }, uniquingKeysWith: max)
        selectedBytes = selected.reduce(0) { $0 + (sizes[$1] ?? 0) }
    }
    var anyDenied: Bool { results.values.contains { $0.denied } }

    func scan(using scanner: @escaping @Sendable (JunkCategory) -> CategoryResult = { JunkScanner.scan($0) }) async {
        guard begin(.scanning) else { return }
        let id = UUID(), token = ScanCancellation()
        scanID = id
        scanToken = token
        selected = []
        jev = [:]
        results = [:]
        completedCategories = 0
        currentCategory = nil
        status = "Scanning 0 of \(totalCategories) categories…"
        let task = Task.detached {
            await ScanWork.$cancellation.withValue(token) {
                _ = await ScanWork.asyncMap(JunkCategory.allCases, workers: 4) { category in
                    let result = scanner(category)
                    guard !ScanWork.isCancelled else { return }
                    await self.accept(result, category: category, id: id)
                }
                guard !ScanWork.isCancelled else { return }
                let snapshot = await self.results
                let deduplicated = Self.droppingOverlaps(snapshot)
                await self.acceptFinal(deduplicated, id: id)
            }
        }
        scanTask = task
        await ScanWork.value(of: task, token: token)
        guard scanID == id else { return }
        scanTask = nil
        scanToken = nil
        activity = .idle
        currentCategory = nil
        guard !token.isCancelled, !Task.isCancelled else { results = [:]; selected = []; status = "Scan cancelled"; return }
        status = "Found \(totalBytes.bytes) in \(itemCount) items"
    }

    private func accept(_ result: CategoryResult, category: JunkCategory, id: UUID) {
        guard scanID == id, activity == .scanning, scanToken?.isCancelled == false else { return }
        results[category] = result
        completedCategories += 1
        currentCategory = category
        status = "\(completedCategories) of \(totalCategories) categories · finished \(category.title.lowercased())"
    }

    private func acceptFinal(_ final: [JunkCategory: CategoryResult], id: UUID) {
        guard scanID == id, scanning, scanToken?.isCancelled == false else { return }
        results = final
        selected.formIntersection(Set(allItems.map(\.url)))
    }

    func cancelScan() {
        guard scanning else { return }
        scanToken?.cancel()
        scanTask?.cancel()
        scanID = UUID()
        scanTask = nil
        scanToken = nil
        currentCategory = nil
        results = [:]
        selected = []
        activity = .idle
        status = "Scan cancelled"
    }

    /// Parents cover their descendants regardless of category completion order.
    /// For identical paths, the first category in display order wins.
    nonisolated private static func droppingOverlaps(_ input: [JunkCategory: CategoryResult]) -> [JunkCategory: CategoryResult] {
        var results = input
        var records: [(Int, JunkCategory, URL, String)] = []
        for (rank, category) in JunkCategory.allCases.enumerated() {
            for item in input[category]?.items ?? [] where item.docker == nil {
                if ScanWork.isCancelled { return [:] }
                records.append((rank, category, item.url, FS.key(item.url)))
            }
        }
        records.sort { ($0.3, $0.0) < ($1.3, $1.0) }
        var listed = Set<String>(), keep: [JunkCategory: Set<URL>] = [:]
        for (_, category, url, path) in records {
            if ScanWork.isCancelled { return [:] }
            var ancestor = path
            var covered = listed.contains(ancestor)
            while !covered, let slash = ancestor.lastIndex(of: "/") {
                ancestor = String(ancestor[..<slash])
                covered = listed.contains(ancestor)
            }
            guard !covered else { continue }
            listed.insert(path)
            keep[category, default: []].insert(url)
        }
        for category in JunkCategory.allCases {
            results[category]?.items.removeAll { $0.docker == nil && keep[category]?.contains($0.url) != true }
        }
        return results
    }

    /// Selects every regenerable item (never downloads or large files — those need a human decision).
    func selectRecommended() {
        selected = Set(allItems.filter { !$0.needsReview && $0.blocked == nil && (jev[$0.url]?.value ?? 1) >= 0.5 }.map(\.url))
    }

    func askJev(_ client: TypeSafeClient) async {
        guard begin(.askingJev) else { return }
        defer { activity = .idle }
        // Downloads/large files are never auto-selected, so don't send personal filenames for them.
        let items = allItems.filter { !$0.needsReview && $0.docker == nil }
        status = "Asking Jev about \(items.count) items…"
        do {
            let verdicts = try await JevJudgments.judgeJunk(items, client: client)
            for (item, verdict) in zip(items, verdicts) { jev[item.url] = verdict }
            let flagged = verdicts.filter { ($0?.value ?? 1) < 0.5 }.count
            status = "Jev reviewed \(items.count) items — \(flagged) look risky to delete"
        } catch {
            status = "Jev error: \(error.localizedDescription)"
        }
    }

    func trashSelected() async {
        guard begin(.trashing) else { return }
        defer { activity = .idle }
        let chosen = allItems.filter { selected.contains($0.url) && $0.blocked == nil }
        let files = chosen.filter { $0.docker == nil }.map { (url: $0.url, size: $0.size) }
        let docker = chosen.filter { $0.docker != nil }
        var result = await Task.detached { FS.trash(files) }.value
        let dockerRemoved = await Task.detached { docker.filter { DockerScanner.remove($0.docker!) } }.value
        result.trashed += dockerRemoved.map(\.url)
        result.freed += dockerRemoved.reduce(0) { $0 + $1.size }
        for failed in docker where !dockerRemoved.contains(failed) { result.failures.append((failed.url, "docker removal failed")) }
        let permanent = result.trashed.filter { FS.isInTrash($0) || $0.scheme == "docker" }.count
        status = "Removed \(result.trashed.count) items (\(result.freed.bytes))"
            + (permanent < result.trashed.count ? " — empty the Trash to actually reclaim the space" : "")
            + (result.failures.isEmpty ? "" : " — \(result.failures.count) failed")
        let gone = Set(result.trashed)
        lastCleanedSummary = gone.isEmpty ? nil : status
        if !result.failures.isEmpty {
            let details = result.failures.prefix(3).map { "\(FS.tildePath($0.0)): \($0.1)" }.joined(separator: " · ")
            lastError = "Couldn't remove \(result.failures.count) item\(result.failures.count == 1 ? "" : "s"): \(details)"
            AppLog.error("Clean", "Smart Clean failed on \(result.failures.count) item(s)", context: details)
        } else {
            lastError = nil
        }
        for key in results.keys { results[key]?.items.removeAll { gone.contains($0.url) } }
        selected.subtract(gone)
    }
}

// MARK: - Duplicates

@MainActor @Observable
final class DuplicatesModel {
    var roots: [URL] = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]
        .map { FS.home.appending(path: $0) }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
    var minSizeMB: Double = 1
    var groups: [DuplicateGroup] = []
    var selected: Set<URL> = []
    var hasScanned = false
    var lastPurgedSummary: String?
    var lastError: String?
    private(set) var activity = Activity.idle
    var status = ""

    var scanning: Bool { activity == .scanning }
    var busy: Bool { activity != .idle }

    var wasted: Int64 { groups.reduce(0) { $0 + $1.wasted } }

    private var scanTask: Task<[DuplicateGroup], Never>?
    private var scanToken: ScanCancellation?
    private var scanID = UUID()

    func scan(using scanner: @escaping DuplicateFinder.Scan = { DuplicateFinder.find(roots: $0, minSize: $1, progress: $2) }) async {
        guard activity == .idle else { return }
        activity = .scanning
        let id = UUID(), token = ScanCancellation()
        scanID = id
        scanToken = token
        selected = []
        groups = []
        status = "Indexing…"
        let roots = roots, minSize = Int64(minSizeMB * 1024 * 1024)
        let task = Task.detached {
            ScanWork.$cancellation.withValue(token) {
                scanner(roots, minSize) { message in
                    Task { @MainActor in
                        guard self.scanID == id, self.scanning, !token.isCancelled else { return }
                        self.status = message
                    }
                }
            }
        }
        scanTask = task
        let found = await ScanWork.value(of: task, token: token)
        guard scanID == id else { return }
        scanTask = nil
        scanToken = nil
        activity = .idle
        guard !token.isCancelled, !Task.isCancelled else { status = "Scan cancelled"; return }
        groups = found
        hasScanned = true
        status = found.isEmpty ? "No duplicates found" : "\(found.count) duplicate groups · \(wasted.bytes) reclaimable"
    }

    func cancelScan() {
        guard scanning else { return }
        scanToken?.cancel()
        scanTask?.cancel()
        scanID = UUID()
        scanTask = nil
        scanToken = nil
        activity = .idle
        status = "Scan cancelled"
    }

    /// All selection strategies use metadata captured by the scanner, never disk I/O on the UI actor.
    func selectAllButOldest() {
        selectKeeping { group, a, b in
            let da = group.dates[a]?.creation ?? .distantFuture
            let db = group.dates[b]?.creation ?? .distantFuture
            return da == db ? a.path < b.path : da < db
        }
    }

    func selectAllButNewest() {
        selectKeeping { group, a, b in
            let da = group.dates[a]?.modification ?? .distantPast
            let db = group.dates[b]?.modification ?? .distantPast
            return da == db ? a.path < b.path : da > db
        }
    }

    func selectAllButShortestPath() {
        selectKeeping { _, a, b in a.path.count == b.path.count ? a.path < b.path : a.path.count < b.path.count }
    }

    private func selectKeeping(_ less: (DuplicateGroup, URL, URL) -> Bool) {
        selected = Set(groups.flatMap { group in group.files.sorted { less(group, $0, $1) }.dropFirst() })
    }

    func trashSelected() async {
        guard activity == .idle else { return }
        activity = .trashing
        defer { activity = .idle }
        // Never let every copy in a group go.
        var targets: [(url: URL, size: Int64)] = []
        for group in groups {
            let chosen = group.files.filter { selected.contains($0) }
            let allowed = chosen.count == group.files.count ? Array(chosen.dropFirst()) : chosen
            targets += allowed.map { ($0, group.size) }
        }
        let result = await Task.detached { FS.trash(targets) }.value
        let gone = Set(result.trashed)
        groups = groups.compactMap { g in
            let left = g.files.filter { !gone.contains($0) }
            return left.count > 1 ? DuplicateGroup(id: g.id, size: g.size, files: left, dates: g.dates.filter { !gone.contains($0.key) }) : nil
        }
        selected.subtract(gone)
        status = "Moved \(result.trashed.count) files (\(result.freed.bytes)) to Trash — empty it to reclaim the space"
            + (result.failures.isEmpty ? "" : " — \(result.failures.count) failed")
        if !gone.isEmpty { lastPurgedSummary = status }
        if !result.failures.isEmpty {
            let details = result.failures.prefix(3).map { "\(FS.tildePath($0.0)): \($0.1)" }.joined(separator: " · ")
            lastError = "Couldn't move \(result.failures.count) duplicate\(result.failures.count == 1 ? "" : "s") to Trash: \(details)"
            AppLog.error("Duplicates", "Failed to trash \(result.failures.count) duplicate(s)", context: details)
        } else {
            lastError = nil
        }
    }
}

// MARK: - Apps

@MainActor @Observable
final class AppsModel {
    var apps: [AppInfo] = []
    var jevRisk: [URL: JevJudgments.Verdict] = [:]
    var unusedDays = 90
    var onlyUnused = false
    var lastUninstalledSummary: String?
    var lastError: String?
    var lastErrorDetails: String?
    private(set) var activity = Activity.idle
    var status = ""

    var scanning: Bool { activity == .scanning }
    var busy: Bool { activity != .idle }

    private func begin(_ a: Activity) -> Bool {
        guard activity == .idle else { return false }
        activity = a
        return true
    }

    var visible: [AppInfo] { onlyUnused ? apps.filter { $0.isUnused(days: unusedDays) } : apps }

    private var scanTask: Task<[AppInfo], Never>?
    private var scanToken: ScanCancellation?
    private var scanID = UUID()
    private(set) var completedApps = 0
    private(set) var totalApps = 0

    func scan(using scanner: @escaping AppScanner.Scan = { AppScanner.scan(progress: $0) }) async {
        guard begin(.scanning) else { return }
        let id = UUID(), token = ScanCancellation()
        scanID = id
        scanToken = token
        completedApps = 0
        totalApps = 0
        status = "Scanning applications…"
        let task = Task.detached {
            ScanWork.$cancellation.withValue(token) {
                scanner { completed, total in
                    Task { @MainActor in
                        guard self.scanID == id, self.scanning, !token.isCancelled else { return }
                        self.completedApps = max(self.completedApps, completed)
                        self.totalApps = total
                        self.status = "Scanning applications (\(self.completedApps)/\(total))…"
                    }
                }
            }
        }
        scanTask = task
        let found = await ScanWork.value(of: task, token: token)
        guard scanID == id else { return }
        scanTask = nil
        scanToken = nil
        activity = .idle
        guard !token.isCancelled, !Task.isCancelled else { status = "Scan cancelled"; return }
        apps = found
        completedApps = found.count
        totalApps = found.count
        let unused = apps.filter { $0.isUnused(days: unusedDays) }
        status = "\(apps.count) apps · \(unused.count) unused for \(unusedDays)+ days (\(unused.reduce(0) { $0 + $1.size }.bytes))"
    }

    func cancelScan() {
        guard scanning else { return }
        scanToken?.cancel()
        scanTask?.cancel()
        scanID = UUID()
        scanTask = nil
        scanToken = nil
        activity = .idle
        status = "Scan cancelled"
    }

    func askJev(_ client: TypeSafeClient) async {
        guard begin(.askingJev) else { return }
        defer { activity = .idle }
        let targets = apps.filter { $0.removable && !$0.isApple }
        status = "Asking Jev about \(targets.count) apps…"
        do {
            let verdicts = try await JevJudgments.judgeApps(targets, client: client)
            for (app, v) in zip(targets, verdicts) { jevRisk[app.url] = v }
            status = "Jev flagged \(verdicts.filter { ($0?.value ?? 0) >= 0.5 }.count) apps as possible dependencies"
        } catch {
            status = "Jev error: \(error.localizedDescription)"
        }
    }

    func uninstall(_ app: AppInfo, includeLeftovers: Bool, includeLaunchItems: Bool = false) async {
        guard begin(.trashing) else { return }
        defer { activity = .idle }
        lastError = nil
        lastErrorDetails = nil
        status = "Removing \(app.name)…"
        let outcome = await Task.detached {
            AppUninstaller.uninstall(app, includeLeftovers: includeLeftovers, includeLaunchItems: includeLaunchItems)
        }.value
        if outcome.removed.contains(app.url) {
            apps.removeAll { $0.url == app.url }
        }
        if outcome.failed.isEmpty {
            let notesPart = outcome.notes.isEmpty ? "" : " · " + outcome.notes.joined(separator: " · ")
            status = "Moved \(app.name) to Trash (\(outcome.freed.bytes))\(notesPart)"
            lastUninstalledSummary = status
        } else if outcome.cancelled {
            let msg = "Cancelled uninstalling \(app.name) (administrator password prompt was dismissed)."
            status = msg
            lastError = msg
        } else {
            let first = outcome.failed[0]
            let msg = "Couldn't remove \(app.name): \(first.1)"
            let allDetails = outcome.failed.map { "\(FS.tildePath($0.0)): \($0.1)" }.joined(separator: "\n")
            status = msg
            lastError = msg
            lastErrorDetails = allDetails
            if outcome.removed.contains(app.url) {
                lastUninstalledSummary = "Moved \(app.name) to Trash, but \(outcome.failed.count) related item(s) could not be removed."
            }
        }
    }
}

// MARK: - Network

struct ConnectionRow: Identifiable, Sendable {
    var id: String { connection.id }
    let connection: Connection
    let exePath: String?
    let signer: Signer
    let signals: [RiskSignal]
    let firstSeen: Date
    /// The user marked this binary as a false positive.
    var trusted = false
    /// Identical (process, remote) sockets collapsed into this row.
    var count = 1
    /// Optional reverse-DNS PTR hostname for the remote IP.
    var hostname: String? = nil
    var level: RiskLevel { trusted ? .none : RiskLevel(signals: signals) }
    var jevKey: String { "\(exePath ?? connection.command)|\(connection.remote)" }
}

struct ClosedConnection: Identifiable, Sendable {
    let id = UUID()
    let row: ConnectionRow
    let closedAt: Date
}

@MainActor @Observable
final class NetworkModel {
    var rows: [ConnectionRow] = []
    /// Connections that disappeared between snapshots during a session (capped at 50) so short-lived beacons remain visible.
    var recentClosed: [ClosedConnection] = []
    /// macOS Application Firewall + Packet Filter (pf) posture and active IP blocklist.
    var posture = TrafficFilter.FirewallPosture()
    var postureDrifts: [StateStore.BlockingDrift] = []
    var blockHistory: [StateStore.BlockEvent] = []
    var filterBusy = false
    var filterMessage: String?
    // Nothing polls until the user clicks Snapshot or Watch.
    var jev: [String: JevJudgments.Verdict] = [:]  // keyed by exe+remote so polling doesn't re-bill
    enum Mode: Equatable { case idle, snapshot, watching }
    /// `watching` owns the polling task; a snapshot never overlaps it or another snapshot.
    private(set) var mode = Mode.idle
    var running: Bool { mode == .watching }
    var busy: Bool { mode != .idle }
    /// Independent of `mode`: Jev can judge the rows on screen while watching, but only one request at a time.
    private var judging = false
    var autoJev = false
    var interval: Double = 5
    var status = "Click Snapshot for one reading, or Watch to poll every few seconds."
    private var firstSeen: [String: Date] = [:]
    private let signatures = SignatureCache()
    private let resolver = HostResolver()
    private var dnsTask: Task<Void, Never>?
    /// Binaries the user marked as false positives; their connections show as OK.
    /// Signed and bound to the binary's signer (see `Marks`): a binary at the same path with a different signer isn't trusted.
    private(set) var trusted = (UserDefaults.standard.dictionary(forKey: "networkTrustMarks") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(trusted, forKey: "networkTrustMarks") }
    }

    private func isTrusted(_ path: String, _ signer: Signer, _ identity: String?) -> Bool {
        Marks.verify(trusted[path], ConnectionRow.trustContent(path: path, signer: signer, identity: identity))
    }

    func setTrusted(_ row: ConnectionRow, _ on: Bool) {
        guard let path = row.exePath else { return }
        let revision = UUID()
        trustRequests[path] = revision
        if !on {
            trusted[path] = nil
            for i in rows.indices where rows[i].exePath == path { rows[i].trusted = false }
            return
        }
        Task {
            async let identity = signatures.identity(for: path)
            async let signer = signatures.signer(for: path)
            let (id, currentSigner) = await (identity, signer)
            guard trustRequests[path] == revision else { return }
            guard let id, currentSigner == row.signer else {
                status = "Couldn't verify this binary; take another snapshot before trusting it."
                return
            }
            trusted[path] = Marks.seal(ConnectionRow.trustContent(path: path, signer: currentSigner, identity: id))
            for i in rows.indices where rows[i].exePath == path { rows[i].trusted = true }
        }
    }
    private var trustRequests: [String: UUID] = [:]
    private var readID = UUID()
    private var modeID = UUID()
    private var readToken: ScanCancellation?
    private var readTask: Task<[PreparedConnection], Error>?
    private var loop: Task<Void, Never>?
    private let launched = Date()

    func isNew(_ row: ConnectionRow) -> Bool {
        row.firstSeen.timeIntervalSince(launched) > interval * 1.5 && Date().timeIntervalSince(row.firstSeen) < 60
    }

    func start(jev settings: JevSettings) {
        guard mode == .idle else { return }
        mode = .watching
        modeID = UUID()
        loop = Task { [weak self] in
            while !Task.isCancelled, let self {
                await self.read()
                guard !Task.isCancelled, self.mode == .watching else { return }
                if self.autoJev, let client = settings.client { await self.askJev(client, onlyUnjudged: true) }
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        readToken?.cancel()
        readTask?.cancel()
        readID = UUID()
        modeID = UUID()
        mode = .idle
    }

    /// One reading (the Snapshot button). Ignored while watching, since the loop is already reading.
    func refresh() async {
        guard mode == .idle else { return }
        mode = .snapshot
        let id = UUID()
        modeID = id
        defer { if modeID == id { mode = .idle } }
        await read()
    }

    private func read() async {
        let id = UUID(), token = ScanCancellation()
        readID = id
        readToken = token
        let signatures = signatures, trustedPaths = Set(trusted.keys)
        let task = Task.detached {
            try await ScanWork.$cancellation.withValue(token) {
                try await Self.snapshot(signatures: signatures, trustedPaths: trustedPaths)
            }
        }
        readTask = task
        defer { if readID == id { readTask = nil; readToken = nil } }
        do {
            let prepared = try await withTaskCancellationHandler { try await task.value } onCancel: {
                token.cancel()
                task.cancel()
            }
            guard readID == id, !token.isCancelled, !Task.isCancelled else { return }
            let previousRows = rows
            var fresh: [ConnectionRow] = []
            for item in prepared {
                let c = item.connection, path = item.path, signer = item.signer
                let seen = firstSeen[c.id] ?? Date()
                firstSeen[c.id] = seen
                let priorHost = previousRows.first(where: { $0.connection.remoteHost == c.remoteHost })?.hostname
                fresh.append(ConnectionRow(connection: c, exePath: path, signer: signer,
                                           signals: item.signals, firstSeen: seen,
                                           trusted: path.map { isTrusted($0, signer, item.identity) } ?? false,
                                           count: item.count, hostname: priorHost))
            }
            let liveIDs = Set(fresh.map(\.id))
            if !previousRows.isEmpty {
                let now = Date()
                let gone = previousRows.filter { !$0.connection.isListening && !liveIDs.contains($0.id) }
                if !gone.isEmpty {
                    let closed = gone.map { ClosedConnection(row: $0, closedAt: now) }
                    recentClosed = Array((closed + recentClosed).prefix(50))
                }
            }
            firstSeen = firstSeen.filter { liveIDs.contains($0.key) }
            rows = fresh.sorted { ($0.level, jev[$0.jevKey]?.value ?? 0) > ($1.level, jev[$1.jevKey]?.value ?? 0) }
            let outbound = rows.filter { !$0.connection.isListening }.count
            let listeners = rows.count - outbound
            let flagged = rows.filter { $0.level >= .medium }.count
            status = "\(outbound) outbound · \(listeners) listening · \(Set(rows.map(\.connection.pid)).count) processes · \(flagged) flagged · \(Date().formatted(date: .omitted, time: .standard))"
            resolveHostnames(for: rows)
        } catch {
            guard readID == id, !token.isCancelled, !Task.isCancelled else { return }
            status = "Socket snapshot failed: \(error.localizedDescription)"
        }
    }

    private func resolveHostnames(for snapshotRows: [ConnectionRow]) {
        let ips = snapshotRows.filter { !$0.connection.isListening && $0.hostname == nil }.map(\.connection.remoteHost)
        guard !ips.isEmpty else { return }
        dnsTask?.cancel()
        let resolver = resolver
        dnsTask = Task { [weak self] in
            let names = await resolver.resolveAll(ips)
            guard !Task.isCancelled, let self, !names.isEmpty else { return }
            for i in self.rows.indices {
                if let name = names[self.rows[i].connection.remoteHost] {
                    self.rows[i].hostname = name
                }
            }
        }
    }

    func refreshPosture() async {
        let p = await Task.detached { TrafficFilter.readPosture() }.value
        posture = p
        postureDrifts = StateStore.shared.validateNetworkPosture(p)
        blockHistory = StateStore.shared.recentBlockEvents(limit: 40)
    }

    func acceptCurrentPostureAsBaseline() {
        let store = StateStore.shared
        if let json = try? JSONEncoder().encode(posture.blockedIPs), let s = String(data: json, encoding: .utf8) {
            store.setBlockState(key: "pf.blocked_ips", value: s)
        }
        store.setBlockState(key: "pf.scrub_enabled", value: posture.scrubEnabled ? "1" : "0")
        if let fw = posture.firewallEnabled { store.setBlockState(key: "firewall.enabled", value: fw ? "1" : "0") }
        if let st = posture.stealthMode { store.setBlockState(key: "firewall.stealth", value: st ? "1" : "0") }
        postureDrifts = []
    }

    func reapplySavedBlockRules() async {
        guard !filterBusy else { return }
        filterBusy = true
        filterMessage = nil
        defer { filterBusy = false }
        let savedIPs = StateStore.shared.savedBlockedIPs()
        let savedScrub = StateStore.shared.savedScrubEnabled()
        let error = await Task.detached { TrafficFilter.applyPacketFilter(blocked: savedIPs, scrub: savedScrub) }.value
        if let error {
            AppLog.error("Network", "Failed to re-apply saved pf rules", context: error)
            StateStore.shared.recordBlockEvent(kind: "pf_ip", target: "\(savedIPs.count) saved IP(s)", action: "reapply", detail: error, succeeded: false)
        } else {
            StateStore.shared.recordBlockEvent(kind: "pf_ip", target: "\(savedIPs.count) saved IP(s)", action: "reapply", detail: "scrub=\(savedScrub)", succeeded: true)
        }
        await refreshPosture()
        filterMessage = error ?? "Re-applied saved Packet Filter (pf) rules."
    }

    func isBlocked(_ ip: String) -> Bool {
        posture.blockedIPs.contains(ip.lowercased())
    }

    func applyAppFirewall(enabled: Bool, stealth: Bool) async {
        guard !filterBusy else { return }
        filterBusy = true
        filterMessage = nil
        defer { filterBusy = false }
        let error = await Task.detached { TrafficFilter.applyAppFirewall(enabled: enabled, stealth: stealth) }.value
        if let error {
            AppLog.error("Network", "Failed to apply Application Firewall settings", context: error)
            StateStore.shared.recordBlockEvent(kind: "firewall", target: "Application Firewall", action: enabled ? "enable" : "disable", detail: error, succeeded: false)
        } else {
            StateStore.shared.setBlockState(key: "firewall.enabled", value: enabled ? "1" : "0")
            StateStore.shared.setBlockState(key: "firewall.stealth", value: stealth ? "1" : "0")
            StateStore.shared.recordBlockEvent(kind: "firewall", target: "Application Firewall", action: enabled ? "enable" : "disable", detail: stealth ? "stealth=on" : "stealth=off", succeeded: true)
        }
        await refreshPosture()
        filterMessage = error ?? (enabled ? "Application Firewall enabled\(stealth ? " with Stealth Mode" : "")." : "Application Firewall turned off.")
    }

    func blockRemoteIP(_ ip: String) async {
        guard !filterBusy else { return }
        let target = ip.lowercased()
        guard TrafficFilter.isValidBlockTarget(target) else {
            filterMessage = "Cannot block \(ip): loopback or invalid IP/CIDR."
            return
        }
        filterBusy = true
        filterMessage = nil
        defer { filterBusy = false }
        let next = TrafficFilter.normalizedTargets(posture.blockedIPs + [target])
        let scrub = posture.scrubEnabled
        let error = await Task.detached { TrafficFilter.applyPacketFilter(blocked: next, scrub: scrub) }.value
        if let error {
            AppLog.error("Network", "Failed to block IP \(target) in pf", context: error)
            StateStore.shared.recordBlockEvent(kind: "pf_ip", target: target, action: "block", detail: error, succeeded: false)
        } else {
            if let data = try? JSONEncoder().encode(next), let s = String(data: data, encoding: .utf8) {
                StateStore.shared.setBlockState(key: "pf.blocked_ips", value: s)
            }
            StateStore.shared.setBlockState(key: "pf.scrub_enabled", value: scrub ? "1" : "0")
            StateStore.shared.recordBlockEvent(kind: "pf_ip", target: target, action: "block", detail: "\(next.count) total blocked", succeeded: true)
        }
        await refreshPosture()
        filterMessage = error ?? "Blocked \(target) in macOS Packet Filter (pf)."
    }

    func unblockRemoteIP(_ ip: String) async {
        guard !filterBusy else { return }
        filterBusy = true
        filterMessage = nil
        defer { filterBusy = false }
        let target = ip.lowercased()
        let next = posture.blockedIPs.filter { $0 != target }
        let scrub = posture.scrubEnabled
        let error = await Task.detached { TrafficFilter.applyPacketFilter(blocked: next, scrub: scrub) }.value
        if let error {
            AppLog.error("Network", "Failed to unblock IP \(target) in pf", context: error)
            StateStore.shared.recordBlockEvent(kind: "pf_ip", target: target, action: "unblock", detail: error, succeeded: false)
        } else {
            if let data = try? JSONEncoder().encode(next), let s = String(data: data, encoding: .utf8) {
                StateStore.shared.setBlockState(key: "pf.blocked_ips", value: s)
            }
            StateStore.shared.recordBlockEvent(kind: "pf_ip", target: target, action: "unblock", detail: "\(next.count) remaining", succeeded: true)
        }
        await refreshPosture()
        filterMessage = error ?? "Unblocked \(target)."
    }

    func setPacketScrub(_ on: Bool) async {
        guard !filterBusy else { return }
        filterBusy = true
        filterMessage = nil
        defer { filterBusy = false }
        let blocked = posture.blockedIPs
        let error = await Task.detached { TrafficFilter.applyPacketFilter(blocked: blocked, scrub: on) }.value
        if let error {
            AppLog.error("Network", "Failed to update pf packet scrubbing", context: error)
            StateStore.shared.recordBlockEvent(kind: "pf_scrub", target: "pf scrub", action: on ? "enable" : "disable", detail: error, succeeded: false)
        } else {
            StateStore.shared.setBlockState(key: "pf.scrub_enabled", value: on ? "1" : "0")
            StateStore.shared.recordBlockEvent(kind: "pf_scrub", target: "pf scrub", action: on ? "enable" : "disable", succeeded: true)
        }
        await refreshPosture()
        filterMessage = error ?? (on ? "Packet scrubbing enabled in pf." : "Packet scrubbing turned off.")
    }

    struct PreparedConnection: Sendable {
        let connection: Connection
        let path: String?
        let signer: Signer
        let identity: String?
        let signals: [RiskSignal]
        let count: Int
    }

    nonisolated static func snapshot(signatures: SignatureCache, trustedPaths: Set<String> = []) async throws -> [PreparedConnection] {
        let connections: [Connection]
        if let fast = ProcNet.sockets(includeListening: true), !fast.isEmpty {
            connections = fast
        } else {
            connections = try Lsof.connections()
        }
        guard !ScanWork.isCancelled else { return [] }
        let paths = Dictionary(uniqueKeysWithValues: Set(connections.map(\.pid)).compactMap { pid in
            Lsof.executablePath(pid: pid).map { (pid, $0) }
        })
        var grouped: [String: (Connection, Int)] = [:]
        for c in connections {
            let key = c.isListening ? "L|\(c.pid)|\(c.proto)|\(c.local)" : "\(c.pid)|\(c.proto)|\(c.remote)"
            if let value = grouped[key] { grouped[key] = (value.0, value.1 + 1) }
            else { grouped[key] = (c, 1) }
        }
        let resolved = await signatures.resolve(Array(paths.values), identities: trustedPaths)
        return grouped.keys.sorted().compactMap { key in
            guard !ScanWork.isCancelled, let (c, count) = grouped[key] else { return nil }
            let path = paths[c.pid], signature = path.flatMap { resolved[$0] }
            let signer = signature?.signer ?? .unknown
            return PreparedConnection(connection: c, path: path, signer: signer, identity: signature?.identity,
                                      signals: RiskSignal.evaluate(c, exePath: path, signer: signer), count: count)
        }
    }

    func askJev(_ client: TypeSafeClient, onlyUnjudged: Bool = false) async {
        // One row per unique (binary, remote) pair.
        var seen = Set<String>()
        let targets = rows.filter { (!onlyUnjudged || jev[$0.jevKey] == nil) && seen.insert($0.jevKey).inserted }
        guard !targets.isEmpty, !judging else { return }
        judging = true
        defer { judging = false }
        do {
            let verdicts = try await JevJudgments.judgeConnections(targets, client: client)
            for (row, v) in zip(targets, verdicts) { jev[row.jevKey] = v }
        } catch {
            status = "Jev error: \(error.localizedDescription)"
        }
    }

    func kill(_ row: ConnectionRow) {
        Darwin.kill(row.connection.pid, SIGTERM)
    }
}

@MainActor @Observable
final class AuditModel {
    var report = AuditReport()
    var verdicts: [String: AuditVerdict] = [:]
    /// Collecting, triaging and removing never overlap: a new audit mid-triage would get the old report's verdicts,
    /// and a second removal would open a second admin prompt.
    enum Phase: Equatable {
        case idle
        case collecting
        case triaging(model: String, items: Int)
        case removing
    }
    private(set) var phase = Phase.idle
    private var collectTask: Task<AuditReport, Never>?
    private var collectToken: ScanCancellation?
    private var collectID = UUID()
    /// Outcome of the last AI triage, shown after the summary until the next audit.
    private var triageNote: String?
    /// Off until the user turns it on: Run audit stays local unless they've chosen to send flagged items to a model.
    var triageAfterScan = UserDefaults.standard.bool(forKey: "triageAfterScan") {
        didSet { UserDefaults.standard.set(triageAfterScan, forKey: "triageAfterScan") }
    }

    var scanning: Bool { phase == .collecting }
    var busy: Bool { phase != .idle }

    var status: String {
        switch phase {
        case .collecting: return "Collecting evidence…"
        case .triaging(let model, let items): return summary + " · asking \(model) about \(items) items…"
        case .removing: return summary + " · removing…"
        case .idle:
            if lastScan == nil, triageNote != nil { return "Collection cancelled." }
            return lastScan == nil ? "Runs only when you click Run audit." : summary + (triageNote ?? "")
        }
    }
    var provider = InferenceProvider(rawValue: UserDefaults.standard.string(forKey: "inferenceProvider") ?? "") ?? .bedrock {
        didSet {
            UserDefaults.standard.set(provider.rawValue, forKey: "inferenceProvider")
            if let first = provider.models.first, !provider.models.contains(where: { $0.0 == model }) { model = first.0 }
        }
    }
    var model = UserDefaults.standard.string(forKey: "bedrockModel") ?? BedrockClient.models[0].0 {
        didSet { UserDefaults.standard.set(model, forKey: "bedrockModel") }
    }
    /// Only for the OpenAI-compatible provider.
    var openAIBaseURL = UserDefaults.standard.string(forKey: "openAIBaseURL") ?? "https://api.openai.com/v1" {
        didSet { UserDefaults.standard.set(openAIBaseURL, forKey: "openAIBaseURL") }
    }
    var openAIModel = UserDefaults.standard.string(forKey: "openAIModel") ?? "" {
        didSet { UserDefaults.standard.set(openAIModel, forKey: "openAIModel") }
    }
    var lastScan: Date?
    /// Observation IDs from the previous audit run (persisted in SQLite across restarts), so rescans highlight newly appearing items.
    private(set) var previousIDs: Set<String> = []
    private(set) var newFindingIDs: Set<String> = []
    /// IDs whose AI verdict was hydrated from local SQLite review history because the item's content hash did not change.
    private(set) var cachedVerdictIDs: Set<String> = []
    private(set) var auditRuns: [StateStore.AuditRunSummary] = StateStore.shared.recentAuditRuns(limit: 25)

    func isNewFinding(_ o: AuditItem) -> Bool { newFindingIDs.contains(o.id) }
    func isCachedVerdict(_ o: AuditItem) -> Bool { cachedVerdictIDs.contains(o.id) }
    func refreshHistory() { auditRuns = StateStore.shared.recentAuditRuns(limit: 25) }

    /// Plain-text Markdown export of the current security audit report (redacted of secrets/home path).
    func markdownReport() -> String {
        let header = "# BigMac Security Audit\n\n- Scanned: \(lastScan?.formatted(date: .abbreviated, time: .shortened) ?? "Not run")\n- Summary: \(summary)\n\n"
        var sections: [String] = [header]
        for kind in AuditItem.Kind.allCases {
            let items = report.observations.filter { $0.kind == kind && !isDismissed($0) && severity($0) > .none }
            guard !items.isEmpty else { continue }
            sections.append("## \(kind.rawValue) (\(items.count))\n")
            for o in items.sorted(by: { severity($0) > severity($1) }) {
                sections.append("- **[\(severity(o).label)]** `\(o.title)`")
                if !o.signals.isEmpty {
                    sections.append("  - Signals: \(o.signals.joined(separator: "; "))")
                }
                for line in o.evidence.prefix(4) {
                    sections.append("  - \(Redact.scrub(line))")
                }
                if let v = verdicts[o.id] {
                    sections.append("  - AI (\(v.call.label)): \(v.rationale) → \(v.action)")
                }
            }
            sections.append("")
        }
        if !report.notes.isEmpty {
            sections.append("## Not Covered\n")
            for n in report.notes { sections.append("- \(n)") }
        }
        return sections.joined(separator: "\n")
    }

    /// The configured model, or why it can't run yet.
    var client: Result<any ToolModel, InferenceError> {
        switch provider {
        case .bedrock:
            return .success(BedrockClient(model: model))
        case .anthropic:
            guard let key = InferenceKeys.resolve(.anthropic) else { return .failure(.init(message: "add an Anthropic API key in Settings")) }
            return .success(AnthropicClient(model: model, key: key))
        case .openai:
            guard let url = URL(string: openAIBaseURL), url.scheme == "https" || url.host() == "localhost" || url.host() == "127.0.0.1" else {
                return .failure(.init(message: "set an https base URL in Settings"))
            }
            guard !openAIModel.isEmpty else { return .failure(.init(message: "set a model id in Settings")) }
            // Only a key saved for this very server goes with it; local servers (Ollama, LM Studio) usually need none.
            return .success(OpenAICompatibleClient(model: openAIModel, baseURL: url, key: InferenceKeys.resolve(.openai, server: url)))
        }
    }

    /// False positives the user marked, by fingerprint (value is the title, for display in Settings/debugging).
    /// Marks are keyed by item id and signed over the item's content (see `Marks`), so they survive rescans but not
    /// a changed program or command, and a mark written into defaults by something else doesn't count.
    /// Dismissed items are never sent to the model.
    private(set) var dismissed = (UserDefaults.standard.dictionary(forKey: "auditMarks") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(dismissed, forKey: "auditMarks") }
    }

    func isDismissed(_ o: AuditItem) -> Bool { Marks.verify(dismissed[o.id], o.markContent) }

    func setDismissed(_ o: AuditItem, _ on: Bool) {
        dismissed[o.id] = on ? Marks.seal(o.markContent) : nil
        if on {
            StateStore.shared.saveReviewDecision(
                itemID: o.id,
                kind: "audit_fp",
                title: o.title,
                decision: "false_positive",
                contentHash: StateStore.contentHash(for: o),
                rationale: "Marked false positive by user",
                severity: o.severity.rawValue
            )
            StateStore.shared.recordBlockEvent(kind: "audit_review", target: o.title, action: "false_positive", succeeded: true)
        } else {
            StateStore.shared.removeReviewDecision(itemID: o.id)
        }
    }

    /// The model's call adjusts the measured severity once it has judged an item; a false-positive mark wins over both.
    /// The evidence the model reads is partly attacker-written, so it can't hide what code measured:
    /// a known-technique match can't be lowered at all, anything else by at most one level.
    func severity(_ o: AuditItem) -> RiskLevel {
        if isDismissed(o) { return .none }
        guard let verdict = verdicts[o.id] else { return o.severity }
        return Self.combine(measured: o.severity, verdict: verdict,
                            knownTechnique: o.signals.contains(where: { $0.hasPrefix("known technique:") }))
    }

    nonisolated static func combine(measured: RiskLevel, verdict: AuditVerdict, knownTechnique: Bool) -> RiskLevel {
        let floor = knownTechnique ? measured : RiskLevel(rawValue: max(0, measured.rawValue - 1)) ?? .none
        // A model that calls something suspicious never gets it shown as OK.
        let modelSays = verdict.call == .confirmed ? max(verdict.severity, .low) : verdict.severity
        return max(modelSays, floor)
    }

    func run() async {
        guard phase == .idle else { return }
        phase = .collecting
        verdicts = [:]
        cachedVerdictIDs = []
        triageNote = nil
        let id = UUID(), token = ScanCancellation()
        collectID = id
        collectToken = token
        let task = Task.detached {
            await ScanWork.$cancellation.withValue(token) { await HostAudit.run() }
        }
        collectTask = task
        let found = await ScanWork.value(of: task, token: token)
        guard collectID == id else { return }
        collectTask = nil
        collectToken = nil
        phase = .idle
        guard !token.isCancelled, !Task.isCancelled else { triageNote = " · collection cancelled"; return }

        // Diff against previous audit run (persisted in SQLite so it survives restarts).
        let persistedPrev = StateStore.shared.latestAuditFindingHashes()
        if !persistedPrev.isEmpty {
            let prev = Set(persistedPrev.keys)
            previousIDs = prev
            newFindingIDs = Set(found.observations.map(\.id)).subtracting(prev)
        } else if lastScan != nil {
            let prev = Set(report.observations.map(\.id))
            previousIDs = prev
            newFindingIDs = Set(found.observations.map(\.id)).subtracting(prev)
        } else {
            newFindingIDs = []
        }

        // Hydrate cached AI verdicts from SQLite when an item's content hash is unchanged.
        let savedAI = Dictionary(uniqueKeysWithValues: StateStore.shared.allReviewDecisions(kind: "audit_ai").map { ($0.itemID, $0) })
        var hydrated: [String: AuditVerdict] = [:]
        var cachedIDs: Set<String> = []
        for item in found.observations {
            guard let rec = savedAI[item.id],
                  rec.contentHash == StateStore.contentHash(for: item),
                  let call = AuditVerdict.Call(rawValue: rec.decision),
                  let sevRaw = rec.severity,
                  let sev = RiskLevel(rawValue: sevRaw),
                  let rationale = rec.rationale else { continue }
            hydrated[item.id] = AuditVerdict(call: call, severity: sev, atRisk: "", rationale: rationale, action: rec.actionText ?? "")
            cachedIDs.insert(item.id)
        }

        report = found
        verdicts = hydrated
        cachedVerdictIDs = cachedIDs
        lastScan = Date()
        StateStore.shared.recordAuditRun(observations: found.observations, notes: found.notes, severityFor: { self.severity($0) })
        refreshHistory()
        phase = .idle
        if triageAfterScan { await triage() }
    }

    func cancel() {
        guard phase == .collecting else { return }
        collectToken?.cancel()
        collectTask?.cancel()
        collectID = UUID()
        collectTask = nil
        collectToken = nil
        phase = .idle
        triageNote = " · collection cancelled"
    }

    func triage() async {
        guard phase == .idle else { return }
        let items = AuditTriage.candidates(report.observations.filter { !isDismissed($0) })
        guard !items.isEmpty else { return }
        let client: any ToolModel
        switch self.client {
        case .success(let c): client = c
        case .failure(let e): triageNote = " · AI triage skipped: \(e.message)"; return
        }
        phase = .triaging(model: client.model, items: items.count)
        let outcome = await Task.detached { AuditTriage.triage(items, client: client) }.value
        for (itemID, verdict) in outcome.verdicts {
            verdicts[itemID] = verdict
            cachedVerdictIDs.remove(itemID)
            if let item = items.first(where: { $0.id == itemID }) {
                StateStore.shared.saveReviewDecision(
                    itemID: itemID,
                    kind: "audit_ai",
                    title: item.title,
                    decision: verdict.call.rawValue,
                    contentHash: StateStore.contentHash(for: item),
                    rationale: verdict.rationale,
                    actionText: verdict.action,
                    severity: verdict.severity.rawValue,
                    model: client.model
                )
            }
        }
        for err in outcome.errors {
            AppLog.error("Audit", "AI triage batch failed", context: err)
        }
        phase = .idle
        let tokens = outcome.usage.input + outcome.usage.output
        let cost = listPrice(model: client.model).map { Double(outcome.usage.input) / 1e6 * $0.0 + Double(outcome.usage.output) / 1e6 * $0.1 }
        triageNote = " · AI judged \(outcome.verdicts.count)/\(items.count)"
            + (outcome.skipped > 0 ? " (\(outcome.skipped) skipped by call cap)" : "")
            + " · \(tokens) tokens" + (cost.map { " ≈ $\(String(format: "%.4f", $0)) list price" } ?? "")
            + (outcome.errors.first.map { " · \(outcome.errors.count) batch(es) failed: \($0)" } ?? "")
    }

    private var summary: String {
        let levels = report.observations.map(severity)
        let high = levels.filter { $0 == .high }.count, medium = levels.filter { $0 == .medium }.count
        let fp = report.observations.filter(isDismissed).count
        return "\(report.observations.count) observations · \(high) high · \(medium) medium"
            + (fp > 0 ? " · \(fp) false positive\(fp == 1 ? "" : "s")" : "")
            + (lastScan.map { " · \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
    }

    func trash(_ o: AuditItem) async -> String {
        guard phase == .idle else { return "Wait for the current audit step to finish." }
        guard let url = o.path else { return "Nothing to remove" }
        phase = .removing
        defer { phase = .idle }
        let result = await Task.detached { FS.trash([(url, 0)]) }.value
        if result.trashed.isEmpty {
            let reason = result.failures.first?.1 ?? "permission denied"
            AppLog.error("Audit", "Failed to trash \(url.lastPathComponent)", context: "\(url.path): \(reason)")
            StateStore.shared.recordBlockEvent(kind: "launch_removal", target: o.title, action: "trash", detail: reason, succeeded: false)
            return "Couldn't move \(FS.tildePath(url)) to Trash (\(reason)). System items need: sudo rm \"\(url.path)\""
        }
        StateStore.shared.recordBlockEvent(kind: "launch_removal", target: o.title, action: "trash", detail: FS.tildePath(url), succeeded: true)
        report.observations.removeAll { $0.id == o.id }
        return "Moved \(url.lastPathComponent) to Trash. Log out or restart to stop anything it already launched."
    }

    func removalPlan(_ o: AuditItem) -> RemovalPlan? {
        guard o.kind == .persistence, let url = o.path, url.pathExtension == "plist" else { return nil }
        return Removal.plan(plist: url)
    }

    /// Full removal (stop, vendor cleanup, Trash). May show the macOS admin prompt for root-owned files.
    func remove(_ o: AuditItem, plan: RemovalPlan, selected: Set<String>) async -> String {
        guard phase == .idle else { return "\(plan.label): wait for the current audit step to finish, then try again." }
        phase = .removing
        defer { phase = .idle }
        let outcome = await Task.detached { Removal.execute(plan, selected: selected) }.value
        if outcome.failed.isEmpty {
            report.observations.removeAll { $0.id == o.id }
            StateStore.shared.recordBlockEvent(kind: "launch_removal", target: plan.label, action: "remove",
                                               detail: "Moved \(outcome.removed.count) item(s) to Trash", succeeded: true)
        } else {
            let errDetail = outcome.failed.map { "\(FS.tildePath($0.0)): \($0.1)" }.joined(separator: "; ")
            AppLog.error("Audit", "Failed to remove launch item \(plan.label)", context: errDetail)
            StateStore.shared.recordBlockEvent(kind: "launch_removal", target: plan.label, action: "remove",
                                               detail: errDetail, succeeded: false)
        }
        var parts = outcome.log
        if !outcome.removed.isEmpty { parts.append("Moved \(outcome.removed.count) item\(outcome.removed.count == 1 ? "" : "s") to the Trash") }
        if !outcome.failed.isEmpty {
            parts.append("\(outcome.failed.count) left in place (\(outcome.failed[0].1)): " + outcome.failed.map { FS.tildePath($0.0) }.joined(separator: ", "))
        }
        return "\(plan.label): " + parts.joined(separator: " · ")
    }

    func quit(_ o: AuditItem) {
        if let pid = o.pid { Darwin.kill(pid, SIGTERM) }
    }
}
