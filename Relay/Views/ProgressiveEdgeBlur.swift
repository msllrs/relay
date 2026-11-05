import SwiftUI

extension View {
    /// Blurs scrolling content progressively where it meets a fixed edge, the
    /// way Lilt's header backdrop does: full strength at the edge, fading out
    /// over `topHeight`/`bottomHeight`. Falls back to the plain edge fade when
    /// the private blur isn't available.
    func progressiveEdgeBlur(
        top: Bool,
        bottom: Bool,
        topHeight: CGFloat = 36,
        bottomHeight: CGFloat = 36
    ) -> some View {
        modifier(ProgressiveEdgeBlurModifier(
            top: top, bottom: bottom,
            topHeight: topHeight, bottomHeight: bottomHeight
        ))
    }
}

/// Sits over the panel's glass as Lilt's `HeaderBackdrop` sits over its own: a window-server
/// backdrop blurring the content and the glass beneath it, clipped to the panel's corners where
/// it reaches into one (a behind-window layer ignores the window's corner clip), with the glass
/// rim it blurs away drawn back on top.
private struct ProgressiveEdgeBlurModifier: ViewModifier {
    let top: Bool
    let bottom: Bool
    let topHeight: CGFloat
    let bottomHeight: CGFloat

    /// The panel this is in (nil outside it): its size, corner and whether it wears a rim.
    @Environment(\.panelShape) private var panel
    /// Each band's frame in the panel's coordinates.
    @State private var topBand: CGRect = .zero
    @State private var bottomBand: CGRect = .zero

    /// Share of the band, from the edge, the backdrop is drawn at full opacity; above it the
    /// backdrop fades out over the band's last stretch. The blur's own radius already ramps to
    /// nothing across the whole band, so the fade only has to soften where the backdrop starts.
    /// It used to begin at 0.3: over most of the band the content then showed sharp through a
    /// fading, weaker blur of itself, so rows passing under the edge looked dimmed, not blurred.
    /// Lilt gets away with its longer fade because a bar of full blur sits right beneath it.
    /// See RelayTests/edge-blur-content-harness.swift.
    private static let fadeStart = 0.8
    private static let animation = Animation.easeOut(duration: 0.12)

    func body(content: Content) -> some View {
        if ProgressiveBlurBackdrop.isAvailable {
            content
                .overlay(alignment: .top) { edge(visible: top, height: topHeight, flipped: false, band: $topBand) }
                .overlay(alignment: .bottom) { edge(visible: bottom, height: bottomHeight, flipped: true, band: $bottomBand) }
        } else {
            content.mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: top ? topHeight : 0)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom ? bottomHeight : 0)
                }
                .animation(Self.animation, value: top)
                .animation(Self.animation, value: bottom)
            }
        }
    }

    private func edge(visible: Bool, height: CGFloat, flipped: Bool, band: Binding<CGRect>) -> some View {
        let frame = band.wrappedValue
        let clip = panelClip(for: frame)
        return ProgressiveBlurBackdrop(
            radius: PanelStyle.EdgeBlur.radius,
            saturation: PanelStyle.EdgeBlur.saturation,
            brightness: PanelStyle.EdgeBlur.brightness,
            fadeStart: Self.fadeStart,
            flipped: flipped,
            cornerRadius: clip?.radius ?? 0,
            panelRect: clip?.rect
        )
        .frame(height: height)
        // The backdrop blurs the glass's own hairline rim away where it covers it; draw the rim
        // back on top, just within this band.
        .overlay { rim(in: frame, flipped: flipped) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { band.wrappedValue = $0 }
        .opacity(visible ? 1 : 0)
        .animation(Self.animation, value: visible)
        .allowsHitTesting(false)
    }

    /// The panel's rect in the band's coordinates and its corner radius, when the band reaches
    /// into one of the panel's corners. Elsewhere the band's sides are the panel's straight
    /// edges and there is nothing to round.
    private func panelClip(for band: CGRect) -> (rect: CGRect, radius: CGFloat)? {
        guard let panel, panel.size.height > 0, band.height > 0 else { return nil }
        let r = panel.cornerRadius
        guard band.minY < r || band.maxY > panel.size.height - r else { return nil }
        return (CGRect(origin: CGPoint(x: -band.minX, y: -band.minY), size: panel.size), r)
    }

    /// The window's rim where it crosses the band: the panel's whole rim, placed where the
    /// window is relative to the band and cut to the band, fading out with the blur so it hands
    /// back to the real rim. Only glass has a rim to restore.
    @ViewBuilder
    private func rim(in band: CGRect, flipped: Bool) -> some View {
        if let panel, panel.hasGlassRim, panel.size.height > 0, band.height > 0 {
            Color.clear
                .frame(width: panel.size.width, height: panel.size.height)
                .glassEdge(
                    RoundedRectangle(cornerRadius: panel.cornerRadius, style: .continuous).inset(by: 0.5),
                    opacity: PanelStyle.EdgeBlur.rimOpacity
                )
                .offset(x: -band.minX, y: -band.minY)
                .frame(width: band.width, height: band.height, alignment: .topLeading)
                .clipped()
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: Self.fadeStart),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: flipped ? .bottom : .top,
                        endPoint: flipped ? .top : .bottom
                    )
                }
        }
    }
}
