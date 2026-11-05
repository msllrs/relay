import CoreGraphics

/// Where the menu bar panel goes: hanging under its status item, centred on it, and kept inside
/// the visible frame of the screen the status item is on. Pure geometry in screen coordinates
/// (y up), so it can be checked without a window.
enum MenuBarPanelPlacement {
    struct Metrics: Equatable {
        var width: CGFloat
        /// Between the bottom of the menu bar and the top of the panel.
        var menuBarGap: CGFloat
        /// The least the panel keeps from the visible frame's edges.
        var screenMargin: CGFloat
    }

    /// The panel's frame for content `contentHeight` tall.
    ///
    /// - Parameters:
    ///   - anchor: the status item's frame on screen, nil when it can't be found (centred at the
    ///     top of the visible frame then).
    ///   - visibleFrame: the visible frame of the screen the status item is on.
    static func frame(contentHeight: CGFloat, anchor: CGRect?, visibleFrame: CGRect, metrics: Metrics) -> CGRect {
        let margin = metrics.screenMargin
        let width = min(metrics.width, max(visibleFrame.width - margin * 2, 0))
        // The top hangs from the menu bar. An auto-hidden menu bar leaves the visible frame
        // reaching the top of the screen while the status item (shown, since it was clicked)
        // sits below that; a status item above the screen (menu bar hidden) leaves the top of
        // the visible frame.
        let menuBarBottom = min(anchor?.minY ?? visibleFrame.maxY, visibleFrame.maxY)
        let top = (menuBarBottom - metrics.menuBarGap).rounded(.down)

        let centre = anchor?.midX ?? visibleFrame.midX
        let minX = visibleFrame.minX + margin
        let maxX = visibleFrame.maxX - margin - width
        let x = min(max((centre - width / 2).rounded(), minX), max(maxX, minX))

        let available = max(top - (visibleFrame.minY + margin), 1)
        let height = min(max(contentHeight.rounded(.up), 1), available)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}
