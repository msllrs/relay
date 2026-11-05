import SwiftUI

/// The menu bar panel's surface tokens: Lilt's default `.glass` window style, carried over as
/// constants. The values are Lilt's (`Theme.Radius.window` and the `glass` entries of
/// `SurfaceDefaults.json`); only what Relay's panel uses is here, with no tweak machinery.
enum PanelStyle {
    /// The panel's width. Every page lays out at this width.
    static let width: CGFloat = 360
    /// The window's corner radius (Lilt's `Theme.Radius.window`). Applied to the window itself
    /// through its private radius, and to every behind-window surface, which ignores the
    /// window's own corner clip.
    static let cornerRadius: CGFloat = 28
    /// What a titled window's corner is on macOS 26 when the private radius setter is missing.
    static let systemCornerRadius: CGFloat = 16

    /// Gap between the bottom of the menu bar and the top of the panel.
    static let menuBarGap: CGFloat = 6
    /// Smallest gap kept between the panel and the edges of the screen's visible frame (Lilt's
    /// `Theme.Size.screenInset`).
    static let screenMargin: CGFloat = 12

    /// How long the panel takes to grow or shrink to a new height when the content changes
    /// without an animation (an animated change carries the window on its own curve). The page
    /// transition's curve (`AppState.pageTransitionAnimation`).
    static let resizeDuration: TimeInterval = 0.25
    static let resizeCurve: UnitCurve = .easeInOut
    /// How long a content change that hasn't been drawn yet gets to start animating before the
    /// window eases to it on its own. SwiftUI draws an animation's first step a frame or two
    /// after the change.
    static let animationStartGrace: TimeInterval = 0.1

    /// A near-invisible fill under the content. Glass pixels are transparent to the window
    /// server, so without it clicks on bare glass would fall through to the window behind.
    static let hitTestFillOpacity: Double = 0.012

    /// The lit rim of a piece of glass (Lilt's `SurfaceStyle.Edge`): white catching light along
    /// the top, a fainter white through the middle, a dark line at the bottom.
    struct Edge: Equatable {
        var topOpacity: Double
        var middleOpacity: Double
        var bottomOpacity: Double
        /// Points.
        var lineWidth: CGFloat

        static let light = Edge(topOpacity: 0.9, middleOpacity: 0.35, bottomOpacity: 0.1, lineWidth: 1)
        static let dark = Edge(topOpacity: 0.45, middleOpacity: 0.12, bottomOpacity: 0.35, lineWidth: 1)

        static func forScheme(_ scheme: ColorScheme) -> Edge { scheme == .dark ? dark : light }

        /// Where the highlight hands over to the fainter middle of the rim.
        static let middleLocation: Double = 0.45
    }

    /// The blur behind the bars content scrolls under (Lilt's glass `headerBlur`). A saturation
    /// of 1 blurs what is there and amplifies nothing.
    enum EdgeBlur {
        /// Blur radius in points under the bar.
        static let radius: Double = 24
        /// How far past the bar the blur reaches before it has faded to nothing.
        static let reach: CGFloat = 32
        /// Points of content scrolled under a bar over which its blur comes in (Lilt's
        /// `backdropVisibility(forScrollOffset:distance:)` default).
        static let fadeInDistance: CGFloat = 24
        static let saturation: Double = 1
        /// Brightness shift of what shows through (-1...1).
        static let brightness: Double = 0
        /// The glass rim redrawn over the blur; 1 is the full rim.
        static let rimOpacity: Double = 0.45
    }
}
