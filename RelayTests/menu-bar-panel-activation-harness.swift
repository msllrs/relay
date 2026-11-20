// Standalone test harness: opening the menu bar panel from the status item must leave it the key
// window of an active Relay, typing landing in it, as the popover's did. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ProgressiveBlurBackdrop.swift \
//       RelayTests/menu-bar-panel-activation-harness.swift > /tmp/mbpa-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/mbpa-test.swift -o /tmp/mbpa-test \
//     && /tmp/mbpa-test && /tmp/mbpa-test regular && /tmp/mbpa-test popover
// Exits non-zero on failure. `regular` runs as a Show in Dock Relay does; `popover` runs the same
// rounds with an NSPopover, the control the panel has to match. Needs Accessibility for the
// terminal: it types real keys (and clicks, moving the pointer to the top of the screen and back),
// activating Finder before each round as the app the user was in.
//
// The bug: the panel opened neither key nor in an active Relay, so its keyboard shortcuts and text
// fields got nothing until it was clicked. A status item's click no longer reaches the app as a
// click in its window: MenuBarAgent hosts the item and sends the app an action
// (NSMenuBarNavigateAction, in the unified log), so Relay runs showPanel() without having had any
// input of its own, and the cooperative `NSApp.activate()` is ignored without a word (the log shows
// no activation request at all; Relay came to the front only when the panel was clicked). The
// popover never needed the activation: AppKit makes a popover's window key over another app (the
// WindowServer logs it as a key thief), which a plain window never is.
//
// So the rounds that reproduce it run the click's action the way MenuBarAgent delivers it, from the
// run loop with no event of Relay's. One more round clicks a stand-in for the status item (a bare
// harness gets no visible item of its own: it is never placed on screen): a click in one of the
// app's own windows always let it activate, and that path must keep working.
//
// Then the same rounds again from an app with secure input on (Terminal with Secure Keyboard Entry,
// or any app with a password field focused): the harness runs a copy of itself as that app. While
// secure input is on, the WindowServer won't bring an app forward on a request it can't trace to
// the app's own input ("CPS: Denying Relay Dev the right to be in front because secureTextInput is
// active ... and this request was not caused by user activity"), and a status item's click is
// MenuBarAgent's input, not Relay's. The forced activation is refused, and AppKit wouldn't make a
// plain window of an inactive app key, so the panel opened unfocused until it was clicked. Those
// rounds check only that the panel is key and typing reaches it, as the popover's did: who ends
// up in front is the WindowServer's call.

import AppKit
import SwiftUI

/// The text field the content shows; the harness reads what it got typed.
@MainActor final class FieldBox { let field = NSTextField(string: "") }

struct FieldView: NSViewRepresentable {
    let box: FieldBox
    func makeNSView(context: Context) -> NSTextField { box.field }
    func updateNSView(_ nsView: NSTextField, context: Context) {}
}

struct HarnessContent: View {
    let box: FieldBox
    var body: some View {
        VStack(spacing: 12) {
            Text("Activation harness")
            FieldView(box: box).frame(height: 24)
        }
        .padding(20)
        .frame(width: PanelStyle.width)
    }
}

/// Either surface, opened and closed the way RelayApp opens and closes it.
@MainActor protocol Surface: AnyObject {
    var window: NSWindow? { get }
    var isShown: Bool { get }
    func show(below button: NSStatusBarButton)
    func close()
}

@MainActor final class PanelSurface: Surface {
    let controller: MenuBarPanelController
    init(box: FieldBox) { controller = MenuBarPanelController(content: HarnessContent(box: box)) }
    var window: NSWindow? { controller.panel }
    var isShown: Bool { controller.isShown }
    /// All RelayApp.showPanel() does.
    func show(below button: NSStatusBarButton) { controller.show(below: button) }
    func close() { controller.close(.requested) }
}

@MainActor final class PopoverSurface: Surface {
    let popover = NSPopover()
    init(box: FieldBox) {
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: HarnessContent(box: box))
    }
    var window: NSWindow? { popover.contentViewController?.view.window }
    var isShown: Bool { popover.isShown }
    func show(below button: NSStatusBarButton) {
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        window?.makeKey()
    }
    func close() { popover.performClose(nil) }
}

/// The app the user was in, with secure input on: this harness again, run as a regular app with a
/// password field focused (which turns secure input on, as Terminal's Secure Keyboard Entry does).
@MainActor struct SecureInputApp {
    static let argument = "secure-input-app"
    let process: Process
    let app: NSRunningApplication

    static func launch() -> SecureInputApp {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = [argument]
        try! process.run()
        var app: NSRunningApplication?
        let end = Date().addingTimeInterval(3)
        while app == nil, Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            app = NSRunningApplication(processIdentifier: process.processIdentifier)
        }
        return SecureInputApp(process: process, app: app!)
    }

    /// Asks the copy to activate itself (it's allowed the front: secure input is its own).
    func bringForward() { kill(process.processIdentifier, SIGUSR1) }

    func quit() {
        process.terminate()
        process.waitUntilExit()
    }

    /// The copy's whole life: in front with the password field focused until terminated.
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 320, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Secure input"
        let field = NSSecureTextField(frame: NSRect(x: 20, y: 28, width: 280, height: 24))
        window.contentView?.addSubview(field)
        func comeForward() {
            // On screen first: the WindowServer won't bring forward an app with no window.
            window.orderFrontRegardless()
            app.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(field)
        }
        comeForward()
        signal(SIGUSR1, SIG_IGN)
        let forward = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        forward.setEventHandler { MainActor.assumeIsolated { comeForward() } }
        forward.resume()
        app.run()
        exit(0)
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
        let arguments = Set(CommandLine.arguments.dropFirst())
        if arguments.contains(SecureInputApp.argument) { SecureInputApp.run() }
        let usePopover = arguments.contains("popover")
        // Show in Dock makes Relay a regular app; the LSUIElement default is accessory.
        let regular = arguments.contains("regular")
        app.setActivationPolicy(regular ? .regular : .accessory)
        app.finishLaunching()
        print("surface: \(usePopover ? "NSPopover (control)" : "MenuBarPanel"), policy: \(regular ? "regular" : "accessory")")

        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS \(name)" : "FAIL \(name) \(detail)")
            if !ok { failures += 1 }
        }
        // Pumps events as NSApplication.run would (a bare run loop never dispatches them).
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

        let box = FieldBox()
        let surface: Surface = usePopover ? PopoverSurface(box: box) : PanelSurface(box: box)

        // The status item's button, in a strip of its own over the menu bar. Nonactivating, as a
        // status item's window is: a click in it doesn't activate the app.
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
            if surface.isShown { surface.close() } else { surface.show(below: button) }
        }
        spin(0.5)

        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            print("FAIL Finder isn't running"); exit(1)
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let originalPointer = CGEvent(source: nil)?.location ?? .zero

        func clickStatusItem() {
            let rect = strip.convertToScreen(button.convert(button.bounds, to: nil))
            // Cocoa's origin is the primary screen's bottom left; Quartz's its top left.
            let point = CGPoint(x: rect.midX, y: primaryHeight - rect.midY)
            for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                usleep(40_000)
            }
        }
        func typeKey(_ key: CGKeyCode) {
            for down in [true, false] {
                CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)?.post(tap: .cghidEventTap)
                usleep(20_000)
            }
        }

        // A regular app activates as it launches; let that land before Finder takes over.
        spin(0.5)
        // Launched for its rounds, which come last: while it's in front with secure input on, the
        // WindowServer won't hand Finder the front either.
        var secureApp: SecureInputApp?
        let rounds: [(name: String, clicks: Bool, secure: Bool)] = [
            ("from MenuBarAgent", false, false), ("from MenuBarAgent, reopened", false, false), ("clicked", true, false),
            ("over secure input, from MenuBarAgent", false, true), ("over secure input, reopened", false, true),
            ("over secure input, clicked", true, true),
        ]
        for (round, clicks, secure) in rounds {
            if secure, secureApp == nil {
                secureApp = SecureInputApp.launch()
                spin(1)
            }
            let previous = secureApp?.app ?? finder
            // Asked again until it lands: an activation can lose to one still settling.
            for _ in 0..<6 where NSWorkspace.shared.frontmostApplication != previous || app.isActive {
                if let secureApp { secureApp.bringForward() } else { previous.activate() }
                waitFor(0.5) { NSWorkspace.shared.frontmostApplication == previous && !app.isActive }
            }
            spin(0.2)
            check("\(round): \(previous.localizedName ?? "the app") is frontmost before the click",
                  NSWorkspace.shared.frontmostApplication == previous)

            box.field.stringValue = ""
            if clicks {
                clickStatusItem()
            } else {
                DispatchQueue.main.async { target.onClick?() }
            }
            waitFor(2) { surface.isShown }
            check("\(round): the click opened the surface", surface.isShown)
            // Long enough for activation and key status to settle (or never come).
            waitFor(1) { app.isActive && surface.window?.isKeyWindow == true }
            spin(0.3)

            let window = surface.window
            let frontmost = NSWorkspace.shared.frontmostApplication
            if secure {
                // Not a check: whether the WindowServer refused the activation this time.
                print("note \(round): frontmost is \(frontmost?.localizedName ?? "nil")")
            } else {
                check("\(round): Relay is active", app.isActive,
                      "frontmost: \(frontmost?.localizedName ?? "nil")")
            }
            // The WindowServer's front process, not just AppKit's notion: a panel key in an app that
            // isn't is the key thief whose input deferral the activation exists to avoid. (The
            // popover is one, so the control skips this.)
            if !usePopover, !secure {
                check("\(round): Relay is the front process", frontmost?.processIdentifier == getpid(),
                      "frontmost: \(frontmost?.localizedName ?? "nil")")
            }
            check("\(round): the surface is the key window", window?.isKeyWindow == true && app.keyWindow === window,
                  "isKey \(window?.isKeyWindow == true), keyWindow \(String(describing: app.keyWindow))")

            window?.makeFirstResponder(box.field)
            spin(0.1)
            // "R", "L", "Y" go to whoever has keyboard focus: the field, or Finder's type-select.
            for key: CGKeyCode in [15, 37, 16] { typeKey(key) }
            spin(0.4)
            check("\(round): typing lands in the field", box.field.stringValue == "rly",
                  "field: \"\(box.field.stringValue)\"")

            surface.close()
            spin(0.3)
            check("\(round): closed", !surface.isShown)
        }

        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: originalPointer, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        strip.orderOut(nil)
        secureApp?.quit()
        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
