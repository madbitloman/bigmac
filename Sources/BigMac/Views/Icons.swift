import SwiftUI

/// Tinted macOS System Settings-style icon tile for sidebar items, Overview cards, and section headers.
struct PaneIconBadge: View {
    let pane: Pane
    var size: CGFloat = 24
    var active: Bool = false

    private var gradient: LinearGradient {
        LinearGradient(colors: [pane.tint.opacity(0.95), pane.tint.opacity(0.72)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(gradient)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                )
            Image(systemName: pane.symbol)
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(.white)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: size, height: size)
        .shadow(color: pane.tint.opacity(active ? 0.35 : 0.14), radius: active ? 4 : 2, y: 1)
    }
}

/// Crisp vector glyph badges for each supported browser in the Ad & Pop-up Blocking pane.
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

        var tint: Color {
            switch self {
            case .safari: Color(light: 0x0A84FF, dark: 0x389BFF)
            case .chrome: Color(light: 0x1A73E8, dark: 0x4E94F7)
            case .brave: Color(light: 0xE64A19, dark: 0xFF6B3D)
            case .edge: Color(light: 0x0078D4, dark: 0x2FA1F6)
            case .arc: Color(light: 0x5B5FC7, dark: 0x8186F5)
            case .vivaldi: Color(light: 0xD93025, dark: 0xF25C54)
            case .opera: Color(light: 0xCC0F16, dark: 0xFF3842)
            case .firefox: Color(light: 0xE66000, dark: 0xFF8126)
            }
        }

        var secondaryTint: Color {
            switch self {
            case .safari: Color(light: 0x34C759, dark: 0x5AD87E)
            case .chrome: Color(light: 0x34A853, dark: 0x57C673)
            case .brave: Color(light: 0xF57C00, dark: 0xFFA23A)
            case .edge: Color(light: 0x00B294, dark: 0x38D4B7)
            case .arc: Color(light: 0xEC4899, dark: 0xF472B6)
            case .vivaldi: Color(light: 0xEF4444, dark: 0xF87171)
            case .opera: Color(light: 0x991B1B, dark: 0xEF4444)
            case .firefox: Color(light: 0x9333EA, dark: 0xB86BFF)
            }
        }

        var monogram: String {
            switch self {
            case .safari: "safari"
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
    var size: CGFloat = 22

    init(brand: Brand, size: CGFloat = 22) {
        self.brand = brand
        self.size = size
    }

    init(bundleID: String, size: CGFloat = 22) {
        self.brand = Brand(bundleID: bundleID)
        self.size = size
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [brand.tint, brand.secondaryTint],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                )
            glyph
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var glyph: some View {
        switch brand {
        case .safari:
            Image(systemName: "safari.fill")
                .font(.system(size: size * 0.58, weight: .semibold))
                .foregroundStyle(.white)
        case .chrome:
            // Stylized aperture ring
            ZStack {
                Circle().strokeBorder(.white.opacity(0.92), lineWidth: size * 0.13)
                    .frame(width: size * 0.58, height: size * 0.58)
                Circle().fill(.white)
                    .frame(width: size * 0.22, height: size * 0.22)
            }
        case .firefox:
            Image(systemName: "flame.fill")
                .font(.system(size: size * 0.54, weight: .semibold))
                .foregroundStyle(.white)
        case .brave:
            Image(systemName: "shield.fill")
                .font(.system(size: size * 0.54, weight: .semibold))
                .foregroundStyle(.white)
        case .edge:
            Image(systemName: "wind")
                .font(.system(size: size * 0.52, weight: .bold))
                .foregroundStyle(.white)
        case .arc:
            Image(systemName: "rainbow")
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(.white)
        case .vivaldi, .opera:
            Text(brand.monogram)
                .font(.system(size: size * 0.54, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}
