// Live check, not a harness: with Position set to Next to Text, a recording in the running Relay
// Dev must show the recording overlay next to the text cursor of the app in front, not under the
// status item. Build and launch Relay Dev (./build-app.sh, then open .build/"Relay Dev.app"),
// then run:
//   swiftc -swift-version 6 RelayTests/relay-dev-next-to-text-check.swift -o /tmp/rdnt-check \
//     && /tmp/rdnt-check [textedit|rex]...
// Exits non-zero on failure. Needs Accessibility for the terminal. Defaults to TextEdit, then
// Rex when it's running.
//
// Each app is brought forward with its caret where it is (TextEdit: an empty file of the check's
// own, closed unchanged; Rex: whichever pane it has focused, only read). The check reads the
// caret's box the way an assistive app does, then starts a recording in Relay Dev through its
// debug test hook (`record-start`: the recording state the overlay follows, so the real
// `isRecording` sink, `showOverlay(below:)`, `FocusedTextLookup` and placement run, without the
// microphone) and reads the overlay's window frame from the window server once it has had time to
// place. The overlay passes when its circle sits by the caret (within the circle's size plus its
// gap). The recording state is then put back (`record-stop`), so nothing is transcribed, kept or
// pasted. Nothing is typed into any app. On a failure the check prints Relay's own NextToText log
// lines for that recording, which say why (no Accessibility permission, no answer by the
// deadline, or what the overlay was placed by). The app that was in front goes back after.
//
// Not named *-harness.swift, so Scripts/run-harnesses.sh leaves it out: it drives the user's real
// apps, which a harness run shouldn't.
//
// The bug: with Next to Text on, the overlay still showed under the status item in Slack and Rex.
// Relay Dev had no Accessibility permission: each ad-hoc build gets a new code hash, and the grant
// in System Settings was pinned to an older build's, so tccd refused every newer one ("Failed to
// match existing code requirement") and the lookup answered empty. build-app.sh now signs debug
// builds ad hoc with a designated requirement on the bundle identifier, so one grant lasts.

import AppKit
import ApplicationServices

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS  \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

let relayBundleID = "com.msllrs.relay.dev"
let testHook = Notification.Name("com.msllrs.relay.dev.test-hook")
/// PanelStyle.RecordingOverlay: the circle, and the panel around it with room for its shadow.
let circleSize: CGFloat = 36
let panelSize: CGFloat = 56
/// How far the circle's center may be from the caret's: the circle beside the line, its gap
/// (PanelStyle.menuBarGap) and some slack for a caret box an app pads.
let nearCaret: CGFloat = circleSize + 24

func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

func hook(_ command: String) {
    DistributedNotificationCenter.default().postNotificationName(
        testHook, object: command, userInfo: nil, deliverImmediately: true)
}

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
}

/// The caret's box in the global display space (top-left origin), as Accessibility reports it.
func caretBox(pid: pid_t) -> CGRect? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let focused = attr(app, kAXFocusedUIElementAttribute) else { return nil }
    let element = focused as! AXUIElement
    guard let range = attr(element, kAXSelectedTextRangeAttribute) else { return nil }
    var cfRange = CFRange()
    AXValueGetValue(range as! AXValue, .cfRange, &cfRange)
    // An empty range has no box in some apps; the character before it does.
    var asked = CFRange(location: cfRange.location, length: max(cfRange.length, 1))
    if cfRange.length == 0, cfRange.location > 0 { asked = CFRange(location: cfRange.location - 1, length: 1) }
    var bounds: AnyObject?
    for candidate in [CFRange(location: cfRange.location, length: cfRange.length), asked] {
        var r = candidate
        guard let param = AXValueCreate(.cfRange, &r) else { continue }
        if AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                      param, &bounds) == .success, let bounds {
            var rect = CGRect.zero
            AXValueGetValue(bounds as! AXValue, .cgRect, &rect)
            if rect.height > 0 { return rect }
        }
    }
    return nil
}

/// The recording overlay's panel, from the window server (top-left origin), if it's on screen.
func overlayFrame(relayPID: pid_t) -> CGRect? {
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    for window in windows where (window[kCGWindowOwnerPID as String] as? pid_t) == relayPID {
        guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
        if abs(rect.width - panelSize) < 1, abs(rect.height - panelSize) < 1 { return rect }
    }
    return nil
}

/// Relay's NextToText log lines since `start`: the decisions behind where the overlay went.
func relayLog(since start: Date) -> [String] {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
    process.arguments = ["show", "--start", formatter.string(from: start.addingTimeInterval(-1)), "--style", "compact",
                         "--predicate", "subsystem == \"com.msllrs.relay\" AND category == \"NextToText\""]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n")
        .compactMap { line in line.range(of: "[com.msllrs.relay:NextToText] ").map { String(line[$0.upperBound...]) } }
}

func describe(_ rect: CGRect) -> String {
    String(format: "(%.0f,%.0f %.0fx%.0f)", rect.minX, rect.minY, rect.width, rect.height)
}

/// Brings `app` forward and waits until it has stayed there for half a second. A plain `activate()`
/// from this process is only a request the active app may turn down (a browser took the front back
/// within half a second), so it goes through Apple Events, which System Events honours.
@MainActor func bringToFront(_ app: NSRunningApplication) -> Bool {
    var inFront = 0
    for attempt in 0..<40 {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
            inFront += 1
            if inFront >= 5 { return true }
        } else {
            inFront = 0
            if attempt % 10 == 0 {
                NSAppleScript(source: """
                    tell application "System Events" to set frontmost of (first process whose unix id is \(app.processIdentifier)) to true
                    """)?.executeAndReturnError(nil)
            }
        }
        pump(0.1)
    }
    return false
}

/// One recording over `app`: where the overlay showed against where the caret is.
@MainActor func recordOver(_ app: NSRunningApplication, relayPID: pid_t, name: String) {
    check(bringToFront(app), "\(name) is in front")
    guard let caret = caretBox(pid: app.processIdentifier) else {
        check(false, "\(name) reports a caret box (focus a text view in it first)")
        return
    }
    print("      \(name) caret \(describe(caret))")

    // What Relay reads when the recording starts; who's in front later (a browser taking focus on
    // a busy machine, say) no longer matters to where the overlay went.
    let frontAtStart = NSWorkspace.shared.frontmostApplication
    let started = Date()
    hook("record-start")
    // The lookup's deadline is 250ms; a late answer moves the overlay within a few hundred more.
    var frame: CGRect?
    for _ in 0..<15 {
        pump(0.1)
        frame = overlayFrame(relayPID: relayPID)
    }
    hook("record-stop")
    pump(0.6)

    check(frontAtStart?.processIdentifier == app.processIdentifier,
          "\(name) is in front as the recording starts (in front: \(frontAtStart?.localizedName ?? "nothing"))")
    guard let frame else {
        check(false, "\(name): the overlay is on screen")
        return
    }
    let circle = CGPoint(x: frame.midX, y: frame.midY)
    let dx = max(0, abs(circle.x - caret.midX) - caret.width / 2)
    let dy = max(0, abs(circle.y - caret.midY) - caret.height / 2)
    let distance = (dx * dx + dy * dy).squareRoot()
    let isNear = distance <= nearCaret
    check(isNear, "\(name): overlay \(describe(frame)) sits by the caret (\(Int(distance))pt from it, at most \(Int(nearCaret)))")
    if !isNear {
        let lines = relayLog(since: started)
        if lines.isEmpty { print("      Relay logged nothing for it (a build without the NextToText log?)") }
        for line in lines { print("      Relay: \(line)") }
    }
    check(overlayFrame(relayPID: relayPID) == nil, "\(name): the overlay is gone after cancelling")
}

@MainActor func main() {
    guard AXIsProcessTrusted() else {
        print("Needs Accessibility for this terminal")
        exit(2)
    }
    guard let relay = NSRunningApplication.runningApplications(withBundleIdentifier: relayBundleID).first else {
        print("Relay Dev isn't running")
        exit(2)
    }
    let position = UserDefaults(suiteName: relayBundleID)?.string(forKey: "recordingOverlayPosition")
    // Next to Text is the default, so an unset position counts.
    if let position, position != "nextToText" {
        print("Set Settings > Recording overlay > Position to Next to Text in Relay Dev first")
        exit(2)
    }
    let previous = NSWorkspace.shared.frontmostApplication
    var targets = Array(CommandLine.arguments.dropFirst())
    if targets.isEmpty {
        targets = ["textedit"]
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").isEmpty {
            targets.append("rex")
        }
    }

    for target in targets {
        switch target {
        case "textedit":
            let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").isEmpty
            let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("relay-next-to-text-check.txt")
            try? Data().write(to: file)
            let config = NSWorkspace.OpenConfiguration()
            nonisolated(unsafe) var opened: NSRunningApplication?
            NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                    configuration: config) { app, _ in opened = app }
            for _ in 0..<50 where opened == nil { pump(0.1) }
            pump(1.0)
            guard let textEdit = opened else {
                check(false, "TextEdit opens")
                continue
            }
            recordOver(textEdit, relayPID: relay.processIdentifier, name: "TextEdit")
            // Close the check's file, unchanged.
            let script = wasRunning
                ? "tell application \"TextEdit\" to close (every document whose path is \"\(file.path)\") saving no"
                : "tell application \"TextEdit\" to quit saving no"
            NSAppleScript(source: script)?.executeAndReturnError(nil)
            try? FileManager.default.removeItem(at: file)
        case "rex":
            guard let rex = NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").first else {
                print("SKIP  Rex isn't running")
                continue
            }
            recordOver(rex, relayPID: relay.processIdentifier, name: "Rex")
        default:
            print("Unknown target \(target)")
        }
    }

    previous?.activate()
    pump(0.3)
    print(failures == 0 ? "All passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { main() }
