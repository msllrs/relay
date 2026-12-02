// Standalone test harness: a click on a control inside the open menu bar panel must run the
// control's action and leave the panel open; a click outside still closes a transient panel, and a
// pinned one stays. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ProgressiveBlurBackdrop.swift \
//       RelayTests/menu-bar-panel-click-harness.swift > /tmp/mbpc-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/mbpc-test.swift -o /tmp/mbpc-test \
//     && /tmp/mbpc-test && /tmp/mbpc-test regular
// Exits non-zero on failure. `regular` runs as a Show in Dock Relay does. Needs Accessibility for
// the terminal: it posts real clicks (moving the pointer, and putting it back at the end),
// activating Finder before each round as the app the user was in.
//
// The panel opens the way the status item opens it on macOS 27: MenuBarAgent hosts the item and
// sends Relay an action, so `show(below:)` runs from the run loop with no event of Relay's (see
// menu-bar-panel-activation-harness.swift). Then the clicks are real HID events at the controls'
// places on screen, so they go through the WindowServer, the global and local monitors and
// activation exactly as the user's do.
//
// The bug: every click in the panel closed it, as a click outside. Once Relay had handed focus back
// to the previous app with its `activate()` (as closing the panel does), the next time the panel
// opened each mouse-down in it reached the controller's global click monitor as well as the panel:
// the same event, carrying the panel's window number. So the second round fails, the first doesn't.

import AppKit
import SwiftUI

/// What the content's controls did, and where they are in the window.
@MainActor final class Probe: ObservableObject {
    var taps: [String: Int] = [:]
    /// Each control's frame in the panel's coordinate space (top left of the window).
    var frames: [String: CGRect] = [:]
}

struct HarnessContent: View {
    let probe: Probe
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 12) {
            Text("Click harness")
            HStack(spacing: 12) {
                control("record")
                control("settings")
            }
            // The second control resizes the window under the pointer, as the gear's switch to the
            // Settings page did before Settings became a window (and a transcript growing does).
            if expanded { Color.clear.frame(height: 60) }
        }
        .padding(20)
        .frame(width: PanelStyle.width)
    }

    private func control(_ name: String) -> some View {
        Button(name) {
            probe.taps[name, default: 0] += 1
            if name == "settings" { withAnimation { expanded.toggle() } }
        }
        .frame(width: 100, height: 32)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: {
            probe.frames[name] = $0
        }
    }
}

@MainActor final class Target: NSObject {
    var onClick: (() -> Void)?
    @objc func clicked(_ sender: Any?) { onClick?() }
}

@main
struct Harness {
    @MainActor static func main() {
        let app = NSApplication.shared
        let regular = CommandLine.arguments.dropFirst().contains("regular")
        app.setActivationPolicy(regular ? .regular : .accessory)
        app.finishLaunching()
        print("policy: \(regular ? "regular" : "accessory")")

        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS \(name)" : "FAIL \(name) \(detail)")
            if !ok { failures += 1 }
        }
        func spin(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
        }
        func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !condition(), Date() < end { spin(0.02) }
        }

        let probe = Probe()
        let controller = MenuBarPanelController(content: HarnessContent(probe: probe))
        var pinned = false
        var closes: [MenuBarPanelController.CloseReason] = []
        controller.isPinned = { pinned }
        controller.onDidClose = { closes.append($0) }

        // The status item's button, in a nonactivating strip of its own over the menu bar.
        let thickness = NSStatusBar.system.thickness
        let screen = NSScreen.screens[0].frame
        let strip = NSPanel(
            contentRect: NSRect(x: screen.midX + 200, y: screen.maxY - thickness, width: 80, height: thickness),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false
        )
        strip.level = .statusBar
        strip.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 80, height: thickness))
        button.title = "RLYTEST"
        strip.contentView = button
        strip.orderFrontRegardless()
        let target = Target()
        button.target = target
        button.action = #selector(Target.clicked(_:))
        button.sendAction(on: [.leftMouseUp])
        target.onClick = {
            if controller.isShown { controller.close(.requested) } else { controller.show(below: button) }
        }
        spin(0.5)

        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            print("FAIL Finder isn't running"); exit(1)
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let originalPointer = CGEvent(source: nil)?.location ?? .zero

        /// A real click at a point in Cocoa screen coordinates.
        func click(at point: NSPoint) {
            // Cocoa's origin is the primary screen's bottom left; Quartz's its top left.
            let quartz = CGPoint(x: point.x, y: primaryHeight - point.y)
            for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: quartz, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                usleep(60_000)
            }
        }
        /// The centre of a control of the content, on screen.
        func centre(of name: String) -> NSPoint? {
            guard let frame = probe.frames[name] else { return nil }
            let window = controller.panel.frame
            return NSPoint(x: window.minX + frame.midX, y: window.maxY - frame.midY)
        }
        /// Closes the panel as the status item's click does, and hands focus back to the app the
        /// user was in the way RelayApp's panelDidClose does: Relay, active, activating it.
        func closeAsRequested() {
            controller.close(.requested)
            if app.isActive { finder.activate() }
            spin(0.3)
        }
        func open(_ round: String) {
            // Otherwise through Launch Services: `finder.activate()` from an app that isn't active
            // (a click outside made another app active) or is still activating as it launches
            // (`regular`) can be ignored.
            if NSWorkspace.shared.frontmostApplication != finder, let url = finder.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            waitFor(3) { NSWorkspace.shared.frontmostApplication == finder && !app.isActive }
            spin(0.2)
            check("\(round): Finder is frontmost before opening", NSWorkspace.shared.frontmostApplication == finder)
            closes = []
            // As MenuBarAgent delivers the status item's click: from the run loop, no event of Relay's.
            DispatchQueue.main.async { target.onClick?() }
            waitFor(2) { controller.isShown }
            waitFor(1) { app.isActive && controller.panel.isKeyWindow }
            spin(0.3)
            check("\(round): opened, key in an active Relay", controller.isShown && app.isActive && controller.panel.isKeyWindow,
                  "shown \(controller.isShown), active \(app.isActive), key \(controller.panel.isKeyWindow)")
        }
        func clickControl(_ name: String, round: String) {
            let before = probe.taps[name, default: 0]
            guard let point = centre(of: name) else {
                check("\(round): \(name) is laid out", false); return
            }
            click(at: point)
            waitFor(1) { probe.taps[name, default: 0] > before || !controller.isShown }
            spin(0.5)
            check("\(round): clicking \(name) ran its action", probe.taps[name, default: 0] == before + 1,
                  "taps \(probe.taps[name, default: 0] - before)")
            check("\(round): the panel is still open after clicking \(name)", controller.isShown,
                  "closed with \(closes)")
            check("\(round): no close reason fired clicking \(name)", closes.isEmpty, "\(closes)")
        }
        /// Somewhere well clear of the panel and the strip: at the left edge of the primary screen, over
        /// whatever is there (Finder's desktop, or one of its windows).
        let outside = NSPoint(x: screen.minX + 40, y: screen.midY)

        // A regular app activates as it launches; let that land before Finder takes over.
        spin(0.5)

        for round in ["first open", "reopened"] {
            open(round)
            clickControl("record", round: round)
            clickControl("settings", round: round)
            clickControl("record", round: round)
            closeAsRequested()
        }

        open("transient")
        click(at: outside)
        waitFor(1) { !controller.isShown }
        spin(0.3)
        check("transient: a click outside closes it", !controller.isShown)
        check("transient: closed as clicked outside or deactivated",
              closes.first.map { $0 == .clickedOutside || $0 == .appDeactivated } ?? false, "\(closes)")

        pinned = true
        open("pinned")
        click(at: outside)
        spin(0.8)
        check("pinned: a click outside leaves it open", controller.isShown, "closed with \(closes)")
        clickControl("record", round: "pinned")
        pinned = false
        closeAsRequested()

        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: originalPointer, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        strip.orderOut(nil)
        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
