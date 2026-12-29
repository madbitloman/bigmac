import SwiftUI

/// The card language shared by the main window and the menu bar panel: quiet matte tiles,
/// editorial desaturated charts, hairline borders (light mode only), and default SF monospaced figures.

enum CardStyle { case window, panel }

private struct CardStyleKey: EnvironmentKey { static let defaultValue = CardStyle.window }
extension EnvironmentValues {
    var cardStyle: CardStyle {
        get { self[CardStyleKey.self] }
        set { self[CardStyleKey.self] = newValue }
    }
}

/// Restrained, harmonious architectural chart tones.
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

    /// Stable color keyed by JunkCategory identity (never shifts when other categories appear/disappear).
    static func color(for category: JunkCategory) -> Color {
        switch category {
        case .userCaches: Color(light: 0x476C96, dark: 0x6C93BD)
        case .logs: Color(light: 0x626C8A, dark: 0x8893B2)
        case .developer: Color(light: 0x3F827A, dark: 0x62A69E)
        case .packageCaches: Color(light: 0x4E8264, dark: 0x6FA384)
        case .docker: Color(light: 0x5A7496, dark: 0x7A94B8)
        case .trash: Color(light: 0x9E6B5E, dark: 0xBA8678)
        case .screenshots: Color(light: 0xA38452, dark: 0xC2A370)
        case .orphanedAppData: Color(light: 0x786A8C, dark: 0x998AAE)
        case .localDatabases: Color(light: 0x7D7971, dark: 0x9A968E)
        case .oldDownloads: Color(light: 0x8D7458, dark: 0xAC9274)
        case .largeFiles: Color(light: 0x5A5E66, dark: 0x6E737D)
        }
    }
}

/// A quiet matte tile — borderless in dark mode, 1 px hairline (zero drop shadow) in light mode.
struct Card<Accessory: View, Content: View>: View {
    @Environment(\.cardStyle) private var style
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale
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
        VStack(alignment: .leading, spacing: panel ? 10 : 12) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary) }
                    Text(title).font(Theme.cardTitle).foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    if let trailing { Text(trailing).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1) }
                    accessory
                }
            }
            content
        }
        .padding(panel ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
            if panel {
                shape.fill(.quaternary.opacity(0.45))
            } else {
                shape.fill(Theme.card)
                    .overlay(shape.strokeBorder(colorScheme == .light ? Theme.border : .clear, lineWidth: 1 / max(1, scale)))
            }
        }
    }
}

extension Card where Accessory == EmptyView {
    init(_ title: String?, symbol: String? = nil, trailing: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, trailing: trailing, accessory: { EmptyView() }, content: content)
    }
}

/// Rows inside a card: no separators, with subtle selection highlight reaching cleanly to card margins.
struct CardRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 1) { content }.padding(.horizontal, -10)
    }
}

/// Quiet label over a crisp default-SF numeric metric. Ordinary totals stay `Theme.text`; carry semantic state via `dot`.
struct BigStat: View {
    @Environment(\.cardStyle) private var style
    let label: String, value: String, color: Color
    var dot: Color? = nil
    var numeric = true
    init(_ label: String, _ value: String, _ color: Color = Theme.text, dot: Color? = nil, numeric: Bool = true) {
        (self.label, self.value, self.color, self.dot, self.numeric) = (label, value, color, dot, numeric)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                Text(label).font(Theme.small).foregroundStyle(Theme.secondary)
            }
            if numeric {
                Text(value).font(style == .panel ? .system(size: 19, weight: .semibold) : Theme.figure)
                    .foregroundStyle(color)
                    .animatedDigits(value: value)
                    .lineLimit(1).fixedSize()
            } else {
                Text(value).font(style == .panel ? .system(size: 19, weight: .semibold) : Theme.figure)
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .lineLimit(1).fixedSize()
            }
        }
        .frame(minWidth: 66, alignment: .leading)
    }
}

/// Compact clickable counter filter: renders zero counts as readable static secondary text rather than disabled buttons.
struct StatTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var hovered = false
    let label: String
    let count: Int
    let color: Color
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        if count == 0 && !isOn {
            tileContent
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(label): 0")
        } else {
            Button(action: action) { tileContent }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : Motion.micro, value: hovered)
                .animation(reduceMotion ? nil : Motion.micro, value: isOn)
                .help(isOn ? "Show everything again" : "Show only \(label.lowercased())")
        }
    }

    private var tileContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(count > 0 ? color : Theme.tertiary).frame(width: 6, height: 6)
                Text(label).font(Theme.small).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Text("\(count)").font(Theme.figure)
                .animatedDigits(value: count)
                .foregroundStyle(count > 0 ? Theme.text : Theme.secondary.opacity(0.65))
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .frame(minWidth: 74, alignment: .leading)
        .background(isOn ? Theme.surfaceElevated : hovered ? Theme.text.opacity(0.04) : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            .strokeBorder(isOn ? color.opacity(0.45) : hovered ? Theme.border : .clear, lineWidth: 1 / max(1, scale)))
        .contentShape(Rectangle())
    }
}

/// Grey label over a plain value, for facts rather than measurements.
struct Fact: View {
    let label: String, value: String
    init(_ label: String, _ value: String) { (self.label, self.value) = (label, value) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Theme.small).foregroundStyle(Theme.secondary)
            Text(value).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.text).monospacedDigit().lineLimit(1)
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
                HStack(spacing: 5) { dot; Text(label).font(Theme.small).foregroundStyle(Theme.secondary) }
                Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).monospacedDigit().padding(.leading, 12)
            }
            .lineLimit(1)
        } else {
            HStack(spacing: 5) {
                dot
                Text(label).font(Theme.small).foregroundStyle(Theme.secondary)
                Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).monospacedDigit()
            }
            .lineLimit(1)
        }
    }

    private var dot: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

/// Architectural horizontal bar with clean hairline segment gaps and smooth animated widths.
struct StackedBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let parts: [(Double, Color)]
    let total: Double
    var height: CGFloat = 9

    var body: some View {
        let nonZero = parts.filter { $0.0 > 0 }
        GeometryReader { geo in
            let gap: CGFloat = nonZero.count > 1 ? 1.5 : 0
            let usable = max(0, geo.size.width - gap * CGFloat(max(0, nonZero.count - 1)))
            HStack(spacing: gap) {
                ForEach(Array(nonZero.enumerated()), id: \.offset) { _, part in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(part.1)
                        .frame(width: total > 0 ? max(2, usable * part.0 / total) : 0)
                }
                Spacer(minLength: 0)
            }
            .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            .animation(reduceMotion ? nil : Motion.gentle, value: parts.map(\.0))
        }
        .frame(height: height)
    }
}

/// Recent CPU load as crisp thin bars, newest on the right (no offset-morphing animation on sample shifts).
struct CPUBars: View {
    @Environment(\.displayScale) private var scale
    let history: [Double]

    var body: some View {
        GeometryReader { geo in
            let slots = SystemStats.historyLength
            let width = geo.size.width / CGFloat(slots)
            HStack(alignment: .bottom, spacing: 0) {
                Spacer(minLength: 0)
                ForEach(Array(history.enumerated()), id: \.offset) { _, v in
                    RoundedRectangle(cornerRadius: 1).fill(Palette.user)
                        .frame(width: max(1.5, width - 2.5), height: max(1.5, geo.size.height * min(v, 1)))
                        .frame(width: width)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1 / max(1, scale)) }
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
            .buttonStyle(.link).font(Theme.small).padding(.top, 6)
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
