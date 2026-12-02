import AppKit
import SwiftUI

/// The panel's own surface: one sheet of Liquid Glass over the desktop, as Lilt's default
/// `.glass` window style is (Lilt/Views/Components/VisualEffectBackground.swift, `GlassBackground`).
///
/// An AppKit view sized to the window rather than a SwiftUI background: the glass is composited
/// by the window server and ignores the window's own corner clip, so it has to follow the
/// window's frame exactly, including while the frame animates and the content is pinned taller
/// than the window.
///
/// Without `NSGlassEffectView` (before macOS 26), or with Reduce Transparency on, it falls back
/// to an `NSVisualEffectView` in the same shape, as Lilt falls back to its sidebar material: the
/// shape comes from `maskImage`, since a layer mask doesn't limit a behind-window blur.
@MainActor
final class PanelSurfaceView: NSView {
    /// The surface's corner, the window's own.
    var cornerRadius: CGFloat {
        didSet { if cornerRadius != oldValue { applyCornerRadius() } }
    }

    /// Whether the surface on screen is glass, which wears a lit rim the edge blur has to redraw.
    private(set) var isGlass = false {
        didSet { if isGlass != oldValue { onSurfaceChange?(isGlass) } }
    }
    var onSurfaceChange: ((Bool) -> Void)?

    private var surface: NSView?
    /// The material standing in for the glass where there is none: the popover's for the panel,
    /// a window's own for the Settings window.
    private let fallbackMaterial: NSVisualEffectView.Material
    private nonisolated(unsafe) var displayObserver: NSObjectProtocol?

    init(cornerRadius: CGFloat, fallbackMaterial: NSVisualEffectView.Material = .popover) {
        self.cornerRadius = cornerRadius
        self.fallbackMaterial = fallbackMaterial
        super.init(frame: .zero)
        rebuild()
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) }
    }

    /// The surface never takes clicks; the content above it does.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Mounts glass, or the material in its place, for the current Reduce Transparency setting.
    private func rebuild() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let wantsGlass: Bool
        if #available(macOS 26.0, *) { wantsGlass = !reduceTransparency } else { wantsGlass = false }
        if surface != nil, wantsGlass == isGlass {
            (surface as? NSVisualEffectView)?.state = reduceTransparency ? .inactive : .active
            return
        }
        surface?.removeFromSuperview()

        let view: NSView
        if wantsGlass, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            view = glass
        } else {
            let material = NSVisualEffectView()
            material.material = fallbackMaterial
            material.blendingMode = .behindWindow
            // Inactive is the material's flat, opaque rendering: the look Reduce Transparency asks for.
            material.state = reduceTransparency ? .inactive : .active
            view = material
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        surface = view
        isGlass = wantsGlass
        applyCornerRadius()
    }

    private func applyCornerRadius() {
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
        } else if let material = surface as? NSVisualEffectView {
            material.maskImage = cornerRadius > 0 ? Self.mask(cornerRadius: cornerRadius) : nil
        }
    }

    /// A stretchable rounded rectangle with the same continuous corners as the window.
    static func mask(cornerRadius radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
