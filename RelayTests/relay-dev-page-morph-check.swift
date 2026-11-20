// Live check, not a harness: the running Relay Dev's page morph (main page to Settings and back)
// must move as production's popover does. Build and launch Relay Dev (./build-app.sh, then open
// .build/"Relay Dev.app"), then run:
//   swiftc -swift-version 6 RelayTests/relay-dev-page-morph-check.swift -o /tmp/rdpm-check \
//     && /tmp/rdpm-check [rounds]
// Exits non-zero on failure. Needs Accessibility for the terminal. `--prod` measures the installed
// Relay (com.msllrs.relay) instead and prints its numbers, which is where `Reference` came from.
//
// Opens the panel by pressing the status item through Accessibility (no pointer moves, no clicks),
// expanding a menu bar hider (Tuck) first, then presses the page's gear and, on Settings, its close
// button, sampling every few milliseconds, in separate passes (an Accessibility query is answered
// on the app's main thread, so querying it while timing the curve would slow both):
// - the window's frame, from the window list: the height must ease on production's curve (the
//   page transition's 0.25s ease-in-out: start, quartiles and landing within `Reference`'s
//   tolerances), never reverse, and keep its top;
// - the frame Accessibility reports for each page's header button: while it is laid out (not
//   collapsed to no height) it must stay where it sits at rest, below the window's top. The
//   content hangs from the top of the window; the window reveals or covers it.
// Closes the panel again afterwards; the settings and the stack are left alone.
//
// Not named *-harness.swift, so Scripts/run-harnesses.sh leaves it out: it drives the user's real
// app and menu bar, which a harness run shouldn't. panel-resize-easing-harness covers the same with
// stand-in content in a bare panel.
//
// The bug: the page morph to Settings opened on bare glass. The hosting view, pinned taller than
// the content for the move, centred SwiftUI's animating root in itself, so the main page dropped
// ~290pt below the window's top in a frame and the Settings page slid up from there as the window
// grew (the header buttons sat at +295pt and climbed back to +10pt). The window's own curve matched
// production's throughout; what it revealed didn't.

import AppKit
import ApplicationServices

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS  \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

/// Production's popover (v0.11.0) measured with `--prod`, four rounds each way (124pt to 703pt
/// and back): milliseconds from the first sample that moves to the sample reaching each fraction
/// of the change, and to landing. The page transition's 0.25s ease-in-out.
enum Reference {
    static let quarter: ClosedRange<Double> = 81...91
    static let half: ClosedRange<Double> = 114...131
    static let threeQuarters: ClosedRange<Double> = 154...169
    static let landed: ClosedRange<Double> = 238...252
    /// Slack around each range: the window list is sampled every few milliseconds, not per frame.
    static let tolerance: Double = 25
    /// How far a header button may stray from where it rests, in points.
    static let buttonSlack: CGFloat = 1.5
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

func statusItems(of pid: pid_t) -> [AXUIElement] {
    guard let bar = attr(AXUIElementCreateApplication(pid), "AXExtrasMenuBar") else { return [] }
    return attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func descendants(of element: AXUIElement, depth: Int = 0, where match: (AXUIElement) -> Bool) -> [AXUIElement] {
    var found = match(element) ? [element] : []
    guard depth < 40 else { return found }
    for child in attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        found += descendants(of: child, depth: depth + 1, where: match)
    }
    return found
}

let measuringProduction = CommandLine.arguments.contains("--prod")
let bundleID = measuringProduction ? "com.msllrs.relay" : "com.msllrs.relay.dev"
let rounds = CommandLine.arguments.dropFirst().compactMap { Int($0) }.first ?? 2

guard AXIsProcessTrusted() else {
    print("FAIL  Accessibility isn't granted to this terminal")
    exit(1)
}
guard let relay = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
    print("FAIL  \(bundleID) isn't running")
    exit(1)
}
let pid = relay.processIdentifier
let app = AXUIElementCreateApplication(pid)

/// Expands Tuck, if it's hiding items: a popover can't show from a hidden item.
func expandMenuBarHider() {
    guard let tuck = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Tuck" }),
          let item = statusItems(of: tuck.processIdentifier).first,
          (attr(item, kAXDescriptionAttribute) as? String) == "Show hidden items" else { return }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
    pump(0.6)
}

/// The panel's (or popover's) frame from the window list: what the window server shows.
func windowFrame() -> CGRect? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.lazy
        .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }
        .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        .first { $0.width > 300 && $0.width < 500 }
}

func pressStatusItem() {
    guard let item = statusItems(of: pid).first else { return }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
}

expandMenuBarHider()
if windowFrame() == nil {
    pressStatusItem()
    pump(1.5)
}
guard let window = attr(app, kAXFocusedWindowAttribute).map({ $0 as! AXUIElement }), windowFrame() != nil else {
    print("FAIL  the status item opened the panel")
    exit(1)
}

/// A page's header button: the gear on the main page, the close button on Settings.
func headerButton(_ title: String) -> AXUIElement? {
    descendants(of: window) { element in
        (attr(element, kAXRoleAttribute) as? String) == "AXButton"
            && ((attr(element, kAXDescriptionAttribute) as? String) == title || (attr(element, kAXHelpAttribute) as? String) == title)
    }.first
}

struct Sample {
    var time: Double
    var window: CGRect
    /// Header buttons laid out this sample (a collapsed page's reports no height): their tops
    /// below the window's top.
    var buttonOffsets: [CGFloat]
}

enum Measure { case curve, content }

func morph(_ name: String, pressing title: String, measuring measure: Measure) {
    guard let pressed = headerButton(title) else {
        check(false, "\(name): found the \(title) button")
        return
    }
    let buttons = [headerButton("Settings"), headerButton("Close Settings")].compactMap { $0 }
    // At rest: where the visible page's header button sits below the window's top.
    guard let rest = windowFrame(), let restButton = frame(of: pressed) else { return }
    let restOffset = restButton.minY - rest.minY

    var samples: [Sample] = []
    let start = CACurrentMediaTime()
    AXUIElementPerformAction(pressed, kAXPressAction as CFString)
    let pressedAt = CACurrentMediaTime() - start
    while CACurrentMediaTime() - start < 0.7 {
        guard let window = windowFrame() else { continue }
        let offsets = measure == .content ? buttons.compactMap(frame(of:)).filter { $0.height > 1 }.map { $0.minY - window.minY } : []
        samples.append(Sample(time: CACurrentMediaTime() - start, window: window, buttonOffsets: offsets))
        usleep(2_000)
    }
    pump(0.3)

    let from = rest.height, to = samples.last?.window.height ?? from
    let change = to - from
    guard abs(change) > 40, let first = samples.first(where: { abs($0.window.height - from) > 0.5 }) else {
        check(false, "\(name): the window changes height (\(from) -> \(to))")
        return
    }
    func reaching(_ fraction: Double) -> Double {
        let hit = samples.first { ($0.window.height - from) / change >= fraction }
        return ((hit?.time ?? .infinity) - first.time) * 1000
    }
    let landed = ((samples.first { $0.time >= first.time && abs($0.window.height - to) < 0.5 }?.time ?? .infinity) - first.time) * 1000
    let marks = (reaching(0.25), reaching(0.5), reaching(0.75), landed)
    let summary = String(format: "%.0f -> %.0f, moving %.0fms after the press: 25%% +%.0fms, 50%% +%.0fms, 75%% +%.0fms, landed +%.0fms",
                         from, to, (first.time - pressedAt) * 1000, marks.0, marks.1, marks.2, marks.3)
    if measuringProduction {
        if measure == .curve { print("note  \(name): \(summary)") }
        return
    }
    if measure == .content {
        let worst = samples.flatMap { $0.buttonOffsets.map { $0 - restOffset } }.max { abs($0) < abs($1) } ?? 0
        check(abs(worst) <= Reference.buttonSlack,
              String(format: "\(name): the content stays hung from the window's top (header button %+.1fpt from where it rests)", worst))
        return
    }
    func near(_ value: Double, _ range: ClosedRange<Double>) -> Bool {
        value >= range.lowerBound - Reference.tolerance && value <= range.upperBound + Reference.tolerance
    }
    check(near(marks.0, Reference.quarter) && near(marks.1, Reference.half) && near(marks.2, Reference.threeQuarters)
            && near(marks.3, Reference.landed),
          "\(name): the height eases on production's curve (\(summary))")
    var previous = from, reversals = 0
    for sample in samples {
        if (sample.window.height - previous) * change < -0.5 { reversals += 1 }
        previous = sample.window.height
    }
    check(reversals == 0, "\(name): the height never reverses (\(reversals) reversals)")
    let topDrift = samples.map { abs($0.window.minY - rest.minY) }.max() ?? 0
    check(topDrift < 0.5, String(format: "\(name): the window's top stays put (moved %.1fpt)", topDrift))
}

for round in 1...rounds {
    for measure in [Measure.curve, .content] {
        morph("round \(round), main page to Settings", pressing: "Settings", measuring: measure)
        morph("round \(round), Settings back to the main page", pressing: "Close Settings", measuring: measure)
    }
}

pressStatusItem()
pump(0.5)
if measuringProduction { exit(0) }
print(failures == 0 ? "All passed" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
