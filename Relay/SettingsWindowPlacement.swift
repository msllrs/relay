import CoreGraphics

/// Where the Settings window opens: where you left it, kept on the screen it opens on; or, with
/// nothing left, centred. Always at its own size, as Lilt's, which can't be resized: a size saved
/// by an older build (a window manager's screen-tall one) doesn't come back. The screen it was
/// left on may since have shrunk or gone.
enum SettingsWindowPlacement {
    /// The frame `saved` opens at on a screen whose visible frame is `visible`: `size`, its top
    /// where `saved`'s was, inside the visible frame (no taller than it, nor shorter than
    /// `least`). Nil, centre the default size: nothing saved, or saved on a screen that's no
    /// longer there.
    static func opening(saved: CGRect?, size: CGSize, least: CGFloat, visible: CGRect) -> CGRect? {
        guard let saved, saved.intersects(visible) else { return nil }
        let height = Self.height(size.height, least: least, visible: visible)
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
