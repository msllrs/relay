// Live check, not a harness: a real click on the running Relay Dev's status item must open the
// menu bar panel key, so typing reaches it without clicking the panel first. Build and launch Relay
// Dev (./build-app.sh, then open .build/"Relay Dev.app"), then run:
//   swiftc -swift-version 6 RelayTests/relay-dev-status-item-focus-check.swift -o /tmp/rdsf-check \
//     && /tmp/rdsf-check [rounds [seconds the button is held]]
// Exits non-zero on failure. Needs Accessibility for the terminal. Each round brings forward the
// app the user was in, posts a real left click (CGEvent mouse-move, down, up) at the frame
// Accessibility reports for Relay Dev's status item, then checks that the panel opened as Relay
// Dev's focused window and that Esc, typed as a real key, reaches it: it closes the panel, and does
// nothing anywhere else. Rounds start from Finder (where Relay Dev must also end up frontmost and
// active) and then from this process, in front with Secure Keyboard Entry on (see SecureInputStart;
// there the front is the WindowServer's call, so it's only printed). The pointer goes back where it
// was. A menu bar hider (Tuck) can hide the item, which then reports a stale frame, possibly another
// item's: the check expands the hider through Accessibility first and won't click a spot another
// item claims.
//
// Not named *-harness.swift, so Scripts/run-harnesses.sh leaves it out: it drives the user's real
// app and menu bar, which a harness run shouldn't.
//
// The bug: with secure input on in the app the user was in, the panel opened unfocused; Esc and
// typing went nowhere until the panel was clicked. menu-bar-panel-activation-harness covers the same
// with the status item's action simulated (a bare harness's item is never placed on screen); this
// is the real click on the real item.

import AppKit
import ApplicationServices
import Carbon

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS  \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
}

func frame(of element: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero, size = CGSize.zero
    guard let p = attr(element, kAXPositionAttribute), let s = attr(element, kAXSizeAttribute),
          AXValueGetValue(p as! AXValue, .cgPoint, &origin),
          AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: origin, size: size)
}

func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

func post(_ events: [CGEvent?]) {
    for event in events {
        event?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
}

/// A click the way a hand makes one: the pointer arrives, rests, presses, holds, lets go.
func click(at point: CGPoint, hold: TimeInterval) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(150_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(useconds_t(hold * 1_000_000))
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}

func typeEsc() {
    post([
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false),
    ])
}

/// The pointer's position in the global display space that CGEvents and Accessibility use.
func pointerPosition() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

guard AXIsProcessTrusted() else {
    print("FAIL  Accessibility isn't granted to this terminal")
    exit(1)
}
guard let relay = NSRunningApplication.runningApplications(withBundleIdentifier: "com.msllrs.relay.dev").first,
      let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
    print("FAIL  Relay Dev or Finder isn't running")
    exit(1)
}
let app = AXUIElementCreateApplication(relay.processIdentifier)
let arguments = CommandLine.arguments.dropFirst().compactMap(Double.init)
let rounds = arguments.first.map(Int.init) ?? 2
/// How long the button stays down, in seconds.
let hold = arguments.dropFirst().first ?? 0.12

func statusItems(of pid: pid_t) -> [AXUIElement] {
    guard let bar = attr(AXUIElementCreateApplication(pid), "AXExtrasMenuBar") else { return [] }
    return attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

/// Expands Tuck, if it's hiding items, so every item is drawn where Accessibility says it is.
/// (A hidden item keeps reporting the frame it last had on screen, which can be another
/// item's: a click there opens the wrong app.) Pressed through Accessibility, which activates
/// nothing, so the app the round starts from stays in front.
@MainActor func expandMenuBarHider() {
    guard let tuck = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Tuck" }),
          let item = statusItems(of: tuck.processIdentifier).first,
          (attr(item, kAXDescriptionAttribute) as? String) == "Show hidden items" else { return }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
    pump(0.5)
}

/// Where to click Relay Dev's status item, once nothing else claims the same spot.
@MainActor func statusItemTarget() -> CGPoint? {
    expandMenuBarHider()
    // Items slide while the hider expands; wait for the item to settle.
    var last = CGRect.null
    for _ in 0..<20 {
        guard let item = statusItems(of: relay.processIdentifier).first, let itemFrame = frame(of: item) else { break }
        if itemFrame == last { break }
        last = itemFrame
        pump(0.15)
    }
    guard let item = statusItems(of: relay.processIdentifier).first, let itemFrame = frame(of: item),
          let screen = NSScreen.screens.first, itemFrame.minX >= 0, itemFrame.maxX <= screen.frame.width else { return nil }
    let center = CGPoint(x: itemFrame.midX, y: itemFrame.midY)
    for other in NSWorkspace.shared.runningApplications where other != relay {
        for otherItem in statusItems(of: other.processIdentifier) {
            if let otherFrame = frame(of: otherItem), otherFrame.contains(center) { return nil }
        }
    }
    return center
}

@MainActor func panelWindows() -> [AXUIElement] { attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] }

/// Closes a panel left open (pinned, or by an earlier failure) without a click that could land elsewhere.
@MainActor func closeLeftoverPanel() {
    guard !panelWindows().isEmpty, let item = statusItems(of: relay.processIdentifier).first else { return }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
    pump(0.6)
}

/// The app the user was in, as each scenario sets it up in front of Relay Dev.
@MainActor protocol StartingApp {
    var name: String { get }
    var running: NSRunningApplication { get }
    func bringToFront()
    func finish()
}

@MainActor struct FinderStart: StartingApp {
    let name = "Finder"
    let running: NSRunningApplication
    func bringToFront() { running.activate() }
    func finish() {}
}

/// This process, in front with a text field focused and Secure Keyboard Entry on, as Terminal
/// is with its Secure Keyboard Entry setting (or any app with a password field focused). While
/// secure input is on the WindowServer denies an app the front unless its request comes from
/// its own input ("CPS: Denying Relay Dev the right to be in front because secureTextInput is
/// active ... and this request was not caused by user activity", in the unified log), which a
/// status item click on macOS 27 isn't: the click goes to MenuBarAgent.
@MainActor final class SecureInputStart: StartingApp {
    let name = "a window with Secure Keyboard Entry on"
    var running: NSRunningApplication { .current }
    private var window: NSWindow?
    private var field: NSTextField?

    func bringToFront() {
        if window == nil {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.finishLaunching()
            let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 320, height: 80),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Secure input stand-in"
            let field = NSSecureTextField(frame: NSRect(x: 20, y: 24, width: 280, height: 24))
            window.contentView?.addSubview(field)
            self.window = window
            self.field = field
        }
        // On screen first: the WindowServer won't bring forward an app with no window.
        window?.orderFrontRegardless()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
        pump(0.3)
        if !IsSecureEventInputEnabled() { EnableSecureEventInput() }
    }

    func finish() {
        while IsSecureEventInputEnabled() { DisableSecureEventInput() }
        window?.orderOut(nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
    }
}

let pointer = pointerPosition()
let starts: [StartingApp] = [FinderStart(running: finder), SecureInputStart()]

for start in starts {
    for round in 1...rounds {
        let label = "from \(start.name), round \(round)"
        closeLeftoverPanel()
        start.bringToFront()
        pump(0.6)
        guard NSWorkspace.shared.frontmostApplication == start.running else {
            check(false, "\(label): \(start.name) came to the front to start")
            continue
        }
        guard let target = statusItemTarget() else {
            check(false, "\(label): Relay Dev's status item is on screen, clear of other items")
            continue
        }

        click(at: target, hold: hold)
        pump(0.6)

        let windows = panelWindows()
        check(!windows.isEmpty, "\(label): the click opened the panel")
        guard !windows.isEmpty else { continue }
        let front = NSWorkspace.shared.frontmostApplication
        if start is SecureInputStart {
            print("note  \(label): frontmost is \(front?.localizedName ?? "none")")
        } else {
            check(front == relay, "\(label): Relay Dev is frontmost (got \(front?.localizedName ?? "none"))")
            check(relay.isActive, "\(label): Relay Dev is active")
        }
        let focused = attr(app, kAXFocusedWindowAttribute)
        check(focused != nil && windows.contains { CFEqual($0, focused) },
              "\(label): the panel is Relay Dev's focused window")
        var focusedPid: pid_t = 0
        if let element = attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) {
            AXUIElementGetPid(element as! AXUIElement, &focusedPid)
        }
        check(focusedPid == relay.processIdentifier,
              "\(label): the system's focused element is Relay Dev's (pid \(focusedPid))")

        // Esc closes an unpinned panel only if the key reaches it.
        typeEsc()
        pump(0.6)
        check(panelWindows().isEmpty, "\(label): Esc typed after the click reached the panel and closed it")
    }
    closeLeftoverPanel()
    start.finish()
}

CGWarpMouseCursorPosition(pointer)
finder.activate()
print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
