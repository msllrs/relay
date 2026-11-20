// Live check, not a harness: the running Relay Dev's panel must resize with its content when the
// main page changes height (the transcript streaming in while recording, chips added and removed,
// Copy Prompt's Copied! step), as production's popover does: the content stays hung from the
// window's top and the window's bottom edge stays with the content's, frame by frame. Build and
// launch Relay Dev (./build-app.sh, then open .build/"Relay Dev.app"), then run:
//   swiftc -O -swift-version 6 RelayTests/relay-dev-panel-resize-check.swift -o /tmp/rdpr-check \
//     && /tmp/rdpr-check [--reduce-motion] [cases...]
// Cases: transcript, chips, copy (all by default). Exits non-zero on failure. Needs Accessibility
// and Screen Recording for the terminal. `--reduce-motion` turns the system's Reduce Motion on in
// System Settings for the run and back off afterwards (it's left alone if it was already on).
// Launch Relay Dev with RELAY_POPOVER_REFERENCE=1 in its environment (`open --env ...`) to run the
// same cases against production's NSPopover holding the same content.
//
// Drives Relay Dev through its debug-only test hooks (AppState's `runTestHook`, posted as
// distributed notifications): a dictation simulated word by word, chips added and removed, the
// Copied! step with and without the clear, all through the state the real paths set and without the
// microphone, the clipboard or the histories. The stack is saved first and put back after each
// case. Opens the panel by pressing the status item through Accessibility (no pointer moves, no
// clicks), expanding a menu bar hider (Tuck) first, and closes it again at the end.
//
// What is measured: every frame the window server composites, streamed from ScreenCaptureKit (the
// panel's window alone, no shadow, at 1 point per pixel). The window's top and bottom come from its
// alpha; the content's position from matching what sits there at rest: the prompt pill (the top of
// the page) and the footer buttons (its bottom), whose rest frames Accessibility gives. For every
// change of height:
// (a) the pill never strays from where it rests below the window's top (beyond `Limit.slide`);
// (b) wherever the footer is drawn whole, it sits its rest margin above the window's bottom
//     (within `Limit.gap`): less is the footer cut off by a window lagging the content, more is
//     bare glass under it;
// (c) the window's top never moves, and its height never reverses mid-move.
// A footer on its way in or out (the page's content transition) is skipped: SwiftUI draws a view
// it's removing where it was laid out, fading, while the page shrinks from under it, so the window
// passes over it as production's popover does over the same content.
//
// Not named *-harness.swift, so Scripts/run-harnesses.sh leaves it out: it drives the user's real
// app and menu bar, which a harness run shouldn't. panel-resize-easing-harness covers the panel's
// part with stand-in content in a bare panel.
//
// The bug: a change of height SwiftUI didn't animate (a new line of the live transcript, a chip
// wrapping to a new row, the stack restored) was drawn at once, but the panel eased its window to it
// over 0.25s on a display link, so the footer hung up to 24pt below the window's bottom, cut off,
// and was uncovered as the window caught up; for a frame or two before the ease started the
// hosting view was still the old height and centred the taller content in it, so the whole page
// jumped up half the change (12pt for a line). With Reduce Motion on, the window waited out a
// 0.1s grace instead, the content centred and cut off at both ends meanwhile, then jumped.
// Production's popover takes the new height in the frame the content does. And removing the last
// chip ran on the chips' spring against the page's own ease: the page shrank faster than the scroll
// view inside it, which overflowed and was centred, so the header and pill rode up 24pt out of the
// top and back (in production's popover holding the same content too).
//
// Copy Prompt's Copied! step changes no height by itself; with the clear it shrinks on SwiftUI's
// own ease, which the panel already followed.

import AppKit
import ApplicationServices
import ScreenCaptureKit

enum Limit {
    /// How far the pill may stray from where it rests, in points.
    static let slide = 1.5
    /// How far the footer's margin above the window's bottom may stray from its rest value.
    static let gap = 2
    /// A footer matching worse than this (mean luminance difference) isn't drawn whole: it's fading
    /// in or out, or it's something else. Skipped (see (b)).
    static let wholeMatch = 1.5
    /// For a step that brings the footer in or takes it away: only the footer as it rests, before
    /// it starts to fade or once it has.
    static let restingMatch = 0.5
    /// The pill matched at an offset with an error under this is the pill moved, even though some
    /// of its look changed (a hover, a fade).
    static let movedMatch = 30.0
}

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

let arguments = CommandLine.arguments.dropFirst()
let withReduceMotion = arguments.contains("--reduce-motion")
/// Prints every frame of every step: the window's height, where the pill and footer were found.
let logFrames = arguments.contains("--log")
let requested = arguments.filter { !$0.hasPrefix("--") }
let cases = requested.isEmpty ? ["transcript", "chips", "copy"] : requested

guard AXIsProcessTrusted() else {
    print("FAIL  Accessibility isn't granted to this terminal")
    exit(1)
}
guard CGPreflightScreenCaptureAccess() else {
    print("FAIL  Screen Recording isn't granted to this terminal")
    exit(1)
}
guard let relay = NSRunningApplication.runningApplications(withBundleIdentifier: "com.msllrs.relay.dev").first else {
    print("FAIL  com.msllrs.relay.dev isn't running")
    exit(1)
}
let pid = relay.processIdentifier
nonisolated(unsafe) let app = AXUIElementCreateApplication(pid)

func hook(_ command: String) {
    DistributedNotificationCenter.default().postNotificationName(
        .init("com.msllrs.relay.dev.test-hook"), object: command, userInfo: nil, deliverImmediately: true)
}

/// The panel's (or reference popover's) frame from the window list.
func windowFrame() -> CGRect? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.lazy
        .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }
        .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        .first { $0.width > 300 && $0.width < 500 }
}

// MARK: Reduce Motion

/// System Settings' Reduce Motion switch (Accessibility > Motion), through Accessibility.
func reduceMotionSwitch() -> AXUIElement? {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Motion")!)
    for _ in 0..<20 {
        pump(0.3)
        guard let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first else { continue }
        let windows = attr(AXUIElementCreateApplication(settings.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
        if let toggle = windows.lazy.compactMap({ descendants(of: $0) { (attr($0, kAXIdentifierAttribute) as? String) == "AX_REDUCE_MOTION" }.first }).first {
            return toggle
        }
    }
    return nil
}

/// Sets Reduce Motion, returning whether it had to change. Waits for this process to see it too.
func setReduceMotion(_ on: Bool) -> Bool {
    guard let toggle = reduceMotionSwitch() else {
        print("FAIL  found System Settings' Reduce Motion switch")
        exit(1)
    }
    let wasOn = (attr(toggle, kAXValueAttribute) as? Int ?? 0) == 1
    if wasOn != on {
        AXUIElementPerformAction(toggle, kAXPressAction as CFString)
        for _ in 0..<50 where NSWorkspace.shared.accessibilityDisplayShouldReduceMotion != on { pump(0.1) }
    }
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.terminate()
    // System Settings quitting hands the front to another app, which can take a moment.
    pump(1.5)
    return wasOn != on
}

nonisolated(unsafe) var turnedReduceMotionOn = false

/// Ends the run, turning Reduce Motion back off if the run turned it on.
func finish(_ code: Int32) -> Never {
    if turnedReduceMotionOn { _ = setReduceMotion(false) }
    exit(code)
}

// MARK: Frames

struct Frame: Sendable {
    var time: Double
    /// The window's top and bottom, global points.
    var top: Int
    var bottom: Int
    /// Luminance of a band of columns across the content, every row of the capture.
    var band: [UInt8]
    var rows: Int
}

/// Columns sampled across the content (points from the content's left edge).
let bandColumns = Array(stride(from: 30, to: 340, by: 3))

/// Streams every frame the window server composites of the panel's window, the region below it.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Frame] = []
    private(set) var region = CGRect.zero
    private var contentX = 0
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "recorder")
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first, let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        let time = (info[.displayTime] as? UInt64).map { Double($0) * Double(timebase.numer) / Double(timebase.denom) / 1e9 } ?? CACurrentMediaTime()
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        // The window's extent down a column clear of its rounded corners.
        let probe = contentX + 44
        var top = -1, bottom = -1
        for y in 0..<height where base[y * stride + probe * 4 + 3] > 128 {
            if top < 0 { top = y }
            bottom = y
        }
        guard top >= 0 else { return }
        var band = [UInt8](repeating: 0, count: bandColumns.count * height)
        for y in 0..<height {
            for (i, column) in bandColumns.enumerated() where contentX + column < width {
                let p = base + y * stride + (contentX + column) * 4
                band[y * bandColumns.count + i] = UInt8((Int(p[2]) * 3 + Int(p[1]) * 6 + Int(p[0])) / 10)
            }
        }
        let frame = Frame(time: time, top: top + Int(region.minY), bottom: bottom + 1 + Int(region.minY), band: band, rows: height)
        lock.lock()
        frames.append(frame)
        lock.unlock()
    }

    func start(window: CGRect) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer > 0 && $0.frame.width > 300 }
        guard let display = content.displays.first(where: { $0.frame.intersects(window) }) else { return }
        let configuration = SCStreamConfiguration()
        region = CGRect(x: window.minX - 8, y: window.minY - 4, width: window.width + 16, height: display.frame.maxY - window.minY)
        configuration.sourceRect = region.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        configuration.width = Int(region.width)
        configuration.height = Int(region.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 240)
        configuration.queueDepth = 8
        configuration.ignoreShadowsDisplay = true
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // The content is 360pt wide, centred (a popover's window is wider than its content).
        contentX = 8 + Int((window.width - 360) / 2)
        let stream = SCStream(filter: SCContentFilter(display: display, including: windows), configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async { try? await stream?.stopCapture() }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        print("note  the capture stopped: \(error.localizedDescription)")
    }

    func take() -> [Frame] {
        lock.lock()
        defer { lock.unlock() }
        let taken = frames
        frames = []
        return taken.sorted { $0.time < $1.time }
    }
}

// MARK: Driving

func expandMenuBarHider() {
    guard let tuck = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Tuck" }),
          let item = statusItems(of: tuck.processIdentifier).first,
          (attr(item, kAXDescriptionAttribute) as? String) == "Show hidden items" else { return }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
    pump(0.6)
}

func pressStatusItem() {
    guard let item = statusItems(of: pid).first else { return }
    AXUIElementPerformAction(item, kAXPressAction as CFString)
}

/// The panel's window, focused or not (a popover's isn't always in the window list).
func panelWindow() -> AXUIElement? {
    let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    return windows.first { (frame(of: $0)?.width ?? 0) > 300 } ?? attr(app, kAXFocusedWindowAttribute).map { $0 as! AXUIElement }
}

func buttonFrame(_ matches: (String) -> Bool) -> CGRect? {
    guard let window = panelWindow() else { return nil }
    return descendants(of: window) { element in
        guard (attr(element, kAXRoleAttribute) as? String) == "AXButton" else { return false }
        return [kAXTitleAttribute, kAXDescriptionAttribute].contains { (attr(element, $0) as? String).map(matches) ?? false }
    }.first.flatMap(frame(of:))
}

/// A step of a case: the hook posted, and where the pill and footer rest just before it.
struct Mark {
    var time: Double
    var command: String
    var pill: CGRect?
    var footer: CGRect?
}

nonisolated(unsafe) var marks: [Mark] = []

func post(_ command: String, wait: TimeInterval) {
    let pill = buttonFrame { $0.contains("to start recording") || $0 == "Stop recording" }
    let footer = buttonFrame { $0 == "Copy Prompt" || $0 == "Copied!" }.flatMap { $0.height > 20 ? $0 : nil }
    marks.append(Mark(time: CACurrentMediaTime(), command: command, pill: pill, footer: footer))
    hook(command)
    pump(wait)
}

let words = """
    so the thing I keep noticing is that the panel grows a little late whenever a new line of the \
    transcript starts and then it catches up with a small jump which feels off next to the popover
    """.split(separator: " ")

func run(_ name: String) {
    post("save", wait: 0.1)
    switch name {
    case "transcript":
        post("clear", wait: 0.5)
        post("record-start", wait: 0.6)
        for word in words { post("record-word:\(word)", wait: 0.13) }
        post("record-stop", wait: 0.6)
    case "chips":
        post("clear", wait: 0.5)
        // Eight: the first chip brings the page's content in, the eighth wraps to a second row.
        for _ in 0..<8 { post("add-chip", wait: 0.55) }
        for _ in 0..<8 { post("remove-chip", wait: 0.55) }
    case "copy":
        post("seed-voice-note:Copy this prompt please, it has a couple of lines of text in it so the panel has some height to lose", wait: 0.5)
        post("copied", wait: 2)
        post("copied-clear", wait: 2.2)
    default:
        print("FAIL  unknown case \(name)")
        failures += 1
    }
    post("restore", wait: 0.4)
}

// MARK: Analysis

struct Match {
    var offset: Int
    var error: Double
}

/// Where `template` (rows of the band starting at `row`) best matches in `frame`, within `range`.
func locate(_ template: [UInt8], at row: Int, in frame: Frame, range: Int) -> Match {
    let columns = bandColumns.count, rows = template.count / columns
    var best = Match(offset: 0, error: .infinity)
    for offset in -range...range {
        let start = row + offset
        guard start >= 0, start + rows <= frame.rows else { continue }
        var sum = 0
        for r in 0..<rows {
            let a = (start + r) * columns, b = r * columns
            for i in 0..<columns { sum += abs(Int(frame.band[a + i]) - Int(template[b + i])) }
        }
        let error = Double(sum) / Double(rows * columns)
        if error < best.error { best = Match(offset: offset, error: error) }
    }
    return best
}

func template(of frame: Frame, rect: CGRect, region: CGRect) -> (rows: [UInt8], row: Int)? {
    let columns = bandColumns.count
    let row = Int(rect.minY - region.minY) - 2, rows = Int(rect.height) + 4
    guard row >= 0, row + rows <= frame.rows else { return nil }
    return (Array(frame.band[(row * columns)..<((row + rows) * columns)]), row)
}

/// Commands that set a case up or put things back, not changes the user sees.
func isSetup(_ command: String) -> Bool {
    ["save", "clear", "restore"].contains(command) || command.hasPrefix("seed-")
}

func analyse(_ name: String, frames: [Frame], region: CGRect) {
    var worstSlide = (offset: 0, step: ""), worstGap = (gap: 16, rest: 16, step: ""), reversals = 0, topDrift = 0
    var moves = 0, matchedFooterFrames = 0
    for (index, mark) in marks.enumerated() where !isSetup(mark.command) {
        let end = index + 1 < marks.count ? marks[index + 1].time : .infinity
        let segment = frames.filter { $0.time > mark.time && $0.time <= end }
        guard let rest = frames.last(where: { $0.time <= mark.time }), let last = segment.last ?? Optional(rest) else { continue }
        let from = rest.bottom - rest.top
        guard segment.contains(where: { $0.bottom - $0.top != from }) else { continue }
        moves += 1
        let step = "\(mark.command) (\(from) -> \(last.bottom - last.top)pt)"
        // The pill, as it rests before the step. It may move only to where it rests after (the
        // header folds away while recording), not past either.
        let next = index + 1 < marks.count ? marks[index + 1] : nil
        if let pill = mark.pill, let reference = template(of: rest, rect: pill, region: region) {
            let landing = next?.pill.map { Int(($0.minY - pill.minY).rounded()) } ?? 0
            for frame in segment {
                let match = locate(reference.rows, at: reference.row, in: frame, range: 60)
                guard match.error < Limit.movedMatch else { continue }
                let stray = match.offset < min(0, landing) ? match.offset - min(0, landing)
                    : match.offset > max(0, landing) ? match.offset - max(0, landing) : 0
                if abs(stray) > abs(worstSlide.offset) { worstSlide = (stray, step) }
            }
        }
        // The footer as it rests on the side of the step that has it: before the window starts to
        // move, or once the step has landed.
        let footerFrame: Frame?, footer: CGRect?
        if let resting = mark.footer {
            footer = resting
            // A change that comes a while after the step (the clear after Copied!) is matched
            // against the footer as it looks just before; otherwise, as it rests before the step.
            let beforeMove = segment.prefix { $0.bottom - $0.top == from }.last
            footerFrame = beforeMove.flatMap { $0.time - mark.time > 0.15 ? $0 : nil } ?? rest
        } else {
            footer = next?.footer
            footerFrame = last
        }
        if let footer, let footerFrame, let reference = template(of: footerFrame, rect: footer, region: region) {
            let restGap = footerFrame.bottom - Int(footer.maxY)
            let threshold = mark.footer != nil && next?.footer != nil ? Limit.wholeMatch : Limit.restingMatch
            for frame in segment {
                let match = locate(reference.rows, at: reference.row, in: frame, range: 300)
                guard match.error < threshold else { continue }
                matchedFooterFrames += 1
                let gap = frame.bottom - (Int(footer.maxY) + match.offset)
                if abs(gap - restGap) > abs(worstGap.gap - worstGap.rest) { worstGap = (gap, restGap, step) }
            }
        }
        if logFrames {
            print("--- \(step)")
            for frame in segment {
                var line = String(format: "  %6.1fms  h %4d", (frame.time - mark.time) * 1000, frame.bottom - frame.top)
                if let pill = mark.pill, let reference = template(of: rest, rect: pill, region: region) {
                    let match = locate(reference.rows, at: reference.row, in: frame, range: 60)
                    line += String(format: "  pill %+4d (%4.1f)", match.offset, match.error)
                }
                if let footer, let footerFrame, let reference = template(of: footerFrame, rect: footer, region: region) {
                    let match = locate(reference.rows, at: reference.row, in: frame, range: 300)
                    line += String(format: "  footer gap %4d (%4.1f)", frame.bottom - (Int(footer.maxY) + match.offset), match.error)
                }
                print(line)
            }
        }
        var previous = from, direction = 0
        for frame in segment {
            topDrift = max(topDrift, abs(frame.top - rest.top))
            let height = frame.bottom - frame.top, change = height - previous
            if change != 0 {
                if direction != 0, change.signum() != direction { reversals += 1 }
                direction = change.signum()
            }
            previous = height
        }
    }
    let label = withReduceMotion ? "\(name), Reduce Motion on" : name
    check(moves > 0, "\(label): the page changed height (\(moves) steps)")
    check(Double(abs(worstSlide.offset)) <= Limit.slide,
          "\(label): the content stays hung from the window's top (pill strays \(worstSlide.offset >= 0 ? "+" : "")\(worstSlide.offset)pt past where it rests\(worstSlide.step.isEmpty ? "" : ", at \(worstSlide.step)"))")
    check(abs(worstGap.gap - worstGap.rest) <= Limit.gap,
          "\(label): the window's bottom stays with the content's (footer \(worstGap.gap)pt above it, \(worstGap.rest)pt at rest\(worstGap.step.isEmpty ? "" : ", at \(worstGap.step)"); \(matchedFooterFrames) frames placed)")
    check(topDrift == 0, "\(label): the window's top stays put (moved \(topDrift)pt)")
    check(reversals == 0, "\(label): the height never reverses mid-step (\(reversals) reversals)")
}

// MARK: Run

turnedReduceMotionOn = withReduceMotion ? setReduceMotion(true) : false
if withReduceMotion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    print("FAIL  Reduce Motion is on")
    finish(1)
}

expandMenuBarHider()
var openedPanel = false
if windowFrame() == nil {
    pressStatusItem()
    pump(1.2)
    openedPanel = true
}
guard let window = windowFrame(), panelWindow() != nil else {
    print("FAIL  the status item opened the panel")
    finish(1)
}

func startRecorder(_ window: CGRect) -> Recorder {
    let recorder = Recorder()
    let started = DispatchSemaphore(value: 0)
    Task.detached {
        try? await recorder.start(window: window)
        started.signal()
    }
    while started.wait(timeout: .now()) == .timedOut { pump(0.01) }
    pump(0.3)
    return recorder
}

func stopRecorder(_ recorder: Recorder) {
    let stopped = DispatchSemaphore(value: 0)
    Task.detached {
        await recorder.stop()
        stopped.signal()
    }
    while stopped.wait(timeout: .now()) == .timedOut { pump(0.01) }
}

for name in cases {
    // A capture per case: a long-running one has been seen to stop delivering frames without a
    // word. A case that captured no frames at all is run again, once, on a fresh capture.
    var frames: [Frame] = [], region = CGRect.zero
    for _ in 0..<2 {
        if windowFrame() == nil {
            pressStatusItem()
            pump(1.2)
        }
        guard let window = windowFrame() else { break }
        let recorder = startRecorder(window)
        marks = []
        run(name)
        frames = recorder.take()
        region = recorder.region
        stopRecorder(recorder)
        if frames.count > 10 { break }
        print("note  \(name): the capture delivered \(frames.count) frames; running it again")
    }
    analyse(name, frames: frames, region: region)
}

if openedPanel {
    pressStatusItem()
    pump(0.4)
}
print(failures == 0 ? "All passed" : "\(failures) failure(s)")
finish(failures == 0 ? 0 : 1)
