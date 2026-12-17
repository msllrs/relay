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

    /// The glass the panel's controls sit on (the record pill, Clear Stack, Copy Prompt): Lilt's
    /// header-control surface as it ships (`HeaderControlStyle.standard`, SwiftUI glass in its
    /// `.clear` mode, and the `glass` window style's `headerControls` entries of
    /// `SurfaceDefaults.json`), with Relay's own shape and hover step.
    enum ControlGlass {
        /// Relay's control shape: 36pt tall, fully rounded (a capsule).
        static let height: CGFloat = 36

        /// Lilt's `.clear` mode: the less frosted glass, more of what's behind (over the panel's
        /// own glass, the page).
        static let clearBase = true
        /// The glass answers the pointer (Lilt's `interactive`).
        static let interactive = true
        /// A neutral tint fed into the glass where no state colours it (Lilt's `glassTint`: none).
        static let neutralTint: Double = 0
        /// Black fed into the glass where no state colours it, by appearance; where set, it stands
        /// in for `neutralTint`. Lilt's controls sit over album art; Relay's sit over the panel's
        /// own glass, which in light mode is near white, and clear glass over that lifts to full
        /// white: an opaque slab, its lit rim (white too) lost against it. The shade keeps the
        /// glass under white, so it reads as it does in dark mode: a step apart from the panel,
        /// the system's bevel catching light along its top. In dark mode clear glass doesn't clip,
        /// but it lifts well above a dark panel, far lighter than the flat fill the controls had:
        /// the record pill's white stop button and bars, and the labels, lost their contrast
        /// against it. The dark shade takes the glass just under the flat fill's lightness, where
        /// they stand out as they did on it (record-pill-contrast-harness.swift) and the glass
        /// still stands apart from the panel; much more and it turns smoky, its bevel dimmed.
        static let lightShade: Double = 0.1
        static let darkShade: Double = 0.25

        static func shade(for scheme: ColorScheme) -> Double { scheme == .dark ? darkShade : lightShade }
        /// The shade under a state colour (a chip's, Copied!'s), by appearance: the dark shade, for
        /// the same contrast; none in light mode, where tinted glass doesn't blow out and a shade
        /// would only dull the coloured label on it.
        static func tintShade(for scheme: ColorScheme) -> Double { scheme == .dark ? darkShade : 0 }
        /// A neutral fill behind the glass (Lilt's `backing`: none).
        static let backing: Double = 0
        /// Lilt's lit hairline over the system's own edge: off, at this strength when on.
        static let rim = false
        static let rimOpacity: Double = 0.5
        /// A state colour handed to the glass (Copied!). Relay's own Copied! strength rather than
        /// Lilt's cast `tintOpacity` (0.6): that is for a cover's muted container colour, and at it
        /// the success green swamps its own green label.
        static let tintOpacity: Double = 0.12

        /// Over the glass while hovered, or while the pill records: Relay's hover step.
        static let highlightOpacity: Double = 0.04

        /// Without glass (before macOS 26, or with Reduce Transparency on): Relay's flat fills,
        /// as the controls were drawn before, as Lilt falls back to its flat mode.
        enum Flat {
            static let fillOpacity: Double = 0.1
            static let highlightedFillOpacity: Double = 0.14
            /// The record pill's quieter fill.
            static let quietFillOpacity: Double = 0.07
            static let quietHighlightedFillOpacity: Double = 0.1
            /// A state colour as a fill.
            static let tintOpacity: Double = 0.12
        }
    }
    /// The floating recording overlay: a circle with room around it for its shadow, placed under
    /// the status item or next to the focused app's text cursor (`RecordingOverlayPlacement`).
    enum RecordingOverlay {
        /// The visible circle.
        static let circleSize: CGFloat = 36
        /// Room on each side of the circle for its shadow; the panel is the circle plus this.
        static let shadowPadding: CGFloat = 10
        static let panelSize: CGFloat = circleSize + shadowPadding * 2

        /// Air between the circle and the line of text it sits by (Voiced's pill gap), the same
        /// as the panel keeps from the menu bar.
        static let textGap: CGFloat = menuBarGap
        /// How far outside its field a caret may be and still count as in it: apps differ in
        /// insets and rounding.
        static let fieldSlack: CGFloat = 4
        /// A focused field up to this tall (a search field, a chat box) may have the overlay above
        /// it when there's no room below; above a whole document is too far from the eye.
        static let tallestSmallField: CGFloat = 120
        /// How long the overlay waits for the focused app to say where its text is before it shows
        /// under the status item instead (moving to the text if the answer comes later).
        static let lookupDeadline: Duration = .milliseconds(250)
    }
}
