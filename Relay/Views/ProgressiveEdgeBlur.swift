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

private struct ProgressiveEdgeBlurModifier: ViewModifier {
    let top: Bool
    let bottom: Bool
    let topHeight: CGFloat
    let bottomHeight: CGFloat

    /// Lilt's header blur values (SurfaceDefaults.json `headerBlur`).
    private static let radius = 24.0
    private static let saturation = 1.0
    private static let brightness = 0.0
    /// Share of the band held at full strength before the fade begins.
    private static let fadeStart = 0.3
    private static let animation = Animation.easeOut(duration: 0.12)

    func body(content: Content) -> some View {
        if ProgressiveBlurBackdrop.isAvailable {
            content
                .overlay(alignment: .top) { edge(visible: top, height: topHeight, flipped: false) }
                .overlay(alignment: .bottom) { edge(visible: bottom, height: bottomHeight, flipped: true) }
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

    private func edge(visible: Bool, height: CGFloat, flipped: Bool) -> some View {
        ProgressiveBlurBackdrop(
            radius: Self.radius,
            saturation: Self.saturation,
            brightness: Self.brightness,
            fadeStart: Self.fadeStart,
            flipped: flipped
        )
        .frame(height: height)
        .opacity(visible ? 1 : 0)
        .animation(Self.animation, value: visible)
        .allowsHitTesting(false)
    }
}
