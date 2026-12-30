import AppKit
import Foundation

/// Safe, reversible app uninstaller supporting root-owned `.app` bundles (e.g. `.pkg`-installed apps like TeamViewer),
/// running app termination, optional LaunchAgent/LaunchDaemon bootout + removal, and structured error reporting.
///
/// Everything moves to the Trash (root-owned files are staged in a root-owned 0700 folder under `/private/var/tmp`,
/// handed to the user via `chown -h`, and moved to the user's Trash — identical to `Removal.execute`).
enum AppUninstaller {
    struct Outcome: Sendable {
        var removed: [URL] = []
        var failed: [(URL, String)] = []
        var freed: Int64 = 0
        var cancelled = false
        var usedAdmin = false
        var notes: [String] = []
        var rawError: String?

        var appRemoved: Bool { !removed.isEmpty }
    }

    static func isRunning(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Uninstalls an app and optionally its support files and matching LaunchAgents/LaunchDaemons/helpers.
    /// Call off the main actor: may wait briefly for the app to quit and may present the macOS admin prompt.
    static func uninstall(
        _ app: AppInfo,
        includeLeftovers: Bool,
        includeLaunchItems: Bool,
        store: StateStore = .shared
    ) -> Outcome {
        var out = Outcome()
        guard !app.isApple, !FS.isProtected(app.url) else {
            let msg = "Refused: \(app.name) is a protected system application."
            out.failed.append((app.url, msg))
            AppLog.warning("Apps", msg, context: app.url.path, store: store)
            store.recordBlockEvent(kind: "app_uninstall", target: app.name, action: "uninstall", detail: msg, succeeded: false)
            return out
        }

        // 1. Ask any running instance of the app to quit gracefully first.
        if let bundleID = app.bundleID {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if !running.isEmpty {
                for proc in running { proc.terminate() }
                let deadline = Date().addingTimeInterval(2.5)
                while Date() < deadline && running.contains(where: { !$0.isTerminated }) {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                for proc in running where !proc.isTerminated {
                    proc.forceTerminate()
                }
                out.notes.append("Quit running \(app.name)")
            }
        }

        // 2. Build the deduplicated target list.
        var targets: [(url: URL, size: Int64, needsAdmin: Bool)] = [
            (app.url, app.size, app.needsAdmin || AppScanner.requiresAdminToRemove(app.url))
        ]
        if includeLeftovers {
            for u in app.leftovers where !targets.contains(where: { $0.url == u }) {
                targets.append((u, FS.allocatedSize(of: u).bytes, AppScanner.requiresAdminToRemove(u)))
            }
        }
        let selectedLaunch = includeLaunchItems ? app.launchItems : []
        for u in selectedLaunch where !targets.contains(where: { $0.url == u }) {
            targets.append((u, FS.allocatedSize(of: u).bytes, AppScanner.requiresAdminToRemove(u)))
        }

        // 3. Validate safety before touching anything.
        var safeTargets: [(url: URL, size: Int64, needsAdmin: Bool)] = []
        for t in targets {
            if FS.isProtected(t.url) || !FS.parentIsReal(t.url) {
                let reason = "skipped: protected or symlinked path"
                out.failed.append((t.url, reason))
                AppLog.warning("Apps", "Skipped unsafe uninstall target \(t.url.lastPathComponent)", context: "\(t.url.path): \(reason)", store: store)
                continue
            }
            safeTargets.append(t)
        }

        // 4. Unload any user-domain LaunchAgents before trashing.
        var systemPlists: [URL] = []
        for u in selectedLaunch where u.pathExtension == "plist" {
            if u.path.hasPrefix(FS.home.path) {
                _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", u.path], anyStatus: true)
            } else {
                systemPlists.append(u)
            }
        }

        // 5. Try unprivileged Trash first for non-admin targets; promote failures to admin fallback.
        var asRoot: [(url: URL, size: Int64, firstError: String?)] = []
        for t in safeTargets {
            if t.needsAdmin {
                asRoot.append((t.url, t.size, nil))
                continue
            }
            let res = FS.trash([(t.url, t.size)])
            if !res.trashed.isEmpty {
                out.removed.append(t.url)
                out.freed += res.freed
            } else {
                let err = res.failures.first?.1 ?? "could not move to Trash"
                asRoot.append((t.url, t.size, err))
            }
        }

        // 6. Privileged reversible move to Trash for root-owned / permission-denied items (e.g. TeamViewer).
        if !asRoot.isEmpty || !systemPlists.isEmpty {
            out.usedAdmin = true
            var adminCmds: [String] = []
            for plist in systemPlists {
                adminCmds.append("/bin/launchctl bootout system \(Removal.q(plist.path)) 2>/dev/null")
            }
            // Stop helper processes running from inside the app bundle (e.g. TeamViewer_Service / Desktop).
            let bundlePrefix = app.url.standardizedFileURL.path + "/"
            let escapedPrefix = Removal.exactProgramPattern(bundlePrefix)
                .replacingOccurrences(of: "([[:space:]]|$)", with: "")
            adminCmds.append("/usr/bin/pkill -f -- \(Removal.q(escapedPrefix)) 2>/dev/null")

            let stage = "/private/var/tmp/BigMac removal \(UUID().uuidString)"
            var rootTargets = asRoot
            if !rootTargets.isEmpty {
                let moves = Removal.rootMoves(rootTargets.map(\.url), stage: stage)
                adminCmds += moves.commands
                for skipped in moves.skipped {
                    out.failed.append((skipped, "skipped: parent folder could not be verified"))
                    rootTargets.removeAll { $0.url == skipped }
                }
            }

            let joined = adminCmds.joined(separator: "; ") + "; true"
            let script = "do shell script \"\(Removal.appleScriptEscape(joined))\" with administrator privileges"
            let exec = runAdminScript(script)
            if !exec.succeeded {
                if exec.cancelled {
                    out.cancelled = true
                } else {
                    out.rawError = exec.stderr
                }
            }

            // Move the user-owned staging folder into the user's Trash so everything stays recoverable.
            if FileManager.default.fileExists(atPath: stage) {
                let left = try? FileManager.default.contentsOfDirectory(atPath: stage)
                if left?.isEmpty == true {
                    try? FileManager.default.removeItem(atPath: stage)
                } else if left == nil || (try? FileManager.default.trashItem(at: URL(filePath: stage), resultingItemURL: nil)) == nil {
                    out.notes.append("Moved items are in \(stage); move that folder to the Trash if needed.")
                }
            }

            for item in rootTargets {
                let stillExists = FileManager.default.fileExists(atPath: item.url.path)
                    || (try? FileManager.default.destinationOfSymbolicLink(atPath: item.url.path)) != nil
                if stillExists {
                    let reason: String
                    if out.cancelled {
                        reason = "administrator password prompt was cancelled"
                    } else if let raw = out.rawError, !raw.isEmpty {
                        reason = raw
                    } else if let firstErr = item.firstError {
                        reason = firstErr
                    } else {
                        reason = "macOS refused to move \(item.url.lastPathComponent) (check Privacy & Security → App Management or Full Disk Access, or quit any helper daemon)"
                    }
                    out.failed.append((item.url, reason))
                } else {
                    out.removed.append(item.url)
                    out.freed += item.size
                }
            }
        }

        // 7. Log outcome and errors into SQLite + AppLog so failures are never silent.
        if !out.failed.isEmpty {
            let summary = out.failed.map { "\(FS.tildePath($0.0)): \($0.1)" }.joined(separator: "; ")
            AppLog.error("Apps", "Failed to uninstall \(app.name)", context: summary, store: store)
            store.recordBlockEvent(kind: "app_uninstall", target: app.name, action: "uninstall",
                                   detail: summary, succeeded: false)
        } else {
            let detail = "Moved \(out.removed.count) item(s) (\(out.freed.bytes)) to Trash" + (out.usedAdmin ? " (admin)" : "")
            AppLog.info("Apps", "Uninstalled \(app.name)", context: detail, store: store)
            store.recordBlockEvent(kind: "app_uninstall", target: app.name, action: "uninstall",
                                   detail: detail, succeeded: true)
        }

        return out
    }

    private static func runAdminScript(_ script: String) -> (succeeded: Bool, cancelled: Bool, stderr: String) {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.environment = Shell.childEnvironment()
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch {
            return (false, false, error.localizedDescription)
        }
        nonisolated(unsafe) var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        _ = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if p.terminationStatus == 0 {
            return (true, false, "")
        }
        let cancelled = errText.contains("-128") || errText.localizedCaseInsensitiveContains("User canceled")
        return (false, cancelled, errText)
    }
}
