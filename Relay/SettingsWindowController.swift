import AppKit
import SwiftUI

/// What the Settings window tells its content about itself: where its buttons sit, which the
/// page's title lines up with, and its corner, which the glass under it takes.
@MainActor
final class SettingsChrome: ObservableObject {
    /// The window's buttons' centre down from its top.
    @Published var titleCentre = SettingsMetrics.titleCentre
    /// Whether the window is on screen: a page asked for while it isn't waits for it.
    @Published var isShown = false
    /// How many times Escape has reached the window with nothing in it taking it, each a step
    /// back out of a page inside a page, which Settings watches.
    @Published private(set) var backRequests = 0
    /// The window's name for the Window menu and Mission Control, the page's title.
    var setTitle: (String) -> Void = { _ in }

    func requestBack() { backRequests += 1 }
}

/// Relay's Settings window: Lilt's Settings (Lilt/Views/SettingsWindow.swift) as a window of
/// Relay's own rather than SwiftUI's `Settings` scene.
///
/// Lilt opens its scene through `openSettings`, captured from its panel, which is up from launch to
/// quit. Relay's panel isn't: its content leaves the window while it's closed (so its views see
/// `onDisappear` and its key monitor comes off), and Settings has to open from the status item's
/// right-click with no panel at all. The scene's own way in from AppKit, `showSettingsWindow:`,
/// now only logs "Please use SettingsLink". And Relay is an accessory app opening Settings from a
/// nonactivating panel: a window it owns is one it can activate for, order front and make key in
/// that order, the way the panel itself does, rather than leaving it to the scene.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let route = SettingsRoute()
    private let chrome = SettingsChrome()
    private let makeContent: (SettingsRoute, SettingsChrome) -> AnyView
    private var window: SettingsWindow?
    private var hosting: NSView?
    /// The window's size, Lilt's (see `makeWindow`).
    private var defaultSize = NSSize(width: SettingsMetrics.windowWidth, height: SettingsMetrics.height)
    /// The size it opened at: a move at any other size is something resizing it from outside
    /// (a window manager, programmatically), not a place to remember.
    private var openedSize = NSSize.zero

    /// The window became key: the caller closes a transient panel and refreshes what Settings
    /// reads from the system (permissions).
    var onDidBecomeKey: (() -> Void)?
    /// The window closed: a shortcut recorder left armed has to give the shortcuts back.
    var onDidClose: (() -> Void)?

    init(content: @escaping (SettingsRoute, SettingsChrome) -> some View) {
        makeContent = { AnyView(content($0, $1)) }
        super.init()
    }

    #if DEBUG
    /// The test hooks' Settings: opened behind everything, Relay left in the background
    /// (relay-dev-settings-window-check.swift runs while you work).
    static var opensQuietly = false
    #endif

    var isShown: Bool { window?.isVisible == true }
    var isKey: Bool { window?.isKeyWindow == true }

    /// Brings Settings up on `page`, inside `path`, or on the page it was left on.
    func show(_ page: SettingsPage? = nil, _ path: [SettingsSubpage] = []) {
        if let page { route.ask(page, path) }
        let window = self.window ?? makeWindow()
        if !window.isVisible { place(window) }
        attachContent(to: window)
        #if DEBUG
        if Self.opensQuietly {
            // Behind every other window, Relay not activated: what's checked is laid out and on
            // screen without taking you away from what you're working in.
            window.order(.below, relativeTo: 0)
            window.openedFrame = window.frame
            chrome.isShown = true
            return
        }
        #endif
        // Activated before it's made key, as the panel does: a background app that makes its
        // window key without being active is flagged as a key thief by the WindowServer. Forced,
        // as the panel's is: the gear's click comes through a nonactivating panel, and the status
        // item's right-click from MenuBarAgent, neither Relay's own input to grant a cooperative
        // request.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        #if DEBUG
        window.openedFrame = window.frame
        #endif
        chrome.isShown = true
    }

    /// Makes the window key again, Relay active, after the panel opened over it has closed.
    func makeKey() {
        guard let window, window.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.performClose(nil)
    }

    // MARK: The window

    /// Where the window was left: `NSStringFromRect` of its frame, of which only its top left is
    /// kept (SettingsWindowPlacement).
    private static let frameKey = "settingsWindowFrame"
    /// AppKit's autosave, which the window used before, kept a frame whatever set it, a tiling
    /// window manager's screen-tall one included, and opened at it from then on.
    private static let autosaveKey = "NSWindow Frame RelaySettings"

    private func makeWindow() -> SettingsWindow {
        let size = NSSize(width: SettingsMetrics.windowWidth, height: SettingsMetrics.height)
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "Settings"
        // Its content up under a clear title bar, no title shown there (the page's own title sits
        // beside the buttons, the window keeping it as its name), dragged by its background.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        // An empty unified toolbar gives the title bar System Settings' height, the window's
        // buttons centred in it, so the page's title beside them has room above and below.
        let toolbar = NSToolbar(identifier: "settings")
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        // One size, as Lilt's: its pages are laid out for it, and a long one scrolls. Not
        // resizable, a window manager tiling resizable windows (Rift) leaves it alone, where it
        // stretched it to the screen's height.
        window.contentMinSize = size
        window.contentMaxSize = size
        // Brought to the Space you're on rather than sending you to the one it was left on: it's
        // opened from the menu bar, which is on every Space.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // Lilt's size: its Settings scene sizes the window to the page's height and then takes the
        // toolbar's title bar on top of it, so its pages have their whole height under the bar.
        defaultSize.height = SettingsMetrics.height + window.frame.height - window.contentLayoutRect.height
        UserDefaults.standard.removeObject(forKey: Self.autosaveKey)

        let corner = Self.corner(of: window) ?? SettingsMetrics.windowCorner
        let container = SettingsContainerView(frame: NSRect(origin: .zero, size: size))
        let surface = PanelSurfaceView(cornerRadius: corner, fallbackMaterial: .underWindowBackground)
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        container.addSubview(surface)
        window.contentView = container

        chrome.titleCentre = Self.titleCentre(in: window)
        chrome.setTitle = { [weak window] title in window?.title = title }
        window.onCancel = { [chrome] in chrome.requestBack() }
        self.window = window
        return window
    }

    /// Opens the window where you left it, kept on the screen it opens on, or in the middle of the
    /// screen (SettingsWindowPlacement): set each time it opens, as whatever
    /// moved it while it was open (a window manager) may have left it anywhere.
    private func place(_ window: NSWindow) {
        let saved = UserDefaults.standard.string(forKey: Self.frameKey).map(NSRectFromString)
        let screen = saved.flatMap { saved in
            NSScreen.screens.max { $0.visibleFrame.intersection(saved).area < $1.visibleFrame.intersection(saved).area }
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? window.frame
        let least = window.contentMinSize.height
        if let frame = SettingsWindowPlacement.opening(saved: saved, size: defaultSize, least: least, visible: visible) {
            window.setFrame(frame, display: false)
        } else {
            window.setContentSize(SettingsWindowPlacement.size(defaultSize, least: least, visible: visible))
            window.center()
        }
        openedSize = window.frame.size
    }

    private func remember(_ window: NSWindow) {
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
    }

    /// The content comes in fresh each time the window opens, on the page it was left on, and
    /// leaves as it closes, so its views see `onDisappear` (a shortcut recorder armed gives the
    /// shortcuts back) and nothing in it keeps observing while it's away.
    private func attachContent(to window: NSWindow) {
        guard hosting == nil, let container = window.contentView else { return }
        let view = NSHostingView(rootView: makeContent(route, chrome))
        // The hidden title bar still counts as a safe area; the content fills the whole window.
        view.safeAreaRegions = []
        view.sizingOptions = []
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        hosting = view
    }

    /// The window's buttons' centre down from its top, which the page's title lines up with.
    private static func titleCentre(in window: NSWindow) -> CGFloat {
        guard let button = window.standardWindowButton(.closeButton), let superview = button.superview else {
            return SettingsMetrics.titleCentre
        }
        let frame = superview.convert(button.frame, to: nil)
        return window.frame.height - frame.midY
    }

    /// The window's corner as the window server draws its edge: a toolbar's window is rounder
    /// than a plain one on macOS 26, and glass at a guessed radius drew a second edge inside the
    /// window's. Read through the window's own private accessor, when it has one.
    private static func corner(of window: NSWindow) -> CGFloat? {
        let selector = NSSelectorFromString("_cornerRadius")
        guard window.responds(to: selector) else { return nil }
        return (window.value(forKey: "_cornerRadius") as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        onDidBecomeKey?()
    }

    /// Moved at the size it opened at: kept, whoever moved it (a window manager's move is harmless
    /// to keep). Moved at another size, something resized it from outside, which isn't kept.
    func windowDidMove(_ notification: Notification) {
        guard let window, window.isVisible, window.frame.size == openedSize else { return }
        remember(window)
    }

    func windowWillClose(_ notification: Notification) {
        hosting?.removeFromSuperview()
        hosting = nil
        chrome.isShown = false
        onDidClose?()
    }
}

/// Settings' window. Escape goes back a page; ⌘W closes it and ⌘, (already open) does nothing more, whether or not the
/// app's menu bar is showing: as a menu bar app Relay is usually an accessory with no menu bar of
/// its own on screen.
final class SettingsWindow: NSWindow {
    /// Escape (or ⌘.) reaching the window: nothing in it took it.
    var onCancel: (() -> Void)?
    #if DEBUG
    /// The frame it last opened at, before a window manager could move it, for the live check.
    var openedFrame = NSRect.zero
    #endif

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Escape goes back a page wherever the keyboard is, the sidebar and the page's controls too,
    /// as `onExitCommand` alone didn't once a click had left the keyboard nowhere in particular.
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The window's content view: the glass, and the page drawn over it.
private final class SettingsContainerView: NSView {
    override var isFlipped: Bool { true }
}

private extension NSRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
