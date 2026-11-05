import SwiftUI

/// The rim of a piece of glass: a hairline that catches light along the top and falls off to a
/// faint dark line at the bottom. Drawn just outside the shape so it never eats into the glass.
/// Ported from Lilt (Lilt/Views/Components/GlassEdge.swift), its lit gradient only.
struct GlassEdge<S: InsettableShape>: ViewModifier {
    let shape: S
    var opacity: Double = 1

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let edge = PanelStyle.Edge.forScheme(colorScheme)
        content.overlay {
            shape.inset(by: -0.5).stroke(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(edge.topOpacity), location: 0),
                        .init(color: .white.opacity(edge.middleOpacity), location: PanelStyle.Edge.middleLocation),
                        .init(color: .black.opacity(edge.bottomOpacity), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: edge.lineWidth
            )
            .opacity(opacity)
            .allowsHitTesting(false)
        }
    }
}

extension View {
    func glassEdge<S: InsettableShape>(_ shape: S, opacity: Double = 1) -> some View {
        modifier(GlassEdge(shape: shape, opacity: opacity))
    }
}
