// Live check, not a harness: Next to Text against real apps (Slack, Rex, TextEdit). Run with:
//   cat Relay/Views/PanelStyle.swift Relay/RecordingOverlayPlacement.swift \
//       Relay/Services/FocusedTextLocator.swift Relay/Services/FocusedTextLookup.swift \
//       RelayTests/focused-text-live-check.swift > /tmp/ftlive.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/ftlive.swift -o /tmp/ftlive && /tmp/ftlive [slack|rex|textedit]...
// Exits non-zero on failure. Needs Accessibility for the terminal. Takes about a minute with Slack.
//
// Each app gets "recordings": the real FocusedTextLookup is asked about the app, the way the
// recording overlay asks, and every answer is put through the real placement rule. A recording
// passes when an answer places the overlay by the caret (or, for Slack, at least by the composer)
// within the lookup's retry window. Before each recording the Accessibility steps the locator
// takes are traced on their own (results, roles, ranges, boxes and timings; never any text).
//
// - Rex: whichever pane it has focused. Only read.
// - TextEdit: an empty file of the check's own, closed unchanged (TextEdit quits after if it
//   wasn't running). Nothing is typed.
// - Slack: whatever it has focused when brought forward (normally the open conversation's
//   composer). Two recordings on one lookup, with Chromium's auto-disable in between: no
//   Accessibility use for 45 seconds, then a few plain clicks into the composer, after which
//   Chromium switches the tree off again. Nothing is typed and Return is never pressed.
// The app that was in front and the pointer go back where they were.
//
// Not named *-harness.swift, so Scripts/run-harnesses.sh leaves it out: it drives the user's
// real apps, which a harness run shouldn't.
//
// The bug: in Slack the overlay stayed at the bottom of the window from the second recording on.
// Relay switched Slack's accessibility on once per run of the app, but Chromium switches it off
// again once it sees user input and no assistive use for a while, so later recordings got "no
// focused element" and no wake read.

import AppKit
import ApplicationServices

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS \(what)" : "FAIL \(what)")
    if !ok { failures += 1 }
}

func ms(since start: Date) -> String { String(format: "%4.0fms", Date().timeIntervalSince(start) * 1000) }

/// The locator's steps, each traced: positions, roles and results only.
func traceAX(pid: pid_t, label: String) -> (role: String?, field: CGRect?, collapsed: Bool?) {
    let start = Date()
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, FocusedTextLocator.timeout)
    func copy(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (result, value)
    }
    func describe(_ value: CFTypeRef?) -> String {
        guard let value else { return "nil" }
        if CFGetTypeID(value) == AXValueGetTypeID() {
            let wrapped = value as! AXValue
            var range = CFRange(); var rect = CGRect.zero; var point = CGPoint.zero; var size = CGSize.zero
            switch AXValueGetType(wrapped) {
            case .cfRange: AXValueGetValue(wrapped, .cfRange, &range); return "{\(range.location), \(range.length)}"
            case .cgRect: AXValueGetValue(wrapped, .cgRect, &rect); return "\(rect)"
            case .cgPoint: AXValueGetValue(wrapped, .cgPoint, &point); return "\(point)"
            case .cgSize: AXValueGetValue(wrapped, .cgSize, &size); return "\(size)"
            default: return "AXValue"
            }
        }
        return CFGetTypeID(value) == CFStringGetTypeID() ? "\(value)" : "<\(CFCopyTypeIDDescription(CFGetTypeID(value)) as String)>"
    }
    let (focusResult, focused) = copy(app, kAXFocusedUIElementAttribute)
    print("  [\(label)] \(ms(since: start)) AXFocusedUIElement -> \(focusResult.rawValue)")
    guard focusResult == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
        let (windowResult, _) = copy(app, kAXFocusedWindowAttribute)
        print("  [\(label)] \(ms(since: start)) AXFocusedWindow -> \(windowResult.rawValue)")
        return (nil, nil, nil)
    }
    let element = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(element, FocusedTextLocator.timeout)
    let (_, role) = copy(element, kAXRoleAttribute)
    print("  [\(label)] \(ms(since: start)) role \(describe(role))")
    let (rangeResult, rangeValue) = copy(element, kAXSelectedTextRangeAttribute)
    print("  [\(label)] \(ms(since: start)) AXSelectedTextRange -> \(rangeResult.rawValue) \(describe(rangeValue))")
    var selection: CFRange?
    if rangeResult == .success, let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() {
        var range = CFRange()
        if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) { selection = range }
    }
    if let selection {
        for (name, location, length) in [("len1", selection.location, 1), ("len0", selection.location, 0), ("prev", selection.location - 1, 1)] {
            var range = CFRange(location: location, length: length)
            guard location >= 0, let parameter = AXValueCreate(.cfRange, &range) else { continue }
            var result: CFTypeRef?
            let bounds = AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &result)
            print("  [\(label)] \(ms(since: start)) AXBoundsForRange(\(name)) -> \(bounds.rawValue) \(describe(result))")
        }
    }
    var parameterized: CFArray?
    AXUIElementCopyParameterizedAttributeNames(element, &parameterized)
    let names = (parameterized as? [String]) ?? []
    print("  [\(label)] text-marker bounds available: \(names.contains("AXBoundsForTextMarkerRange"))")
    let (markerResult, markers) = copy(element, "AXSelectedTextMarkerRange")
    print("  [\(label)] \(ms(since: start)) AXSelectedTextMarkerRange -> \(markerResult.rawValue)")
    if markerResult == .success, let markers {
        var result: CFTypeRef?
        let bounds = AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForTextMarkerRange" as CFString, markers, &result)
        print("  [\(label)] \(ms(since: start)) AXBoundsForTextMarkerRange -> \(bounds.rawValue) \(describe(result))")
    }
    let (_, position) = copy(element, kAXPositionAttribute)
    let (_, size) = copy(element, kAXSizeAttribute)
    print("  [\(label)] \(ms(since: start)) frame \(describe(position)) \(describe(size))")
    var origin = CGPoint.zero, extent = CGSize.zero
    var field: CGRect?
    if let position, let size, AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) {
        field = FocusedTextGeometry.appKitRect(fromTopLeft: CGRect(origin: origin, size: extent), primaryDisplayHeight: NSScreen.screens[0].frame.height)
    }
    return (role as? String, field, selection.map { $0.length == 0 })
}

let metrics = RecordingOverlayPlacement.Metrics(
    size: PanelStyle.RecordingOverlay.circleSize,
    textGap: PanelStyle.RecordingOverlay.textGap,
    screenMargin: PanelStyle.screenMargin,
    fieldSlack: PanelStyle.RecordingOverlay.fieldSlack,
    tallestSmallField: PanelStyle.RecordingOverlay.tallestSmallField
)

struct Answer {
    var geometry: FocusedTextGeometry
    var isLater: Bool
    var after: TimeInterval
    var placement: RecordingOverlayPlacement.Placement
}

/// One recording: the lookup is asked, as the overlay asks, and answers are collected for as long
/// as it may ask again (plus a little).
@MainActor
func record(_ lookup: FocusedTextLookup, app: NSRunningApplication, label: String) async -> [Answer] {
    var answers: [Answer] = []
    let start = Date()
    let displays = NSScreen.screens.map { RecordingOverlayPlacement.Display(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    lookup.onAnswer = { geometry, isLater in
        let placement = RecordingOverlayPlacement.place(geometry: geometry, displays: displays, metrics: metrics)
        answers.append(Answer(geometry: geometry, isLater: isLater, after: Date().timeIntervalSince(start), placement: placement))
        print("  [\(label)] \(ms(since: start)) answer\(isLater ? " (later)" : "") -> \(placement.source.rawValue)"
            + " caret=\(geometry.insertionPoint.map { "\($0.rect)" } ?? "nil") field=\(geometry.field.map { "\($0)" } ?? "nil")"
            + " window=\(geometry.window.map { "\($0)" } ?? "nil")")
    }
    lookup.begin(app: app)
    try? await Task.sleep(for: .milliseconds(1800))
    lookup.end()
    return answers
}

/// Whether the recording placed the overlay by the text in time, and where the caret was.
@MainActor
func judge(_ answers: [Answer], label: String, field: CGRect?, collapsed: Bool?, acceptField: Bool) {
    let budget = 1.6
    let byText = answers.first { answer in
        answer.after <= budget && (answer.placement.source == .insertionPoint || (acceptField && answer.placement.source == .field))
    }
    check(byText != nil, "\(label): overlay placed by the text within \(budget)s (sources: \(answers.map(\.placement.source.rawValue)))")
    if let byText {
        let firstByText = answers.first?.placement.source == byText.placement.source
        print("  note: \(label) by the text \(firstByText ? "in the first answer" : "after moving") at \(Int(byText.after * 1000))ms")
    }
    guard let caret = answers.compactMap(\.geometry.insertionPoint).first, let field else { return }
    let reach = field.insetBy(dx: -metrics.fieldSlack, dy: -metrics.fieldSlack)
    // As the placement rule has it, a box that may be the line above may sit on the field's top edge.
    let middle = CGPoint(x: caret.rect.midX, y: caret.rect.midY)
    let oneLineDown = CGPoint(x: middle.x, y: middle.y - caret.rect.height)
    check(reach.contains(middle) || (caret.mayBeOneLineUp && reach.contains(oneLineDown)),
          "\(label): caret \(caret.rect) inside the focused field \(field)")
    if collapsed == true {
        // A caret has no width. A wide box for a collapsed selection is a line or a run, and
        // centring on it puts the overlay away from where the words go.
        check(caret.rect.width <= 2, "\(label): collapsed selection gives a caret, not a \(caret.rect.width)pt-wide box")
    }
}

func runningApp(_ bundleID: String) -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
}

func click(at point: CGPoint) {
    for dx in stride(from: -20.0, through: 0, by: 5) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: point.x + dx, y: point.y), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(40_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}

/// Cmd-W to one process only, so it can't land anywhere else.
func closeFrontWindow(of pid: pid_t) {
    let source = CGEventSource(stateID: .hidSystemState)
    for isDown in [true, false] {
        let key = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: isDown)  // W
        key?.flags = .maskCommand
        key?.postToPid(pid)
    }
}

@main
struct LiveCheck {
    @MainActor static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        print("note: accessibility trusted=\(AXIsProcessTrusted())")
        guard AXIsProcessTrusted() else { print("FAIL the terminal needs Accessibility"); exit(1) }
        let requested = Set(CommandLine.arguments.dropFirst())
        let wants = { (name: String) in requested.isEmpty || requested.contains(name) }
        let front = NSWorkspace.shared.frontmostApplication
        let pointer = CGEvent(source: nil)?.location ?? .zero
        let primaryHeight = NSScreen.screens[0].frame.height
        func finish() -> Never {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointer, mouseButton: .left)?.post(tap: .cghidEventTap)
            front?.activate()
            print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
            exit(failures == 0 ? 0 : 1)
        }

        if wants("rex") {
            if let rex = runningApp("com.superlogical.rex") {
                rex.activate()
                try? await Task.sleep(for: .milliseconds(600))
                print("== Rex (pid \(rex.processIdentifier), \(rex.bundleURL?.path ?? "?"), kind \(AppKind.of(bundle: rex.bundleURL)))")
                let traced = traceAX(pid: rex.processIdentifier, label: "rex")
                let answers = await record(FocusedTextLookup(), app: rex, label: "rex")
                judge(answers, label: "Rex", field: traced.field, collapsed: traced.collapsed, acceptField: false)
            } else {
                print("note: Rex isn't running")
            }
        }

        if wants("textedit") {
            let wasRunning = runningApp("com.apple.TextEdit") != nil
            // An empty file of the check's own, opened in TextEdit and closed unchanged.
            let empty = FileManager.default.temporaryDirectory.appendingPathComponent("focused-text-live-check.txt")
            FileManager.default.createFile(atPath: empty.path, contents: Data())
            let textEditURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            let configuration = NSWorkspace.OpenConfiguration()
            _ = try? await NSWorkspace.shared.open([empty], withApplicationAt: textEditURL, configuration: configuration)
            try? await Task.sleep(for: .milliseconds(1200))
            if let textEdit = runningApp("com.apple.TextEdit") {
                textEdit.activate()
                try? await Task.sleep(for: .milliseconds(600))
                print("== TextEdit (pid \(textEdit.processIdentifier), kind \(AppKind.of(bundle: textEdit.bundleURL)))")
                let traced = traceAX(pid: textEdit.processIdentifier, label: "textedit")
                let answers = await record(FocusedTextLookup(), app: textEdit, label: "textedit")
                judge(answers, label: "TextEdit", field: traced.field, collapsed: traced.collapsed, acceptField: false)
                closeFrontWindow(of: textEdit.processIdentifier)
                try? await Task.sleep(for: .milliseconds(400))
                if !wasRunning { textEdit.terminate() }
                try? FileManager.default.removeItem(at: empty)
            } else {
                check(false, "TextEdit launched")
            }
        }

        if wants("slack") {
            guard let slack = runningApp("com.tinyspeck.slackmacgap") else {
                print("note: Slack isn't running; launch it to check it")
                finish()
            }
            let kind = AppKind.of(bundle: slack.bundleURL)
            print("== Slack (pid \(slack.processIdentifier), \(slack.bundleURL?.path ?? "?"), kind \(kind))")
            check(kind == .electron, "Slack is seen as Electron")
            // One lookup for both recordings, as the overlay keeps one for the app's lifetime.
            let lookup = FocusedTextLookup()

            slack.activate()
            try? await Task.sleep(for: .milliseconds(800))
            _ = traceAX(pid: slack.processIdentifier, label: "slack 1")
            let first = await record(lookup, app: slack, label: "slack 1")
            let traced = traceAX(pid: slack.processIdentifier, label: "slack 1 after")
            judge(first, label: "Slack, first recording", field: traced.field, collapsed: traced.collapsed, acceptField: true)
            guard traced.role == "AXTextArea", let composer = traced.field else {
                check(false, "Slack's focused element is its composer (role \(traced.role ?? "none")); focus a conversation's composer and rerun")
                finish()
            }

            // Chromium's auto-disable: no assistive use for a while, then user input.
            // Slack stays in front throughout: bringing an app forward sets off reads by other
            // assistive clients, which count as use.
            print("  [slack] no Accessibility use for 45s, then clicks into the composer (nothing typed)")
            try? await Task.sleep(for: .seconds(45))
            // AppKit coordinates to the top-left ones events use; near the composer's right end,
            // clear of its formatting buttons and of any text at its start.
            let target = CGPoint(x: composer.maxX - 40, y: primaryHeight - composer.midY)
            for _ in 0..<8 {
                click(at: target)
                usleep(400_000)
            }
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointer, mouseButton: .left)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .seconds(1))

            let second = await record(lookup, app: slack, label: "slack 2")
            let after = traceAX(pid: slack.processIdentifier, label: "slack 2 after")
            judge(second, label: "Slack, recording after Chromium switched its tree off", field: after.field, collapsed: after.collapsed, acceptField: true)
            // When Chromium switches the tree off isn't in the check's hands; say whether it did.
            if second.first?.geometry.insertionPoint == nil, second.first?.geometry.field == nil {
                print("  note: Slack's tree was off for the second recording and the wake read brought it back")
            } else {
                print("  note: Chromium kept Slack's tree on this time, so the second wake wasn't exercised; rerun later")
            }
        }

        finish()
    }
}
