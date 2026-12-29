import SwiftUI

/// Subtle, tactile macOS-native motion primitives.
/// Every animation is critically damped (no gimmicky bounce or neon halos), pauses when idle,
/// and disables gracefully when `accessibilityReduceMotion` is enabled.

enum Motion {
    static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.92)
    static let disclosure = Animation.spring(response: 0.26, dampingFraction: 0.90)
    static let gentle = Animation.easeOut(duration: 0.20)
    static let micro = Animation.easeOut(duration: 0.12)
}

/// Quiet status icon with a gentle opacity breath only when actively working — never a loud expanding halo.
struct ShieldPulseIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    let tint: Color
    var size: CGFloat = 17
    var active: Bool = false
    @State private var dim = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tint.opacity(0.22), lineWidth: 0.75)
                )
            Image(systemName: symbol)
                .font(.system(size: size * 0.88, weight: .medium))
                .foregroundStyle(tint)
                .opacity(active && !reduceMotion && dim ? 0.58 : 1.0)
        }
        .frame(width: size + 14, height: size + 14)
        .onAppear { sync() }
        .onChange(of: active) { _, _ in sync() }
        .onDisappear { dim = false }
    }

    private func sync() {
        guard active && !reduceMotion else { dim = false; return }
        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
            dim = true
        }
    }
}

/// Minimal monochrome rotating arc shown while a scan is running.
struct ScanSweepBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tint: Color = Theme.secondary
    var size: CGFloat = 14
    @State private var angle: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.20), lineWidth: 1.75)
            Circle()
                .trim(from: 0, to: 0.30)
                .stroke(tint, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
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

/// Subtle breathing status dot (opacity only, no ripple ring) for live Watch mode.
struct LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var color: Color = Theme.green
    var active: Bool = true
    @State private var soft = false

    var body: some View {
        Circle()
            .fill(color)
            .opacity(active && !reduceMotion && soft ? 0.38 : 1.0)
            .frame(width: 6, height: 6)
            .onAppear { sync() }
            .onChange(of: active) { _, _ in sync() }
            .onDisappear { soft = false }
    }

    private func sync() {
        guard active && !reduceMotion else { soft = false; return }
        withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
            soft = true
        }
    }
}

/// Tactile segmented filter pill bar with a fluid `matchedGeometryEffect` sliding thumb.
struct SlidingSegmentControl<Item: Hashable & Identifiable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var ns
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let active = selection == item
                Button {
                    if reduceMotion {
                        selection = item
                    } else {
                        withAnimation(Motion.snappy) { selection = item }
                    }
                } label: {
                    Text(label(item))
                        .font(.system(size: 12.5, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? Theme.text : Theme.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Theme.surfaceElevated)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Theme.border.opacity(0.85), lineWidth: 0.75)
                                    )
                                    .matchedGeometryEffect(id: "segmentThumb", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border.opacity(0.75), lineWidth: 0.75))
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
