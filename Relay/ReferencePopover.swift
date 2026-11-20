#if DEBUG
import SwiftUI

/// Production's container for the menu bar UI, kept in debug builds as a reference to measure the
/// panel against: the same content in an `NSPopover`, set up as the app shipped it before the panel
/// (main's RelayApp.swift). Relay Dev uses it in place of the panel when launched with
/// `RELAY_POPOVER_REFERENCE=1` in its environment, so RelayTests/relay-dev-panel-resize-check.swift
/// can drive both through the same test hooks (`AppState.runTestHook`) and compare frames.
@MainActor
final class ReferencePopover: NSObject, NSPopoverDelegate {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["RELAY_POPOVER_REFERENCE"] == "1" }

    private let popover = NSPopover()
    private let appState: AppState

    init(appState: AppState) {
        self.appState = appState
        super.init()
        popover.contentSize = NSSize(width: 360, height: 10)
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = MaxHeightHostingController(rootView: MenuBarPopover().environmentObject(appState))
    }

    var isShown: Bool { popover.isShown }

    func toggle(from button: NSStatusBarButton) {
        if popover.isShown {
            popover.close()
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate()
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidShow(_ notification: Notification) { appState.popoverVisible = true }

    func popoverDidClose(_ notification: Notification) {
        appState.popoverVisible = false
        appState.showSettings = false
    }

    /// Production's: caps the popover at 85% of the screen's visible height, so a ScrollView gets
    /// a finite proposal.
    private final class MaxHeightHostingController<Content: View>: NSHostingController<Content> {
        override var preferredContentSize: NSSize {
            get {
                var size = super.preferredContentSize
                size.width = min(size.width, 360)
                if let screen = NSScreen.main {
                    size.height = min(size.height, screen.visibleFrame.height * 0.85)
                }
                return size
            }
            set { super.preferredContentSize = newValue }
        }
    }
}
#endif
