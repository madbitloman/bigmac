import SwiftUI

/// Brief, quiet macOS-native motion primitives.
/// Every animation respects `accessibilityReduceMotion`; persistent status conditions remain static.

enum Motion {
    static let snappy = Animation.easeOut(duration: 0.16)
    static let disclosure = Animation.easeInOut(duration: 0.18)
    static let gentle = Animation.easeOut(duration: 0.20)
    static let micro = Animation.easeOut(duration: 0.12)
}

/// Static semantic status glyph — persistent conditions (firewall state, findings) never pulse.
struct StatusGlyph: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 16

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(tint)
    }
}

/// Minimal monochrome rotating arc shown strictly while an active scan/operation is running.
struct ScanSweepBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tint: Color = Theme.secondary
    var size: CGFloat = 14
    @State private var angle: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.20), lineWidth: 1.5)
            Circle()
                .trim(from: 0, to: 0.30)
                .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(reduceMotion ? 0 : angle))
        }
        .frame(width: size, height: size)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                angle = 360
            }
        }
        .onDisappear { angle = 0 }
    }
}

/// Static live indicator dot beside active "Live" labels (no looping animation noise).
struct LiveDot: View {
    var color: Color = Theme.green

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
    }
}

extension View {
    /// Smoothly animates numeric counter updates when Reduce Motion is off.
    /// Apply only to numeric metrics (never non-numeric strings like "Not scanned").
    func animatedDigits<V: Equatable>(value: V) -> some View {
        modifier(AnimatedDigitsModifier(value: value))
    }
}

private struct AnimatedDigitsModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: V

    func body(content: Content) -> some View {
        if reduceMotion {
            content.monospacedDigit()
        } else {
            content
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(Motion.snappy, value: value)
        }
    }
}
