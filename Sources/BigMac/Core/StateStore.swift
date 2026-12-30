import CryptoKit
import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Local-only SQLite state & history store (`~/Library/Application Support/BigMac/bigmac.sqlite`).
/// Uses macOS's built-in `libsqlite3` (zero external dependencies) with WAL mode and serialized access.
/// Tracks:
///   1. Structured error & bug logs (`error_logs`)
///   2. Blocking & removal history + desired state for live drift validation (`block_events`, `block_state`)
///   3. Security audit runs, findings, AI/user review decisions (`audit_runs`, `audit_findings`, `review_decisions`)
///   4. Browser extension snapshots across scans for version & permission-creep detection (`extension_snapshots`)
final class StateStore: @unchecked Sendable {
    static let shared = StateStore()

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "BigMac/bigmac.sqlite")
    }

    // MARK: Models

    struct ErrorLogEntry: Identifiable, Sendable, Equatable {
        let id: Int64
        let createdAt: Date
        let level: String
        let subsystem: String
        let message: String
        let context: String?
    }

    struct BlockEvent: Identifiable, Sendable, Equatable {
        let id: Int64
        let createdAt: Date
        let kind: String
        let target: String
        let action: String
        let detail: String?
        let succeeded: Bool
    }

    struct BlockingDrift: Identifiable, Sendable, Equatable {
        var id: String { kind + ":" + expected }
        let kind: String
        let summary: String
        let expected: String
        let actual: String
    }

    struct AuditRunSummary: Identifiable, Sendable, Equatable {
        let id: Int64
        let createdAt: Date
        let totalCount: Int
        let highCount: Int
        let mediumCount: Int
        let lowCount: Int
        let notes: [String]
    }

    struct AuditFindingSnapshot: Sendable, Equatable {
        let itemID: String
        let kind: String
        let title: String
        let severity: Int
        let contentHash: String
        let signals: [String]
        let evidence: [String]
        let path: String?
    }

    struct ReviewDecision: Identifiable, Sendable, Equatable {
        var id: String { itemID }
        let itemID: String
        let kind: String
        let title: String
        let decision: String
        let contentHash: String
        let rationale: String?
        let actionText: String?
        let severity: Int?
        let model: String?
        let updatedAt: Date
    }

    struct ExtensionSnapshot: Identifiable, Sendable, Equatable {
        let id: Int64
        let scannedAt: Date
        let extID: String
        let browser: String
        let profile: String
        let name: String
        let version: String
        let enabled: Bool
        let permissions: [String]
        let hostPermissions: [String]
        let riskLevel: Int
        let issues: [String]
        let contentHash: String

        var key: String { "\(browser)|\(profile)|\(extID)" }
    }

    struct DatabaseStats: Sendable, Equatable {
        let path: String
        let sizeBytes: Int64
        let errorLogCount: Int
        let blockEventCount: Int
        let auditRunCount: Int
        let extensionSnapshotCount: Int
        let reviewDecisionCount: Int
    }

    // MARK: Lifecycle

    let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    init(url: URL = StateStore.defaultURL) {
        self.url = url
        openAndMigrate()
    }

    deinit {
        lock.lock()
        if let db { sqlite3_close(db) }
        db = nil
        lock.unlock()
    }

    private func openAndMigrate() {
        lock.lock()
        defer { lock.unlock() }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        db = handle
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        execLocked("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA busy_timeout = 5000;
            PRAGMA foreign_keys = ON;
            """)
        migrateLocked()
    }

    private func migrateLocked() {
        let version = queryIntLocked("PRAGMA user_version;") ?? 0
        if version < 1 {
            execLocked("""
                CREATE TABLE IF NOT EXISTS error_logs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    created_at REAL NOT NULL,
                    level TEXT NOT NULL,
                    subsystem TEXT NOT NULL,
                    message TEXT NOT NULL,
                    context TEXT
                );
                CREATE INDEX IF NOT EXISTS idx_error_logs_created ON error_logs(created_at DESC);

                CREATE TABLE IF NOT EXISTS block_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    created_at REAL NOT NULL,
                    kind TEXT NOT NULL,
                    target TEXT NOT NULL,
                    action TEXT NOT NULL,
                    detail TEXT,
                    succeeded INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_block_events_created ON block_events(created_at DESC);

                CREATE TABLE IF NOT EXISTS block_state (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS audit_runs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    created_at REAL NOT NULL,
                    total_count INTEGER NOT NULL,
                    high_count INTEGER NOT NULL,
                    medium_count INTEGER NOT NULL,
                    low_count INTEGER NOT NULL,
                    notes_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_audit_runs_created ON audit_runs(created_at DESC);

                CREATE TABLE IF NOT EXISTS audit_findings (
                    run_id INTEGER NOT NULL REFERENCES audit_runs(id) ON DELETE CASCADE,
                    item_id TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    title TEXT NOT NULL,
                    severity INTEGER NOT NULL,
                    content_hash TEXT NOT NULL,
                    signals_json TEXT NOT NULL,
                    evidence_json TEXT NOT NULL,
                    path TEXT,
                    PRIMARY KEY (run_id, item_id)
                );
                CREATE INDEX IF NOT EXISTS idx_audit_findings_item ON audit_findings(item_id);

                CREATE TABLE IF NOT EXISTS review_decisions (
                    item_id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    title TEXT NOT NULL,
                    decision TEXT NOT NULL,
                    content_hash TEXT NOT NULL,
                    rationale TEXT,
                    action_text TEXT,
                    severity INTEGER,
                    model TEXT,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS extension_snapshots (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    scanned_at REAL NOT NULL,
                    ext_id TEXT NOT NULL,
                    browser TEXT NOT NULL,
                    profile TEXT NOT NULL,
                    name TEXT NOT NULL,
                    version TEXT NOT NULL,
                    enabled INTEGER NOT NULL,
                    permissions_json TEXT NOT NULL,
                    host_permissions_json TEXT NOT NULL,
                    risk_level INTEGER NOT NULL,
                    issues_json TEXT NOT NULL,
                    content_hash TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_ext_snap_key ON extension_snapshots(browser, profile, ext_id, scanned_at DESC);
                CREATE INDEX IF NOT EXISTS idx_ext_snap_time ON extension_snapshots(scanned_at DESC);

                PRAGMA user_version = 1;
                """)
        }
    }

    // MARK: Error Logs

    func recordError(level: String, subsystem: String, message: String, context: String? = nil, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let sql = "INSERT INTO error_logs (created_at, level, subsystem, message, context) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        bindText(stmt, 2, level)
        bindText(stmt, 3, subsystem)
        bindText(stmt, 4, message)
        bindOptionalText(stmt, 5, context)
        sqlite3_step(stmt)
        // Keep the latest 1,000 log rows so the database never grows unbounded.
        execLocked("DELETE FROM error_logs WHERE id NOT IN (SELECT id FROM error_logs ORDER BY id DESC LIMIT 1000);")
    }

    func recentErrors(limit: Int = 100) -> [ErrorLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        let sql = "SELECT id, created_at, level, subsystem, message, context FROM error_logs ORDER BY id DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var rows: [ErrorLogEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(ErrorLogEntry(
                id: sqlite3_column_int64(stmt, 0),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                level: columnText(stmt, 2),
                subsystem: columnText(stmt, 3),
                message: columnText(stmt, 4),
                context: columnOptionalText(stmt, 5)
            ))
        }
        return rows
    }

    func clearErrorLogs() {
        lock.lock()
        defer { lock.unlock() }
        execLocked("DELETE FROM error_logs;")
    }

    // MARK: Blocking & Action History + Desired State

    func recordBlockEvent(kind: String, target: String, action: String, detail: String? = nil, succeeded: Bool = true, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let sql = "INSERT INTO block_events (created_at, kind, target, action, detail, succeeded) VALUES (?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        bindText(stmt, 2, kind)
        bindText(stmt, 3, target)
        bindText(stmt, 4, action)
        bindOptionalText(stmt, 5, detail)
        sqlite3_bind_int(stmt, 6, succeeded ? 1 : 0)
        sqlite3_step(stmt)
        execLocked("DELETE FROM block_events WHERE id NOT IN (SELECT id FROM block_events ORDER BY id DESC LIMIT 2000);")
    }

    func recentBlockEvents(kind: String? = nil, limit: Int = 100) -> [BlockEvent] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        let sql = kind == nil
            ? "SELECT id, created_at, kind, target, action, detail, succeeded FROM block_events ORDER BY id DESC LIMIT ?;"
            : "SELECT id, created_at, kind, target, action, detail, succeeded FROM block_events WHERE kind = ? ORDER BY id DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        if let kind {
            bindText(stmt, 1, kind)
            sqlite3_bind_int(stmt, 2, Int32(limit))
        } else {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        }
        var rows: [BlockEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(BlockEvent(
                id: sqlite3_column_int64(stmt, 0),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                kind: columnText(stmt, 2),
                target: columnText(stmt, 3),
                action: columnText(stmt, 4),
                detail: columnOptionalText(stmt, 5),
                succeeded: sqlite3_column_int(stmt, 6) != 0
            ))
        }
        return rows
    }

    func setBlockState(key: String, value: String, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let sql = """
            INSERT INTO block_state (key, value, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        bindText(stmt, 2, value)
        sqlite3_bind_double(stmt, 3, date.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func blockState(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        let sql = "SELECT value FROM block_state WHERE key = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
    }

    func allBlockState() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM block_state;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var map: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            map[columnText(stmt, 0)] = columnText(stmt, 1)
        }
        return map
    }

    /// Validates live macOS firewall / pf posture against the last desired state BigMac saved.
    func validateNetworkPosture(_ posture: TrafficFilter.FirewallPosture) -> [BlockingDrift] {
        let state = allBlockState()
        var drifts: [BlockingDrift] = []

        if let savedIPsRaw = state["pf.blocked_ips"] {
            let expected = decodeStringArray(savedIPsRaw).sorted()
            let actual = posture.blockedIPs.sorted()
            if expected != actual {
                let missing = expected.filter { !actual.contains($0) }
                let added = actual.filter { !expected.contains($0) }
                var parts: [String] = []
                if !missing.isEmpty { parts.append("\(missing.count) saved IP(s) no longer blocked: \(missing.prefix(3).joined(separator: ", "))") }
                if !added.isEmpty { parts.append("\(added.count) unexpected IP(s) in pf: \(added.prefix(3).joined(separator: ", "))") }
                drifts.append(BlockingDrift(
                    kind: "pf.blocked_ips",
                    summary: "Packet Filter (pf) blocklist drifted from saved state — " + parts.joined(separator: "; "),
                    expected: expected.joined(separator: ", "),
                    actual: actual.joined(separator: ", ")
                ))
            }
        }
        if let savedScrub = state["pf.scrub_enabled"] {
            let expected = savedScrub == "1"
            if expected != posture.scrubEnabled {
                drifts.append(BlockingDrift(
                    kind: "pf.scrub_enabled",
                    summary: "Packet scrubbing is \(posture.scrubEnabled ? "on" : "off") in pf, but BigMac last set it \(expected ? "on" : "off").",
                    expected: expected ? "on" : "off",
                    actual: posture.scrubEnabled ? "on" : "off"
                ))
            }
        }
        if let savedFW = state["firewall.enabled"], let liveFW = posture.firewallEnabled {
            let expected = savedFW == "1"
            if expected != liveFW {
                drifts.append(BlockingDrift(
                    kind: "firewall.enabled",
                    summary: "Application Firewall is \(liveFW ? "on" : "off"), but BigMac last set it \(expected ? "on" : "off").",
                    expected: expected ? "on" : "off",
                    actual: liveFW ? "on" : "off"
                ))
            }
        }
        if let savedStealth = state["firewall.stealth"], let liveStealth = posture.stealthMode {
            let expected = savedStealth == "1"
            if expected != liveStealth {
                drifts.append(BlockingDrift(
                    kind: "firewall.stealth",
                    summary: "Firewall Stealth Mode is \(liveStealth ? "on" : "off"), but BigMac last set it \(expected ? "on" : "off").",
                    expected: expected ? "on" : "off",
                    actual: liveStealth ? "on" : "off"
                ))
            }
        }
        return drifts
    }

    /// Validates live `/etc/hosts` status against the last desired hosts state BigMac saved.
    func validateHostsStatus(_ hosts: HostsBlocker.Status) -> BlockingDrift? {
        let state = allBlockState()
        guard let savedInstalled = state["hosts.installed"] else { return nil }
        let expectedOn = savedInstalled == "1"
        if expectedOn && !hosts.installed {
            return BlockingDrift(
                kind: "hosts.installed",
                summary: "System-wide /etc/hosts ad blocking was turned on in BigMac, but its section is missing from /etc/hosts.",
                expected: "installed",
                actual: "missing"
            )
        }
        if !expectedOn && hosts.installed {
            return BlockingDrift(
                kind: "hosts.installed",
                summary: "BigMac's /etc/hosts section is present even though it was last turned off.",
                expected: "off",
                actual: "installed"
            )
        }
        if expectedOn, let expectedFP = state["hosts.fingerprint"], !expectedFP.isEmpty,
           let actualFP = hosts.fingerprint, actualFP != expectedFP {
            return BlockingDrift(
                kind: "hosts.fingerprint",
                summary: "System-wide /etc/hosts blocklist fingerprint changed outside BigMac (expected \(expectedFP), found \(actualFP)).",
                expected: expectedFP,
                actual: actualFP
            )
        }
        return nil
    }

    func savedBlockedIPs() -> [String] {
        guard let raw = blockState(key: "pf.blocked_ips") else { return [] }
        return decodeStringArray(raw)
    }

    func savedScrubEnabled() -> Bool {
        blockState(key: "pf.scrub_enabled") == "1"
    }

    // MARK: Audit Runs & Findings

    @discardableResult
    func recordAuditRun(observations: [AuditItem], notes: [String], severityFor: (AuditItem) -> RiskLevel, at date: Date = Date()) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        let levels = observations.map(severityFor)
        let high = levels.filter { $0 == .high }.count
        let med = levels.filter { $0 == .medium }.count
        let low = levels.filter { $0 == .low }.count

        execLocked("BEGIN IMMEDIATE;")
        let runSQL = "INSERT INTO audit_runs (created_at, total_count, high_count, medium_count, low_count, notes_json) VALUES (?, ?, ?, ?, ?, ?);"
        var runStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, runSQL, -1, &runStmt, nil) == SQLITE_OK, let runStmt else {
            execLocked("ROLLBACK;")
            return nil
        }
        sqlite3_bind_double(runStmt, 1, date.timeIntervalSince1970)
        sqlite3_bind_int(runStmt, 2, Int32(observations.count))
        sqlite3_bind_int(runStmt, 3, Int32(high))
        sqlite3_bind_int(runStmt, 4, Int32(med))
        sqlite3_bind_int(runStmt, 5, Int32(low))
        bindText(runStmt, 6, encodeStringArray(notes))
        let stepOK = sqlite3_step(runStmt) == SQLITE_DONE
        sqlite3_finalize(runStmt)
        guard stepOK else { execLocked("ROLLBACK;"); return nil }
        let runID = sqlite3_last_insert_rowid(db)

        let itemSQL = """
            INSERT OR REPLACE INTO audit_findings
            (run_id, item_id, kind, title, severity, content_hash, signals_json, evidence_json, path)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var itemStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, itemSQL, -1, &itemStmt, nil) == SQLITE_OK, let itemStmt {
            for item in observations {
                sqlite3_reset(itemStmt)
                sqlite3_clear_bindings(itemStmt)
                sqlite3_bind_int64(itemStmt, 1, runID)
                bindText(itemStmt, 2, item.id)
                bindText(itemStmt, 3, item.kind.rawValue)
                bindText(itemStmt, 4, item.title)
                sqlite3_bind_int(itemStmt, 5, Int32(severityFor(item).rawValue))
                bindText(itemStmt, 6, Self.contentHash(for: item))
                bindText(itemStmt, 7, encodeStringArray(item.signals))
                bindText(itemStmt, 8, encodeStringArray(item.evidence.map { Redact.scrub($0) }))
                bindOptionalText(itemStmt, 9, item.path.map { FS.tildePath($0) })
                sqlite3_step(itemStmt)
            }
            sqlite3_finalize(itemStmt)
        }
        // Keep the latest 50 audit runs so history stays fast and compact.
        execLocked("DELETE FROM audit_runs WHERE id NOT IN (SELECT id FROM audit_runs ORDER BY id DESC LIMIT 50);")
        execLocked("COMMIT;")
        return runID
    }

    func recentAuditRuns(limit: Int = 25) -> [AuditRunSummary] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        let sql = "SELECT id, created_at, total_count, high_count, medium_count, low_count, notes_json FROM audit_runs ORDER BY id DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var out: [AuditRunSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(AuditRunSummary(
                id: sqlite3_column_int64(stmt, 0),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                totalCount: Int(sqlite3_column_int(stmt, 2)),
                highCount: Int(sqlite3_column_int(stmt, 3)),
                mediumCount: Int(sqlite3_column_int(stmt, 4)),
                lowCount: Int(sqlite3_column_int(stmt, 5)),
                notes: decodeStringArray(columnText(stmt, 6))
            ))
        }
        return out
    }

    /// Returns `(itemID -> contentHash)` from the most recent recorded audit run (used for cross-restart diffing).
    func latestAuditFindingHashes() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [:] }
        let sql = """
            SELECT item_id, content_hash FROM audit_findings
            WHERE run_id = (SELECT id FROM audit_runs ORDER BY id DESC LIMIT 1);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var map: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            map[columnText(stmt, 0)] = columnText(stmt, 1)
        }
        return map
    }

    func findings(forRun runID: Int64) -> [AuditFindingSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        let sql = """
            SELECT item_id, kind, title, severity, content_hash, signals_json, evidence_json, path
            FROM audit_findings WHERE run_id = ? ORDER BY severity DESC, title ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, runID)
        var out: [AuditFindingSnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(AuditFindingSnapshot(
                itemID: columnText(stmt, 0),
                kind: columnText(stmt, 1),
                title: columnText(stmt, 2),
                severity: Int(sqlite3_column_int(stmt, 3)),
                contentHash: columnText(stmt, 4),
                signals: decodeStringArray(columnText(stmt, 5)),
                evidence: decodeStringArray(columnText(stmt, 6)),
                path: columnOptionalText(stmt, 7)
            ))
        }
        return out
    }

    // MARK: Review Decisions (AI verdicts & user marks)

    func saveReviewDecision(
        itemID: String,
        kind: String,
        title: String,
        decision: String,
        contentHash: String,
        rationale: String? = nil,
        actionText: String? = nil,
        severity: Int? = nil,
        model: String? = nil,
        at date: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let sql = """
            INSERT INTO review_decisions
            (item_id, kind, title, decision, content_hash, rationale, action_text, severity, model, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(item_id) DO UPDATE SET
                kind = excluded.kind,
                title = excluded.title,
                decision = excluded.decision,
                content_hash = excluded.content_hash,
                rationale = excluded.rationale,
                action_text = excluded.action_text,
                severity = excluded.severity,
                model = excluded.model,
                updated_at = excluded.updated_at;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, itemID)
        bindText(stmt, 2, kind)
        bindText(stmt, 3, title)
        bindText(stmt, 4, decision)
        bindText(stmt, 5, contentHash)
        bindOptionalText(stmt, 6, rationale)
        bindOptionalText(stmt, 7, actionText)
        if let severity { sqlite3_bind_int(stmt, 8, Int32(severity)) } else { sqlite3_bind_null(stmt, 8) }
        bindOptionalText(stmt, 9, model)
        sqlite3_bind_double(stmt, 10, date.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func removeReviewDecision(itemID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let sql = "DELETE FROM review_decisions WHERE item_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, itemID)
        sqlite3_step(stmt)
    }

    func reviewDecision(itemID: String) -> ReviewDecision? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        let sql = """
            SELECT item_id, kind, title, decision, content_hash, rationale, action_text, severity, model, updated_at
            FROM review_decisions WHERE item_id = ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, itemID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readReviewDecision(stmt)
    }

    func allReviewDecisions(kind: String? = nil, limit: Int = 500) -> [ReviewDecision] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        let sql = kind == nil
            ? """
              SELECT item_id, kind, title, decision, content_hash, rationale, action_text, severity, model, updated_at
              FROM review_decisions ORDER BY updated_at DESC LIMIT ?;
              """
            : """
              SELECT item_id, kind, title, decision, content_hash, rationale, action_text, severity, model, updated_at
              FROM review_decisions WHERE kind = ? ORDER BY updated_at DESC LIMIT ?;
              """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        if let kind {
            bindText(stmt, 1, kind)
            sqlite3_bind_int(stmt, 2, Int32(limit))
        } else {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        }
        var out: [ReviewDecision] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(readReviewDecision(stmt))
        }
        return out
    }

    private func readReviewDecision(_ stmt: OpaquePointer) -> ReviewDecision {
        let sev: Int? = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 7))
        return ReviewDecision(
            itemID: columnText(stmt, 0),
            kind: columnText(stmt, 1),
            title: columnText(stmt, 2),
            decision: columnText(stmt, 3),
            contentHash: columnText(stmt, 4),
            rationale: columnOptionalText(stmt, 5),
            actionText: columnOptionalText(stmt, 6),
            severity: sev,
            model: columnOptionalText(stmt, 8),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        )
    }

    // MARK: Browser Extension Snapshots & Drift

    /// Returns the most recent saved snapshot for every `(browser|profile|extID)` seen previously.
    func latestExtensionSnapshots() -> [String: ExtensionSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [:] }
        let sql = """
            SELECT s.id, s.scanned_at, s.ext_id, s.browser, s.profile, s.name, s.version,
                   s.enabled, s.permissions_json, s.host_permissions_json, s.risk_level, s.issues_json, s.content_hash
            FROM extension_snapshots s
            INNER JOIN (
                SELECT browser, profile, ext_id, MAX(id) AS max_id
                FROM extension_snapshots
                GROUP BY browser, profile, ext_id
            ) latest ON s.id = latest.max_id;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var out: [String: ExtensionSnapshot] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let snap = readExtensionSnapshot(stmt)
            out[snap.key] = snap
        }
        return out
    }

    func recordExtensionSnapshots(_ snapshots: [ExtensionSnapshot], at date: Date = Date()) {
        guard !snapshots.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        execLocked("BEGIN IMMEDIATE;")
        let sql = """
            INSERT INTO extension_snapshots
            (scanned_at, ext_id, browser, profile, name, version, enabled, permissions_json, host_permissions_json, risk_level, issues_json, content_hash)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            for snap in snapshots {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
                bindText(stmt, 2, snap.extID)
                bindText(stmt, 3, snap.browser)
                bindText(stmt, 4, snap.profile)
                bindText(stmt, 5, snap.name)
                bindText(stmt, 6, snap.version)
                sqlite3_bind_int(stmt, 7, snap.enabled ? 1 : 0)
                bindText(stmt, 8, encodeStringArray(snap.permissions))
                bindText(stmt, 9, encodeStringArray(snap.hostPermissions))
                sqlite3_bind_int(stmt, 10, Int32(snap.riskLevel))
                bindText(stmt, 11, encodeStringArray(snap.issues))
                bindText(stmt, 12, snap.contentHash)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        // Keep the latest 2,500 extension snapshot rows.
        execLocked("DELETE FROM extension_snapshots WHERE id NOT IN (SELECT id FROM extension_snapshots ORDER BY id DESC LIMIT 2500);")
        execLocked("COMMIT;")
    }

    func extensionHistory(browser: String, profile: String, extID: String, limit: Int = 20) -> [ExtensionSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        let sql = """
            SELECT id, scanned_at, ext_id, browser, profile, name, version,
                   enabled, permissions_json, host_permissions_json, risk_level, issues_json, content_hash
            FROM extension_snapshots
            WHERE browser = ? AND profile = ? AND ext_id = ?
            ORDER BY id DESC LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, browser)
        bindText(stmt, 2, profile)
        bindText(stmt, 3, extID)
        sqlite3_bind_int(stmt, 4, Int32(limit))
        var out: [ExtensionSnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(readExtensionSnapshot(stmt))
        }
        return out
    }

    private func readExtensionSnapshot(_ stmt: OpaquePointer) -> ExtensionSnapshot {
        ExtensionSnapshot(
            id: sqlite3_column_int64(stmt, 0),
            scannedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
            extID: columnText(stmt, 2),
            browser: columnText(stmt, 3),
            profile: columnText(stmt, 4),
            name: columnText(stmt, 5),
            version: columnText(stmt, 6),
            enabled: sqlite3_column_int(stmt, 7) != 0,
            permissions: decodeStringArray(columnText(stmt, 8)),
            hostPermissions: decodeStringArray(columnText(stmt, 9)),
            riskLevel: Int(sqlite3_column_int(stmt, 10)),
            issues: decodeStringArray(columnText(stmt, 11)),
            contentHash: columnText(stmt, 12)
        )
    }

    // MARK: Stats & Maintenance

    func stats() -> DatabaseStats {
        lock.lock()
        defer { lock.unlock() }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return DatabaseStats(
            path: url.path,
            sizeBytes: fileSize,
            errorLogCount: queryIntLocked("SELECT COUNT(*) FROM error_logs;") ?? 0,
            blockEventCount: queryIntLocked("SELECT COUNT(*) FROM block_events;") ?? 0,
            auditRunCount: queryIntLocked("SELECT COUNT(*) FROM audit_runs;") ?? 0,
            extensionSnapshotCount: queryIntLocked("SELECT COUNT(*) FROM extension_snapshots;") ?? 0,
            reviewDecisionCount: queryIntLocked("SELECT COUNT(*) FROM review_decisions;") ?? 0
        )
    }

    func clearHistory(keepErrorLogs: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        execLocked("""
            DELETE FROM block_events;
            DELETE FROM block_state;
            DELETE FROM audit_findings;
            DELETE FROM audit_runs;
            DELETE FROM review_decisions;
            DELETE FROM extension_snapshots;
            """)
        if !keepErrorLogs {
            execLocked("DELETE FROM error_logs;")
        }
        execLocked("VACUUM;")
    }

    // MARK: Hashing & JSON helpers

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func contentHash(for item: AuditItem) -> String {
        sha256(item.markContent)
    }

    private func encodeStringArray(_ arr: [String]) -> String {
        guard let data = try? JSONEncoder().encode(arr),
              let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    private func decodeStringArray(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return arr
    }

    // MARK: Low-level SQLite helpers

    private func execLocked(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func queryIntLocked(_ sql: String) -> Int? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ text: String) {
        sqlite3_bind_text(stmt, index, text, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ text: String?) {
        if let text {
            sqlite3_bind_text(stmt, index, text, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private func columnOptionalText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }
}
