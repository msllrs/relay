import SwiftUI

/// The surface of the panel's controls (the record pill, Clear Stack, Copy Prompt): Lilt's
/// header-control glass (Lilt/Views/Components/GlassSurface.swift, `HeaderControlSurface` in its
/// default `.clear` mode), values from `PanelStyle.ControlGlass`. The glass takes a shade: in light
/// mode so over the panel's light glass it doesn't blow out to white, in dark so it doesn't lift so
/// far above the panel that what's on it loses its contrast (see `lightShade`).
///
/// The glass is drawn behind the control's label, not around it: SwiftUI draws the content of a
/// glass effect vibrant, blended with the glass, which turned the record pill's stop button grey.
///
/// Without SwiftUI's glass (before macOS 26), or with Reduce Transparency on, the control keeps
/// the flat fill it had, as Lilt falls back to its flat mode.
struct ControlGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    /// Hovered, or (the record pill) recording: a step brighter.
    var isHighlighted = false
    /// A state colour for the glass (Copied!).
    var tint: Color? = nil
    /// The record pill's quieter flat fill.
    var quiet = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Whether the controls are drawn on glass here.
    static func usesGlass(reduceTransparency: Bool) -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        return !reduceTransparency
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), Self.usesGlass(reduceTransparency: reduceTransparency) {
            glass(content)
        } else {
            flat(content)
        }
    }

    private var highlighted: Bool { isHighlighted && isEnabled }

    @available(macOS 26.0, *)
    private func glass(_ content: Content) -> some View {
        typealias Token = PanelStyle.ControlGlass
        // Neutral for the scheme: what the glass tint and the backing calm the glass with.
        let neutral: Color = colorScheme == .dark ? .black : .white
        // At rest: the scheme's shade, else Lilt's neutral tint.
        let shade = Token.shade(for: colorScheme)
        let resting: Color? = shade > 0 ? .black.opacity(shade) : (Token.neutralTint > 0 ? neutral.opacity(Token.neutralTint) : nil)
        let tint = tint.map { Self.glassTint($0, shade: Token.tintShade(for: colorScheme)) } ?? resting
        let base: Glass = Token.clearBase ? .clear : .regular
        return content
            // The glass is a layer of its own behind the label, not wrapped around it (see the
            // type's comment): over it the label keeps its own colour, as on the flat fill.
            .background {
                shape.fill(Color.primary.opacity(highlighted ? Token.highlightOpacity : 0))
                    .glassEffect(base.tint(tint).interactive(Token.interactive && isEnabled), in: shape)
            }
            .glassEdge(shape, opacity: Token.rim ? Token.rimOpacity : 0)
            // Backing: a faint fill behind the glass, so busy content beneath reads quieter.
            .background { if Token.backing > 0 { shape.fill(neutral.opacity(Token.backing)) } }
            // Glass pixels are transparent to the window server; keep the control clickable.
            .background { shape.fill(Color.black.opacity(PanelStyle.hitTestFillOpacity)) }
            .contentShape(shape)
    }

    /// A state colour as the glass takes it: at `tintOpacity`, laid over black at `shade`, as one
    /// colour (the glass takes a single tint).
    private static func glassTint(_ color: Color, shade: Double) -> Color {
        let opacity = PanelStyle.ControlGlass.tintOpacity
        guard shade > 0 else { return color.opacity(opacity) }
        let alpha = opacity + shade * (1 - opacity)
        return color.mix(with: .black, by: 1 - opacity / alpha).opacity(alpha)
    }

    private func flat(_ content: Content) -> some View {
        typealias Flat = PanelStyle.ControlGlass.Flat
        let fill: Color
        if let tint {
            fill = tint.opacity(Flat.tintOpacity)
        } else if quiet {
            fill = .primary.opacity(highlighted ? Flat.quietHighlightedFillOpacity : Flat.quietFillOpacity)
        } else {
            fill = .primary.opacity(highlighted ? Flat.highlightedFillOpacity : Flat.fillOpacity)
        }
        return content
            .background { shape.fill(fill) }
            .contentShape(shape)
    }
}

extension View {
    /// The panel's control surface in `shape` (see `ControlGlass`).
    func controlGlass<S: InsettableShape>(_ shape: S, isHighlighted: Bool = false, tint: Color? = nil, quiet: Bool = false) -> some View {
        modifier(ControlGlass(shape: shape, isHighlighted: isHighlighted, tint: tint, quiet: quiet))
    }

    /// The panel's control surface in its usual capsule.
    func controlGlass(isHighlighted: Bool = false, tint: Color? = nil, quiet: Bool = false) -> some View {
        controlGlass(Capsule(style: .continuous), isHighlighted: isHighlighted, tint: tint, quiet: quiet)
    }
}
