// Standalone test harness for FocusedTextLocator against real AppKit text views (XCTest needs
// Xcode, which this machine doesn't have). Run with:
//   cat Relay/RecordingOverlayPlacement.swift Relay/Services/FocusedTextLocator.swift \
//       RelayTests/focused-text-locator-harness.swift > /tmp/ftl-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/ftl-test.swift -o /tmp/ftl-test && /tmp/ftl-test
// Exits non-zero on failure.
//
// The harness asks its own process, through Accessibility, where the caret is in an
// NSTextView and an NSTextField in a non-activating panel (so it takes no focus from whatever
// app is in front), and compares the answers with AppKit's own figures for the same text. The
// question is asked off the main thread while the main run loop spins, since AppKit answers
// Accessibility on the main thread.

import AppKit

@main
struct Harness {
    @MainActor static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // AppKit only answers Accessibility once the app has finished launching.
        NSApp.finishLaunching()
        print("note: accessibility trusted=\(AXIsProcessTrusted())")
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "PASS \(name)" : "FAIL \(name) \(detail())")
            if !ok { failures += 1 }
        }

        guard let screen = NSScreen.main else {
            print("FAIL no display")
            exit(1)
        }
        let primaryHeight = NSScreen.screens[0].frame.height
        let visible = screen.visibleFrame

        // A small panel in a corner of the main screen, the way Voiced's own check does it.
        let panel = NSPanel(
            contentRect: NSRect(x: visible.minX + 40, y: visible.minY + 40, width: 440, height: 190),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = "Locator Harness"
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.font = .systemFont(ofSize: 14)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = "The quick brown fox\njumps over the lazy dog"
        scrollView.frame = NSRect(x: 0, y: 80, width: 440, height: 110)
        let textField = NSTextField(string: "A single line field")
        textField.frame = NSRect(x: 12, y: 44, width: 300, height: 24)
        let button = NSButton(title: "A Button", target: nil, action: nil)
        button.frame = NSRect(x: 12, y: 8, width: 100, height: 24)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 190))
        [scrollView, textField, button].forEach(content.addSubview)
        panel.contentView = content
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        spin(0.3)

        /// Asks this process where its text is, off the main thread.
        func locate() -> FocusedTextAnswer {
            let pid = getpid()
            let box = AnswerBox()
            Thread.detachNewThread {
                box.set(FocusedTextLocator.locate(pid: pid, primaryDisplayHeight: primaryHeight))
            }
            let deadline = Date().addingTimeInterval(3)
            while box.get() == nil, Date() < deadline { spin(0.02) }
            return box.get() ?? FocusedTextAnswer()
        }
        func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1.5) -> Bool { abs(a - b) <= tolerance }
        func describe(_ r: CGRect?) -> String {
            r.map { "\(Int($0.width))×\(Int($0.height)) at x=\(Int($0.minX)) y=\(Int($0.minY))" } ?? "nil"
        }

        // MARK: NSTextView: caret mid-line

        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        spin(0.1)
        do {
            let answer = locate()
            let caret = answer.geometry.insertionPoint
            let expected = textView.firstRect(forCharacterRange: NSRange(location: 4, length: 1), actualRange: nil)
            check("text view: the focused element answers", answer.focusResult == 0, "focus=\(String(describing: answer.focusResult))")
            check("text view: a caret is given", caret != nil)
            check("text view: caret is where the character after it starts", near(caret?.rect.minX ?? -1, expected.minX), "\(describe(caret?.rect)) vs \(describe(expected))")
            check("text view: caret is on its line", near(caret?.rect.minY ?? -1, expected.minY) && near(caret?.rect.height ?? -1, expected.height), "\(describe(caret?.rect)) vs \(describe(expected))")
            check("text view: caret has no width", caret?.rect.width == 0)
            check("text view: mid-text caret isn't a line up", caret?.mayBeOneLineUp == false)
            let field = answer.geometry.field
            check("text view: the field is the text view's frame", field.map { near($0.minX, textView.accessibilityFrame().minX) && near($0.width, textView.accessibilityFrame().width) } == true,
                  "\(describe(field)) vs \(describe(textView.accessibilityFrame()))")
            check("text view: the window isn't asked for once text answered", answer.geometry.window == nil)

            // End to end: the overlay goes below this line and inside the text view.
            let metrics = RecordingOverlayPlacement.Metrics(size: 36, textGap: 6, screenMargin: 12, fieldSlack: 4, tallestSmallField: 120)
            let displays = NSScreen.screens.map { RecordingOverlayPlacement.Display(frame: $0.frame, visibleFrame: $0.visibleFrame) }
            let placed = RecordingOverlayPlacement.place(geometry: answer.geometry, displays: displays, metrics: metrics)
            check("text view: the overlay is placed by the caret", placed.source == .insertionPoint, placed.source.rawValue)
            if let frame = placed.frame, let field {
                check("text view: the overlay doesn't cover the line", frame.maxY <= expected.minY || frame.minY >= expected.maxY, "\(describe(frame)) line \(describe(expected))")
                check("text view: the overlay is within the field's edges", frame.minX >= field.minX - 1 && frame.maxX <= field.maxX + 1, "\(describe(frame)) field \(describe(field))")
            }
        }

        // MARK: NSTextView: caret on the second line, and at the very end

        textView.setSelectedRange(NSRange(location: 25, length: 0))
        spin(0.1)
        do {
            let caret = locate().geometry.insertionPoint
            let expected = textView.firstRect(forCharacterRange: NSRange(location: 25, length: 1), actualRange: nil)
            check("text view: caret on the second line", near(caret?.rect.minY ?? -1, expected.minY) && near(caret?.rect.minX ?? -1, expected.minX), "\(describe(caret?.rect)) vs \(describe(expected))")
        }
        let end = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))
        spin(0.1)
        do {
            let caret = locate().geometry.insertionPoint
            let lastCharacter = textView.firstRect(forCharacterRange: NSRange(location: end - 1, length: 1), actualRange: nil)
            check("text view: caret at the end is given", caret != nil)
            // AppKit may give the box of the line above here; the flag says so, and the caret
            // is then on its line or exactly one up.
            let onLine = near(caret?.rect.minY ?? -1, lastCharacter.minY)
            let oneUp = caret?.mayBeOneLineUp == true && near((caret?.rect.minY ?? -1) - lastCharacter.height, lastCharacter.minY, 3)
            check("text view: caret at the end is on the last line, or flagged one line up", onLine || oneUp,
                  "\(describe(caret?.rect)) oneLineUp=\(String(describing: caret?.mayBeOneLineUp)) last char \(describe(lastCharacter))")
            check("text view: caret at the end is after the last character", near(caret?.rect.minX ?? -1, lastCharacter.maxX, 2), "\(describe(caret?.rect)) vs \(describe(lastCharacter))")
        }

        // MARK: NSTextView: a selection

        textView.setSelectedRange(NSRange(location: 4, length: 5)) // "quick"
        spin(0.1)
        do {
            let caret = locate().geometry.insertionPoint
            let expected = textView.firstRect(forCharacterRange: NSRange(location: 4, length: 5), actualRange: nil)
            check("text view: a selection gives its box", near(caret?.rect.minX ?? -1, expected.minX) && near(caret?.rect.width ?? -1, expected.width), "\(describe(caret?.rect)) vs \(describe(expected))")
        }

        // MARK: NSTextField (edited through the window's field editor)

        panel.makeFirstResponder(textField)
        if let editor = textField.currentEditor() {
            editor.selectedRange = NSRange(location: 2, length: 0)
        }
        spin(0.1)
        do {
            let answer = locate()
            let caret = answer.geometry.insertionPoint
            let fieldFrame = textField.accessibilityFrame()
            check("text field: a caret is given", caret != nil, "focus=\(String(describing: answer.focusResult))")
            if let caret, let editor = textField.currentEditor() as? NSTextView {
                let expected = editor.firstRect(forCharacterRange: NSRange(location: 2, length: 1), actualRange: nil)
                check("text field: caret is where the character after it starts", near(caret.rect.minX, expected.minX), "\(describe(caret.rect)) vs \(describe(expected))")
            }
            check("text field: caret is inside the field", caret.map { fieldFrame.insetBy(dx: -1, dy: -1).contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) } == true,
                  "\(describe(caret?.rect)) field \(describe(fieldFrame))")
            check("text field: the field is the text field's frame", answer.geometry.field.map { near($0.minX, fieldFrame.minX) && near($0.width, fieldFrame.width) } == true,
                  "\(describe(answer.geometry.field)) vs \(describe(fieldFrame))")
        }

        // MARK: A button has the keyboard: no text, so the window

        panel.makeFirstResponder(button)
        spin(0.1)
        do {
            let answer = locate()
            check("button: no caret", answer.geometry.insertionPoint == nil)
            check("button: no field", answer.geometry.field == nil)
            check("button: the focused window's frame instead", answer.geometry.window.map { near($0.minX, panel.frame.minX) && near($0.minY, panel.frame.minY) && near($0.height, panel.frame.height) } == true,
                  "\(describe(answer.geometry.window)) vs \(describe(panel.frame))")
        }

        // MARK: The wake rule

        check("wake: an Electron app with no focused element", AccessibilityWake.isCalledFor(kind: .electron, focusResult: AccessibilityWake.noFocusedElement))
        // Chromium switches the tree off again during a run (seen in Slack), so an app woken
        // before that says "no focused element" again and needs the read again.
        check("wake: again whenever a Chromium app has gone quiet", AccessibilityWake.isCalledFor(kind: .chromium, focusResult: AccessibilityWake.noFocusedElement))
        check("wake: not an app that answered", !AccessibilityWake.isCalledFor(kind: .electron, focusResult: 0))
        check("wake: not a native app", !AccessibilityWake.isCalledFor(kind: .other, focusResult: AccessibilityWake.noFocusedElement))
        check("wake: not an app of unknown kind", !AccessibilityWake.isCalledFor(kind: .unknown, focusResult: AccessibilityWake.noFocusedElement))

        // MARK: Web content's box for a collapsed selection

        // Slack's empty composer answers the text-marker question for its caret with the whole
        // line, 1492pt wide; the caret is at the box's leading edge.
        do {
            let line = CGRect(x: 274, y: 62, width: 1492, height: 16)
            let caret = FocusedTextLocator.insertionPoint(markerBox: line, selectionLength: 0)
            check("marker box: a collapsed selection is a caret at the box's start", caret == CGRect(x: 274, y: 62, width: 0, height: 16), describe(caret))
            let selected = FocusedTextLocator.insertionPoint(markerBox: line, selectionLength: 5)
            check("marker box: a selection keeps its box", selected == line, describe(selected))
            let unknown = FocusedTextLocator.insertionPoint(markerBox: line, selectionLength: nil)
            check("marker box: without a numeric selection the box is kept", unknown == line, describe(unknown))
        }
        check("kind: Electron from its frameworks", AppKind.of(frameworks: ["Electron Framework.framework", "Squirrel.framework"]) == .electron)
        check("kind: Chrome from its frameworks", AppKind.of(frameworks: ["Google Chrome Framework.framework"]) == .chromium)
        check("kind: a native app", AppKind.of(frameworks: ["Sparkle.framework"]) == .other)
        check("kind: an app outside the application folders isn't looked into",
              AppKind.of(bundle: URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/Some.app")) == .unknown)
        check("kind: a path climbing out of /Applications isn't looked into",
              AppKind.of(bundle: URL(fileURLWithPath: "/Applications/../Users/Some.app")) == .unknown)

        if failures > 0 {
            print("\(failures) failure(s)")
            exit(1)
        }
        print("all passed")
    }

    @MainActor static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

/// Hands the answer from the asking thread back to the main thread.
final class AnswerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: FocusedTextAnswer?
    func set(_ value: FocusedTextAnswer) { lock.withLock { answer = value } }
    func get() -> FocusedTextAnswer? { lock.withLock { answer } }
}
