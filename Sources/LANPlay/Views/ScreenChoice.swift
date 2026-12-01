import AppKit

/// Where to play: picking a screen (the TV or a monitor plugged into the Mac) and whether it shows HDR.
@MainActor
enum ScreenChoice {
    static func screen(named name: String?) -> NSScreen? {
        guard let name else { return nil }
        return NSScreen.screens.first { $0.localizedName == name }
    }

    /// True when the screen can go above SDR white (HDR / EDR), e.g. the MacBook Pro's XDR display.
    static func supportsHDR(_ screen: NSScreen?) -> Bool {
        (screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
    }

    /// Moves the main window to `screen` and makes it full screen there.
    static func goFullScreen(on screen: NSScreen) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        let full = window.styleMask.contains(.fullScreen)
        if full, window.screen == screen { return }
        let move = {
            let size = window.frame.size
            let f = screen.visibleFrame
            window.setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2,
                                   width: min(size.width, f.width), height: min(size.height, f.height)), display: true)
            window.toggleFullScreen(nil)
        }
        if full {
            // Leave full screen on the other screen first; the animation takes about a second.
            window.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: move)
        } else {
            move()
        }
    }
}
