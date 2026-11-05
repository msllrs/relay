import AppKit
import Combine
import SwiftUI

/// The window the menu bar UI lives in, in place of an `NSPopover`: Lilt's panel window
/// (Lilt/App/PanelWindow.swift) hung under the status item.
///
/// A real titled window with its title bar hidden, as Lilt's is, rather than a borderless one:
/// the system then supplies the shadow, the hairline border and the corner clip for in-process
/// content, all following the window's private corner radius. Only behind-window layers (the
/// glass, the edge blur) ignore that clip, which is why they take the radius themselves.
@MainActor
final class MenuBarPanel: NSPanel {
    /// Esc (or ⌘.) reaching the window: nothing in the panel handled it.
    var onCancel: (() -> Void)?
    /// `performClose(_:)`, which the panel's own Esc shortcut sends to the key window.
    var onPerformClose: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelStyle.width, height: 100),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        // Transient dismissal is the controller's: on deactivation it closes properly (with its
        // callbacks), and a pinned panel stays.
        hidesOnDeactivate = false
        // Over other apps' windows, as the status item's popover was; menus still open above it.
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        // Shown and closed instantly, as the popover was (`animates = false`), so a quick second
        // click never lands mid-animation.
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isExcludedFromWindowsMenu = true
    }

    /// Text fields in the panel take typing.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    /// No close button, so AppKit's own `performClose` would only beep.
    override func performClose(_ sender: Any?) { onPerformClose?() }

    /// The controller places the panel inside the visible frame itself; AppKit's constraint
    /// would only fight the frame animation.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Sets the window's corner through `-[NSWindow _setCornerRadius:]`, which the shape, the
    /// clip and the shadow all follow. Reached through its implementation pointer because the
    /// argument is a CGFloat (KVC would box it, `perform` can't pass it). Returns the radius the
    /// window ends up with: the system's own when the private setter is missing.
    @discardableResult
    func applyCornerRadius(_ radius: CGFloat) -> CGFloat {
        typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        let selector = NSSelectorFromString("_setCornerRadius:")
        guard responds(to: selector), let imp = method(for: selector) else { return PanelStyle.systemCornerRadius }
        unsafeBitCast(imp, to: Setter.self)(self, selector, radius)
        return radius
    }
}

/// The panel's shape as the content sees it: what the edge blur needs to clip itself to the
/// window's corners and redraw the glass rim it covers.
struct PanelShape: Equatable {
    /// The window's size, settled (not each step of a resize).
    var size: CGSize
    var cornerRadius: CGFloat
    /// Whether the surface is glass, which wears a rim (the fallback material has none).
    var hasGlassRim: Bool

    /// The coordinate space of the window's content, top-left at the window's top-left.
    static let coordinateSpace = "menuBarPanel"
}

private struct PanelShapeKey: EnvironmentKey {
    static let defaultValue: PanelShape? = nil
}

extension EnvironmentValues {
    /// The panel the view is in, nil outside it.
    var panelShape: PanelShape? {
        get { self[PanelShapeKey.self] }
        set { self[PanelShapeKey.self] = newValue }
    }
}

/// What the controller and the content tell each other: the panel's shape one way, the
/// content's height (a page switch, a transcript growing) the other.
@MainActor
final class PanelGeometry: ObservableObject {
    @Published var shape = PanelShape(size: .zero, cornerRadius: PanelStyle.cornerRadius, hasGlassRim: false)
    /// The content's ideal height changed; the window follows it.
    var onContentHeightChange: (() -> Void)?
}

/// The content's root: its ideal height (which the window follows), held to the top of the
/// hosting view, on the hit-test fill, with the panel's shape in the environment.
struct MenuBarPanelRoot<Content: View>: View {
    @ObservedObject var geometry: PanelGeometry
    let content: Content

    var body: some View {
        let shape = geometry.shape
        content
            .fixedSize(horizontal: false, vertical: true)
            // Layout's final value, not the animation's frames: the window runs its own move.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                geometry.onContentHeightChange?()
            }
            // Keeps the content clickable where only glass is behind it. Inset by a point so its
            // antialiased edge never shows beyond the glass.
            .background {
                RoundedRectangle(cornerRadius: max(shape.cornerRadius - 1, 0), style: .continuous)
                    .fill(Color.black.opacity(PanelStyle.hitTestFillOpacity))
                    .padding(1)
            }
            .coordinateSpace(.named(PanelShape.coordinateSpace))
            .environment(\.panelShape, shape)
            // While the window shrinks the hosting view stays as tall as it was; the content
            // keeps to its top rather than centring in it.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Shows, places, resizes and dismisses the panel, standing in for what `NSPopover` did.
@MainActor
final class MenuBarPanelController: NSObject {
    enum CloseReason {
        /// Asked for: the status item, Esc, AppState's close signal.
        case requested
        /// A click in another app while transient.
        case clickedOutside
        /// Relay stopped being the active app while transient.
        case appDeactivated
    }

    let panel: MenuBarPanel
    private let container = NSView()
    private let surface: PanelSurfaceView
    private let hosting: NSHostingView<MenuBarPanelRoot<AnyView>>
    private let geometry: PanelGeometry

    /// Read each time it matters, so the setting can change while the panel is open.
    var isPinned: () -> Bool = { false }
    var onDidShow: (() -> Void)?
    var onDidClose: ((CloseReason) -> Void)?

    var isShown: Bool { panel.isVisible }

    private weak var anchorButton: NSStatusBarButton?
    private var clickMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    /// Set while the panel is opening: the first measurements land at once, not animated.
    private var isOpening = false
    private var resizeScheduled = false

    private var link: CADisplayLink?
    private var resizeFrom = NSRect.zero
    private var resizeTo = NSRect.zero
    private var resizeStart: CFTimeInterval = 0

    private static let metrics = MenuBarPanelPlacement.Metrics(
        width: PanelStyle.width,
        menuBarGap: PanelStyle.menuBarGap,
        screenMargin: PanelStyle.screenMargin
    )

    init(content: some View) {
        let panel = MenuBarPanel()
        let geometry = PanelGeometry()
        let radius = panel.applyCornerRadius(PanelStyle.cornerRadius)
        self.panel = panel
        self.geometry = geometry
        surface = PanelSurfaceView(cornerRadius: radius)
        hosting = NSHostingView(rootView: MenuBarPanelRoot(geometry: geometry, content: AnyView(content)))
        super.init()

        // The window's frame comes from the controller; the content only reports its ideal
        // size, which `contentHeight` reads.
        hosting.sizingOptions = [.intrinsicContentSize]
        // The hidden title bar still counts as a safe area; the content fills the whole window.
        hosting.safeAreaRegions = []
        geometry.onContentHeightChange = { [weak self] in self?.scheduleResize() }

        container.frame = NSRect(origin: .zero, size: panel.frame.size)
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        container.addSubview(surface)
        panel.contentView = container

        geometry.shape = PanelShape(size: panel.frame.size, cornerRadius: radius, hasGlassRim: surface.isGlass)
        surface.onSurfaceChange = { [weak self] isGlass in self?.geometry.shape.hasGlassRim = isGlass }

        panel.onCancel = { [weak self] in
            // A transient popover closes on Esc; a pinned one only through the panel's own
            // Esc shortcut (which calls performClose).
            guard let self, !self.isPinned() else { return }
            self.close(.requested)
        }
        panel.onPerformClose = { [weak self] in self?.close(.requested) }
    }

    // MARK: Showing and closing

    func show(below button: NSStatusBarButton) {
        guard !isShown else { return }
        anchorButton = button
        isOpening = true
        attachContent()
        resize(animated: false)
        panel.orderFrontRegardless()
        installDismissal()
        onDidShow?()
        // Measurements still arriving from the attach settle without animating.
        DispatchQueue.main.async { [weak self] in self?.isOpening = false }
    }

    func close(_ reason: CloseReason) {
        guard isShown else { return }
        stopResize()
        removeDismissal()
        panel.orderOut(nil)
        detachContent()
        onDidClose?(reason)
    }

    /// The content leaves the window while it's closed, as a popover's does: views see
    /// `onDisappear`, and the key shortcuts' local monitor comes off with its view.
    private func attachContent() {
        guard hosting.superview == nil else { return }
        container.addSubview(hosting)
        pinHosting(height: contentHeight)
        hosting.layoutSubtreeIfNeeded()
    }

    private func detachContent() {
        hosting.removeFromSuperview()
    }

    // MARK: Transient dismissal

    private func installDismissal() {
        // Clicks in other apps (their windows, the desktop, other menu bar items). Clicks in
        // Relay's own windows, the status item and any popover the panel opens, are local
        // events and never come here.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPinned() else { return }
                self.close(.clickedOutside)
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isPinned() else { return }
                    self.close(.appDeactivated)
                }
            },
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resize(animated: false) }
            },
        ]
    }

    private func removeDismissal() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    // MARK: Size and place

    private var contentHeight: CGFloat {
        let height = hosting.intrinsicContentSize.height
        return height > 0 ? height : hosting.fittingSize.height
    }

    /// Coalesces the content's size changes into one resize, outside SwiftUI's update.
    private func scheduleResize() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            guard self.isShown else { return }
            self.resize(animated: !self.isOpening)
        }
    }

    /// Fits the window to the content, hanging from under the status item: the top stays put
    /// and the panel grows or shrinks downward.
    private func resize(animated: Bool) {
        let height = contentHeight
        let target = targetFrame(contentHeight: height)
        let current = panel.frame
        // Already on its way there: a repeated report of the same size mustn't restart the move.
        if link != nil, target == resizeTo { return }
        let animate = animated && isShown && current.height > 0 && target != current
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The content never shifts while the window moves: pinned to the top and as tall as
        // the taller of the two frames, the window reveals or hides it. Unpinned on arrival.
        pinHosting(height: animate ? max(height, current.height) : height)
        guard animate else {
            stopResize()
            panel.setFrame(target, display: true)
            settle()
            return
        }
        resizeFrom = current
        resizeTo = target
        resizeStart = CACurrentMediaTime()
        if link == nil {
            let link = panel.displayLink(target: self, selector: #selector(stepResize(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    /// One display link drives the frame, so every refresh gets exactly one step (NSWindow's
    /// own animator ticks on a timer that isn't locked to the display). Lilt's native frame.
    @objc private func stepResize(_ link: CADisplayLink) {
        // Aim at the moment this step will be shown, not the moment it's computed.
        let t = min(max((link.targetTimestamp - resizeStart) / PanelStyle.resizeDuration, 0), 1)
        let eased = t >= 1 ? 1 : PanelStyle.resizeCurve.value(at: t)
        let frame = NSRect(
            x: resizeFrom.minX + (resizeTo.minX - resizeFrom.minX) * eased,
            y: resizeFrom.minY + (resizeTo.minY - resizeFrom.minY) * eased,
            width: resizeFrom.width + (resizeTo.width - resizeFrom.width) * eased,
            height: resizeFrom.height + (resizeTo.height - resizeFrom.height) * eased
        )
        // Just move the frame; the display cycle draws it once per refresh.
        panel.setFrame(t >= 1 ? resizeTo : frame, display: false)
        if t >= 1 {
            stopResize()
            pinHosting(height: contentHeight)
            settle()
        }
    }

    private func stopResize() {
        link?.invalidate()
        link = nil
    }

    /// The window has its frame: tell the content its shape.
    private func settle() {
        let size = panel.frame.size
        if geometry.shape.size != size { geometry.shape.size = size }
    }

    /// Hosting view along the top of the window, `height` tall, keeping its top as the window
    /// resizes beneath it.
    private func pinHosting(height: CGFloat) {
        let bounds = container.bounds
        hosting.autoresizingMask = [.width, .minYMargin]
        hosting.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    private func targetFrame(contentHeight: CGFloat) -> NSRect {
        let screen: NSScreen?
        var anchor: CGRect?
        if let button = anchorButton, let window = button.window {
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            anchor = rect
            screen = window.screen ?? NSScreen.screens.first { $0.frame.intersects(rect) }
        } else {
            screen = nil
        }
        let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? panel.frame
        return MenuBarPanelPlacement.frame(contentHeight: contentHeight, anchor: anchor, visibleFrame: visible, metrics: Self.metrics)
    }
}
