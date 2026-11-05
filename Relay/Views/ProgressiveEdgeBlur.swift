import AppKit
import ObjectiveC
import QuartzCore
import SwiftUI

extension View {
    /// Blurs scrolling content progressively where it meets a fixed edge: full
    /// strength at the edge, fading to nothing over `topHeight`/`bottomHeight`.
    /// Falls back to the plain edge fade when the private blur isn't available.
    func progressiveEdgeBlur(
        top: Bool,
        bottom: Bool,
        topHeight: CGFloat = 36,
        bottomHeight: CGFloat = 36,
        radius: Double = 24
    ) -> some View {
        modifier(ProgressiveEdgeBlurModifier(
            top: top, bottom: bottom,
            topHeight: topHeight, bottomHeight: bottomHeight,
            radius: radius
        ))
    }
}

private struct ProgressiveEdgeBlurModifier: ViewModifier {
    let top: Bool
    let bottom: Bool
    let topHeight: CGFloat
    let bottomHeight: CGFloat
    let radius: Double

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
        ProgressiveBlurBackdrop(radius: radius, flipped: flipped)
            .frame(height: height)
            .opacity(visible ? 1 : 0)
            .animation(Self.animation, value: visible)
            .allowsHitTesting(false)
    }
}

/// A real progressive blur: a Core Animation backdrop layer whose blur radius
/// ramps from full at one edge to nothing at the other. Ported from Lilt. It
/// goes through private classes (`CABackdropLayer`, `CAFilter` with the
/// `variableBlur` type), so everything is looked up at runtime and
/// `isAvailable` gates its use.
///
/// The backdrop renders in-process from the layers beneath it, so it blurs the
/// popover's own scrolling content. An NSVisualEffectView can't: it samples
/// behind the window, which is why the earlier attempts here only produced a
/// flat frosted band.
struct ProgressiveBlurBackdrop: NSViewRepresentable {
    /// Blur radius in points at the strong edge.
    var radius: Double
    /// Strong edge at the bottom, fading upward.
    var flipped = false

    /// True when the private classes exist and accept the filter we need.
    static let isAvailable: Bool = {
        guard NSClassFromString("CABackdropLayer") is CALayer.Type else { return false }
        return makeFilter("variableBlur") != nil
    }()

    func makeNSView(context: Context) -> BackdropHostView { BackdropHostView() }

    func updateNSView(_ view: BackdropHostView, context: Context) {
        view.configure(radius: radius, flipped: flipped)
    }

    /// `+[CAFilter filterWithType:]`, reached dynamically.
    fileprivate static func makeFilter(_ type: String) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        let selector = NSSelectorFromString("filterWithType:")
        guard cls.responds(to: selector) else { return nil }
        return cls.perform(selector, with: type)?.takeUnretainedValue() as? NSObject
    }
}

final class BackdropHostView: NSView {
    private var backdrop: CALayer?
    /// Fades the whole effect out toward the weak edge, so content melts into
    /// the blur instead of meeting a hard line where it stops.
    private let fade = CAGradientLayer()
    private var radius = 0.0
    private var rampFlipped = false
    private var maskSize = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let type = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return }
        let layer = type.init()
        // The blur never needs full resolution; half is what the system uses.
        if layer.responds(to: NSSelectorFromString("setScale:")) { layer.setValue(0.5, forKey: "scale") }
        // `windowServerAware` is the private switch between renderers: false
        // renders here from Relay's own layers only. It's a BOOL, checked
        // before the write since a wrong type through KVC raises.
        if Self.isBoolProperty("windowServerAware", of: layer) { layer.setValue(false, forKey: "windowServerAware") }
        fade.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        layer.mask = fade
        self.layer?.addSublayer(layer)
        backdrop = layer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { false }

    func configure(radius: Double, flipped: Bool) {
        guard radius != self.radius || flipped != rampFlipped else { return }
        self.radius = radius
        rampFlipped = flipped
        maskSize = .zero
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop?.frame = bounds
        fade.frame = bounds
        // Layer coordinates are y-up: the top edge is y = 1.
        fade.startPoint = CGPoint(x: 0.5, y: rampFlipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: rampFlipped ? 1 : 0)
        CATransaction.commit()
        applyFilters()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        maskSize = .zero
        applyFilters()
    }

    /// The filter maps its mask image 1:1 in pixels (it doesn't stretch it),
    /// so the mask is rebuilt whenever the layer's pixel size changes, and the
    /// filter array is reassigned because edits in place aren't picked up.
    private func applyFilters() {
        guard let backdrop, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size != maskSize else { return }
        maskSize = size
        guard let blur = ProgressiveBlurBackdrop.makeFilter("variableBlur"),
              let mask = Self.rampMask(size: size, flipped: rampFlipped) else { return }
        blur.setValue(radius, forKey: "inputRadius")
        blur.setValue(mask, forKey: "inputMaskImage")
        blur.setValue(true, forKey: "inputNormalizeEdges")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.filters = [blur]
        CATransaction.commit()
    }

    /// The variable blur reads the mask's alpha: opaque is the full radius,
    /// clear is none.
    private static func rampMask(size: CGSize, flipped: Bool) -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let colors = [CGColor(red: 0, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 0, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return nil }
        let top = CGPoint(x: 0, y: size.height)
        context.drawLinearGradient(gradient, start: flipped ? .zero : top, end: flipped ? top : .zero, options: [])
        return context.makeImage()
    }

    private static func isBoolProperty(_ name: String, of object: NSObject) -> Bool {
        guard let property = class_getProperty(type(of: object), name),
              let attributes = property_getAttributes(property) else { return false }
        return String(cString: attributes).hasPrefix("TB")
    }
}
