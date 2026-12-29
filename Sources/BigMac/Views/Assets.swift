import AppKit
import SwiftUI

/// Loads Blender 5.1.1 3D renders and Nano Banana editorial illustrations from either
/// `BigMac.app/Contents/Resources/Assets` or the local checkout's `Resources/Assets`.
@MainActor
enum AssetLibrary {
    private static var cache: [String: NSImage] = [:]

    private static var rootDirectories: [URL] {
        var dirs: [URL] = []
        if let res = Bundle.main.resourceURL {
            dirs.append(res.appending(path: "Assets"))
        }
        dirs.append(URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Resources/Assets"))
        return dirs
    }

    static func image(_ relativePath: String) -> NSImage? {
        if let hit = cache[relativePath] { return hit }
        for dir in rootDirectories {
            let url = dir.appending(path: relativePath)
            if FileManager.default.fileExists(atPath: url.path), let img = NSImage(contentsOf: url) {
                cache[relativePath] = img
                return img
            }
        }
        return nil
    }

    static func adaptiveImage(base: String, ext: String = "jpg", scheme: ColorScheme) -> NSImage? {
        let suffix = scheme == .dark ? "dark" : "light"
        return image("\(base)_\(suffix).\(ext)")
    }

    static let burgerReliefFrameCount = 24
    static func burgerReliefFrame(_ index: Int) -> NSImage? {
        let clamped = max(0, min(burgerReliefFrameCount - 1, index))
        return image(String(format: "burger_relief/frame_%02d.png", clamped))
    }

    static let purgeSweepFrameCount = 24
    static func purgeSweepFrame(_ index: Int) -> NSImage? {
        let clamped = max(0, min(purgeSweepFrameCount - 1, index))
        return image(String(format: "purge_sweep/frame_%02d.png", clamped))
    }
}

/// Plays the 24-frame Bloodshot halftone sector-sweep animation once whenever items are
/// trashed, purged, or uninstalled (respects Reduce Motion with a crisp static cleared frame).
struct PurgeSweepBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale
    let summary: String
    var actionTitle: String? = "Open Trash"
    var action: (() -> Void)? = { NSWorkspace.shared.open(FS.trashDir) }
    let dismiss: () -> Void

    @State private var frameIndex = 0
    @State private var playID = UUID()

    private var staticFrame: Int { AssetLibrary.purgeSweepFrameCount - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Color(light: 0x090A0C, dark: 0x090A0C)
                if let img = AssetLibrary.purgeSweepFrame(reduceMotion ? staticFrame : frameIndex) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: 136)
                        .clipped()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 136)
            .clipped()

            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.green)
                Text(summary)
                    .font(Theme.small)
                    .foregroundStyle(Theme.text.opacity(0.92))
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if !reduceMotion {
                    Button {
                        playID = UUID()
                    } label: {
                        ActionLabel("Replay", symbol: "arrow.counterclockwise")
                    }
                    .buttonStyle(.ghost)
                }
                if let actionTitle, let action {
                    Button(actionTitle, action: action).buttonStyle(.ghost)
                }
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.plain)
                    .font(Theme.small)
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.card)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(colorScheme == .light ? Theme.border : Color.white.opacity(0.08), lineWidth: 1 / max(1, scale))
        )
        .task(id: playID) {
            guard !reduceMotion else {
                frameIndex = staticFrame
                return
            }
            frameIndex = 0
            for i in 1..<AssetLibrary.purgeSweepFrameCount {
                try? await Task.sleep(for: .milliseconds(45))
                if Task.isCancelled { break }
                frameIndex = i
            }
        }
    }
}

/// Plays the 24-frame Blender 5.1.1 matte ceramic burger relief settling animation once on appear (0.8s @ 30fps).
/// Shows the static resting final frame immediately when Reduce Motion is enabled.
struct CeramicBurgerReliefView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat = 72
    @State private var frameIndex: Int = AssetLibrary.burgerReliefFrameCount - 1
    @State private var hasPlayed = false

    var body: some View {
        Group {
            if let img = AssetLibrary.burgerReliefFrame(reduceMotion ? AssetLibrary.burgerReliefFrameCount - 1 : frameIndex) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                LogoBadge(size: size)
            }
        }
        .frame(width: size, height: size)
        .task {
            guard !reduceMotion, !hasPlayed else {
                frameIndex = AssetLibrary.burgerReliefFrameCount - 1
                return
            }
            hasPlayed = true
            frameIndex = 0
            for i in 1..<AssetLibrary.burgerReliefFrameCount {
                try? await Task.sleep(for: .milliseconds(33))
                if Task.isCancelled { break }
                frameIndex = i
            }
        }
    }
}

/// Editorial artwork frame for empty states — renders a Blender transparent 3D object or a Nano Banana dark/light study.
struct EmptyStateArtwork: View {
    @Environment(\.colorScheme) private var colorScheme
    enum Kind {
        case clean
        case network
        case duplicates
        case security
    }

    let kind: Kind

    var body: some View {
        switch kind {
        case .clean:
            if let img = AssetLibrary.adaptiveImage(base: "empty_clean", ext: "jpg", scheme: colorScheme) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 220, height: 124)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.5))
            }
        case .network:
            if let img = AssetLibrary.adaptiveImage(base: "empty_network", ext: "jpg", scheme: colorScheme) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 240, height: 124)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.5))
            }
        case .duplicates:
            if let img = AssetLibrary.image("empty_duplicates.png") {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 150, height: 108)
            }
        case .security:
            if let img = AssetLibrary.image("empty_security.png") {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 140, height: 104)
            }
        }
    }
}
