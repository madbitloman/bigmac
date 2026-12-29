import AppKit
import SwiftUI

/// Real macOS application icon for installed browsers via `NSWorkspace`, avoiding invented symbol stand-ins.
/// Falls back to a quiet monochrome system symbol only if the browser bundle isn't installed on this Mac (e.g. demo mode).
struct BrowserAppIcon: View {
    let bundleID: String
    var size: CGFloat = 18

    private var iconImage: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileIconCache.icon(for: url)
    }

    var body: some View {
        if let img = iconImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: bundleID == "com.apple.Safari" ? "safari" : "globe")
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: size, height: size)
        }
    }
}
