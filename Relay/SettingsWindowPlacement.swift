import CoreGraphics

/// Where the Settings window opens: where you left it, at the height you gave it, kept on the
/// screen it opens on; or, with nothing left, its default size, centred. What's saved is only ever
/// what you chose (SettingsWindowController saves a drag of its edge or of the window, never a size
/// set from outside), but the screen it was chosen on may since have shrunk or gone.
enum SettingsWindowPlacement {
    /// The frame `saved` opens at on a screen whose visible frame is `visible`: no taller than it
    /// (its top kept under the top of it) nor shorter than `least`, inside it, and the window's
    /// own width, `size`'s. Nil, centre the default size: nothing saved, or saved on a screen
    /// that's no longer there.
    static func opening(saved: CGRect?, size: CGSize, least: CGFloat, visible: CGRect) -> CGRect? {
        guard let saved, saved.intersects(visible) else { return nil }
        let height = Self.height(saved.height, least: least, visible: visible)
        let top = min(saved.maxY, visible.maxY)
        let y = max(top - height, visible.minY)
        let x = min(max(saved.minX, visible.minX), visible.maxX - size.width)
        return CGRect(x: x, y: y, width: size.width, height: height)
    }

    /// The default size on a screen whose visible frame is `visible`: no taller than it, nor
    /// shorter than `least`.
    static func size(_ size: CGSize, least: CGFloat, visible: CGRect) -> CGSize {
        CGSize(width: size.width, height: height(size.height, least: least, visible: visible))
    }

    private static func height(_ height: CGFloat, least: CGFloat, visible: CGRect) -> CGFloat {
        max(min(height, visible.height), least)
    }
}
