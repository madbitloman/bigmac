import Foundation
import os

/// Local structured error & diagnostic logger.
/// Writes redacted messages to Apple's unified log (`os.Logger`), the local SQLite database (`StateStore`),
/// and a size-capped rotating text log at `~/Library/Logs/BigMac/bigmac.log`.
/// Never phones home; exports a redacted bug report only when the user clicks Copy / Export in Settings.
enum AppLog {
    enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    static let logFileURL: URL = FS.home.appending(path: "Library/Logs/BigMac/bigmac.log")
    private static let fileLock = NSLock()
    private static let maxLogBytes: UInt64 = 512 * 1024

    private static let osLog = Logger(subsystem: "com.bigmac.app", category: "app")

    static func info(_ subsystem: String, _ message: String, context: String? = nil, store: StateStore = .shared) {
        log(.info, subsystem: subsystem, message: message, context: context, store: store)
    }

    static func warning(_ subsystem: String, _ message: String, context: String? = nil, store: StateStore = .shared) {
        log(.warning, subsystem: subsystem, message: message, context: context, store: store)
    }

    static func error(_ subsystem: String, _ message: String, context: String? = nil, store: StateStore = .shared) {
        log(.error, subsystem: subsystem, message: message, context: context, store: store)
    }

    static func log(_ level: Level, subsystem: String, message: String, context: String? = nil, store: StateStore = .shared) {
        let safeMessage = Redact.scrub(message, limit: 1000)
        let safeContext = context.map { Redact.scrub($0, limit: 2000) }
        switch level {
        case .info:
            osLog.info("[\(subsystem, privacy: .public)] \(safeMessage, privacy: .public)")
        case .warning:
            osLog.warning("[\(subsystem, privacy: .public)] \(safeMessage, privacy: .public)")
        case .error:
            osLog.error("[\(subsystem, privacy: .public)] \(safeMessage, privacy: .public)")
        }
        store.recordError(level: level.rawValue, subsystem: subsystem, message: safeMessage, context: safeContext)
        appendToRotatingFile(level: level, subsystem: subsystem, message: safeMessage, context: safeContext)
    }

    private static func appendToRotatingFile(level: Level, subsystem: String, message: String, context: String?) {
        fileLock.lock()
        defer { fileLock.unlock() }
        let fm = FileManager.default
        let dir = logFileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? UInt64, size > maxLogBytes {
            let rotated = dir.appending(path: "bigmac.log.1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: logFileURL, to: rotated)
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let ctxPart = context.map { " | \($0.replacingOccurrences(of: "\n", with: " "))" } ?? ""
        let line = "[\(stamp)] [\(level.rawValue)] [\(subsystem)] \(message.replacingOccurrences(of: "\n", with: " "))\(ctxPart)\n"
        guard let data = line.data(using: .utf8) else { return }
        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: data, attributes: [.posixPermissions: 0o600])
        } else if let handle = try? FileHandle(forWritingTo: logFileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    /// Generates a redacted plain-text / Markdown diagnostic report suitable for bug reports.
    static func exportDiagnostics(store: StateStore = .shared) -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let dbStats = store.stats()
        let errors = store.recentErrors(limit: 40)
        let events = store.recentBlockEvents(limit: 30)
        let runs = store.recentAuditRuns(limit: 5)

        var lines: [String] = [
            "# BigMac Diagnostic Report",
            "",
            "- Generated: \(ISO8601DateFormatter().string(from: Date()))",
            "- App Version: \(version) (build \(build))",
            "- macOS: \(osVersion)",
            "- Full Disk Access: \(FS.hasFullDiskAccess ? "Granted" : "Not granted")",
            "- State DB: \(dbStats.sizeBytes.bytes) (\(dbStats.errorLogCount) logs, \(dbStats.blockEventCount) block/action events, \(dbStats.auditRunCount) audit runs, \(dbStats.extensionSnapshotCount) extension snapshots)",
            "",
            "## Recent Errors & Warnings (\(errors.count))",
            "",
        ]
        let fmt = ISO8601DateFormatter()
        if errors.isEmpty {
            lines.append("_No errors recorded._")
        } else {
            for entry in errors {
                let ctx = entry.context.map { " — `\($0)`" } ?? ""
                lines.append("- `\(fmt.string(from: entry.createdAt))` **[\(entry.level)]** `\(entry.subsystem)`: \(entry.message)\(ctx)")
            }
        }
        lines += ["", "## Recent Blocking & Removal Events (\(events.count))", ""]
        if events.isEmpty {
            lines.append("_No blocking or removal events recorded._")
        } else {
            for ev in events {
                let status = ev.succeeded ? "ok" : "failed"
                let detail = ev.detail.map { " — \($0)" } ?? ""
                lines.append("- `\(fmt.string(from: ev.createdAt))` [\(status)] `\(ev.kind)` \(ev.action) `\(ev.target)`\(detail)")
            }
        }
        if !runs.isEmpty {
            lines += ["", "## Recent Audit Runs (\(runs.count))", ""]
            for run in runs {
                lines.append("- `\(fmt.string(from: run.createdAt))`: \(run.totalCount) observations (\(run.highCount) high, \(run.mediumCount) medium, \(run.lowCount) low)")
            }
        }
        return lines.map { Redact.scrub($0, limit: 2000) }.joined(separator: "\n")
    }
}
