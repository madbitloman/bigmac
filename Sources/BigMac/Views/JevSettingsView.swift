import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window (BigMac > Settings…, ⌘,): standard tabs of grouped forms, like System Settings.
struct SettingsView: View {
    private enum Tab: String, CaseIterable {
        case general = "General"
        case triage = "AI Triage"
        case jev = "TypeSafe Jev"
        case diagnostics = "Diagnostics"

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .triage: "sparkle"
            case .jev: "brain"
            case .diagnostics: "doc.text.magnifyingglass"
            }
        }
    }
    @State private var tab = Tab.general
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button { tab = item } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(tab == item ? Theme.accent : Theme.text)
                            .background(tab == item ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == item ? [.isSelected] : [])
                }
            }.padding(12)
            Divider()
            switch tab {
            case .general: GeneralSettings()
            case .triage: TriageSettings()
            case .jev: JevSettingsTab()
            case .diagnostics: DiagnosticsSettingsTab()
            }
        }
        .frame(width: 640)
        .frame(minHeight: 520)
    }
}

private struct GeneralSettings: View {
    @AppStorage("showMenuBar") private var showMenuBar = true
    @State private var fullDiskAccess = FS.hasFullDiskAccess

    var body: some View {
        Form {
            Section("Menu Bar") {
                Toggle(isOn: $showMenuBar) {
                    Text("Show BigMac in the menu bar")
                    Text("Quick scans and a Mac summary. Closing the window keeps BigMac in the menu bar.")
                }
            }
            Section("Permissions") {
                LabeledContent("Full Disk Access") {
                    Pill(text: fullDiskAccess ? "Granted" : "Not granted", tint: fullDiskAccess ? Theme.green : Theme.orange)
                }
                Text("Unlocks protected caches, Mail data and other restricted folders for a more complete scan. BigMac reads them only when you ask.")
                    .font(Theme.small).foregroundStyle(Theme.secondary)
                HStack {
                    Button("Open System Settings", action: openFullDiskAccessSettings)
                    Button("Refresh") { fullDiskAccess = FS.hasFullDiskAccess }
                }
            }
            Section("About BigMac") {
                HStack(spacing: 12) {
                    CeramicBurgerReliefView(size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("BigMac \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.4")").font(.headline)
                        Text("Local first. No automatic scans or background daemons. Optional AI sends data only when enabled; details are in each AI tab.")
                            .font(Theme.small).foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fullDiskAccess = FS.hasFullDiskAccess
        }
    }
}

private struct TriageSettings: View {
    @Environment(AuditModel.self) private var audit
    @State private var providerKey = ""
    @State private var keyRevision = 0

    var body: some View {
        @Bindable var audit = audit
        Form {
            Section {
                Picker("Provider", selection: $audit.provider) {
                    ForEach(InferenceProvider.allCases) { Text($0.title).tag($0) }
                }
                if audit.provider == .openai {
                    TextField("Base URL", text: $audit.openAIBaseURL, prompt: Text("https://api.openai.com/v1"))
                        .font(Theme.mono)
                    TextField("Model", text: $audit.openAIModel, prompt: Text("model id"))
                        .font(Theme.mono)
                } else {
                    Picker("Model", selection: $audit.model) {
                        ForEach(audit.provider.models, id: \.0) { Text($0.1).tag($0.0) }
                    }
                }
                if audit.provider == .bedrock {
                    LabeledContent("AWS") {
                        Text("\(TypeSafeKey.awsProfile) · \(TypeSafeKey.awsRegion)").font(Theme.mono).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Security Audit")
            } footer: {
                Text(audit.provider == .openai
                     ? "The base URL ends in /v1: https, or http://localhost for Ollama and LM Studio. The model must support tool calling."
                     : "Where flagged items go when you click Run audit or Ask AI. Haiku 5.5 is about 10× cheaper than Haiku 4.5 at list price.")
                    .formFooter()
            }
            if audit.provider != .bedrock {
                Section {
                    LabeledContent("Status") { Text(keyStatus).foregroundStyle(.secondary) }
                    HStack {
                        SecureField("API key", text: $providerKey, prompt: Text(audit.provider == .anthropic ? "sk-ant-…" : "sk-…"))
                            .font(Theme.mono)
                        Button("Save") {
                            InferenceKeys.save(providerKey.trimmed, for: audit.provider, server: keyServer)
                            providerKey = ""
                            keyRevision += 1
                        }
                        .disabled(providerKey.trimmed.isEmpty || (audit.provider == .openai && keyServer.flatMap(InferenceKeys.origin) == nil))
                        Button("Forget") {
                            InferenceKeys.delete(audit.provider, server: keyServer)
                            keyRevision += 1
                        }
                        .disabled(InferenceKeys.read(audit.provider, server: keyServer) == nil)
                    }
                } header: {
                    Text("API Key")
                }
                .id(keyRevision)
            }
            Section {
                Text("Flagged items go out under opaque ids with secrets and your home path redacted: launch-item commands, process paths, remote IPs, extension and certificate names. At most \(AuditTriage.maxCalls) calls of \(AuditTriage.batchSize) items per audit. API keys stay in your Keychain. An OpenAI-compatible key is saved for one server and only ever sent there; change the base URL and it needs its own key.")
                    .font(Theme.small).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// The server an OpenAI-compatible key is saved for: the base URL, parsed exactly as AuditModel.client parses it.
    private var keyServer: URL? { audit.provider == .openai ? URL(string: audit.openAIBaseURL) : nil }

    private var keyStatus: String {
        let provider = audit.provider, server = keyServer
        if InferenceKeys.envKeyApplies(provider, server: server), let env = provider.envKey,
           ProcessInfo.processInfo.environment[env]?.isEmpty == false { return "Using \(env) from the environment." }
        let origin = server.flatMap(InferenceKeys.origin)
        if InferenceKeys.read(provider, server: server) != nil { return origin.map { "Saved in your Keychain for \($0)." } ?? "Saved in your Keychain." }
        guard provider == .openai else { return "Not set." }
        return origin.map { "No key for \($0). Local servers usually need none." } ?? "Enter a valid base URL first."
    }
}

private struct JevSettingsTab: View {
    @Environment(JevSettings.self) private var jev
    @State private var manualKey = ""

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") { Pill(text: jev.status, tint: jev.client == nil ? Theme.tertiary : Theme.green) }
                LabeledContent("Model") { Text(jev.client?.model ?? "–").font(Theme.mono).foregroundStyle(.secondary) }
                LabeledContent {
                    HStack {
                        if jev.busy { ProgressView().controlSize(.small) }
                        Button("Fetch from AWS") { Task { await jev.fetchFromAWS() } }.disabled(jev.busy)
                        Button("Forget") { jev.disconnect() }.disabled(jev.client == nil)
                    }
                } label: {
                    Text("API key")
                    Text("SSM \(TypeSafeKey.ssmName), stored in your Keychain.")
                }
                HStack {
                    SecureField("Paste key", text: $manualKey, prompt: Text("sk-…")).font(Theme.mono)
                    Button("Save") {
                        TypeSafeKey.keychainSave(manualKey)
                        jev.connect(manualKey, source: "Keychain")
                        manualKey = ""
                    }
                    .disabled(manualKey.isEmpty)
                }
            } footer: {
                Text("Jev judges which cache items are safe to delete, which apps look like drivers or dependencies, and how suspicious a connection looks. It runs only when you click Ask Jev or turn on Auto-Jev, and sends paths, app names, process paths and remote IPs to api.typesafe.ai.")
                    .formFooter()
            }
        }
        .formStyle(.grouped)
    }
}

private struct DiagnosticsSettingsTab: View {
    @State private var stats = StateStore.shared.stats()
    @State private var errors = StateStore.shared.recentErrors(limit: 40)
    @State private var note: String?
    @State private var confirmClearHistory = false

    private func reload() {
        stats = StateStore.shared.stats()
        errors = StateStore.shared.recentErrors(limit: 40)
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "BigMac-Diagnostics-\(Int(Date().timeIntervalSince1970)).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AppLog.exportDiagnostics().write(to: url, atomically: true, encoding: .utf8)
            note = "Exported redacted diagnostic report to \(FS.tildePath(url))."
        } catch {
            note = "Could not save report: \(error.localizedDescription)"
        }
    }

    var body: some View {
        Form {
            Section("Local SQLite State & History") {
                LabeledContent("Database") {
                    Text(FS.tildePath(URL(filePath: stats.path))).font(Theme.mono).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                LabeledContent("Size") { Text(stats.sizeBytes.bytes).monospacedDigit() }
                LabeledContent("Tracked Records") {
                    Text("\(stats.auditRunCount) audit runs · \(stats.extensionSnapshotCount) extension snapshots · \(stats.blockEventCount) block/action events · \(stats.reviewDecisionCount) reviews")
                        .font(Theme.small).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("Reveal DB in Finder") { revealInFinder(StateStore.shared.url) }
                    Button("Reveal Log File") { revealInFinder(AppLog.logFileURL) }
                        .disabled(!FileManager.default.fileExists(atPath: AppLog.logFileURL.path))
                    Spacer()
                    Button("Clear History…", role: .destructive) { confirmClearHistory = true }
                }
            }

            Section("Error & Bug Logs (\(errors.count))") {
                if let note {
                    Text(note).font(Theme.small).foregroundStyle(Theme.green)
                }
                HStack(spacing: 8) {
                    Button("Copy Bug Report") {
                        copyText(AppLog.exportDiagnostics())
                        note = "Copied redacted diagnostic report to clipboard."
                    }
                    Button("Export Bug Report…", action: exportReport)
                    Button("Refresh", action: reload)
                    Spacer()
                    Button("Clear Logs") {
                        StateStore.shared.clearErrorLogs()
                        reload()
                        note = "Cleared error logs."
                    }.disabled(errors.isEmpty)
                }

                if errors.isEmpty {
                    Text("No errors or warnings recorded.").font(Theme.small).foregroundStyle(Theme.secondary)
                } else {
                    ForEach(errors.prefix(20)) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Pill(text: entry.level, tint: entry.level == "ERROR" ? Theme.red : entry.level == "WARN" ? Theme.orange : Theme.secondary, dot: false)
                                Text(entry.subsystem).font(Theme.label).foregroundStyle(Theme.secondary)
                                Spacer()
                                Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(Theme.mono).foregroundStyle(Theme.tertiary)
                            }
                            Text(entry.message).font(Theme.small).foregroundStyle(Theme.text).textSelection(.enabled)
                            if let ctx = entry.context, !ctx.isEmpty {
                                Text(ctx).font(Theme.mono).foregroundStyle(Theme.secondary).lineLimit(2).textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
        .confirmationDialog("Clear saved audit, extension, and blocking history?", isPresented: $confirmClearHistory) {
            Button("Clear History", role: .destructive) {
                StateStore.shared.clearHistory(keepErrorLogs: true)
                reload()
                note = "Cleared local history database."
            }
        } message: {
            Text("Keychain-signed false-positive and trust marks stay intact; saved run history, snapshots, and drift baselines are removed.")
        }
    }
}
