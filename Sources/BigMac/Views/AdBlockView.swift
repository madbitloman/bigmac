import SwiftUI

/// Ad & Pop-up Blocking: truthful Safari blocking controls, allowed sites, installed browsers, and system-wide /etc/hosts blocking.
struct AdBlockView: View {
    @Environment(AdBlockModel.self) private var model
    @State private var newSite = ""
    @State private var siteRejected = false
    @State private var confirmSystemWide: Bool?
    var scrollTo: String?

    var body: some View {
        if model.included { pane } else { notIncluded }
    }

    private var notIncluded: some View {
        PaneView(title: "Ad & Pop-up Blocking", status: "Not included in this build") {
            EmptyView()
        } content: {
            CardColumn {
                Card("Ad blocking isn't included in this build", symbol: "hand.raised") {
                    Text("This copy of BigMac was built without its ad and pop-up blocker, so it adds nothing to Safari or to other browsers, and it leaves /etc/hosts alone. Everything else in BigMac works as usual.")
                        .font(Theme.body).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    Note("BigMac's released app includes it.")
                }
            }
        }
    }

    private var pane: some View {
        PaneView(title: "Ad & Pop-up Blocking", status: status, busy: model.hostsBusy) {
            Text("Safari blocking").font(Theme.small).foregroundStyle(Theme.secondary)
            Toggle("Safari blocking", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.regular)
                .help(model.isEnabled ? "Turn off BigMac's blocking in Safari" : "Turn on BigMac's blocking in Safari")
        } content: {
            ScrollViewReader { proxy in
                CardColumn {
                    if let message = model.message {
                        Callout(symbol: "exclamationmark.triangle", text: message, actionTitle: "Dismiss") { model.message = nil }
                    }
                    if let drift = model.hostsDrift {
                        Callout(
                            symbol: "exclamationmark.shield",
                            text: drift.summary,
                            tint: Theme.orange,
                            actionTitle: drift.expected == "off" ? "Accept current" : "Re-apply /etc/hosts",
                            dismiss: { model.acceptCurrentHostsBaseline() },
                            action: {
                                if drift.expected == "off" {
                                    model.acceptCurrentHostsBaseline()
                                } else {
                                    confirmSystemWide = true
                                }
                            }
                        )
                    }
                    if model.showLayoutNotice {
                        Callout(symbol: "puzzlepiece.extension", text: "BigMac's pop-up blocker and YouTube ad skipper are now one Safari extension, BigMac Pop-up and YouTube Blocker. Check that it's on in Safari's Extensions settings; the separate YouTube Ad Skipper is gone.",
                                tint: Theme.blue, actionTitle: "OK") { model.dismissLayoutNotice() }
                    }
                    if !model.isEnabled {
                        Callout(symbol: "hand.raised", text: "BigMac's Safari blocking is off. Your category choices below are kept.", tint: Theme.secondary)
                    }
                    if model.linkedToSafari && model.isEnabled && (model.blockerEnabled != true || model.webExtensionEnabled != true) {
                        safariSetup
                    }
                    categories
                    allowed
                    SectionHeader("Browsers").id("browsers")
                    safari
                    BrowserExtensionCard()
                    SectionHeader("System-Wide")
                    systemWide
                    credits
                }
                .onAppear { if let scrollTo { proxy.scrollTo(scrollTo, anchor: .top) } }
            }
        }
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirmSystemWide != nil }, set: { if !$0 { confirmSystemWide = nil } })) {
            if let on = confirmSystemWide {
                Button(on ? "Turn On" : "Turn Off") { Task { await model.setSystemWide(on) } }
            }
        } message: {
            Text("BigMac edits only its own section of /etc/hosts. macOS will ask for your password.")
        }
    }

    private var status: String {
        var parts: [String] = []
        if !model.isEnabled {
            parts.append("Safari blocking off")
        } else {
            let stateText: String = {
                guard model.linkedToSafari else { return "\(model.ruleCount.formatted()) Safari rules ready" }
                switch (model.blockerEnabled, model.webExtensionEnabled) {
                case (true?, true?): return "On in Safari · \(model.ruleCount.formatted()) rules · \(model.blockedPopups.formatted()) pop-ups stopped"
                case (true?, _), (_, true?): return "Partly on in Safari (one extension off)"
                default: return "Not enabled in Safari yet"
                }
            }()
            parts.append(stateText)
        }
        if model.hosts.installed { parts.append("\(model.hosts.entries.formatted()) hosts blocked system-wide") }
        return parts.joined(separator: " · ")
    }

    private var confirmTitle: String {
        confirmSystemWide == true ? "Block \(model.hostsAvailable.formatted()) ad and tracker servers in every app?" : "Turn off system-wide blocking?"
    }

    // MARK: Cards

    private var safariSetup: some View {
        Card("Finish Safari Setup", symbol: "safari") {
            Text("Turn on both extensions in Safari to block ads and unwanted pop-ups.")
                .font(Theme.small).foregroundStyle(Theme.secondary)
            Label("Ad & tracker blocking", systemImage: model.blockerEnabled == true ? "checkmark.circle.fill" : "circle")
                .font(Theme.body)
                .foregroundStyle(model.blockerEnabled == true ? Theme.green : Theme.secondary)
            Label("Pop-up & YouTube blocking", systemImage: model.webExtensionEnabled == true ? "checkmark.circle.fill" : "circle")
                .font(Theme.body)
                .foregroundStyle(model.webExtensionEnabled == true ? Theme.green : Theme.secondary)
            Button("Open Safari Extensions Settings", action: model.openSafariExtensions).buttonStyle(.primary)
        }
    }

    private var categories: some View {
        Card("Block in Safari", trailing: model.isEnabled ? "\(model.ruleCount.formatted()) rules" : "Off") {
            CardRows {
                ForEach(Self.categoryOrder) { category in
                    SettingRow(title: category.title, detail: detail(for: category)) {
                        Toggle("Block \(category.title.lowercased()) in Safari",
                               isOn: Binding(get: { model.isOn(category) }, set: { model.set(category, on: $0) }))
                            .toggleStyle(.switch).labelsHidden()
                    }
                }
            }
            .disabled(!model.isEnabled)
            .opacity(model.isEnabled ? 1 : 0.55)
            Note("Applies to Safari. The extension for Chrome and Firefox keeps its own settings under its toolbar button.")
        }
    }

    private static let categoryOrder: [AdBlockCategory] = [.ads, .trackers, .popups, .strictPopups, .annoyances, .social, .youtube]

    private func detail(for category: AdBlockCategory) -> String {
        if category == .youtube, !model.youTubeSkipperBundled, model.linkedToSafari {
            return category.detail + ". Not included in this copy of BigMac."
        }
        return category.detail
    }

    private var safari: some View {
        Card("Safari", accessory: {
            Button { model.openSafariExtensions() } label: { ActionLabel("Open Safari Extensions Settings", symbol: "gearshape") }
                .buttonStyle(.ghost).disabled(!model.linkedToSafari)
        }) {
            HStack(spacing: 8) {
                BrowserAppIcon(bundleID: "com.apple.Safari", size: 20)
                Text("Native Safari extensions, controlled by the switches above.")
                    .font(Theme.small).foregroundStyle(Theme.secondary)
            }
            CardRows {
                extensionRow(title: "BigMac Ad Blocker",
                             detail: "Ads, trackers, pop-up networks and cookie notices. \(model.ruleCount.formatted()) rules. Never sees your pages.",
                             enabled: model.blockerEnabled)
                extensionRow(title: "BigMac Pop-up and YouTube Blocker",
                             detail: "Stops tabs and windows opened without your click and skips YouTube ads. \(model.blockedPopups.formatted()) pop-ups stopped.",
                             enabled: model.webExtensionEnabled)
            }
            if !model.linkedToSafari {
                Note("Open BigMac.app (not a development build) to use the Safari extensions.")
            } else if model.blockerEnabled != true || model.webExtensionEnabled != true {
                Note("Switch both on in Safari → Settings → Extensions. The pop-up blocker needs page access to tell your clicks apart from a site's script; it sends nothing anywhere.")
            }
        }
    }

    private func extensionRow(title: String, detail: String, enabled: Bool?) -> some View {
        SettingRow(title: title, detail: detail) {
            switch enabled {
            case true?: Pill(text: "On", tint: Theme.green)
            case false?: Pill(text: "Off in Safari", tint: Theme.tertiary)
            case nil: EmptyView()
            }
        }
    }

    private var allowed: some View {
        Card("Allowed Sites", trailing: "\(model.settings.allowedDomains.count)") {
            if !model.settings.allowedDomains.isEmpty {
                CardRows {
                    ForEach(model.settings.allowedDomains, id: \.self) { domain in
                        Row {
                            Text(domain)
                            Spacer()
                            Button { model.removeAllowed(domain) } label: {
                                Image(systemName: "minus.circle.fill").frame(width: 24, height: 24)
                            }
                            .buttonStyle(.borderless).foregroundStyle(Theme.secondary)
                            .help("Block on \(domain) again")
                            .accessibilityLabel("Remove \(domain) from allowed sites")
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                InlineTextField(text: $newSite, prompt: "Allow a site (e.g. example.com)", onSubmit: add)
                    .onChange(of: newSite) { siteRejected = false }
                Button("Add", action: add).buttonStyle(.ghost).disabled(newSite.trimmed.isEmpty)
            }
            Note(siteRejected ? "That isn't a site name. Enter something like example.com."
                              : "Nothing is blocked on these sites. They are also excluded from the system-wide hosts list.",
                 color: siteRejected ? Theme.red : Theme.secondary)
        }
    }

    private func add() {
        if model.allow(newSite) { newSite = "" } else { siteRejected = true }
    }

    private var systemWide: some View {
        Card("Block via /etc/hosts", trailing: "Needs admin password") {
            CardRows {
                SettingRow(title: "Block ad and tracker servers in every app", detail: systemWideDetail) {
                    if model.hostsBusy { ScanSweepBadge(tint: Theme.secondary, size: 14) }
                    if model.hosts.installed {
                        if !model.hostsUpToDate {
                            Button("Update…") { confirmSystemWide = true }.buttonStyle(.ghost).disabled(model.hostsBusy)
                        }
                        Button("Turn Off…") { confirmSystemWide = false }.buttonStyle(.ghost).disabled(model.hostsBusy)
                    } else {
                        Button("Turn On…") { confirmSystemWide = true }.buttonStyle(.ghost).disabled(model.hostsBusy || model.hosts.malformed)
                    }
                }
            }
            Note("Blocks whole servers across all apps via BigMac's marked section in /etc/hosts. Browsers using their own DNS-over-HTTPS, and some VPNs, bypass it.")
        }
    }

    private var systemWideDetail: String {
        if model.hosts.malformed { return "BigMac's section of /etc/hosts is damaged; fix it by hand first." }
        guard model.hosts.installed else { return "Off. \(model.hostsAvailable.formatted()) servers ready to block." }
        return model.hostsUpToDate
            ? "On: \(model.hosts.entries.formatted()) servers blocked."
            : "On: \(model.hosts.entries.formatted()) servers blocked. Allowed sites changed; update to apply."
    }

    private var credits: some View {
        Card("Block Lists") {
            CardRows {
                ForEach(model.filterLists) { list in
                    SettingRow(title: list.title, detail: "\(list.ruleCount.formatted()) rules · version \(list.version)") {
                        Link(list.license, destination: URL(string: list.homepage) ?? URL(string: "https://easylist.to")!)
                    }
                }
                SettingRow(title: "StevenBlack hosts", detail: "System-wide server list") {
                    Link("MIT", destination: URL(string: "https://github.com/StevenBlack/hosts")!)
                }
            }
        }
    }
}

/// Title and grey detail on the left, controls on the right, as in a settings list.
struct SettingRow<Trailing: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        Row {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(Theme.small).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            HStack(spacing: 10) { trailing }
        }
    }
}

/// A small heading between groups of cards.
struct SectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(Theme.label).foregroundStyle(Theme.tertiary)
            .textCase(.uppercase).padding(.top, 8).padding(.leading, 4)
    }
}

/// Explanatory grey text at the bottom of a card.
struct Note: View {
    let text: String
    var color: Color = Theme.secondary
    init(_ text: String, color: Color = Theme.secondary) { (self.text, self.color) = (text, color) }

    var body: some View {
        Text(text).font(Theme.small).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}
