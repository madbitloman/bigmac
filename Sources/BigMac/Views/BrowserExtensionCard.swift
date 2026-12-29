import SwiftUI

/// "Chrome and Firefox": ad, tracker, pop-up and YouTube blocking for Chromium browsers and Firefox.
/// Supports 1-click install when a Chrome Web Store ID or Mozilla-signed Firefox .xpi is bundled,
/// with clean guided unpacked / temporary add-on fallback.
struct BrowserExtensionCard: View {
    @Environment(AdBlockModel.self) private var model
    @State private var showManualSteps = false

    private var chromium: [BrowserExtension.Browser] { model.browsers.filter { $0.engine == .chromium } }
    private var firefox: [BrowserExtension.Browser] { model.browsers.filter { $0.engine == .firefox } }

    var body: some View {
        Card("Chrome and Firefox", symbol: "puzzlepiece.extension", trailing: model.browserExtension.map { "Version \($0.version)" }) {
            if let bundled = model.browserExtension {
                CardRows {
                    SettingRow(title: bundled.name,
                               detail: "Ad, tracker, pop-up and YouTube blocking for Chrome, Brave, Edge, Arc, Vivaldi, Opera and Firefox. Keeps its own settings under its toolbar button.") {
                        Button { model.showBrowserExtension() } label: { ActionLabel("Show Extension in Finder", symbol: "folder") }
                            .buttonStyle(.ghost)
                    }
                }
                if let note = model.browserExtensionNote {
                    Callout(symbol: "checkmark.circle", text: note, tint: Theme.green)
                }
                if model.browsers.isEmpty {
                    Note("No Chrome, Brave, Edge, Arc, Vivaldi, Opera or Firefox found on this Mac. Install one, then come back here.")
                }
                if !chromium.isEmpty { chromiumSection }
                if !firefox.isEmpty { firefoxSection }
            } else {
                Note("This copy of BigMac was built without the Chrome and Firefox extension.")
            }
        }
    }

    // MARK: Chromium (Chrome, Brave, Edge, Arc, Vivaldi, Opera)

    private var chromiumSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Hairline()
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(chromium.prefix(4)) { BrowserGlyph(bundleID: $0.id, size: 20) }
                }
                Text(ListFormatter.localizedString(byJoining: chromium.map(\.name))).fontWeight(.semibold)
                Spacer(minLength: 8)
                if model.chromeWebStoreID != nil {
                    Pill(text: "1-click store install", tint: Theme.green)
                }
            }
            if model.chromeWebStoreID != nil {
                CardRows {
                    ForEach(chromium) { browser in
                        Row {
                            BrowserGlyph(bundleID: browser.id, size: 22)
                            Text(browser.name).fontWeight(.medium)
                            Spacer()
                            if browser.externalExtensionsRelPath != nil {
                                let registered = model.registeredExternalBrowsers.contains(browser.id)
                                Button(registered ? "Auto-install registered" : "Auto-install on launch") {
                                    model.toggleExternalRegistration(for: browser)
                                }
                                .buttonStyle(.ghost)
                                .help("Writes Chromium's External Extensions JSON so \(browser.name) prompts to enable it automatically.")
                            }
                            Button("Install in \(browser.name)") {
                                model.openChromeWebStore(in: browser)
                            }
                            .buttonStyle(.primary)
                        }
                    }
                }
                DisclosureGroup("Or load unpacked from disk (developer mode)", isExpanded: $showManualSteps) {
                    chromiumManualSteps.padding(.top, 6)
                }
                .font(Theme.small).foregroundStyle(Theme.secondary)
            } else {
                chromiumManualSteps
            }
        }
    }

    private var chromiumManualSteps: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 8) {
                ForEach(chromium) { browser in
                    Button { model.openExtensionsPage(of: browser) } label: {
                        HStack(spacing: 6) {
                            BrowserGlyph(bundleID: browser.id, size: 16)
                            Text("Open \(browser.name) Extensions")
                        }
                    }
                    .buttonStyle(.ghost)
                    .help("Opens \(browser.extensionsPage) in \(browser.name) and copies the address.")
                }
            }
            StepList(steps: [
                "Click Show Extension in Finder. BigMac puts it in a stable folder that stays put across updates.",
                "Open the browser's extensions page and switch on Developer mode.",
                "Click Load unpacked and choose the BrowserExtension folder.",
                "After a BigMac update, click Show Extension in Finder again, then the extension's Reload button.",
            ])
            Note("The browser lists it as an unpacked extension and may show a developer-mode banner on startup. Once published to the Chrome Web Store, BigMac switches automatically to 1-click store install.")
        }
    }

    // MARK: Firefox

    private var firefoxSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Hairline()
            HStack(alignment: .center, spacing: 8) {
                BrowserGlyph(brand: .firefox, size: 20)
                Text(ListFormatter.localizedString(byJoining: firefox.map(\.name))).fontWeight(.semibold)
                Spacer(minLength: 8)
                if model.signedFirefoxXPI != nil {
                    Pill(text: "Signed add-on ready", tint: Theme.green)
                }
            }
            if model.signedFirefoxXPI != nil {
                CardRows {
                    ForEach(firefox) { browser in
                        Row {
                            BrowserGlyph(bundleID: browser.id, size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(browser.name).fontWeight(.medium)
                                Text("Permanent install via Mozilla-signed .xpi add-on").font(Theme.small).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            Button("Install in \(browser.name)") {
                                model.installSignedFirefoxXPI(in: browser)
                            }
                            .buttonStyle(.primary)
                        }
                    }
                }
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(firefox) { browser in
                        Button { model.openExtensionsPage(of: browser) } label: {
                            HStack(spacing: 6) {
                                BrowserGlyph(bundleID: browser.id, size: 16)
                                Text("Open \(browser.name) Add-ons")
                            }
                        }
                        .buttonStyle(.ghost)
                        .help("Opens \(browser.extensionsPage) in \(browser.name) and copies the address.")
                    }
                }
                StepList(steps: [
                    "Click Show Extension in Finder.",
                    "Open the add-ons page (This Firefox) and click Load Temporary Add-on.",
                    "Choose manifest.json in the BrowserExtension folder.",
                ])
                Note("Firefox keeps an unsigned temporary add-on until it quits, so load it again after restarting. When a Mozilla-signed add-on is bundled, BigMac installs it permanently in one click.")
            }
        }
    }
}

private struct StepList: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(Theme.secondary).frame(width: 18, alignment: .trailing)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
                .font(Theme.small)
            }
        }
    }
}
