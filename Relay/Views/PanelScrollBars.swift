import SwiftUI

extension View {
    /// Floats `top` and `bottom` over this scroll view as see-through bars, the way Lilt's
    /// headers float over its lists (`HeaderBackdrop` on a safe-area bar): the scroll view runs
    /// the full height, its content starts just below the top bar at rest and can scroll up to
    /// just above the bottom one, and passes under both. Behind each bar a progressive blur sits
    /// at full strength over the bar and fades out over `PanelStyle.EdgeBlur.reach` beyond it,
    /// shown only once content is under the bar.
    ///
    /// Sized to the content (bars included) up to `maxContentHeight` of scroll area between the
    /// bars, and fixed at that ideal height, so the panel's height morph keeps following the page.
    ///
    /// Each bar has to be a view with a size of its own (`Color.clear.frame(height: 0)` for none,
    /// not `EmptyView`): modifiers on an `EmptyView` measure the backdrop behind it instead, which
    /// is sized from that measurement and grows without end.
    func panelScrollBars<Top: View, Bottom: View>(
        maxContentHeight: CGFloat,
        @ViewBuilder top: () -> Top,
        @ViewBuilder bottom: () -> Bottom
    ) -> some View {
        modifier(PanelScrollBars(maxContentHeight: maxContentHeight, top: top(), bottom: bottom()))
    }
}

/// How far content is under each bar, as the blur's visibility there: 0 at rest at that end (no
/// blur over an empty bar), 1 once `PanelStyle.EdgeBlur.fadeInDistance` of content has passed
/// under it (Lilt's `backdropVisibility(forScrollOffset:distance:)`). Rounded to whole points of
/// scroll, so a scroll only reports while it is within that distance of an end.
struct PanelScrollEdges: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    init() {}

    init(_ geometry: ScrollGeometry) {
        // Offsets from the rest positions: the content offset counts the top bar's inset, and the
        // container is the area between the bars.
        let scrolled = geometry.contentOffset.y + geometry.contentInsets.top
        let remaining = geometry.contentSize.height - geometry.containerSize.height - scrolled
        top = Self.visibility(forScrollOffset: scrolled)
        bottom = Self.visibility(forScrollOffset: remaining)
    }

    static func visibility(forScrollOffset offset: CGFloat, distance: CGFloat = PanelStyle.EdgeBlur.fadeInDistance) -> CGFloat {
        min(max(offset.rounded() / distance, 0), 1)
    }
}

private struct PanelScrollBars<Top: View, Bottom: View>: ViewModifier {
    let maxContentHeight: CGFloat
    let top: Top
    let bottom: Bottom

    @State private var topHeight: CGFloat = 0
    @State private var bottomHeight: CGFloat = 0
    @State private var edges = PanelScrollEdges()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: PanelScrollEdges.self, of: PanelScrollEdges.init) { _, new in edges = new }
            // A plain inset rather than macOS 26's `safeAreaBar`: the same layout, back to macOS
            // 15, and no AppKit scroll pocket (macOS 27 draws its toolbar band in one under a
            // bar, which Lilt has to hunt down and hide).
            .safeAreaInset(edge: .top, spacing: 0) {
                top
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topHeight = $0 }
                    .background(alignment: .top) { PanelBarBackdrop(edge: .top, barHeight: topHeight, visibility: edges.top) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottom
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
                    .background(alignment: .bottom) { PanelBarBackdrop(edge: .bottom, barHeight: bottomHeight, visibility: edges.bottom) }
            }
            .frame(maxHeight: maxContentHeight + topHeight + bottomHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The blur behind one bar, as Lilt's `HeaderBackdrop` draws it: a window-server backdrop over
/// the bar and its reach, at full strength under the whole bar and fading out over the reach
/// (`fadeStart = bar / (bar + reach)`). Clipped to the panel's corners where it reaches into
/// them (a behind-window layer ignores the window's corner clip), with the glass rim it blurs
/// away drawn back on top. Without the private blur, a system material faded the same way, as
/// Lilt falls back.
private struct PanelBarBackdrop: View {
    let edge: VerticalEdge
    let barHeight: CGFloat
    let visibility: CGFloat

    /// The panel this is in (nil outside it): its size, corner and whether it wears a rim.
    @Environment(\.panelShape) private var panel
    /// The backdrop's frame in the panel's coordinates.
    @State private var frame: CGRect = .zero

    private var reach: CGFloat { PanelStyle.EdgeBlur.reach }
    private var height: CGFloat { barHeight + reach }
    private var fadeStart: Double { height > 0 ? Double(barHeight / height) : 1 }
    private var flipped: Bool { edge == .bottom }

    var body: some View {
        Group {
            if ProgressiveBlurBackdrop.isAvailable {
                let clip = panelClip(for: frame)
                ProgressiveBlurBackdrop(
                    radius: PanelStyle.EdgeBlur.radius,
                    saturation: PanelStyle.EdgeBlur.saturation,
                    brightness: PanelStyle.EdgeBlur.brightness,
                    fadeStart: fadeStart,
                    flipped: flipped,
                    cornerRadius: clip?.radius ?? 0,
                    panelRect: clip?.rect
                )
                .overlay { rim(in: frame) }
            } else {
                Rectangle()
                    .fill(.thinMaterial)
                    .mask { fade }
            }
        }
        .frame(height: height)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { frame = $0 }
        .opacity(visibility)
        .allowsHitTesting(false)
    }

    /// Opaque from the bar's outer edge to the end of the bar, clear by the end of the reach.
    private var fade: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: fadeStart),
                .init(color: .clear, location: 1),
            ],
            startPoint: flipped ? .bottom : .top,
            endPoint: flipped ? .top : .bottom
        )
    }

    /// The panel's rect in the backdrop's coordinates and its corner radius, when the backdrop
    /// reaches into one of the panel's corners (the top bar always does, from the panel's top
    /// edge; the bottom one when it sits at the panel's bottom). Elsewhere its sides are the
    /// panel's straight edges and there is nothing to round.
    private func panelClip(for band: CGRect) -> (rect: CGRect, radius: CGFloat)? {
        guard let panel, panel.size.height > 0, band.height > 0 else { return nil }
        let r = panel.cornerRadius
        guard band.minY < r || band.maxY > panel.size.height - r else { return nil }
        return (CGRect(origin: CGPoint(x: -band.minX, y: -band.minY), size: panel.size), r)
    }

    /// The window's rim where it crosses the backdrop: the panel's whole rim, placed where the
    /// window is relative to the backdrop and cut to it, fading out with the blur so it hands
    /// back to the real rim. Only glass has a rim to restore.
    @ViewBuilder
    private func rim(in band: CGRect) -> some View {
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
                .mask { fade }
        }
    }
}
