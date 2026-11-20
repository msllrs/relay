// Standalone test harness for RecordingOverlayPlacement (XCTest needs Xcode, which this
// machine doesn't have). Run with:
//   cat Relay/RecordingOverlayPlacement.swift RelayTests/recording-overlay-placement-harness.swift > /tmp/rop-test.swift && swift /tmp/rop-test.swift
// Exits non-zero on failure.
//
// Next to Text puts the recording overlay below the caret's line (above when there's no room),
// centred on the caret but inside the field's left and right edges, on the screen the caret is
// on; and falls back field → window → status item when the app gives less.

import CoreGraphics
import Foundation

var failures = 0
func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition {
        print("PASS \(name)")
    } else {
        print("FAIL \(name) \(detail())")
        failures += 1
    }
}

// The values Relay passes from PanelStyle.RecordingOverlay.
let metrics = RecordingOverlayPlacement.Metrics(size: 36, textGap: 6, screenMargin: 12, fieldSlack: 4, tallestSmallField: 120)
// A 1440×900 primary screen with a 24pt menu bar and a 70pt Dock (AppKit coords, y up), and a
// second 1920×1080 screen to its right, without a menu bar or Dock.
let main = RecordingOverlayPlacement.Display(
    frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
    visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 806)
)
let side = RecordingOverlayPlacement.Display(
    frame: CGRect(x: 1440, y: -100, width: 1920, height: 1080),
    visibleFrame: CGRect(x: 1440, y: -100, width: 1920, height: 1080)
)
let displays = [main, side]

func caret(_ x: CGFloat, _ y: CGFloat, height: CGFloat = 17, oneLineUp: Bool = false) -> FocusedTextGeometry.InsertionPoint {
    .init(rect: CGRect(x: x, y: y, width: 0, height: height), mayBeOneLineUp: oneLineUp)
}
func place(_ geometry: FocusedTextGeometry?) -> RecordingOverlayPlacement.Placement {
    RecordingOverlayPlacement.place(geometry: geometry, displays: displays, metrics: metrics)
}
func describe(_ p: RecordingOverlayPlacement.Placement) -> String {
    "\(p.source.rawValue) \(p.frame.map { "\($0)" } ?? "-") above=\(p.isAbove)"
}

let field = CGRect(x: 200, y: 400, width: 600, height: 200)

// MARK: Below / above the caret

do {
    let p = place(FocusedTextGeometry(insertionPoint: caret(500, 500), field: field))
    check("caret: placed by the caret", p.source == .insertionPoint, describe(p))
    check("caret: circle's top is the text gap below the line", p.frame?.maxY == 500 - 6, describe(p))
    check("caret: centred on the caret", p.frame?.midX == 500, describe(p))
    check("caret: grows down from its top", p.isAbove == false)
}
do {
    // A caret whose box may be the line above leaves room for one more line.
    let p = place(FocusedTextGeometry(insertionPoint: caret(500, 500, oneLineUp: true), field: field))
    check("one line up: a line further down", p.frame?.maxY == 500 - 17 - 6, describe(p))
}
do {
    // Line just above the Dock: no room below, so above the line.
    let low = CGRect(x: 200, y: 75, width: 600, height: 40)
    let p = place(FocusedTextGeometry(insertionPoint: caret(500, 90), field: low))
    check("no room below: above the line", p.source == .insertionPoint && p.frame?.minY == 90 + 17 + 6 && p.isAbove, describe(p))
}

// MARK: Sideways: inside the field, then inside the screen

do {
    // At the start of an empty chat box the circle would hang over the box's left edge.
    let p = place(FocusedTextGeometry(insertionPoint: caret(202, 500), field: field))
    check("field's left edge: moved right to stay inside the field", p.frame?.minX == field.minX, describe(p))
    let q = place(FocusedTextGeometry(insertionPoint: caret(799, 500), field: field))
    check("field's right edge: moved left to stay inside the field", q.frame?.maxX == field.maxX, describe(q))
    let narrow = CGRect(x: 300, y: 400, width: 20, height: 30)
    let r = place(FocusedTextGeometry(insertionPoint: caret(305, 410), field: narrow))
    check("field narrower than the circle: centred on the field", r.frame?.midX == narrow.midX, describe(r))
}
do {
    // A caret at the screen's left edge, no field: kept a margin inside the visible frame.
    let p = place(FocusedTextGeometry(insertionPoint: caret(2, 500)))
    check("screen's left edge: kept inside the visible frame", p.frame?.minX == main.visibleFrame.minX + 12, describe(p))
}

// MARK: Multiple displays

do {
    // A caret on the second screen, near its right edge, below the primary screen's bottom.
    let p = place(FocusedTextGeometry(insertionPoint: caret(3355, -60)))
    check("second screen: placed there", p.source == .insertionPoint, describe(p))
    if let f = p.frame {
        check("second screen: inside its visible frame", side.visibleFrame.insetBy(dx: 12, dy: 12).contains(f), describe(p))
        check("second screen: clamped off its right edge", f.maxX == side.visibleFrame.maxX - 12, describe(p))
        check("second screen: no room below, so above", p.isAbove && f.minY == -60 + 17 + 6, describe(p))
    }
    let off = place(FocusedTextGeometry(insertionPoint: caret(-500, 500)))
    check("caret off every screen: not by the caret", off.source == .statusItem, describe(off))
}

// MARK: Rejected carets

do {
    let scrolledAway = place(FocusedTextGeometry(insertionPoint: caret(500, 300), field: field))
    check("caret outside its field: by the field instead", scrolledAway.source == .field, describe(scrolledAway))
    let flat = place(FocusedTextGeometry(insertionPoint: caret(500, 500, height: 0), field: field))
    check("zero-height caret: by the field instead", flat.source == .field, describe(flat))
    let tall = place(FocusedTextGeometry(insertionPoint: .init(rect: CGRect(x: 300, y: 100, width: 400, height: 600), mayBeOneLineUp: false)))
    check("a selection half the screen tall: not by it", tall.source != .insertionPoint, describe(tall))
    let nan = place(FocusedTextGeometry(insertionPoint: caret(.nan, 500)))
    check("non-finite caret: not by it", nan.source != .insertionPoint, describe(nan))
}

// MARK: Fallback chain

do {
    let p = place(FocusedTextGeometry(field: field))
    check("field only: below the field", p.source == .field && p.frame?.maxY == field.minY - 6, describe(p))
    check("field only: centred on it", p.frame?.midX == field.midX, describe(p))

    // A small field at the bottom of the screen: above it.
    let chat = CGRect(x: 200, y: 75, width: 600, height: 40)
    let q = place(FocusedTextGeometry(field: chat))
    check("small field at the bottom: above it", q.source == .field && q.frame?.minY == chat.maxY + 6 && q.isAbove, describe(q))

    // A document filling the screen: along the bottom of what shows of it.
    let document = CGRect(x: 0, y: 70, width: 1440, height: 806)
    let r = place(FocusedTextGeometry(field: document))
    check("full-screen field: inside along its bottom", r.source == .field && r.frame?.minY == 70 + 12, describe(r))

    let window = CGRect(x: 100, y: 200, width: 800, height: 500)
    let w = place(FocusedTextGeometry(window: window))
    check("window only: inside its bottom centre", w.source == .window && w.frame?.minY == 200 + 12 && w.frame?.midX == window.midX, describe(w))

    // A window mostly on the second screen goes to that screen.
    let straddling = CGRect(x: 1340, y: 200, width: 900, height: 500)
    let s = place(FocusedTextGeometry(window: straddling))
    check("window across screens: on the one showing most of it", s.frame.map { side.visibleFrame.contains($0) } == true, describe(s))

    let tiny = place(FocusedTextGeometry(window: CGRect(x: 100, y: 200, width: 30, height: 30)))
    check("window too small for the circle: status item", tiny.source == .statusItem, describe(tiny))
    check("nothing given: status item", place(FocusedTextGeometry()).source == .statusItem)
    check("no answer: status item", place(nil).source == .statusItem)
}

// MARK: Moving once a late answer arrives

check("moves from the window to the caret", RecordingOverlayPlacement.isWorthMoving(from: .window, to: .insertionPoint))
check("moves from the status item to the field", RecordingOverlayPlacement.isWorthMoving(from: .statusItem, to: .field))
check("never moves off the caret", !RecordingOverlayPlacement.isWorthMoving(from: .insertionPoint, to: .field))
check("never moves to a stand-in", !RecordingOverlayPlacement.isWorthMoving(from: .statusItem, to: .window))

// MARK: Coordinates

check("AX top-left rect → AppKit bottom-left",
      FocusedTextGeometry.appKitRect(fromTopLeft: CGRect(x: 10, y: 100, width: 50, height: 20), primaryDisplayHeight: 900)
        == CGRect(x: 10, y: 780, width: 50, height: 20))

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("all passed")
