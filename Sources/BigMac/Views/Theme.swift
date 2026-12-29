import AppKit
import SwiftUI

/// Matte graphite surfaces, hairline borders, monochrome chrome, and restrained semantic accents —
/// matching BigMac's minimalist black-and-white icon across dark and light macOS appearances.
enum Theme {
    /// Quiet window canvas behind the cards.
    static let canvas = Color(light: 0xF5F5F7, dark: 0x151619)
    /// Elevated card fill.
    static let card = Color(light: 0xFFFFFF, dark: 0x1D1F23)
    /// Interactive surface step above a card (active segments, hover chips).
    static let surfaceElevated = Color(light: 0xEBECEF, dark: 0x2A2D33)
    static let raised = Color(nsColor: .windowBackgroundColor)
    static let selected = Color(light: 0x000000, dark: 0xFFFFFF, alpha: 0.075)
    static let border = Color(light: 0x000000, dark: 0xFFFFFF, alpha: 0.095)
    static let text = Color(nsColor: .labelColor)
    static let secondary = Color(nsColor: .secondaryLabelColor)
    static let tertiary = Color(nsColor: .tertiaryLabelColor)
    /// Primary monochrome ink & fill for primary actions.
    static let primaryFill = Color(light: 0x18191C, dark: 0xF0F1F4)
    static let primaryInk = Color(light: 0xFFFFFF, dark: 0x121316)
    /// Restrained semantic accent (used sparingly for active selection & links).
    static let accent = Color(light: 0x3569B0, dark: 0x7BA4DC)

    /// Desaturated, harmonious semantic tones — reserved strictly for meaning, never decoration.
    static let red = Color(light: 0xC43B3B, dark: 0xDF6B6B)
    static let orange = Color(light: 0xB36B1B, dark: 0xD49B54)
    static let yellow = Color(light: 0x9E7F1E, dark: 0xC7B062)
    static let green = Color(light: 0x2D8656, dark: 0x5CB585)
    static let blue = Color(light: 0x3569B0, dark: 0x7BA4DC)

    static let body = Font.system(size: 13.5)
    static let small = Font.system(size: 12.5)
    static let label = Font.system(size: 11.5, weight: .medium)
    static let mono = Font.system(size: 12.5, design: .monospaced)
    static let title = Font.title3.weight(.semibold)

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
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(Theme.text.opacity(enabled ? 0.92 : 0.4))
            .background(
                (configuration.isPressed ? Theme.text.opacity(0.11) : hovered ? Theme.text.opacity(0.075) : Theme.text.opacity(0.04)),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Theme.border.opacity(hovered ? 1.3 : 0.9), lineWidth: 0.75)
            )
            .lineLimit(1)
            .fixedSize()
            .onHover { hovered = $0 }
            .animation(Motion.micro, value: hovered)
    }
}

/// Primary action: high-contrast monochrome ink button (or crimson for `.danger`).
struct PrimaryButtonStyle: PrimitiveButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(AccentButtonStyle(tint: tint))
    }
}

private struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    let tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint ?? Theme.primaryFill
        let ink = tint != nil ? Color.white : Theme.primaryInk
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 5.5)
            .foregroundStyle(ink.opacity(enabled ? 1 : 0.55))
            .background(
                fill.opacity(enabled ? (configuration.isPressed ? 0.78 : hovered ? 0.90 : 1.0) : 0.35),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.white.opacity(tint != nil ? 0.14 : 0.08), lineWidth: 0.75)
            )
            .lineLimit(1)
            .fixedSize()
            .onHover { hovered = $0 }
            .animation(Motion.micro, value: hovered)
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
    static var primary: PrimaryButtonStyle { .init() }
    static var danger: PrimaryButtonStyle { .init(tint: Theme.red) }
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

/// Quiet semantic status tag: hairline border, subtle tint wash, tiny dot.
struct Pill: View {
    let text: String
    var tint: Color = Theme.secondary
    var dot = true

    var body: some View {
        HStack(spacing: 5) {
            if dot { Circle().fill(tint).frame(width: 6, height: 6) }
            Text(text).font(Theme.label).foregroundStyle(dot ? Theme.text.opacity(0.9) : tint)
        }
        .padding(.horizontal, 8).frame(height: 21)
        .background(tint.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.75))
        .fixedSize()
    }
}

/// A standard macOS checkbox without a title.
struct CheckBox: View {
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        Toggle("", isOn: $isOn).toggleStyle(.checkbox).labelsHidden().disabled(disabled)
    }
}

/// Restrained monochrome toggle chip.
struct FilterChip: View {
    @Environment(\.isEnabled) private var enabled
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(Motion.snappy) { isOn.toggle() }
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: isOn ? .medium : .regular))
                .foregroundStyle(isOn ? Theme.text : Theme.secondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(
                    isOn ? Theme.surfaceElevated : Theme.text.opacity(0.03),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isOn ? Theme.text.opacity(0.24) : Theme.border.opacity(0.85), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.border).frame(height: 0.75)
    }
}

// MARK: Layout

/// Pane chrome: crisp title, status subtitle, right-aligned actions, and quiet canvas.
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
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 24, weight: .bold)).foregroundStyle(Theme.text)
                    Text(status.isEmpty ? " " : status).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 16)
                if busy { ScanSweepBadge(tint: Theme.secondary, size: 15) }
                HStack(spacing: 8) { actions }
            }
            .padding(.horizontal, Theme.gutter).padding(.top, 8).padding(.bottom, 16)
            if busy, let progress {
                VStack(spacing: 6) {
                    ProgressView(value: min(1, max(0, progress)))
                        .progressViewStyle(.linear)
                        .tint(Theme.text.opacity(0.7))
                    HStack {
                        Text(status).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
                        Spacer()
                        if let cancel { Button("Cancel", action: cancel).buttonStyle(.ghost) }
                    }
                }
                .padding(.horizontal, Theme.gutter).padding(.bottom, 14)
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(title)
    }
}

extension Theme {
    /// Space between the window edge and the cards.
    static let gutter: CGFloat = 26
}

/// The pane's scrolling column of cards.
struct CardColumn<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) { content }
                .padding(.horizontal, Theme.gutter).padding(.bottom, Theme.gutter)
        }
    }
}

/// One row in a card's list. No separators; clean subtle highlight on hover/select.
struct Row<Content: View>: View {
    @State private var hovered = false
    var selected = false
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .environment(\.rowHovered, hovered)
            .font(Theme.body).foregroundStyle(Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 38)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.selected : hovered ? Theme.text.opacity(0.035) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(Motion.micro, value: hovered)
    }
}

/// The system's empty-state view, on a card.
struct EmptyState<Action: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var action: Action

    var body: some View {
        Card(nil) {
            ContentUnavailableView {
                Label(title, systemImage: symbol)
            } description: {
                Text(message).frame(maxWidth: 440)
            } actions: {
                action.controlSize(.large)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }
}

extension EmptyState where Action == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

/// Architectural inline notice: clean neutral card surface with a thin semantic accent strip on the left.
struct Callout: View {
    let symbol: String
    let text: String
    var tint: Color = Theme.orange
    var actionTitle: String?
    var dismiss: (() -> Void)? = nil
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(tint)
                .frame(width: 3, height: 18)
            Image(systemName: symbol).font(.system(size: 13.5, weight: .medium)).foregroundStyle(tint)
            Text(text).font(Theme.small).foregroundStyle(Theme.text.opacity(0.92)).textSelection(.enabled)
            Spacer()
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.ghost) }
            if let dismiss {
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.plain).font(Theme.small).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.75))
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
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12.5)).foregroundStyle(Theme.tertiary)
            TextField(prompt, text: $text).textFieldStyle(.plain).accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary).help("Clear search")
                    .accessibilityLabel("Clear search")
            }
        }
        .font(Theme.small).padding(.horizontal, 10).padding(.vertical, 7.5)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.75))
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

/// Revealed on hover or keyboard focus without shifting the row.
struct HoverActions<Content: View>: View {
    @Environment(\.rowHovered) private var hovered
    @FocusState private var focused: Bool
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 6) { content }.buttonStyle(.borderless).foregroundStyle(Theme.secondary)
            .focused($focused).opacity(hovered || focused ? 1 : 0.25)
            .animation(Motion.micro, value: hovered)
    }
}

extension View {
    /// Explanatory text under a grouped form section, aligned with the rows above it.
    func formFooter(_ color: Color = Theme.secondary) -> some View {
        foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
    }
}
