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

    /// Nonactivating, so the panel can be key without Relay being active, as the popover's window
    /// could. Showing it still activates Relay first (see `activateAndMakeKey()`), and when that
    /// lands the panel is an active app's key window as before; this is for when it doesn't. While
    /// the app the user was in has secure input on (Terminal's Secure Keyboard Entry, a focused
    /// password field), the WindowServer only brings an app forward on its own input, and a status
    /// item's click is MenuBarAgent's, so the activation is refused ("CPS: Denying Relay Dev the
    /// right to be in front because secureTextInput is active", in the unified log). AppKit won't
    /// make a plain window of an inactive app key, so typing went nowhere and the panel opened
    /// unfocused until it was clicked.
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelStyle.width, height: 100),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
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
    /// The content's ideal height changed: layout's final value, reported once per change.
    var onContentHeightChange: ((CGFloat) -> Void)?
    /// The content's height as SwiftUI draws it this frame: every step of an animated change,
    /// or the new height at once for an unanimated one. Called while SwiftUI lays out the frame.
    var onPresentedHeightChange: ((CGFloat) -> Void)?
}

/// Reports the height SwiftUI gives it on every frame. A platform view behind the content: SwiftUI
/// animates a platform view's frame step by step with the content around it, under whatever
/// animation the change carries, which no SwiftUI geometry reader reports (they give layout's
/// final value).
private struct PresentedHeightProbe: NSViewRepresentable {
    let geometry: PanelGeometry

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.geometry = geometry
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.geometry = geometry
    }

    final class ProbeView: NSView {
        weak var geometry: PanelGeometry?

        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize.height != frame.height
            super.setFrameSize(newSize)
            if changed { geometry?.onPresentedHeightChange?(newSize.height) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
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
            // Layout's final value: where the window is headed.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                geometry.onContentHeightChange?(height)
            }
            // Each frame of the way there, as drawn: what the window follows while SwiftUI animates.
            .background(PresentedHeightProbe(geometry: geometry))
            // Keeps the content clickable where only glass is behind it. Inset by a point so its
            // antialiased edge never shows beyond the glass.
            .background {
                RoundedRectangle(cornerRadius: max(shape.cornerRadius - 1, 0), style: .continuous)
                    .fill(Color.black.opacity(PanelStyle.hitTestFillOpacity))
                    .padding(1)
            }
            .coordinateSpace(.named(PanelShape.coordinateSpace))
            .environment(\.panelShape, shape)
            .frame(maxWidth: .infinity, alignment: .top)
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
    private let container = PanelContentView()
    private let surface: PanelSurfaceView
    private let hosting: NSHostingView<MenuBarPanelRoot<AnyView>>
    private let geometry: PanelGeometry

    /// Read each time it matters, so the setting can change while the panel is open.
    var isPinned: () -> Bool = { false }
    var onDidShow: (() -> Void)?
    var onDidClose: ((CloseReason) -> Void)?

    var isShown: Bool { panel.isVisible }

    private weak var anchorButton: NSStatusBarButton?
    /// The status item the menu bar shows as pressed while the panel is open (see `presentInMenuBar`).
    private weak var presentingItem: NSStatusItem?
    /// Counts presentations, so a late cancellation of an earlier one can't close a reopened panel.
    private var presentation = 0
    private var clickMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    /// Set while the panel is opening: the first measurements land at once, not animated.
    private var isOpening = false
    private var resizeScheduled = false

    /// The content's height as last drawn, and its final height in layout.
    private var presentedHeight: CGFloat = 0
    private var layoutHeight: CGFloat = 0
    /// Set while the window follows SwiftUI's own animation of the content, frame by frame.
    private var isFollowing = false
    private var settleScheduled = false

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
        geometry.onContentHeightChange = { [weak self] height in
            self?.layoutHeight = height
            self?.scheduleResize()
        }
        geometry.onPresentedHeightChange = { [weak self] height in self?.contentPresented(height: height) }

        container.frame = NSRect(origin: .zero, size: panel.frame.size)
        surface.frame = container.bounds
        container.addSubview(surface)
        container.surface = surface
        container.topPinned = hosting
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
        activateAndMakeKey()
        installDismissal()
        presentInMenuBar(from: button)
        onDidShow?()
        // Measurements still arriving from the attach settle without animating.
        DispatchQueue.main.async { [weak self] in self?.isOpening = false }
    }

    func close(_ reason: CloseReason) {
        guard isShown else { return }
        stopResize()
        isFollowing = false
        removeDismissal()
        panel.orderOut(nil)
        endMenuBarPresentation()
        detachContent()
        onDidClose?(reason)
    }

    /// Makes Relay active and the panel key, as showing the popover did.
    ///
    /// Activates after the panel is ordered in (macOS only activates an app with a window on
    /// screen), and activates for real before making the panel key: a background app that makes
    /// its window key without being active is flagged as a "key thief" by the WindowServer, which
    /// then defers HID event delivery (clicks on the status item lag ~1s or get dropped).
    ///
    /// Forced, not the cooperative `activate()`: a status item's click reaches Relay as an action
    /// from MenuBarAgent, which hosts the item, rather than as input of Relay's own, so a
    /// cooperative request has nothing to grant it and is dropped without a word, and the panel
    /// opened neither key nor active. The popover got away with that because AppKit makes a
    /// popover's window key over another app (a key thief, as it happens), as it does the panel's
    /// only because it's nonactivating: the fallback for when even this activation is refused
    /// (see `MenuBarPanel.init`). Deprecated, but the click is the user asking for Relay.
    private func activateAndMakeKey() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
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

    // MARK: Menu bar highlight

    /// Tells the status item the panel is showing from it, as NSPopover tells its item, so the menu
    /// bar draws the item pressed (the highlight behind the icon) for as long as the panel is open.
    ///
    /// On macOS 27 MenuBarAgent draws status items, and the button's own pressed look (RelayApp's
    /// `state = .on`) no longer reaches the screen; nor does `highlight(true)`. What the menu bar
    /// highlights is an item presenting content: `-[NSStatusItem _willPresentContent:
    /// cancellationHandler:]` marks the item and has AppKit request a menu bar navigation session
    /// for it, which MenuBarAgent draws as the highlight until `-_didPresentContent:` ends it. It's
    /// what the popover's `show(relativeTo:of:preferredEdge:)` calls, and it works the same with no
    /// click behind it (a Dock click, a drop on the icon). Both are private, so they're looked up at
    /// run time; where they're missing (before macOS 27) the state draws the pressed look instead.
    ///
    /// Begun as the panel orders in, in the same turn of the run loop, so a click's own press
    /// highlight carries straight on rather than dropping for a frame.
    private func presentInMenuBar(from button: NSStatusBarButton) {
        let itemKey = "_statusItem"
        let selector = NSSelectorFromString("_willPresentContent:cancellationHandler:")
        guard button.responds(to: NSSelectorFromString(itemKey)),
              let item = button.value(forKey: itemKey) as? NSStatusItem,
              item.responds(to: selector), let imp = item.method(for: selector) else { return }
        typealias Present = @convention(c) (AnyObject, Selector, AnyObject, @escaping @convention(block) () -> Void) -> Void
        presentation += 1
        let current = presentation
        // The menu bar can end the session itself, the way it takes a menu down: the panel goes
        // with it, as with a click elsewhere, unless pinned. (Close still ends the presentation.)
        let cancelled: @Sendable () -> Void = {
            Task { @MainActor [weak self] in
                guard let self, self.presentation == current, self.isShown, !self.isPinned() else { return }
                self.close(.clickedOutside)
            }
        }
        unsafeBitCast(imp, to: Present.self)(item, selector, panel, cancelled)
        presentingItem = item
    }

    /// Ends what `presentInMenuBar` began: the item stops showing as pressed.
    private func endMenuBarPresentation() {
        guard let item = presentingItem else { return }
        presentingItem = nil
        let selector = NSSelectorFromString("_didPresentContent:")
        guard item.responds(to: selector) else { return }
        item.perform(selector, with: panel)
    }

    // MARK: Transient dismissal

    private func installDismissal() {
        // Clicks in other apps (their windows, the desktop, other menu bar items). Clicks in
        // Relay's own windows (the panel, any popover it opens) are local events and shouldn't
        // come here, but on macOS 27 they can: once Relay has handed focus back to another app
        // with its `activate()`, as closing the panel does, a click in the reopened panel reaches
        // this monitor as well, the same event with the panel's window number, and every click
        // in the panel closed it. So a click in a window of Relay's never counts as outside.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let windowNumber = event.windowNumber
            MainActor.assumeIsolated {
                guard let self, !self.isPinned(), NSApp.window(withWindowNumber: windowNumber) == nil else { return }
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
    ///
    /// By then SwiftUI has drawn the change's first frame or is about to: an unanimated change
    /// has already been drawn at its new height, an animated one not yet (its first step lands a
    /// frame or two later), and `contentPresented(height:)` takes the window along with it.
    private func scheduleResize() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            guard self.isShown else { return }
            let height = self.contentHeight
            if !self.isOpening, abs(self.presentedHeight - height) > 0.5 {
                // An animation is under way or about to start: let its frames drive the window
                // and the hosting view both. Should none come, ease there anyway.
                self.stopResize()
                DispatchQueue.main.asyncAfter(deadline: .now() + PanelStyle.animationStartGrace) { [weak self] in
                    guard let self, self.isShown, !self.isFollowing else { return }
                    self.resize(animated: true)
                }
                return
            }
            self.resize(animated: !self.isOpening)
        }
    }

    /// The content was drawn at `height` this frame. Partway to its layout height, SwiftUI is
    /// animating it: the window takes the same height in the same frame, so the two move as one
    /// surface on the content's own curve, whichever it is (the page morph's ease, a spring, a
    /// shorter ease). Arrived, the window lands with it.
    ///
    /// The hosting view takes that height too, along the window's top. `NSHostingView` sizes its
    /// root to the root's own animating size, not its bounds (a flexible frame on the root doesn't
    /// stretch it), and centres it in them: pinned any taller, as it was for the move, the content
    /// dropped half the difference below the window's top, so the page morph opened on bare glass
    /// with the page sliding up into place, and the main page slid down out of the window.
    private func contentPresented(height: CGFloat) {
        presentedHeight = height
        guard isShown, !isOpening else { return }
        let animating = abs(height - layoutHeight) > 0.5
        guard animating || isFollowing else { return }
        isFollowing = animating
        stopResize()
        // Landed: on layout's height, not the last step's (a spring's tail ends a hair off it).
        let drawn = animating ? height : layoutHeight
        let target = targetFrame(contentHeight: drawn)
        if panel.frame != target { panel.setFrame(target, display: false) }
        if hosting.frame.height != drawn { pinHosting(height: drawn) }
        if !animating { scheduleSettle() }
    }

    /// Re-pins the content and tells it the window's shape once a followed animation has landed,
    /// outside the layout pass that reported it.
    private func scheduleSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.settleScheduled = false
            guard self.isShown, !self.isFollowing, self.link == nil else { return }
            self.pinHosting(height: self.contentHeight)
            self.settle()
        }
    }

    /// Fits the window to the content, hanging from under the status item: the top stays put
    /// and the panel grows or shrinks downward.
    private func resize(animated: Bool) {
        let height = contentHeight
        layoutHeight = height
        let target = targetFrame(contentHeight: height)
        let current = panel.frame
        // Already on its way there: a repeated report of the same size mustn't restart the move.
        if link != nil, target == resizeTo { return }
        let animate = animated && isShown && current.height > 0 && target != current
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The content never shifts while the window moves: already at its new height (nothing
        // animates it), pinned to the top, the window reveals or hides it. Exactly its height:
        // a taller hosting view would centre it (see `contentPresented(height:)`).
        pinHosting(height: height)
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

/// The panel's content view: the surface filling the window and the hosting view along its top,
/// kept there by hand rather than by autoresizing.
///
/// A resize that follows the content arrives while SwiftUI lays the hosting view out, inside the
/// window's layout pass, and the window's layout engine then replays the size change on the content
/// view on top of the one already made (each step of a grow landing it a step taller than the
/// window). So the window's frame decides this view's size, whatever it is handed, and its
/// subviews are placed from its bounds rather than moved by the change.
@MainActor
final class PanelContentView: NSView {
    weak var surface: NSView?
    /// Kept at its own height along the top: the content, which the window reveals as it grows
    /// and covers as it shrinks.
    weak var topPinned: NSView?

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if let window { size = window.contentRect(forFrameRect: window.frame).size }
        super.setFrameSize(size)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        surface?.frame = bounds
        if let topPinned, topPinned.superview === self {
            let height = topPinned.frame.height
            topPinned.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        }
    }
}
