import AppKit
import SwiftUI

/// Matte graphite surfaces, platform-native macOS type scale, monochrome chrome, and WCAG-compliant semantic accents.
enum Theme {
    /// Quiet window canvas behind the cards.
    static let canvas = Color(light: 0xF5F5F7, dark: 0x151619)
    /// Elevated card fill.
    static let card = Color(light: 0xFFFFFF, dark: 0x1D1F23)
    /// Interactive surface step above a card.
    static let surfaceElevated = Color(light: 0xEBECEF, dark: 0x2A2D33)
    static let raised = Color(nsColor: .windowBackgroundColor)
    static let selected = Color(light: 0x000000, dark: 0xFFFFFF, alpha: 0.075)
    static let border = Color(light: 0x000000, dark: 0xFFFFFF, alpha: 0.09)
    static let text = Color(nsColor: .labelColor)
    static let secondary = Color(nsColor: .secondaryLabelColor)
    static let tertiary = Color(nsColor: .tertiaryLabelColor)
    /// Primary monochrome ink & fill for default actions.
    static let primaryFill = Color(light: 0x18191C, dark: 0xF0F1F4)
    static let primaryInk = Color(light: 0xFFFFFF, dark: 0x121316)
    /// Accessible opaque fill for destructive buttons (>= 5.2:1 contrast with white in both appearances).
    static let dangerFill = Color(light: 0xC43B3B, dark: 0xB33737)
    static let dangerFillHover = Color(light: 0xAC3131, dark: 0x9D2E2E)
    /// Restrained semantic accent (used sparingly for active links & selection).
    static let accent = Color(light: 0x3569B0, dark: 0x7BA4DC)

    /// Desaturated semantic tones — reserved strictly for status/meaning, never decoration.
    static let red = Color(light: 0xC43B3B, dark: 0xDF6B6B)
    static let orange = Color(light: 0xB36B1B, dark: 0xD49B54)
    static let yellow = Color(light: 0x9E7F1E, dark: 0xC7B062)
    static let green = Color(light: 0x2D8656, dark: 0x5CB585)
    static let blue = Color(light: 0x3569B0, dark: 0x7BA4DC)

    /// Platform-native macOS type ramp.
    static let paneTitle = Font.system(size: 20, weight: .semibold)
    static let cardTitle = Font.system(size: 14, weight: .semibold)
    static let figure = Font.system(size: 22, weight: .semibold)
    static let body = Font.system(size: 13)
    static let small = Font.system(size: 12)
    static let label = Font.system(size: 11, weight: .medium)
    static let mono = Font.system(size: 11.5, design: .monospaced)
    static let title = Font.title3.weight(.semibold)

    /// Standardized layout spacing & corner radii (6 for controls/rows, 10 for cards).
    static let gutter: CGFloat = 22
    static let cardRadius: CGFloat = 10
    static let controlRadius: CGFloat = 6

    static func risk(_ level: RiskLevel) -> Color {
        switch level {
        case .none: green
        case .low: yellow
        case .medium: orange
        case .high: red
        }
    }
}

extension Color {
    /// A fixed light/dark pair.
    init(light: UInt32, dark: UInt32, alpha: Double = 1) {
        func ns(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light) })
    }
}

// MARK: Buttons

/// Secondary action: crisp matte hairline button.
struct GhostButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration).buttonStyle(SubtleHairlineButtonStyle())
    }
}

private struct SubtleHairlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(Theme.text.opacity(enabled ? 0.92 : 0.4))
            .background(
                (configuration.isPressed ? Theme.text.opacity(0.11) : hovered ? Theme.text.opacity(0.075) : Theme.text.opacity(0.04)),
                in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .strokeBorder(Theme.border.opacity(hovered ? 1.35 : 0.9), lineWidth: 1 / max(1, scale))
            )
            .lineLimit(1)
            .fixedSize()
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : Motion.micro, value: hovered)
    }
}

/// Primary action: high-contrast monochrome button, or WCAG-compliant `.danger`.
struct PrimaryButtonStyle: PrimitiveButtonStyle {
    var danger = false

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(AccentButtonStyle(danger: danger))
    }
}

private struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let danger: Bool

    func makeBody(configuration: Configuration) -> some View {
        let baseFill = danger ? (configuration.isPressed || hovered ? Theme.dangerFillHover : Theme.dangerFill)
                              : Theme.primaryFill.opacity(configuration.isPressed ? 0.78 : hovered ? 0.90 : 1.0)
        let ink = danger ? Color.white : Theme.primaryInk
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .foregroundStyle(ink.opacity(enabled ? 1 : 0.55))
            .background(
                enabled ? baseFill : (danger ? Theme.dangerFill.opacity(0.4) : Theme.primaryFill.opacity(0.32)),
                in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            )
            .lineLimit(1)
            .fixedSize()
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : Motion.micro, value: hovered)
    }
}

struct ScanButtonStyle: PrimitiveButtonStyle {
    var primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        if primary { Button(configuration).buttonStyle(.primary) }
        else { Button(configuration).buttonStyle(.ghost) }
    }
}

extension PrimitiveButtonStyle where Self == GhostButtonStyle { static var ghost: GhostButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { .init(danger: false) }
    static var danger: PrimaryButtonStyle { .init(danger: true) }
}

/// Button label: title with an optional SF Symbol. `key` is shown as a tooltip, the way macOS shows shortcuts.
struct ActionLabel: View {
    let title: String
    var symbol: String?
    var key: String?

    init(_ title: String, symbol: String? = nil, key: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.key = key
    }

    var body: some View {
        Group {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .help(key.map { "\(title) (\($0))" } ?? "")
    }
}

// MARK: Small parts

/// Quiet status tag: dot + text without stacked box borders; solid subtle tag only when dot is false.
struct Pill: View {
    let text: String
    var tint: Color = Theme.secondary
    var dot = true

    var body: some View {
        if dot {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(text).font(Theme.label).foregroundStyle(Theme.text.opacity(0.9))
            }
            .fixedSize()
        } else {
            Text(text).font(Theme.label).foregroundStyle(tint)
                .padding(.horizontal, 7).frame(height: 19)
                .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .fixedSize()
        }
    }
}

/// Standard macOS checkbox with an accessible VoiceOver label (visually hidden).
struct CheckBox: View {
    let label: String
    @Binding var isOn: Bool
    var disabled = false

    init(_ label: String = "Select item", isOn: Binding<Bool>, disabled: Bool = false) {
        self.label = label
        self._isOn = isOn
        self.disabled = disabled
    }

    var body: some View {
        Toggle(label, isOn: $isOn).toggleStyle(.checkbox).labelsHidden().disabled(disabled)
    }
}

/// Native macOS checkbox-styled option toggle — visually distinct from action buttons.
struct OptionToggle: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.checkbox)
            .font(Theme.small)
            .foregroundStyle(Theme.secondary)
    }
}

/// Backwards-compatible alias for compact boolean filters rendered as a subtle labeled toggle.
struct FilterChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        OptionToggle(title: title, isOn: $isOn)
    }
}

struct Hairline: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        Rectangle().fill(Theme.border).frame(height: 1 / max(1, scale))
    }
}

// MARK: Layout

/// Pane chrome: crisp title, status subtitle, right-aligned actions, and an overlay 2 pt scan progress bar
/// that never shifts content downward.
struct PaneView<Actions: View, Content: View>: View {
    let title: String
    let status: String
    var busy = false
    var progress: Double? = nil
    var cancel: (() -> Void)? = nil
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.paneTitle).foregroundStyle(Theme.text)
                    Text(status.isEmpty ? " " : status).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 14)
                if busy { ScanSweepBadge(tint: Theme.secondary, size: 14) }
                if busy, let cancel {
                    Button("Stop", action: cancel).buttonStyle(.ghost)
                }
                HStack(spacing: 8) { actions }
            }
            .padding(.horizontal, Theme.gutter).padding(.top, 8).padding(.bottom, 14)
            .overlay(alignment: .bottom) {
                if busy, let progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Theme.border.opacity(0.6))
                            Rectangle()
                                .fill(Theme.text.opacity(0.65))
                                .frame(width: geo.size.width * min(1, max(0, progress)))
                                .animation(Motion.gentle, value: progress)
                        }
                    }
                    .frame(height: 2)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(title)
    }
}

/// The pane's scrolling column of cards.
struct CardColumn<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) { content }
                .padding(.horizontal, Theme.gutter).padding(.bottom, Theme.gutter)
        }
    }
}

/// One row in a card's list. Tight macOS rhythm; subtle selection with 4 pt corners so adjacent selections stay crisp.
struct Row<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    var selected = false
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .environment(\.rowHovered, hovered)
            .font(Theme.body).foregroundStyle(Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(minHeight: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.selected : hovered ? Theme.text.opacity(0.035) : .clear,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : Motion.micro, value: hovered)
    }
}

/// Empty state card with optional Blender 3D or Nano Banana editorial artwork.
struct EmptyState<Action: View>: View {
    let symbol: String
    let title: String
    let message: String
    var artwork: EmptyStateArtwork.Kind? = nil
    @ViewBuilder var action: Action

    var body: some View {
        Card(nil) {
            VStack(spacing: 14) {
                if let artwork {
                    EmptyStateArtwork(kind: artwork)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Theme.tertiary)
                }
                VStack(spacing: 5) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(message).font(Theme.small).foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                action
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }
}

extension EmptyState where Action == EmptyView {
    init(symbol: String, title: String, message: String, artwork: EmptyStateArtwork.Kind? = nil) {
        self.init(symbol: symbol, title: title, message: message, artwork: artwork) { EmptyView() }
    }
}

/// Architectural inline notice: clean surface with a 3 pt semantic accent bar on the left.
struct Callout: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale
    let symbol: String
    let text: String
    var tint: Color = Theme.orange
    var actionTitle: String?
    var dismiss: (() -> Void)? = nil
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(tint)
                .frame(width: 3, height: 16)
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(tint)
            Text(text).font(Theme.small).foregroundStyle(Theme.text.opacity(0.92)).textSelection(.enabled)
            Spacer()
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.ghost) }
            if let dismiss {
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.plain).font(Theme.small).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(colorScheme == .light ? Theme.border : .clear, lineWidth: 1 / max(1, scale))
        )
    }
}

struct FDACallout: View {
    var body: some View {
        Callout(symbol: "lock", text: "Some folders couldn't be read. Grant Full Disk Access for a complete scan.",
                actionTitle: "Open Settings") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        }
    }
}

extension View {
    func monoSecondary() -> some View { font(Theme.mono).foregroundStyle(Theme.secondary) }
}

func revealInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
}

func openFullDiskAccessSettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
}

func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct SearchField: View {
    @Environment(\.displayScale) private var scale
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            TextField(prompt, text: $text).textFieldStyle(.plain).accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary).help("Clear search")
                    .accessibilityLabel("Clear search")
            }
        }
        .font(Theme.small).padding(.horizontal, 9).padding(.vertical, 6)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            .strokeBorder(Theme.border, lineWidth: 1 / max(1, scale)))
    }
}

/// Consistent inline text input matching `SearchField` chrome (replaces mismatched `.roundedBorder` fields).
struct InlineTextField: View {
    @Environment(\.displayScale) private var scale
    @Binding var text: String
    let prompt: String
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(Theme.small)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1 / max(1, scale)))
            .onSubmit(onSubmit)
            .accessibilityLabel(prompt)
    }
}

/// Measures and places chips with the same wrapping rule, including unspecified-width proposals.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (CGSize, [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, used: CGFloat = 0
        var points: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width { x = 0; y += height + spacing; height = 0 }
            points.append(CGPoint(x: x, y: y))
            used = max(used, x + size.width)
            x += size.width + spacing
            height = max(height, size.height)
        }
        return (CGSize(width: used, height: y + height), points)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).0
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = arrange(subviews, width: bounds.width).1
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + points[index].x, y: bounds.minY + points[index].y),
                       proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

private struct RowHoveredKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var rowHovered: Bool {
        get { self[RowHoveredKey.self] }
        set { self[RowHoveredKey.self] = newValue }
    }
}

/// Row accessory actions: hidden at rest (no ghost icons), revealed cleanly on hover or keyboard focus with 24×24 hit regions.
struct HoverActions<Content: View>: View {
    @Environment(\.rowHovered) private var hovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.secondary)
            .focused($focused)
            .opacity(hovered || focused ? 1 : 0)
            .animation(reduceMotion ? nil : Motion.micro, value: hovered)
    }
}

extension View {
    /// Explanatory text under a grouped form section, aligned with the rows above it.
    func formFooter(_ color: Color = Theme.secondary) -> some View {
        foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
    }
}
