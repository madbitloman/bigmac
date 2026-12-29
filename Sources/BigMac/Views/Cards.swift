import SwiftUI

/// The card language shared by the main window and the menu bar panel: quiet matte tiles,
/// editorial desaturated charts, crisp hairline borders, and monospaced figures.

enum CardStyle { case window, panel }

private struct CardStyleKey: EnvironmentKey { static let defaultValue = CardStyle.window }
extension EnvironmentValues {
    /// `.panel` in the menu bar popover: translucent tiles over its material, slightly tighter.
    var cardStyle: CardStyle {
        get { self[CardStyleKey.self] }
        set { self[CardStyleKey.self] = newValue }
    }
}

/// Restrained, harmonious architectural chart tones — zero neon rainbow collisions.
enum Palette {
    static let cpu = Color(light: 0x5B6682, dark: 0x8F9BB8)
    static let ram = Color(light: 0xA6834E, dark: 0xC9A773)
    static let ssd = Color(light: 0x3F7F78, dark: 0x6BAFA7)
    static let user = Color(light: 0x456B96, dark: 0x769BC7)
    static let system = Color(light: 0xA85757, dark: 0xC97979)
    static let wired = system
    static let app = ram
    static let compressed = cpu
    static let cache = user
    static let free = Color(light: 0x2D8656, dark: 0x5CB585)
    /// Desaturated mineral-slate progression for multi-category stacked bars (Smart Clean).
    static let series: [Color] = [
        Color(light: 0x476C96, dark: 0x6C93BD),  // steel blue
        Color(light: 0x626C8A, dark: 0x8893B2),  // slate indigo
        Color(light: 0x3F827A, dark: 0x62A69E),  // sea-slate
        Color(light: 0x4E8264, dark: 0x6FA384),  // muted sage
        Color(light: 0xA38452, dark: 0xC2A370),  // warm sand
        Color(light: 0x9E6B5E, dark: 0xBA8678),  // muted terracotta
        Color(light: 0x786A8C, dark: 0x998AAE),  // dusty plum
        Color(light: 0x7D7971, dark: 0x9A968E),  // warm pewter
        Color(light: 0x5A5E66, dark: 0x6E737D),  // graphite mist
    ]
}

/// A titled tile. `trailing` is grey text at the right of the title; `accessory` holds small header actions.
struct Card<Accessory: View, Content: View>: View {
    @Environment(\.cardStyle) private var style
    @Environment(\.colorScheme) private var colorScheme
    let title: String?
    var symbol: String?
    var trailing: String?
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    init(_ title: String?, symbol: String? = nil, trailing: String? = nil,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.trailing = trailing
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        let panel = style == .panel
        VStack(alignment: .leading, spacing: panel ? 10 : 14) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary) }
                    Text(title).font(.system(size: panel ? 15 : 17, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    if let trailing { Text(trailing).font(.system(size: 12.5)).foregroundStyle(Theme.secondary).lineLimit(1) }
                    accessory
                }
            }
            content
        }
        .padding(panel ? 14 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            if panel {
                shape.fill(.quaternary.opacity(0.5))
                    .overlay(shape.strokeBorder(Theme.border.opacity(0.6), lineWidth: 0.75))
            } else {
                shape.fill(Theme.card)
                    .shadow(color: .black.opacity(colorScheme == .light ? 0.035 : 0), radius: 5, y: 1.5)
                    .overlay(shape.strokeBorder(Theme.border, lineWidth: 0.75))
            }
        }
    }
}

extension Card where Accessory == EmptyView {
    init(_ title: String?, symbol: String? = nil, trailing: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, trailing: trailing, accessory: { EmptyView() }, content: content)
    }
}

/// Rows inside a card: no separators, with the selection highlight reaching slightly past the text.
struct CardRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }.padding(.horizontal, -10)
    }
}

/// Concentric usage ring with smooth spring updates.
struct Ring: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Double
    let color: Color
    let diameter: CGFloat
    var width: CGFloat = 10

    var body: some View {
        ZStack {
            Circle().stroke(Theme.border.opacity(0.85), lineWidth: width)
            Circle().trim(from: 0, to: max(0.005, min(value, 1)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.90), value: value)
        }
        .frame(width: diameter - width, height: diameter - width)
    }
}

/// Quiet label over a crisp animated figure.
struct BigStat: View {
    @Environment(\.cardStyle) private var style
    let label: String, value: String, color: Color
    init(_ label: String, _ value: String, _ color: Color) { (self.label, self.value, self.color) = (label, value, color) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
            Text(value).font(.system(size: style == .panel ? 22 : 26, weight: .semibold, design: .rounded)).foregroundStyle(color)
                .animatedDigits(value: value)
                .lineLimit(1).fixedSize()
        }
        .frame(minWidth: 70, alignment: .leading)
    }
}

/// A count that filters what's below when clicked: quiet hairline elevation on hover/active.
struct StatTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let label: String
    let count: Int
    let color: Color
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Circle().fill(count > 0 ? color : Theme.tertiary).frame(width: 7, height: 7)
                    Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Text("\(count)").font(.system(size: 24, weight: .semibold, design: .rounded))
                    .animatedDigits(value: count)
                    .foregroundStyle(count > 0 ? color : Theme.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minWidth: 82, alignment: .leading)
            .background(isOn ? color.opacity(0.11) : hovered ? Theme.text.opacity(0.04) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isOn ? color.opacity(0.35) : hovered ? Theme.border : .clear, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : Motion.micro, value: hovered)
        .animation(reduceMotion ? nil : Motion.micro, value: isOn)
        .disabled(count == 0 && !isOn)
        .help(isOn ? "Show everything again" : "Show only \(label.lowercased())")
    }
}

/// Grey label over a plain value, for facts rather than measurements.
struct Fact: View {
    let label: String, value: String
    init(_ label: String, _ value: String) { (self.label, self.value) = (label, value) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
            Text(value).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Theme.text).monospacedDigit().lineLimit(1)
        }
    }
}

/// Coloured dot, label and value; `stacked` puts the value under the label.
struct Legend: View {
    let color: Color, label: String, value: String
    var stacked = false
    init(_ color: Color, _ label: String, _ value: String, stacked: Bool = false) {
        (self.color, self.label, self.value, self.stacked) = (color, label, value, stacked)
    }

    var body: some View {
        if stacked {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) { dot; Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.secondary) }
                Text(value).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text).monospacedDigit().padding(.leading, 14)
            }
            .lineLimit(1)
        } else {
            HStack(spacing: 6) {
                dot
                Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                Text(value).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text).monospacedDigit()
            }
            .lineLimit(1)
        }
    }

    private var dot: some View { Circle().fill(color).frame(width: 8, height: 8) }
}

/// Architectural horizontal bar with clean hairline segment gaps and smooth animated widths.
struct StackedBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let parts: [(Double, Color)]
    let total: Double
    var height: CGFloat = 10

    var body: some View {
        let nonZero = parts.filter { $0.0 > 0 }
        GeometryReader { geo in
            let gap: CGFloat = nonZero.count > 1 ? 1.5 : 0
            let usable = max(0, geo.size.width - gap * CGFloat(max(0, nonZero.count - 1)))
            HStack(spacing: gap) {
                ForEach(Array(nonZero.enumerated()), id: \.offset) { _, part in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(part.1)
                        .frame(width: total > 0 ? max(2, usable * part.0 / total) : 0)
                }
                Spacer(minLength: 0)
            }
            .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .animation(reduceMotion ? nil : Motion.gentle, value: parts.map(\.0))
        }
        .frame(height: height)
    }
}

/// Recent CPU load as crisp thin bars, newest on the right.
struct CPUBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let history: [Double]

    var body: some View {
        GeometryReader { geo in
            let slots = SystemStats.historyLength
            let width = geo.size.width / CGFloat(slots)
            HStack(alignment: .bottom, spacing: 0) {
                Spacer(minLength: 0)
                ForEach(Array(history.enumerated()), id: \.offset) { _, v in
                    RoundedRectangle(cornerRadius: 1.5).fill(Palette.user)
                        .frame(width: max(1.5, width - 2.5), height: max(1.5, geo.size.height * min(v, 1)))
                        .frame(width: width)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 0.75) }
            .animation(reduceMotion ? nil : Motion.gentle, value: history)
        }
    }
}

/// Columns of legends/facts that wrap evenly, like the memory legend.
struct LegendGrid<Content: View>: View {
    var columns = 3
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns), alignment: .leading, spacing: 10) {
            content
        }
    }
}

/// "Show all 240" under a capped list.
struct ShowMore: View {
    let hidden: Int
    let action: () -> Void

    var body: some View {
        Button("Show \(hidden) more", action: action)
            .buttonStyle(.link).font(.system(size: 12.5)).padding(.top, 6)
    }
}

@MainActor enum Format {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    private static let shortUptime = uptimeFormatter([.hour, .minute])
    private static let longUptime = uptimeFormatter([.day, .hour])
    private static func uptimeFormatter(_ units: NSCalendar.Unit) -> DateComponentsFormatter {
        let f = DateComponentsFormatter()
        f.allowedUnits = units
        f.unitsStyle = .abbreviated
        return f
    }

    static func uptime(_ t: TimeInterval) -> String {
        (t >= 86_400 ? longUptime : shortUptime).string(from: t) ?? ""
    }

    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()
    static func memory(_ bytes: UInt64) -> String { memoryFormatter.string(fromByteCount: Int64(bytes)) }
}
