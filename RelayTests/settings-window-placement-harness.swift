// Standalone test harness for SettingsWindowPlacement, where the Settings window opens. Run with:
//   cat Relay/SettingsWindowPlacement.swift RelayTests/settings-window-placement-harness.swift \
//       > /tmp/swp-test.swift && swift /tmp/swp-test.swift
// Exits non-zero on failure.
//
// What has to hold: with nothing saved, Settings opens at its default size, centred, no taller than
// the screen's visible frame; a frame you left it at opens as you left it, at your height, however
// tall, while it fits; one taller than the visible frame (left on a taller display, or a window
// manager's) opens no taller than it, its top kept on screen, and never shorter than the window's
// least; one partly off the visible frame comes back inside it; one on a screen that's gone opens
// centred instead. The width is always the window's own.
//
// The bug (relay-dev-settings-window-check.swift): AppKit's autosave kept whatever frame the window
// last had, a tiling window manager's screen-tall one included, and Settings opened at it every
// time after.

import CoreGraphics

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print(ok ? "PASS  \(name)" : "FAIL  \(name)\(detail().isEmpty ? "" : ": \(detail())")")
    if !ok { failures += 1 }
}

// A 1800 × 1169 display under a 39-point menu bar, as on the machine the bug was found on.
let visible = CGRect(x: 0, y: 0, width: 1800, height: 1130)
let size = CGSize(width: 665, height: 666)
let least: CGFloat = 600

func opening(_ saved: CGRect?, visible: CGRect = visible) -> CGRect? {
    SettingsWindowPlacement.opening(saved: saved, size: size, least: least, visible: visible)
}

// Nothing saved: centred, at the default size.
check("nothing saved opens centred", opening(nil) == nil)
check("the default size fits a tall enough screen",
      SettingsWindowPlacement.size(size, least: least, visible: visible) == size)
check("the default size is no taller than a short screen's visible frame",
      SettingsWindowPlacement.size(size, least: least, visible: CGRect(x: 0, y: 0, width: 1280, height: 620)).height == 620)
check("nor shorter than the window's least",
      SettingsWindowPlacement.size(size, least: least, visible: CGRect(x: 0, y: 0, width: 1280, height: 500)).height == least)

// Where you left it, at the height you chose.
let left = CGRect(x: 300, y: 200, width: 665, height: 800)
check("a frame you left opens as you left it", opening(left) == left, "\(String(describing: opening(left)))")
let tallButFits = CGRect(x: 457, y: 8, width: 665, height: 1113)
check("a tall frame that fits is yours to keep", opening(tallButFits) == tallButFits)

// Taller than the visible frame.
let tooTall = CGRect(x: 400, y: 0, width: 665, height: 2000)
let clamped = opening(tooTall)
check("a frame taller than the visible frame opens no taller than it",
      clamped.map { $0.height == visible.height && visible.contains($0) } ?? false, "\(String(describing: clamped))")
let pokingAbove = CGRect(x: 400, y: 600, width: 665, height: 900)
check("a frame whose top is above the visible frame comes down under it, at its height",
      opening(pokingAbove) == CGRect(x: 400, y: visible.maxY - 900, width: 665, height: 900),
      "\(String(describing: opening(pokingAbove)))")

// Shorter than the least, or the wrong width (an older build's).
check("a frame shorter than the least opens at the least",
      opening(CGRect(x: 300, y: 200, width: 665, height: 400))?.height == least)
check("the width is always the window's own",
      opening(CGRect(x: 300, y: 200, width: 900, height: 700))?.width == size.width)

// Off the screen.
let offRight = CGRect(x: 1600, y: 200, width: 665, height: 700)
check("a frame partly off the visible frame comes back inside it",
      opening(offRight).map { visible.contains($0) && $0.height == 700 } ?? false, "\(String(describing: opening(offRight)))")
let below = CGRect(x: 300, y: -300, width: 665, height: 700)
check("a frame hanging below the visible frame comes up into it",
      opening(below).map { visible.contains($0) && $0.height == 700 } ?? false, "\(String(describing: opening(below)))")
let gone = CGRect(x: 2400, y: 100, width: 665, height: 700)
check("a frame on a screen that's gone opens centred", opening(gone) == nil)

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
if failures > 0 { exit(1) }
