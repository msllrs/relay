import AppKit
import SwiftUI

@MainActor
final class RecordingOverlayController {
    private let panel: NSPanel
    private let hostingView: NSHostingView<AnyView>
    private let panelSize = PanelStyle.RecordingOverlay.panelSize
    private weak var statusItemButton: NSStatusBarButton?
    private var customOrigin: NSPoint?
    private var cachedDefaultOrigin: NSPoint?
    private var dragMonitor: Any?
    private var dragStartOrigin: NSPoint?
    private var dragStartMouse: NSPoint?
    private var isDragging = false
    private let visibility = OverlayVisibility()
    private var hideTask: Task<Void, Never>?

    /// Next to Text: where the focused app's text is, asked once per showing.
    private let textLookup = FocusedTextLookup()
    /// What placed the overlay this showing; nil while it waits for the lookup, and for
    /// Under Menu Bar Icon.
    private var shownSource: RecordingOverlayPlacement.Source?
    /// Waiting for the lookup's first answer before showing.
    private var isAwaitingPlacement = false
    /// The user dragged the overlay this showing: a late answer no longer moves it.
    private var wasMovedThisShowing = false
    private var lookupDeadlineTask: Task<Void, Never>?

    private static let placementMetrics = RecordingOverlayPlacement.Metrics(
        size: PanelStyle.RecordingOverlay.circleSize,
        textGap: PanelStyle.RecordingOverlay.textGap,
        screenMargin: PanelStyle.screenMargin,
        fieldSlack: PanelStyle.RecordingOverlay.fieldSlack,
        tallestSmallField: PanelStyle.RecordingOverlay.tallestSmallField
    )

    init(appState: AppState) {
        let panelSize = PanelStyle.RecordingOverlay.panelSize
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelSize, height: panelSize),
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.isMovable = false

        let view = RecordingOverlayView(visibility: visibility).environmentObject(appState)
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(x: 0, y: 0, width: panelSize, height: panelSize)
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting

        textLookup.onAnswer = { [weak self] geometry, isLater in
            self?.textLookupAnswered(geometry, isLater: isLater)
        }
    }

    /// Shows the overlay under the status item or, with `textApp` (Next to Text), next to that
    /// app's text cursor once it says where that is. The overlay waits up to
    /// `PanelStyle.RecordingOverlay.lookupDeadline` for the answer, then shows under the status
    /// item and moves to the text if the answer comes later.
    func show(below statusItemButton: NSStatusBarButton, nextToTextIn textApp: NSRunningApplication? = nil) {
        hideTask?.cancel()
        hideTask = nil
        lookupDeadlineTask?.cancel()
        lookupDeadlineTask = nil
        visibility.suppressTap = false
        self.statusItemButton = statusItemButton
        cachedDefaultOrigin = defaultOrigin()
        shownSource = nil
        wasMovedThisShowing = false
        isAwaitingPlacement = false

        guard let textApp else {
            textLookup.end()
            present(at: Placement(source: .statusItem))
            return
        }
        isAwaitingPlacement = true
        // Hidden while it waits, so the first frame is already in its place.
        panel.orderOut(nil)
        visibility.visible = false
        lookupDeadlineTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: PanelStyle.RecordingOverlay.lookupDeadline)
            guard !Task.isCancelled, let self, self.isAwaitingPlacement else { return }
            nextToTextLog.notice("No answer by the deadline: under the status item for now")
            self.present(at: Placement(source: .statusItem))
        }
        textLookup.begin(app: textApp)
    }

    private typealias Placement = RecordingOverlayPlacement.Placement

    private func textLookupAnswered(_ geometry: FocusedTextGeometry, isLater: Bool) {
        let displays = NSScreen.screens.map {
            RecordingOverlayPlacement.Display(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        let placed = RecordingOverlayPlacement.place(geometry: geometry, displays: displays, metrics: Self.placementMetrics)
        // The decision only: where the text is stays unlogged (see AGENTS.md).
        nextToTextLog.notice("Placed by the \(placed.source.rawValue, privacy: .public)\(isLater ? " (later answer)" : "", privacy: .public)")
        if isAwaitingPlacement {
            present(at: placed)
        } else if let shown = shownSource, !wasMovedThisShowing, !isDragging, dragStartMouse == nil,
                  RecordingOverlayPlacement.isWorthMoving(from: shown, to: placed.source),
                  let origin = panelOrigin(for: placed) {
            // The one time the overlay moves by itself: a Chromium or Electron app started
            // answering after its accessibility was switched on.
            shownSource = placed.source
            visibility.growsUpward = placed.isAbove
            animateOrigin(to: origin)
        }
    }

    /// The panel's origin for a placement next to the text; nil for the status item.
    private func panelOrigin(for placed: Placement) -> NSPoint? {
        guard let circle = placed.frame else { return nil }
        let padding = PanelStyle.RecordingOverlay.shadowPadding
        return NSPoint(x: circle.minX - padding, y: circle.minY - padding)
    }

    private func present(at placed: Placement) {
        isAwaitingPlacement = false
        lookupDeadlineTask?.cancel()
        lookupDeadlineTask = nil
        shownSource = placed.source
        // Under the status item it's wherever the user last left it there.
        let origin = panelOrigin(for: placed) ?? customOrigin ?? cachedDefaultOrigin ?? defaultOrigin()
        visibility.growsUpward = placed.isAbove
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        installDragMonitor()

        // Defer one runloop turn so the collapsed state renders first,
        // then the SwiftUI spring animates the bubble growing out of the menubar.
        DispatchQueue.main.async { [visibility] in
            MainActor.assumeIsolated {
                visibility.visible = true
            }
        }
    }

    /// Whether the overlay is placed by the text this showing (rather than under the status item,
    /// where a drag is remembered).
    private var isNearText: Bool {
        shownSource != nil && shownSource != .statusItem
    }

    func hide() {
        textLookup.end()
        lookupDeadlineTask?.cancel()
        lookupDeadlineTask = nil
        isAwaitingPlacement = false
        if isDragging, !isNearText {
            customOrigin = panel.frame.origin
        }
        dragStartOrigin = nil
        dragStartMouse = nil
        isDragging = false
        removeDragMonitor()
        visibility.visible = false
        hideTask?.cancel()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hideTask = nil
            panel.orderOut(nil)
            return
        }
        // Keep the panel on screen until the SwiftUI retract animation finishes.
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    // MARK: - Positioning

    private func defaultOrigin() -> NSPoint {
        guard let button = statusItemButton, let buttonWindow = button.window else {
            return cachedDefaultOrigin ?? panel.frame.origin
        }
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        let x = screenRect.midX - panelSize / 2
        let y = screenRect.minY - panelSize
        return NSPoint(x: x, y: y)
    }

    private func statusItemCenter() -> NSPoint? {
        guard let button = statusItemButton, let buttonWindow = button.window else {
            return nil
        }
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        return NSPoint(x: screenRect.midX, y: screenRect.midY)
    }

    // MARK: - Drag handling

    private func installDragMonitor() {
        removeDragMonitor()
        let panelRef = panel

        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            switch event.type {
            case .leftMouseDown:
                // Only start tracking if the click is on our panel
                guard event.window === panelRef else { return event }
                MainActor.assumeIsolated {
                    self?.beginTracking()
                }
            case .leftMouseDragged:
                MainActor.assumeIsolated {
                    self?.continueTracking()
                }
            case .leftMouseUp:
                MainActor.assumeIsolated {
                    self?.endTracking()
                }
            default:
                break
            }
            return event
        }
    }

    private func beginTracking() {
        visibility.suppressTap = false
        dragStartOrigin = panel.frame.origin
        dragStartMouse = NSEvent.mouseLocation
        isDragging = false
    }

    private func continueTracking() {
        guard let origin = dragStartOrigin, let start = dragStartMouse else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - start.x
        let dy = current.y - start.y

        if !isDragging {
            // Only start dragging after 3pt movement to preserve tap gesture
            guard sqrt(dx * dx + dy * dy) > 3 else { return }
            isDragging = true
            visibility.suppressTap = true
        }

        panel.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
    }

    private func endTracking() {
        guard dragStartMouse != nil else { return }
        if isDragging {
            commitDragPosition()
        }
        dragStartOrigin = nil
        dragStartMouse = nil
        isDragging = false
    }

    private func removeDragMonitor() {
        if let monitor = dragMonitor {
            NSEvent.removeMonitor(monitor)
            dragMonitor = nil
        }
    }

    private func commitDragPosition() {
        // By the text, a drag moves the overlay for this recording only.
        wasMovedThisShowing = true
        guard !isNearText else { return }
        let panelCenter = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let home = defaultOrigin()
        let homeCenter = NSPoint(x: home.x + panelSize / 2, y: home.y + panelSize / 2)
        var distance = distanceBetween(panelCenter, homeCenter)
        if let iconCenter = statusItemCenter() {
            distance = min(distance, distanceBetween(panelCenter, iconCenter))
        }

        if distance < 40 {
            customOrigin = nil
            cachedDefaultOrigin = home
            animateOrigin(to: home)
            return
        }
        customOrigin = panel.frame.origin
    }

    private func distanceBetween(_ a: NSPoint, _ b: NSPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return sqrt(dx * dx + dy * dy)
    }

    /// Animate panel origin with async frame stepping.
    private func animateOrigin(to target: NSPoint) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrameOrigin(target)
            return
        }
        let start = panel.frame.origin
        let duration: CFTimeInterval = 0.2
        let startTime = CACurrentMediaTime()

        Task { @MainActor [weak self] in
            while let self {
                let elapsed = CACurrentMediaTime() - startTime
                let t = min(elapsed / duration, 1.0)
                // Ease-out cubic
                let eased = 1.0 - pow(1.0 - t, 3)
                let x = start.x + (target.x - start.x) * eased
                let y = start.y + (target.y - start.y) * eased
                self.panel.setFrameOrigin(NSPoint(x: x, y: y))
                if t >= 1.0 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}
