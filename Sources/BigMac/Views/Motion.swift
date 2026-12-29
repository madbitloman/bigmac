import SwiftUI

/// Lightweight, compositor-only animations tailored for BigMac.
/// Every looping animation pauses automatically when inactive and respects `accessibilityReduceMotion`.

enum Motion {
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)
    static let gentle = Animation.easeOut(duration: 0.22)
    static let micro = Animation.easeOut(duration: 0.14)
}

/// Pulsing protection/live badge: animates a soft concentric wave only while `active` is true and Reduce Motion is off.
struct ShieldPulseIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    let tint: Color
    var size: CGFloat = 18
    var active: Bool = false
    @State private var pulsing = false

    var body: some View {
        ZStack {
            if active && !reduceMotion {
                Circle()
                    .stroke(tint.opacity(pulsing ? 0 : 0.45), lineWidth: 2)
                    .scaleEffect(pulsing ? 1.65 : 0.95)
                    .frame(width: size + 8, height: size + 8)
            }
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, isActive: active && !reduceMotion)
        }
        .frame(width: size + 10, height: size + 10)
        .onAppear { syncPulse() }
        .onChange(of: active) { _, _ in syncPulse() }
        .onDisappear { pulsing = false }
    }

    private func syncPulse() {
        guard active && !reduceMotion else {
            pulsing = false
            return
        }
        pulsing = false
        withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) {
            pulsing = true
        }
    }
}

/// Compact radar-sweep ring shown while a scan or live watch is active.
struct ScanSweepBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tint: Color = Theme.accent
    var size: CGFloat = 16
    @State private var angle: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.22), lineWidth: 2)
            Circle()
                .trim(from: 0, to: 0.34)
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(reduceMotion ? 0 : angle))
        }
        .frame(width: size, height: size)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                angle = 360
            }
        }
        .onDisappear { angle = 0 }
    }
}

/// Small live status dot with an optional breathing halo (e.g. Watch mode active).
struct LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var color: Color = Theme.green
    var active: Bool = true
    @State private var expanded = false

    var body: some View {
        ZStack {
            if active && !reduceMotion {
                Circle()
                    .fill(color.opacity(expanded ? 0 : 0.38))
                    .frame(width: 8, height: 8)
                    .scaleEffect(expanded ? 2.2 : 1)
            }
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 14, height: 14)
        .onAppear { sync() }
        .onChange(of: active) { _, _ in sync() }
        .onDisappear { expanded = false }
    }

    private func sync() {
        guard active && !reduceMotion else { expanded = false; return }
        expanded = false
        withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) {
            expanded = true
        }
    }
}

extension View {
    /// Smoothly animates numeric counter updates when Reduce Motion is off.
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
