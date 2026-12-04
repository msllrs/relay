// Live check, not a harness: the running Relay Dev's Settings window opens at Lilt's size, whatever
// was saved, and its pages only scroll when they don't fit. Build Relay Dev (./build-app.sh), then:
//   swiftc -O -swift-version 6 RelayTests/relay-dev-settings-window-check.swift -o /tmp/rdsw-check \
//     && /tmp/rdsw-check [cases...]
// Cases: stale, tall, fixed, scroll (all by default). Exits non-zero on failure. Needs
// Accessibility and Screen Recording for the terminal. Quits and relaunches Relay Dev from this
// worktree's .build, writing its saved Settings frame for each case, and leaves it running with
// nothing saved.
//
// Drives Relay Dev through its debug-only test hooks (AppState's `runTestHook`): `settings:<page>`
// opens Settings, `settings-overscroll` sends the page two trackpad swipes and answers how far it
// moved. Sizes and closes the window through Accessibility, as a window manager does; no pointer
// moves, no clicks.
//
// What has to hold:
// (stale)    a frame saved by AppKit's autosave before this check's fix (the screen's height, which
//            a tiling window manager had given it) is ignored: Settings opens at its default size;
// (tall)     a saved frame taller than the default (an older build's) opens at the default size;
// (fixed)    the window can't be resized, as Lilt's can't: Accessibility (a window manager) can't
//            set its size, so it stays at its default size on screen, Rift running or not;
// (quiet)    every case: Settings opens behind the app you're working in, Relay Dev never brought
//            forward, so the check can run while you work;
// (scroll)   a page that fits (General) doesn't move under a swipe, either way; a page that doesn't
//            (History) scrolls, and gives at its top as the system's pages do.
// The default size is Lilt's: its SwiftUI Settings scene sizes the window to the 600 of its content
// and then takes the unified toolbar's title bar on top (665 × 666 on macOS 26), and isn't
// resizable, so a window manager can't stretch it.
//
// The bug: Relay Dev's Settings opened 665 × 1113 on a 1130-point-tall visible frame. Not Relay
// resizing it: logged with a backtrace, every resize after it came up was
// `NSAccessibilityEntryPointSetValueForAttribute`, an Accessibility client setting its size, which
// was Rift, the tiling window manager, tiling the window to the screen's height less its gaps
// (`rift-cli query windows`: managed, not floating; its config floats com.msllrs.relay, not
// com.msllrs.relay.dev). The window was resizable, so Rift could; and AppKit's autosave saved the
// size Rift gave it and opened at it from then on. Every page also rubber-banded under a swipe
// although none but the longest needed to scroll.
//
// The frame measured is the one Relay opened the window at, as it ordered it front (the
// `settings-frame` hook): a window manager may resize it as soon as it's on screen, which says
// nothing about Relay's own. What it settled at, and whether Rift manages it, is printed for
// reference.

import AppKit
import ApplicationServices

let bundleID = "com.msllrs.relay.dev"
let appURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent(".build/Relay Dev.app")
/// AppKit's autosave key the window used before; what Relay saves now.
let autosaveKey = "NSWindow Frame RelaySettings"
let savedKey = "settingsWindowFrame"
/// The window's least height and width (SettingsMetrics).
let minHeight: CGFloat = 600
let width: CGFloat = 665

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

func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

func hook(_ command: String) {
    DistributedNotificationCenter.default().postNotificationName(
        .init("\(bundleID).test-hook"), object: command, userInfo: nil, deliverImmediately: true)
}

/// Lilt's Settings window's height: its content's 600 and a unified toolbar's title bar over it.
@MainActor func liltHeight() -> CGFloat {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: minHeight),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
    window.toolbar = NSToolbar(identifier: "check")
    window.toolbarStyle = .unified
    return minHeight + window.frame.height - window.contentLayoutRect.height
}

func defaults(_ arguments: String...) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
}

func quitRelay() {
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
        app.forceTerminate()
    }
    let deadline = Date().addingTimeInterval(5)
    while !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty, Date() < deadline { pump(0.1) }
    pump(0.5)
}

/// Relaunches Relay Dev with `saved` as what's on disk for the window (nil: nothing).
func relaunch(autosave: String? = nil, saved: String? = nil) -> pid_t? {
    quitRelay()
    defaults("delete", bundleID, autosaveKey)
    defaults("delete", bundleID, savedKey)
    if let autosave { defaults("write", bundleID, autosaveKey, "-string", autosave) }
    if let saved { defaults("write", bundleID, savedKey, "-string", saved) }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    nonisolated(unsafe) var launched: pid_t?
    NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { app, _ in launched = app?.processIdentifier }
    let deadline = Date().addingTimeInterval(10)
    while launched == nil, Date() < deadline { pump(0.1) }
    // Its test hooks are installed once it's finished launching.
    pump(3)
    return launched
}

/// The Settings window's frame in the window list, top-left origin.
func windowFrame(_ pid: pid_t) -> CGRect? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for info in list where info[kCGWindowOwnerPID as String] as? pid_t == pid && info[kCGWindowLayer as String] as? Int == 0 {
        if let bounds = info[kCGWindowBounds as String], let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary),
           abs(rect.width - width) < 1 { return rect }
    }
    return nil
}

/// Asks Relay Dev a test hook that answers, and returns the answer after its prefix.
func ask(_ command: String, _ prefix: String, timeout: TimeInterval = 6) -> String? {
    nonisolated(unsafe) var reply: String?
    let observer = DistributedNotificationCenter.default().addObserver(
        forName: .init("\(bundleID).test-hook-reply"), object: nil, queue: .main
    ) { note in
        if let answer = note.object as? String, answer.hasPrefix(prefix) { reply = String(answer.dropFirst(prefix.count)) }
    }
    defer { DistributedNotificationCenter.default().removeObserver(observer) }
    hook(command)
    let deadline = Date().addingTimeInterval(timeout)
    while reply == nil, Date() < deadline { pump(0.05) }
    return reply
}

/// Opens Settings on `page` and returns the frame Relay opened it at, before a window manager could
/// move it, and the one it settled at in the window list.
func open(_ pid: pid_t, _ page: String = "general") -> (opened: CGRect?, settled: CGRect?) {
    hook("settings:\(page)")
    pump(1.5)
    let opened = ask("settings-frame", "frame:").map { NSRectFromString($0) }.flatMap { $0.isEmpty ? nil : $0 }
    // Opened behind what you're working in: Relay Dev never comes forward, nor takes the keyboard.
    let front = NSWorkspace.shared.frontmostApplication
    check(front?.processIdentifier != pid,
          "quiet: Settings on \(page) opens without bringing Relay Dev forward (frontmost: \(front?.localizedName ?? "none"))")
    return (opened, windowFrame(pid))
}

func settingsWindow(_ pid: pid_t) -> AXUIElement? {
    let windows = attr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []
    return windows.first { attr($0, kAXSubroleAttribute) as? String == "AXStandardWindow" }
}

func setHeight(_ pid: pid_t, _ height: CGFloat) {
    guard let window = settingsWindow(pid) else { return }
    var size = CGSize(width: width, height: height)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    pump(0.5)
}

func closeSettings(_ pid: pid_t) {
    guard let window = settingsWindow(pid), let button = attr(window, kAXCloseButtonAttribute) else { return }
    AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    pump(0.5)
}

/// Whether Rift, the tiling window manager, manages (tiles) the window, if it's running.
func riftTiles(_ pid: pid_t) -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: NSHomeDirectory() + "/.local/bin/rift-cli")
    process.arguments = ["query", "windows"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "no Rift" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let windows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    guard let window = windows.first(where: { ($0["id"] as? [String: Any])?["pid"] as? Int == Int(pid) }) else {
        return "Rift doesn't manage it"
    }
    return (window["is_floating"] as? Bool) == true ? "Rift floats it" : "Rift tiles it"
}

func overscroll() -> (pull: CGFloat, push: CGFloat)? {
    guard let reply = ask("settings-overscroll", "overscroll:") else { return nil }
    let values = reply.split(separator: " ").compactMap { Double($0) }
    guard values.count == 2 else { return nil }
    return (values[0], values[1])
}

func describe(_ frame: CGRect?) -> String {
    frame.map { "\(Int($0.width)) × \(Int($0.height))" } ?? "none"
}

let requested = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
let cases = requested.isEmpty ? ["stale", "tall", "fixed", "scroll"] : Array(requested)

guard AXIsProcessTrusted() else { print("FAIL  Accessibility isn't granted to this terminal"); exit(1) }
guard CGPreflightScreenCaptureAccess() else { print("FAIL  Screen Recording isn't granted to this terminal"); exit(1) }
guard FileManager.default.fileExists(atPath: appURL.path) else { print("FAIL  no \(appURL.path); run ./build-app.sh"); exit(1) }

let expected = MainActor.assumeIsolated { liltHeight() }
let visible = NSScreen.main?.visibleFrame ?? .zero
print("Lilt's height \(Int(expected)), the visible frame \(Int(visible.width)) × \(Int(visible.height))")

if cases.contains("stale"), let pid = relaunch(autosave: "457 8 665 1113 0 0 1800 1130") {
    let (opened, settled) = open(pid)
    check(opened.map { abs($0.height - expected) < 1 } ?? false,
          "stale: a screen-tall frame autosaved before is ignored: opens at \(describe(opened)), Lilt's \(Int(width)) × \(Int(expected))")
    print("      settled at \(describe(settled)); \(riftTiles(pid))")
    closeSettings(pid)
}

if cases.contains("tall"), let pid = relaunch(saved: "{{400, 0}, {665, 2000}}") {
    let (opened, settled) = open(pid)
    check(opened.map { abs($0.height - min(expected, visible.height)) < 1 } ?? false,
          "tall: a taller frame saved before opens at the default size: \(describe(opened)), Lilt's \(Int(width)) × \(Int(expected))")
    print("      settled at \(describe(settled)); \(riftTiles(pid))")
    closeSettings(pid)
}

if cases.contains("fixed"), let pid = relaunch() {
    _ = open(pid)
    pump(1)
    var settable = DarwinBoolean(true)
    if let window = settingsWindow(pid) {
        AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable)
    }
    check(!settable.boolValue, "fixed: Accessibility can't set the window's size")
    let settled = windowFrame(pid)
    check(settled.map { abs($0.height - expected) < 1 } ?? false,
          "fixed: on screen it stays at the default size: \(describe(settled)); \(riftTiles(pid))")
    setHeight(pid, 900)
    let after = windowFrame(pid)
    check(after.map { abs($0.height - expected) < 1 } ?? false,
          "fixed: a size set from outside doesn't take: \(describe(after)), not 900")
    closeSettings(pid)
}

if cases.contains("scroll"), let pid = relaunch() {
    // The window at its default height, whatever a window manager made it, so History overflows.
    _ = open(pid, "general")
    setHeight(pid, expected)
    if let general = overscroll() {
        check(general.pull == 0 && general.push == 0,
              "scroll: General fits and doesn't move under a swipe: pulled to \(general.pull), pushed to \(general.push)")
    } else {
        check(false, "scroll: General answered the overscroll hook")
    }
    _ = open(pid, "history")
    setHeight(pid, expected)
    if let history = overscroll() {
        check(history.push > 0, "scroll: History overflows and scrolls: pushed to \(history.push)")
        check(history.pull < 0, "scroll: History gives at its top: pulled to \(history.pull)")
    } else {
        check(false, "scroll: History answered the overscroll hook")
    }
    _ = open(pid, "general")
    closeSettings(pid)
}

// Left running from this worktree, with nothing saved for the window.
if relaunch() == nil { check(false, "Relay Dev relaunched") }

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
