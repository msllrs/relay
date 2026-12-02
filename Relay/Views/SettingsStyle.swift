import AppKit
import SwiftUI

/// The Settings window's design tokens: the part of Lilt's `Theme` (Lilt/Core/Theme.swift) its
/// Settings uses, carried over as constants, as `PanelStyle` carries the panel's. Every spacing,
/// size, colour and curve in the Settings window comes from here or `SettingsMetrics`.
enum SettingsStyle {
    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
    }

    enum Size {
        /// A page's icon: a rounded square of colour with the page's symbol in white, at the
        /// sidebar's size (System Settings' own) and beside the page's title.
        static let settingsIcon: CGFloat = 24
    }

    /// How strongly something reads against the rest.
    enum Emphasis {
        /// A row that can't be changed just now, greyed as a disabled control is.
        static let disabled: Double = 0.48
        /// A glyph button or title bar button while pressed.
        static let pressed: Double = 0.64
    }

    /// Lilt's motion tokens, at their designed lengths (Relay has no Animation speed dial). Each
    /// says what it becomes under Reduce Motion: travel lands at once, or keeps only its fade;
    /// fades and small in-place changes stay as they are.
    enum Motion {
        static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        private static func instantIfReduced(_ animation: Animation) -> Animation? { reducesMotion ? nil : animation }

        /// Reduce Motion: kept, a short fade.
        static var quick: Animation { .easeOut(duration: 0.18) }
        /// A container changing size, with no overshoot. Reduce Motion: instant.
        static var settle: Animation? { instantIfReduced(.smooth(duration: 0.3)) }
        /// A switch or picker showing or hiding the rows that depend on it: the card grows or
        /// shrinks, its edge uncovering or covering rows that fade on the same spring. Critically
        /// damped, fitted by Lilt to a reference measured frame by frame. Reduce Motion: instant.
        static var disclose: Animation? { instantIfReduced(.smooth(duration: 0.208)) }
        /// A page arriving after the one it replaces has gone. Reduce Motion: kept.
        static var pageEnter: Animation { .easeOut(duration: 0.2) }
        static var pageExit: Animation { .easeOut(duration: 0.12) }
        /// A control changing state where it stands: a row greying, the sidebar's pill going to
        /// a page. Critically damped, so it lands without a bounce. Reduce Motion: kept (where it
        /// would travel, the pill, the caller lands it at once).
        static var state: Animation { .spring(response: 0.24, dampingFraction: 1) }
        /// A fill or a dimming under the pointer. Reduce Motion: kept, a fade.
        static var hover: Animation { .easeOut(duration: 0.08) }
    }
}

/// Settings' measurements, read by Lilt off the system's own windows so the page and its sidebar
/// sit as System Settings' do (Lilt's `SettingsMetrics`, Lilt/Views/SettingsWindow.swift).
enum SettingsMetrics {
    typealias Space = SettingsStyle.Space

    /// Wide enough for the longest page's name, After Dictation's, beside its icon.
    static let sidebarWidth: CGFloat = 224
    /// The page column: Lilt's grouped form's width, so every row wraps as it does there.
    static let pageWidth: CGFloat = 440
    /// The window's smallest height; it can be pulled taller, never wider.
    static let height: CGFloat = 600
    /// The whole window's width: the sidebar, its divider's point and the page.
    static var windowWidth: CGFloat { sidebarWidth + hairlineSlot + pageWidth }
    /// The point a hairline takes in a layout, of which it draws the leading pixel.
    static let hairlineSlot: CGFloat = 1
    /// A titled window's corner on macOS 26, for the glass under it, until the window says.
    static let windowCorner: CGFloat = PanelStyle.systemCornerRadius
    /// Where the window's buttons sit until the window says (a titled window's, 16 down).
    static let titleCentre: CGFloat = 16
    /// A sidebar row: 40 tall, in 12 from the sidebar's sides, its 24 icon 8 in from the row's
    /// edge and its name 8 past the icon. The selection's corner is concentric with the icon's,
    /// 8 further out: 16 round an 8.
    static let sidebarRow: CGFloat = 40
    static let sidebarInset: CGFloat = 12
    static let sidebarPadding: CGFloat = 8
    static var sidebarCorner: CGFloat { iconCorner(SettingsStyle.Size.settingsIcon) + sidebarPadding }
    /// A page icon's corner as a fraction of its side, as round as the system's settings icons:
    /// 8 at the sidebar's 24, so the selection round it, 8 further out, is concentric at 16.
    static let iconCornerFraction: CGFloat = 1.0 / 3
    static func iconCorner(_ size: CGFloat) -> CGFloat { size * iconCornerFraction }
    /// The hairline just inside an icon's square: one device pixel on a 2x display.
    static let iconRim: CGFloat = 0.5
    /// An icon's symbol as a fraction of its square.
    static let iconSymbolFraction: CGFloat = 0.56
    /// Between one of the sidebar's groups and the one before.
    static let groupGap: CGFloat = 16
    /// A card's corner, as round as the system's settings cards draw theirs.
    static let cardCorner: CGFloat = 16
    /// A card's edge lines and highlight, and how far its light-mode shadow falls and spreads.
    static let surfaceLine: CGFloat = 1
    static let surfaceShadow: CGFloat = 1
    /// The page's cards, and its title over them, in from the column's edges.
    static let pageInset: CGFloat = 16
    /// A page's rhythm: the page's inset between one card and the next, and 20 above a section
    /// with a title; a section's title 8 above its card and its footer 8 below.
    static let sectionGap: CGFloat = pageInset
    static let titledSectionGap: CGFloat = 20
    static let titleGap: CGFloat = 8
    static let footerGap: CGFloat = 8
    /// A row: its content 12 in from the card's sides, every row 44 tall, taller content keeping
    /// 8 above and below.
    static let rowInset: CGFloat = 12
    static let rowHeight: CGFloat = 44
    static let rowPadding: CGFloat = Space.sm
    /// How far a row led by an icon moves it toward the card's edge, so it stands as far in as
    /// from the row's top and bottom, 10, rather than at the row's 12.
    static var iconRowLeading: CGFloat { (rowHeight - SettingsStyle.Size.settingsIcon) / 2 - rowInset }
    /// A small glyph button's target (an info mark), round a glyph about half as wide.
    static let glyphTarget: CGFloat = 24
    /// An info mark's popover, as wide as the system's help popovers.
    static let infoWidth: CGFloat = 240
    /// The About page's icon.
    static let aboutIcon: CGFloat = 96
    /// The select's chevron capsule, 16 by 20, the small switch's height so the two kinds of row
    /// stand alike, its glyph 8.
    static let selectBadge = CGSize(width: 16, height: 20)
    static let selectChevron: CGFloat = 8
    /// How far AppKit's borderless pop-up button keeps its face in from either side, which the
    /// select takes back so its face sits flush with the row's edge.
    static let popUpFaceInset: CGFloat = 3
    /// Going into a page and back, and a page picked in the sidebar: a smooth ease out, no
    /// overshoot. Reduce Motion: a short fade, nothing sliding.
    @MainActor static var pushMotion: Animation? { SettingsStyle.Motion.reducesMotion ? SettingsStyle.Motion.quick : SettingsStyle.Motion.settle }
    /// A button in the title bar (a crumb back), and the corner of the fill under the pointer:
    /// concentric with the icon inside it.
    static let titleBarButton: CGFloat = 32
    static var titleBarButtonCorner: CGFloat {
        iconCorner(SettingsStyle.Size.settingsIcon) + (titleBarButton - SettingsStyle.Size.settingsIcon) / 2
    }
    /// How small a crumb, its chevron or the page's name is as it blurs in or out.
    static let crumbScale: CGFloat = 0.64
    static let crumbBlur: CGFloat = 6
    /// Room below a page's last section: the page's inset at its sides.
    static let pageBottom: CGFloat = pageInset
    /// The page come back to waits this long before fading in, so the page leaving has mostly
    /// cleared it.
    static let popDelay: TimeInterval = 0.12
    /// How long after a key the next still adds to the page name being typed in the sidebar.
    static let typingPause: TimeInterval = 1
}

/// How Settings' cards sit on the window's glass (Lilt's `SettingsCardLook`, as it ships). In the
/// light: white at 64% filling the card, a black line at 12% just outside, a white top highlight
/// at 20% and a shadow a point deep, black at 8%. In the dark a shadow doesn't read on the glass,
/// so the edge is two lines: black at 12% just outside and white at 8% just inside, round a light
/// tint at 6%. The window's own background colour lies over the glass at 32% (light) and 64%
/// (dark), so the page reads on something steadier than whatever is behind the window.
enum SettingsCardLook {
    struct Edges {
        var edge: Double
        /// Black in the light, white in the dark.
        var edgeIsBlack: Bool
        var outer: Double
        var highlight: Double
        var shadow: Double
        var shadowRadius: CGFloat
        var shadowY: CGFloat
    }

    static let lightFillOpacity = 0.64
    static let lightOuter = 0.12
    static let lightHighlight = 0.2
    static let lightShadow = 0.08
    static let darkFillOpacity = 0.06
    static let darkEdge = 0.08
    static let darkOuter = 0.12
    static let lightWindowOpacity = 0.32
    static let darkWindowOpacity = 0.64

    static func windowFill(dark: Bool) -> Color {
        Color(nsColor: .windowBackgroundColor).opacity(dark ? darkWindowOpacity : lightWindowOpacity)
    }

    static func fill(dark: Bool) -> Color {
        dark ? .white.opacity(darkFillOpacity) : .white.opacity(lightFillOpacity)
    }

    static func edges(dark: Bool) -> Edges {
        dark
            ? Edges(edge: darkEdge, edgeIsBlack: false, outer: darkOuter, highlight: 0, shadow: 0, shadowRadius: 0, shadowY: 0)
            : Edges(edge: 0, edgeIsBlack: true, outer: lightOuter, highlight: lightHighlight, shadow: lightShadow,
                    shadowRadius: SettingsMetrics.surfaceShadow, shadowY: SettingsMetrics.surfaceShadow)
    }
}

/// How Settings' buttons (Check for Updates, Copy Command) sit on their cards (Lilt's
/// `SettingsButtonLook`, as it ships): in the light white at 88% with a black edge at 12% just
/// outside, a white top highlight at 28% and a shadow a point deep, black at 16%; in the dark
/// white at 16% edged white at 20%. Pressed, it's at 80%.
enum SettingsButtonLook {
    static let lightFillOpacity = 0.88
    static let lightEdge = 0.12
    static let lightHighlight = 0.28
    static let lightShadow = 0.16
    static let darkFillOpacity = 0.16
    static let darkEdge = 0.2
    static let pressedOpacity = 0.8
}

extension Color {
    /// A line between Settings' parts (the sidebar and the page, a card's rows): white at 10% in
    /// the dark and black at 8% in the light.
    static let settingsInset = Color.settingsAppearance("settingsInset", light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.1))
    /// The hairline just inside a page icon's square: black at 24% in the light, white at 32% in
    /// the dark (Lilt's `SettingsInsetLook`).
    static let settingsIconEdge = Color.settingsAppearance("settingsIconEdge", light: NSColor(white: 0, alpha: 0.24), dark: NSColor(white: 1, alpha: 0.32))
    /// Small fills inside a row (a menu's chevron): black at 4% in the light and white at 5% in
    /// the dark, edged black at 8% and white at 10%.
    static let settingsInlineFill = Color.settingsAppearance("settingsInlineFill", light: NSColor(white: 0, alpha: 0.04), dark: NSColor(white: 1, alpha: 0.05))
    static let settingsInlineEdge = Color.settingsAppearance("settingsInlineEdge", light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.1))
    /// The sidebar's selection pill, and a row's fill under the pointer and pressed.
    static let settingsSelection = Color.primary.opacity(0.10)
    static let settingsRowHover = Color.primary.opacity(0.04)
    static let settingsRowPressed = Color.primary.opacity(0.08)

    /// A colour that's `light` in the light and `dark` in the dark, as the window's appearance is.
    static func settingsAppearance(_ name: String, light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name(name)) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// Settings' icon colours, as two-tone gradients, lighter at the top and turning a little in hue
/// towards the foot as the system's own settings icons do (Lilt's `SettingsShade`): the white
/// symbol on each at least 3:1 against its foot.
struct SettingsShade: Equatable {
    let top: Color
    let bottom: Color

    init(_ top: Int, _ bottom: Int) {
        self.top = Self.rgb(top)
        self.bottom = Self.rgb(bottom)
    }

    var gradient: LinearGradient { LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom) }

    private static func rgb(_ hex: Int) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Lilt's palette, each page its own hue so it's found by its colour as much as its name; Relay
/// itself and how it's reached (General, Shortcuts, About) in grey, as the system's General and
/// Keyboard wear it.
enum SettingsPalette {
    static let gray = SettingsShade(0x8E8E96, 0x787684)
    static let blue = SettingsShade(0x358CF7, 0x3275ED)
    static let sky = SettingsShade(0x1AA8E6, 0x2B86E8)
    static let red = SettingsShade(0xF15B50, 0xEF3D7B)
    static let green = SettingsShade(0x2FB84A, 0x12A06B)
    static let teal = SettingsShade(0x14AEC0, 0x0A8AA8)
    static let orange = SettingsShade(0xEC8A16, 0xE0620E)
    static let purple = SettingsShade(0xA05CF2, 0x7E43E6)
    static let indigo = SettingsShade(0x7470F5, 0x5651E2)
    static let pink = SettingsShade(0xEC5FCF, 0xC93BB4)

    static func shade(for page: SettingsPage) -> SettingsShade {
        switch page {
        case .general, .shortcuts, .about: gray
        // Red, as a recording's own light is.
        case .recording: red
        case .afterDictation: green
        case .prompt: purple
        case .capture: orange
        case .dictionary: indigo
        case .history: blue
        case .integrations: teal
        }
    }

    /// A page inside a page has a colour of its own, unlike its parent's, so the breadcrumb's
    /// icons tell the two apart.
    static func shade(for subpage: SettingsSubpage) -> SettingsShade {
        switch subpage {
        case .audio: sky
        case .annotation: pink
        }
    }
}
