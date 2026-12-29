import SwiftUI

/// Restrained monochrome icon tile for Overview cards and Menu Bar rows — matches BigMac's matte black-and-white icon.
struct PaneIconBadge: View {
    let pane: Pane
    var size: CGFloat = 24
    var active: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(active ? Theme.text.opacity(0.12) : Theme.text.opacity(0.055))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .strokeBorder(Theme.border.opacity(active ? 0.9 : 0.6), lineWidth: 0.75)
                )
            Image(systemName: pane.symbol)
                .font(.system(size: size * 0.50, weight: .medium))
                .foregroundStyle(active ? Theme.text : Theme.secondary)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: size, height: size)
    }
}

/// Minimal monochrome vector glyphs for browsers — cohesive with BigMac's quiet neutral chrome.
struct BrowserGlyph: View {
    enum Brand {
        case safari, chrome, brave, edge, arc, vivaldi, opera, firefox

        init(bundleID: String) {
            switch bundleID {
            case "com.apple.Safari": self = .safari
            case "com.google.Chrome", "com.google.Chrome.canary": self = .chrome
            case "com.brave.Browser": self = .brave
            case "com.microsoft.edgemac": self = .edge
            case "company.thebrowser.Browser": self = .arc
            case "com.vivaldi.Vivaldi": self = .vivaldi
            case "com.operasoftware.Opera": self = .opera
            default: self = .firefox
            }
        }

        var monogram: String {
            switch self {
            case .safari: "S"
            case .chrome: "C"
            case .brave: "B"
            case .edge: "E"
            case .arc: "A"
            case .vivaldi: "V"
            case .opera: "O"
            case .firefox: "F"
            }
        }
    }

    let brand: Brand
    var size: CGFloat = 20

    init(brand: Brand, size: CGFloat = 20) {
        self.brand = brand
        self.size = size
    }

    init(bundleID: String, size: CGFloat = 20) {
        self.brand = Brand(bundleID: bundleID)
        self.size = size
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Theme.text.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .strokeBorder(Theme.border.opacity(0.7), lineWidth: 0.75)
                )
            glyph
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var glyph: some View {
        switch brand {
        case .safari:
            Image(systemName: "safari")
                .font(.system(size: size * 0.56, weight: .medium))
                .foregroundStyle(Theme.text.opacity(0.85))
        case .chrome:
            ZStack {
                Circle().strokeBorder(Theme.text.opacity(0.8), lineWidth: size * 0.11)
                    .frame(width: size * 0.56, height: size * 0.56)
                Circle().fill(Theme.text.opacity(0.85))
                    .frame(width: size * 0.20, height: size * 0.20)
            }
        case .firefox:
            Image(systemName: "flame")
                .font(.system(size: size * 0.52, weight: .medium))
                .foregroundStyle(Theme.text.opacity(0.85))
        case .brave:
            Image(systemName: "shield")
                .font(.system(size: size * 0.52, weight: .medium))
                .foregroundStyle(Theme.text.opacity(0.85))
        case .edge:
            Image(systemName: "wind")
                .font(.system(size: size * 0.50, weight: .medium))
                .foregroundStyle(Theme.text.opacity(0.85))
        case .arc:
            Image(systemName: "circle.tophalf.filled")
                .font(.system(size: size * 0.52, weight: .medium))
                .foregroundStyle(Theme.text.opacity(0.85))
        case .vivaldi, .opera:
            Text(brand.monogram)
                .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.text.opacity(0.85))
        }
    }
}
