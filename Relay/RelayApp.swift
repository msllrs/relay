import Combine
import SwiftUI

@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // No visible scenes: everything is driven by the status item, and Settings is a window
        // of Relay's own (`SettingsWindowController`). The empty scene keeps SwiftUI's menu bar,
        // whose Settings… item (shown while Relay is in the Dock) opens that window instead.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.openSettings() }
                        .keyboardShortcut(",")
                }
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: MenuBarPanelController!
    private let appState = AppState()
    private var cancellables: [Any] = []
    private var lastIconState: MenuBarIconBuilder.IconState?
    private var dotLayer: CALayer?
    private var dotGeneration = 0
    private var overlayController: RecordingOverlayController?
    private var settingsWindow: SettingsWindowController!
    /// Whether the Settings window was Relay's key window when the panel opened over it, so
    /// closing the panel gives the keyboard back to Settings rather than to the app before.
    private var settingsWasKeyUnderPanel = false
    #if DEBUG
    /// Production's popover in place of the panel, to measure against (see `ReferencePopover`).
    private var referencePopover: ReferencePopover?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        // didSet observers don't fire during AppState.init, so apply the
        // persisted Show in Dock choice here. Skip the default (accessory)
        // case — LSUIElement already handles it.
        if appState.showInDock {
            appState.applyDockVisibility()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = MenuBarIconBuilder.buildIcon(state: .normal)
            button.action = #selector(togglePanel)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // Held-menu look while the panel is open comes from state (.on),
            // not highlight(): the click tracking's deferred unhighlight wipes
            // highlight() ~150ms after opening, blinking the icon for a frame.
            // That only draws before macOS 27; from 27 MenuBarAgent draws the
            // item, and MenuBarPanelController has the menu bar highlight it.
            (button.cell as? NSButtonCell)?.showsStateBy = .changeBackgroundCellMask

            let dropView = StatusItemDropView(
                appState: appState,
                openPopover: { [weak self] in self?.showPanel() }
            )
            dropView.frame = button.bounds
            dropView.autoresizingMask = [.width, .height]
            button.addSubview(dropView)
        }

        // The menu bar UI, on Lilt's glass in a panel under the status item. Transient
        // (closes on a click elsewhere or when Relay deactivates) unless pinned; the pin is
        // read on every dismissal, so toggling it applies while the panel is open.
        panel = MenuBarPanelController(content: MenuBarPopover().environmentObject(appState))
        panel.isPinned = { [weak self] in self?.appState.pinPopover ?? false }
        #if DEBUG
        if ReferencePopover.isRequested { referencePopover = ReferencePopover(appState: appState) }
        #endif
        panel.onDidShow = { [weak self] in self?.panelDidShow() }
        panel.onDidClose = { [weak self] reason in self?.panelDidClose(reason) }

        settingsWindow = SettingsWindowController { [appState] route, chrome in
            SettingsView(route: route, chrome: chrome).environmentObject(appState)
        }
        settingsWindow.onDidBecomeKey = { [weak self] in self?.settingsDidBecomeKey() }
        settingsWindow.onDidClose = { [weak self] in self?.settingsDidClose() }
        cancellables.append(appState.settingsRequests
            .sink { [weak self] asked in
                self?.openSettings(asked?.page, asked?.path ?? [])
            })

        // Close the panel when AppState asks (e.g. after copying)
        cancellables.append(appState.popoverCloseRequests
            .sink { [weak self] in
                self?.panel.close(.requested)
            })

        // Update the icon when any AppState property changes.
        // objectWillChange fires before the value is set, so defer to next run loop.
        cancellables.append(appState.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() })

        // Show/hide recording overlay when recording state changes
        overlayController = RecordingOverlayController(appState: appState)
        cancellables.append(appState.$isRecording
            .removeDuplicates()
            .sink { [weak self] isRecording in
                guard let self, let button = self.statusItem.button else { return }
                if isRecording && self.appState.showRecordingOverlay && !self.menuIsShown {
                    self.showOverlay(below: button)
                } else {
                    self.overlayController?.hide()
                }
            })

        // Hide/show overlay immediately when the setting is toggled mid-recording
        cancellables.append(appState.$showRecordingOverlay
            .removeDuplicates()
            .sink { [weak self] showOverlay in
                guard let self else { return }
                if self.appState.isRecording && !self.menuIsShown {
                    if showOverlay, let button = self.statusItem.button {
                        self.showOverlay(below: button)
                    } else if !showOverlay {
                        self.overlayController?.hide()
                    }
                }
            })
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            appState.handleURLCommand(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.prepareForTermination()
    }

    // MARK: - Dock integration (visible when Show in Dock is on)

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let recording = appState.voiceManager.isRecording
        let toggle = NSMenuItem(
            title: recording ? "Stop Recording" : "Start Recording",
            action: #selector(toggleRecordingFromDock),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)

        let pasteLast = NSMenuItem(
            title: "Paste Last Transcript",
            action: #selector(pasteLastTranscriptFromDock),
            keyEquivalent: ""
        )
        pasteLast.target = self
        // Grey out once the newest voice note has aged out of history —
        // clicking would otherwise silently do nothing.
        menu.autoenablesItems = false
        pasteLast.isEnabled = appState.captureHistory.contains {
            $0.contentType == .voiceNote && !($0.textContent ?? "").isEmpty
        }
        menu.addItem(pasteLast)
        return menu
    }

    @objc private func pasteLastTranscriptFromDock() {
        appState.pasteLastTranscript()
    }

    @objc private func toggleRecordingFromDock() {
        if appState.voiceManager.isRecording {
            appState.finishDictationAndStop()
        } else {
            // No key is held for push-to-talk when triggered from the Dock
            appState.startDictation(installPushToTalkMonitor: false)
        }
    }

    /// Clicking the Dock icon opens the panel (the app has no windows).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panel.isShown {
            showPanel()
        }
        return false
    }

    /// Whether the menu bar UI is on screen: the panel, or in a debug build the reference popover.
    private var menuIsShown: Bool {
        #if DEBUG
        if let referencePopover { return referencePopover.isShown }
        #endif
        return panel.isShown
    }

    @objc private func togglePanel() {
        #if DEBUG
        if let referencePopover, let button = statusItem.button {
            referencePopover.toggle(from: button)
            return
        }
        #endif
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp

        // Opt-in: left-click toggles recording; right-click keeps opening the
        // panel. When the panel is already open, a click just closes it so
        // dismissing the panel can't accidentally start a recording.
        if appState.startRecordingOnMenubarClick,
           !isRightClick,
           !panel.isShown {
            if appState.voiceManager.isRecording {
                appState.finishDictationAndStop()
            } else {
                appState.startDictation(installPushToTalkMonitor: false)
            }
            return
        }

        // Right-click jumps straight to Settings — except in click-to-record
        // mode, where right-click is the only mouse path to the main panel.
        if isRightClick, !appState.startRecordingOnMenubarClick {
            openSettings()
            return
        }

        if panel.isShown {
            panel.close(.requested)
        } else {
            // Anchor-click race: when the click's mouse-down already dismissed
            // the panel transiently, its mouse-up lands here with isShown ==
            // false and would instantly reopen it — reading as a dead click.
            if ProcessInfo.processInfo.systemUptime - lastPanelClose < 0.25 {
                return
            }
            showPanel()
        }
    }

    private var lastPanelClose: TimeInterval = 0
    /// How long after a click in another app to check who ended up active.
    private static let focusRestoreDelay: TimeInterval = 0.15

    private func showPanel() {
        guard let button = statusItem.button else { return }
        settingsWasKeyUnderPanel = NSApp.isActive && settingsWindow.isKey
        // Activates Relay and makes the panel key itself, as the popover did.
        panel.show(below: button)
    }

    // MARK: - Settings window

    /// Brings up the Settings window on `page` (or where it was left), Relay active and the window
    /// in front, and closes the menu bar panel, pinned or not: Settings takes over from it.
    func openSettings(_ page: SettingsPage? = nil, _ path: [SettingsSubpage] = []) {
        if panel.isShown { panel.close(.handedOff) }
        settingsWindow.show(page, path)
    }

    /// Settings in front: a transient panel left open over it goes, as a click elsewhere closes
    /// it, and what Settings shows about permissions is read again.
    private func settingsDidBecomeKey() {
        if panel.isShown, !appState.pinPopover { panel.close(.handedOff) }
        appState.refreshAccessibilityStatus()
    }

    /// A shortcut recorder still armed as the window closed gives the shortcuts back. Its own
    /// `onDisappear` does that as the content leaves; this is for when that hasn't run.
    private func settingsDidClose() {
        DispatchQueue.main.async { [appState] in
            guard appState.shortcutRecorderArmed else { return }
            appState.shortcutRecorderArmed = false
            appState.hotkeyManager?.resumeMonitors()
        }
    }

    // MARK: - Panel show/close (what the NSPopoverDelegate callbacks did)

    private func panelDidShow() {
        appState.popoverVisible = true
        statusItem.button?.state = .on
        overlayController?.hide()
    }

    private func panelDidClose(_ reason: MenuBarPanelController.CloseReason) {
        lastPanelClose = ProcessInfo.processInfo.systemUptime
        appState.popoverVisible = false
        statusItem.button?.state = .off
        // We activated to show the panel; hand focus back to the app the
        // user was in so their typing doesn't land nowhere.
        let backToSettings = settingsWasKeyUnderPanel && settingsWindow.isShown
        settingsWasKeyUnderPanel = false
        switch reason {
        case _ where backToSettings && reason != .appDeactivated:
            // Opened over Settings while it had the keyboard: give it back to Settings.
            settingsWindow.makeKey()
        case .requested:
            if NSApp.isActive, let previous = appState.lastExternalApp {
                previous.activate()
            }
        case .clickedOutside:
            // The click may be activating the app it landed in; only take focus
            // back if Relay is still active once it has (a click on another
            // menu bar item, say, activates nothing).
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusRestoreDelay) { [weak self] in
                guard let self, NSApp.isActive, !self.panel.isShown,
                      let previous = self.appState.lastExternalApp else { return }
                previous.activate()
            }
        case .appDeactivated:
            // Another app is already active.
            break
        case .handedOff:
            // Settings is taking the keyboard.
            break
        }
        // Reset to the main page after popoverVisible is false, so the reset
        // is instant (no invisible cross-fade a quick reopen could catch).
        appState.showSettings = false
        if appState.isRecording, appState.showRecordingOverlay, let button = statusItem.button {
            showOverlay(below: button)
        }
    }

    /// Shows the recording overlay where the setting puts it: next to the text cursor of the app
    /// being typed into (the frontmost app, or the one Relay's panel was opened over), or under
    /// the status item.
    private func showOverlay(below button: NSStatusBarButton) {
        var textApp: NSRunningApplication?
        if appState.recordingOverlayPosition == .nextToText {
            let frontmost = NSWorkspace.shared.frontmostApplication
            textApp = frontmost?.processIdentifier == getpid() ? appState.lastExternalApp : frontmost
        }
        overlayController?.show(below: button, nextToTextIn: textApp)
    }

    private func updateIcon() {
        let state: MenuBarIconBuilder.IconState
        if appState.isRecording {
            // Recording outranks the capture badge: the one always-visible
            // "mic is live" indicator must not blink out for two seconds per
            // capture (the overlay flash already confirms the capture).
            state = .recording
        } else if appState.itemJustAdded {
            state = .badge
        } else if appState.isMonitoring {
            state = .active
        } else {
            state = .normal
        }
        guard state != lastIconState else { return }
        let previousState = lastIconState
        lastIconState = state
        let appearance = statusItem.button?.effectiveAppearance
        statusItem.button?.image = MenuBarIconBuilder.buildIcon(state: state, appearance: appearance)

        // Manage the animated dot overlay
        let newColor = MenuBarIconBuilder.dotColor(for: state)
        let hadDot = previousState.flatMap(MenuBarIconBuilder.dotColor(for:)) != nil

        if let color = newColor {
            let dot = dotLayer ?? makeDotLayer()
            dot.backgroundColor = color.cgColor

            if hadDot {
                // Transition between dot colors: scale down then back up
                let scaleDown = CABasicAnimation(keyPath: "transform.scale")
                scaleDown.fromValue = 1.0
                scaleDown.toValue = 0.01
                scaleDown.duration = 0.1

                let scaleUp = CABasicAnimation(keyPath: "transform.scale")
                scaleUp.fromValue = 0.01
                scaleUp.toValue = 1.0
                scaleUp.duration = 0.15
                scaleUp.beginTime = 0.1

                let group = CAAnimationGroup()
                group.animations = [scaleDown, scaleUp]
                group.duration = 0.25
                dot.add(group, forKey: "dotSwap")
            } else {
                // Appear: scale up from zero
                let appear = CABasicAnimation(keyPath: "transform.scale")
                appear.fromValue = 0.01
                appear.toValue = 1.0
                appear.duration = 0.15
                dot.add(appear, forKey: "dotAppear")
            }
        } else if let dot = dotLayer {
            // Disappear: scale down then remove
            let disappear = CABasicAnimation(keyPath: "transform.scale")
            disappear.fromValue = 1.0
            disappear.toValue = 0.01
            disappear.duration = 0.12
            disappear.fillMode = .forwards
            disappear.isRemovedOnCompletion = false
            dot.add(disappear, forKey: "dotDisappear")

            dotGeneration += 1
            let expectedGeneration = dotGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, self.dotGeneration == expectedGeneration else { return }
                self.dotLayer?.removeFromSuperlayer()
                self.dotLayer = nil
            }
        }
    }

    private func makeDotLayer() -> CALayer {
        guard let button = statusItem.button else { fatalError("No status button") }
        button.wantsLayer = true
        // SVG dot: center (28, 8) in 36×36 viewBox → (14, 4) in 18pt icon.
        // NSStatusBarButton is flipped, but its layer is geometry-flipped to match,
        // so we use the same Y=4 from top.
        let dotSize: CGFloat = 5.5
        let buttonSize = button.bounds.size
        let iconSize: CGFloat = 18
        let iconX = (buttonSize.width - iconSize) / 2
        let iconY = (buttonSize.height - iconSize) / 2

        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
        // anchorPoint defaults to (0.5, 0.5) — position is the center point
        layer.position = CGPoint(x: iconX + 14, y: iconY + 4)
        layer.cornerRadius = dotSize / 2
        layer.masksToBounds = true
        button.layer?.addSublayer(layer)
        dotLayer = layer
        return layer
    }
}

// MARK: - Drag-and-drop target for the status bar button

private final class StatusItemDropView: NSView {
    private weak var appState: AppState?
    private let openPopover: () -> Void

    init(appState: AppState, openPopover: @escaping () -> Void) {
        self.appState = appState
        self.openPopover = openPopover
        super.init(frame: .zero)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    /// Anything a copy would capture: files, images, text, and links.
    private static let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .string, .URL]

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Allow drags to reach this view, but forward all mouse events to the button
    override func hitTest(_ point: NSPoint) -> NSView? {
        // During a drag session the system resolves destinations separately,
        // so returning nil here lets normal clicks pass through to the button.
        nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.availableType(from: Self.acceptedTypes) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let items = ClipboardMonitor.items(from: sender.draggingPasteboard)
        guard !items.isEmpty else { return false }

        MainActor.assumeIsolated {
            guard let appState else { return }
            for item in items {
                appState.addItem(item)
            }
            openPopover()
        }
        return true
    }
}
