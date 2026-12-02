import ApplicationServices
import Foundation

// Ported from Voiced's FocusedTextLocator, AppKind and AccessibilityWake
// (Voiced/Indicator/FocusedTextLocator.swift, VoicedKit/Presentation/{AppKind,AccessibilityWake}.swift),
// MIT License, Copyright (c) 2026 Eric Zakariasson. https://github.com/ericzakariasson/voiced

/// What came of asking an app where its text is being edited.
struct FocusedTextAnswer: Sendable {
    var geometry = FocusedTextGeometry()
    /// The accessibility result of asking for the focused element (0 for an answer); nil when
    /// it wasn't asked. Chromium and Electron apps answer "no value" while their tree is off.
    var focusResult: Int32?
}

/// Asks an app, through Accessibility, where its text is being edited, so the recording overlay
/// can sit next to the caret.
///
/// Privacy: only positions are read. Which element has the keyboard, where the selection starts
/// and how long it is (two numbers, needed to ask for its box), the box of that stretch of text
/// (or the text-marker equivalent web content uses), and the element's position and size; and,
/// when the app gives none of that, which window has the keyboard and its position and size. The
/// text itself is never asked for: no value, no selected text, no string for a range, no title.
/// Nothing is written to the other app: `AXUIElementSetMessagingTimeout` only sets how long
/// Relay waits. The answer places the overlay and is neither stored nor sent.
///
/// One read is made for its effect rather than its answer: `readApplicationRole`, which
/// switches on the accessibility tree of a Chromium or Electron app (see `AccessibilityWake`).
/// Setting `AXManualAccessibility` or `AXEnhancedUserInterface` would do the same, but those are
/// writes that tell the app a screen reader is present, and editors built on VS Code (Cursor
/// among them) then switch into their screen-reader mode, so Relay never sets them.
enum FocusedTextLocator {
    /// How long one question may take. The overlay shows as recording starts, and a busy app
    /// mustn't hold that up.
    static let timeout: Float = 0.1

    static func locate(pid: pid_t, primaryDisplayHeight: CGFloat) -> FocusedTextAnswer {
        var answer = FocusedTextAnswer()
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, timeout)
        let isAnswering = askAboutText(application, primaryDisplayHeight: primaryDisplayHeight, into: &answer)
        // An app that says nothing about its text can still say where its window is. One that
        // didn't answer in time, or may not be asked at all, isn't asked a second thing.
        if isAnswering, answer.geometry.insertionPoint == nil, answer.geometry.field == nil {
            answer.geometry.window = focusedWindowFrame(application, primaryDisplayHeight: primaryDisplayHeight)
        }
        return answer
    }

    /// Reads the role of the app's own accessibility object (which says "application" for every
    /// app) and throws the answer away. Chromium and Electron apps take the read as the sign of
    /// an assistive app other than VoiceOver and switch on a basic accessibility tree, after
    /// which they say where their text is. The tree doesn't stay on for the app's whole run:
    /// Chromium can switch it off again (see `AccessibilityWake`).
    ///
    /// Returns the accessibility result of the read, 0 for an answer.
    static func readApplicationRole(pid: pid_t) -> Int32 {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, timeout)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(application, kAXRoleAttribute as CFString, &role).rawValue
    }

    // MARK: - Questions

    /// The focused window, or the main one when the app names none as focused.
    private static func focusedWindowFrame(_ application: AXUIElement, primaryDisplayHeight: CGFloat) -> CGRect? {
        var windowValue: CFTypeRef?
        var result = AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &windowValue)
        if result != .success, result != .cannotComplete {
            result = AXUIElementCopyAttributeValue(application, kAXMainWindowAttribute as CFString, &windowValue)
        }
        guard result == .success, let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() else { return nil }
        let window = windowValue as! AXUIElement
        AXUIElementSetMessagingTimeout(window, timeout)
        return frame(of: window).map { FocusedTextGeometry.appKitRect(fromTopLeft: $0, primaryDisplayHeight: primaryDisplayHeight) }
    }

    /// Returns whether the app is answering: false when it may not be asked or took too long.
    private static func askAboutText(_ application: AXUIElement, primaryDisplayHeight: CGFloat, into answer: inout FocusedTextAnswer) -> Bool {
        var focused: CFTypeRef?
        let focusResult = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused)
        answer.focusResult = focusResult.rawValue
        guard focusResult == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return focusResult != .cannotComplete && focusResult != .apiDisabled
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, timeout)

        func screenRect(_ rect: CGRect) -> CGRect {
            FocusedTextGeometry.appKitRect(fromTopLeft: rect, primaryDisplayHeight: primaryDisplayHeight)
        }

        // Where the selection is, as a position and a length (never its text).
        var rangeValue: CFTypeRef?
        let rangeResult = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue)
        if rangeResult == .cannotComplete { return false }
        let selection = rangeResult == .success ? range(rangeValue) : nil

        /// The box of a stretch of text, when the app gives one that has a height.
        func box(location: Int, length: Int) -> CGRect? {
            var range = CFRange(location: location, length: length)
            guard location >= 0, let parameter = AXValueCreate(.cfRange, &range) else { return nil }
            var result: CFTypeRef?
            let boundsResult = AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &result
            )
            guard boundsResult == .success, let rect = rect(result), rect.height > 0 else { return nil }
            return rect
        }

        var isText = selection != nil
        if let selection {
            if selection.length > 0 {
                if let selected = box(location: selection.location, length: selection.length) {
                    answer.geometry.insertionPoint = .init(rect: screenRect(selected), mayBeOneLineUp: false)
                }
            } else if let next = box(location: selection.location, length: 1) {
                // The character after the caret is on its line, and starts where the caret is.
                let rect = CGRect(x: next.minX, y: next.minY, width: 0, height: next.height)
                answer.geometry.insertionPoint = .init(rect: screenRect(rect), mayBeOneLineUp: false)
            } else if let empty = box(location: selection.location, length: 0) {
                // At the end of the text there's no character after. The box of an empty stretch
                // is right across, but AppKit reports it one line higher than it is.
                answer.geometry.insertionPoint = .init(rect: screenRect(empty), mayBeOneLineUp: true)
            } else if let previous = box(location: selection.location - 1, length: 1) {
                // The character before ends where the caret is, unless it's a line break, which
                // sits at the end of the line above.
                let rect = CGRect(x: previous.maxX, y: previous.minY, width: 0, height: previous.height)
                answer.geometry.insertionPoint = .init(rect: screenRect(rect), mayBeOneLineUp: true)
            }
        }

        if answer.geometry.insertionPoint == nil {
            // Web content names its positions with opaque markers instead of numbers; the
            // marker range is passed straight back to ask for its box, never for its text.
            var markers: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markers) == .success, let markers {
                isText = true
                var result: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForTextMarkerRange" as CFString, markers, &result) == .success,
                   let rect = rect(result), rect.height > 0 {
                    let caret = insertionPoint(markerBox: rect, selectionLength: selection?.length)
                    answer.geometry.insertionPoint = .init(rect: screenRect(caret), mayBeOneLineUp: true)
                }
            }
        }

        // The element's frame, once it has shown itself to hold text. A button or a window has
        // the keyboard at times too, and the overlay has no business beside those.
        if isText, let frame = frame(of: element) {
            answer.geometry.field = screenRect(frame)
        }
        return true
    }

    /// The caret from web content's box for the selected marker range. A collapsed selection
    /// has no width, but Chromium can answer for it with a wide box: in Slack's empty composer,
    /// the whole 1492pt line. Centring on that put the overlay mid-box, away from the caret at
    /// its leading edge. A selection, or one of unknown length, keeps its box.
    static func insertionPoint(markerBox box: CGRect, selectionLength: Int?) -> CGRect {
        guard selectionLength == 0 else { return box }
        return CGRect(x: box.minX, y: box.minY, width: 0, height: box.height)
    }

    // MARK: - Unpacking

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let position = point(positionValue), let size = size(sizeValue) else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// The app's answer as a packed range, point, size or rectangle; nil when it sent something else.
    private static func packed(_ reference: CFTypeRef?, as type: AXValueType) -> AXValue? {
        guard let reference, CFGetTypeID(reference) == AXValueGetTypeID() else { return nil }
        let wrapped = reference as! AXValue
        return AXValueGetType(wrapped) == type ? wrapped : nil
    }

    private static func range(_ reference: CFTypeRef?) -> CFRange? {
        var range = CFRange()
        guard let wrapped = packed(reference, as: .cfRange), AXValueGetValue(wrapped, .cfRange, &range) else { return nil }
        return range
    }

    private static func rect(_ reference: CFTypeRef?) -> CGRect? {
        var rect = CGRect.zero
        guard let wrapped = packed(reference, as: .cgRect), AXValueGetValue(wrapped, .cgRect, &rect) else { return nil }
        return rect
    }

    private static func point(_ reference: CFTypeRef?) -> CGPoint? {
        var point = CGPoint.zero
        guard let wrapped = packed(reference, as: .cgPoint), AXValueGetValue(wrapped, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(_ reference: CFTypeRef?) -> CGSize? {
        var size = CGSize.zero
        guard let wrapped = packed(reference, as: .cgSize), AXValueGetValue(wrapped, .cgSize, &size) else { return nil }
        return size
    }
}

// MARK: - Switching on a Chromium or Electron app's accessibility

/// What an app is built on, as far as finding its text goes: Electron apps and Chromium browsers
/// give no position for their text until something has switched their accessibility on.
enum AppKind: String, Sendable {
    case electron
    case chromium
    case other
    /// Not looked at: the app isn't in a standard application folder.
    case unknown

    /// - Parameter frameworks: the names of the items in the app's `Contents/Frameworks`.
    static func of(frameworks: [String]) -> AppKind {
        if frameworks.contains("Electron Framework.framework") { return .electron }
        let isChromium = frameworks.contains { name in
            name == "Chromium Embedded Framework.framework" || chromiumBrowsers.contains { name == "\($0) Framework.framework" }
        }
        return isChromium ? .chromium : .other
    }

    /// The kind of the app at `bundle`. Only an app inside a standard application folder, reached
    /// without a symbolic link, is looked into: opening a bundle on the Desktop, in Documents or
    /// Downloads, or on a removable volume can make macOS ask whether Relay may access that place.
    static func of(bundle: URL?, homeDirectory: String = NSHomeDirectory()) -> AppKind {
        guard let bundle, bundle.isFileURL else { return .unknown }
        let path = bundle.standardizedFileURL.path
        guard let root = standardFolders(homeDirectory: homeDirectory).first(where: { path.hasPrefix($0 + "/") }) else {
            return .unknown
        }
        let files = FileManager.default
        var step = root
        for component in path.dropFirst(root.count).split(separator: "/").map(String.init) + ["Contents", "Frameworks"] {
            step += "/" + component
            if (try? files.attributesOfItem(atPath: step)[.type] as? FileAttributeType) == .typeSymbolicLink {
                return .unknown
            }
        }
        return of(frameworks: (try? files.contentsOfDirectory(atPath: step)) ?? [])
    }

    static func standardFolders(homeDirectory: String) -> [String] {
        ["/Applications", "/System/Applications", "/System/Library/CoreServices", homeDirectory + "/Applications"]
    }

    /// Browsers that name their Chromium framework after themselves.
    private static let chromiumBrowsers = [
        "Google Chrome", "Chromium", "Microsoft Edge", "Brave Browser", "Vivaldi", "Opera", "Arc",
    ]
}

/// When Relay makes the one read it makes for its effect on another app
/// (`FocusedTextLocator.readApplicationRole`): only for a Chromium or Electron app that said it
/// has no focused element. The tree is built after the read, so the answer that prompted it
/// stays empty; the app is asked again a few times while recording continues, and the overlay
/// moves to the text once an answer comes.
///
/// Not once per run of the app: Chromium switches the tree off again on its own. Slack (Electron
/// 45, Chrome 156) woken at the start of a run answered "no focused element" again minutes
/// later, and a recording that didn't make the read again found only its window. An app whose
/// tree is on answers for its focused element, so the read is never repeated while it's on.
enum AccessibilityWake {
    /// The accessibility result "no value", which such an app answers for its focused element
    /// while its tree is off.
    static let noFocusedElement: Int32 = -25212

    /// When the app is asked again after the read: closely at first, then left alone until the
    /// next recording. How long an app takes to build its tree is its own affair; this covers
    /// a second and a half.
    static let askAgainAfter: [Duration] = [150, 300, 500, 750, 1000, 1500].map { .milliseconds($0) }

    static func isCalledFor(kind: AppKind, focusResult: Int32?) -> Bool {
        (kind == .electron || kind == .chromium) && focusResult == noFocusedElement
    }
}
