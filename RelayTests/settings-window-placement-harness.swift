// Standalone test harness for SettingsWindowPlacement, where the Settings window opens. Run with:
//   cat Relay/SettingsWindowPlacement.swift RelayTests/settings-window-placement-harness.swift \
//       > /tmp/swp-test.swift && swift /tmp/swp-test.swift
// Exits non-zero on failure.
//
// What has to hold: with nothing saved, Settings opens at its default size, centred, no taller than
// the screen's visible frame; a frame you left it at opens where you left it, its top where its top
// was, but always at the window's own size, as Lilt's, which you can't resize: a taller one saved
// (an older build's, or a window manager's) doesn't come back; one that would poke out of the
// visible frame comes back inside it; one on a screen that's gone opens centred instead.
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

// Where you left it, at the window's size: its top where your frame's top was.
let left = CGRect(x: 300, y: 200, width: 665, height: 666)
check("a frame you left opens as you left it", opening(left) == left, "\(String(describing: opening(left)))")
let tall = CGRect(x: 457, y: 8, width: 665, height: 1113)
check("a taller frame saved before opens at the window's size, its top kept",
      opening(tall) == CGRect(x: 457, y: tall.maxY - 666, width: 665, height: 666), "\(String(describing: opening(tall)))")
check("a shorter one too",
      opening(CGRect(x: 300, y: 400, width: 665, height: 400)) == CGRect(x: 300, y: 800 - 666, width: 665, height: 666),
      "\(String(describing: opening(CGRect(x: 300, y: 400, width: 665, height: 400))))")
check("the width is always the window's own",
      opening(CGRect(x: 300, y: 200, width: 900, height: 700))?.width == size.width)

// Taller than the visible frame, or poking out of it.
let tooTall = CGRect(x: 400, y: 0, width: 665, height: 2000)
check("a frame taller than the visible frame opens at the window's size inside it",
      opening(tooTall).map { $0.size == size && visible.contains($0) } ?? false, "\(String(describing: opening(tooTall)))")
let pokingAbove = CGRect(x: 400, y: 600, width: 665, height: 666)
check("a frame whose top is above the visible frame comes down under it",
      opening(pokingAbove) == CGRect(x: 400, y: visible.maxY - 666, width: 665, height: 666),
      "\(String(describing: opening(pokingAbove)))")
let offRight = CGRect(x: 1600, y: 200, width: 665, height: 666)
check("a frame partly off the visible frame comes back inside it",
      opening(offRight).map { visible.contains($0) && $0.size == size } ?? false, "\(String(describing: opening(offRight)))")
let below = CGRect(x: 300, y: -300, width: 665, height: 666)
check("a frame hanging below the visible frame comes up into it",
      opening(below).map { visible.contains($0) && $0.size == size } ?? false, "\(String(describing: opening(below)))")
let gone = CGRect(x: 2400, y: 100, width: 665, height: 666)
check("a frame on a screen that's gone opens centred", opening(gone) == nil)

// A screen shorter than the window: as tall as it, never shorter than the least.
let short = CGRect(x: 0, y: 0, width: 1280, height: 620)
check("on a short screen it opens as tall as its visible frame",
      opening(CGRect(x: 100, y: 0, width: 665, height: 666), visible: short)?.height == 620)

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
if failures > 0 { exit(1) }
