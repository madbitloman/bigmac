import SwiftUI

/// "Other Browsers": one clean row per detected Chromium/Firefox browser with its real macOS app icon
/// and on-demand setup instructions (or direct Store / signed .xpi install when available).
struct BrowserExtensionCard: View {
    @Environment(AdBlockModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedBrowserID: String?

    var body: some View {
        Card("Chrome and Firefox", trailing: model.browserExtension.map { "Version \($0.version)" }) {
            if let bundled = model.browserExtension {
                CardRows {
                    SettingRow(title: bundled.name,
                               detail: "Ad, tracker, pop-up and YouTube blocking for Chromium browsers and Firefox. Keeps its own settings under its toolbar button.") {
                        Button { model.showBrowserExtension() } label: { ActionLabel("Show in Finder", symbol: "folder") }
                            .buttonStyle(.ghost)
                    }
                }
                if let note = model.browserExtensionNote {
                    Text(note).font(Theme.small).foregroundStyle(Theme.green)
                }
                if model.browsers.isEmpty {
                    Note("No Chrome, Brave, Edge, Arc, Vivaldi, Opera or Firefox found on this Mac.")
                } else {
                    Hairline()
                    CardRows {
                        ForEach(model.browsers) { browser in
                            browserRow(browser)
                        }
                    }
                }
            } else {
                Note("This copy of BigMac was built without the Chrome and Firefox extension.")
            }
        }
    }

    private func browserRow(_ browser: BrowserExtension.Browser) -> some View {
        let open = expandedBrowserID == browser.id
        return VStack(alignment: .leading, spacing: 0) {
            Row(selected: open) {
                Button {
                    withAnimation(reduceMotion ? nil : Motion.disclosure) {
                        expandedBrowserID = open ? nil : browser.id
                    }
                } label: {
                    HStack(spacing: 10) {
                        BrowserAppIcon(bundleID: browser.id, size: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(browser.name).fontWeight(.medium).foregroundStyle(Theme.text)
                            Text(browserSubtitle(browser)).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                browserPrimaryAction(browser)

                Button {
                    withAnimation(reduceMotion ? nil : Motion.disclosure) {
                        expandedBrowserID = open ? nil : browser.id
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(open ? "Hide" : "Show") \(browser.name) setup steps")
            }

            if open {
                browserDetails(browser)
                    .padding(.leading, 40).padding(.trailing, 12).padding(.vertical, 8)
            }
        }
    }

    private func browserSubtitle(_ browser: BrowserExtension.Browser) -> String {
        switch browser.engine {
        case .chromium:
            if model.chromeWebStoreID != nil { return "Available via Chrome Web Store" }
            return "Load unpacked in Developer mode"
        case .firefox:
            if model.signedFirefoxXPI != nil { return "Signed add-on ready — stays installed permanently" }
            return "Temporary add-on — removed when Firefox quits"
        }
    }

    @ViewBuilder
    private func browserPrimaryAction(_ browser: BrowserExtension.Browser) -> some View {
        switch browser.engine {
        case .chromium:
            if model.chromeWebStoreID != nil {
                Button("Install from Store…") { model.openChromeWebStore(in: browser) }
                    .buttonStyle(.ghost)
            } else {
                Button("Open Extensions") { model.openExtensionsPage(of: browser) }
                    .buttonStyle(.ghost)
                    .help("Opens \(browser.extensionsPage) in \(browser.name) and copies the address.")
            }
        case .firefox:
            if model.signedFirefoxXPI != nil {
                Button("Install Add-on…") { model.installSignedFirefoxXPI(in: browser) }
                    .buttonStyle(.ghost)
            } else {
                Button("Open Add-ons") { model.openExtensionsPage(of: browser) }
                    .buttonStyle(.ghost)
                    .help("Opens \(browser.extensionsPage) in \(browser.name) and copies the address.")
            }
        }
    }

    @ViewBuilder
    private func browserDetails(_ browser: BrowserExtension.Browser) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch browser.engine {
            case .chromium:
                if model.chromeWebStoreID != nil, browser.externalExtensionsRelPath != nil {
                    let registered = model.registeredExternalBrowsers.contains(browser.id)
                    HStack(spacing: 8) {
                        Button(registered ? "Remove auto-prompt" : "Prompt on next launch") {
                            model.toggleExternalRegistration(for: browser)
                        }
                        .buttonStyle(.ghost)
                        Text("Registers Chromium's External Extensions JSON for \(browser.name).")
                            .font(Theme.small).foregroundStyle(Theme.secondary)
                    }
                }
                StepList(steps: [
                    "Click Show in Finder to copy the extension to a stable folder that stays put across updates.",
                    "Open \(browser.extensionsPage) and turn on Developer mode.",
                    "Click Load unpacked and choose the BrowserExtension folder.",
                    "After a BigMac update, click Show in Finder again, then Reload in \(browser.name).",
                ])
            case .firefox:
                if model.signedFirefoxXPI != nil {
                    Text("Click Install Add-on… to open the Mozilla-signed .xpi directly in \(browser.name) and confirm installation.")
                        .font(Theme.small).foregroundStyle(Theme.secondary)
                } else {
                    StepList(steps: [
                        "Click Show in Finder.",
                        "Open \(browser.extensionsPage) and click Load Temporary Add-on.",
                        "Choose manifest.json inside the BrowserExtension folder.",
                    ])
                    Note("Firefox removes unsigned temporary add-ons when it quits.")
                }
            }
        }
    }
}

private struct StepList: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(Theme.tertiary).frame(width: 16, alignment: .trailing)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
                .font(Theme.small).foregroundStyle(Theme.secondary)
            }
        }
    }
}
