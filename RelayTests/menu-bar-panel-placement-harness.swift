// Standalone test harness for MenuBarPanelPlacement (XCTest needs Xcode, which this
// machine doesn't have). Run with:
//   cat Relay/MenuBarPanelPlacement.swift RelayTests/menu-bar-panel-placement-harness.swift > /tmp/mbpp-test.swift && swift /tmp/mbpp-test.swift
// Exits non-zero on failure.
//
// The panel replaced an NSPopover, which AppKit placed for us. It must hang under the status
// item without an arrow, never run off the screen the item is on, and grow downward only.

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

let metrics = MenuBarPanelPlacement.Metrics(width: 360, menuBarGap: 6, screenMargin: 12)
// A 1440×900 screen with a 24pt menu bar and a Dock at the bottom (screen coords, y up).
let visible = CGRect(x: 0, y: 70, width: 1440, height: 806) // maxY 876 = 900 - 24
func item(atX x: CGFloat) -> CGRect { CGRect(x: x, y: 876, width: 24, height: 24) }

// MARK: Under the status item

do {
    let anchor = item(atX: 1000)
    let f = MenuBarPanelPlacement.frame(contentHeight: 400, anchor: anchor, visibleFrame: visible, metrics: metrics)
    check("centred on the status item", f.midX == anchor.midX, "\(f)")
    check("top sits the gap below the menu bar", f.maxY == 876 - 6, "\(f)")
    check("width is the panel width", f.width == 360)
    check("height is the content height", f.height == 400)
}

// MARK: Growing keeps the top fixed

do {
    let anchor = item(atX: 1000)
    let short = MenuBarPanelPlacement.frame(contentHeight: 200, anchor: anchor, visibleFrame: visible, metrics: metrics)
    let tall = MenuBarPanelPlacement.frame(contentHeight: 520, anchor: anchor, visibleFrame: visible, metrics: metrics)
    check("a taller page keeps the same top", short.maxY == tall.maxY)
    check("a taller page grows downward", tall.minY < short.minY)
    check("x doesn't move between pages", short.minX == tall.minX)
}

// MARK: Horizontal clamping

do {
    let right = MenuBarPanelPlacement.frame(contentHeight: 300, anchor: item(atX: 1410), visibleFrame: visible, metrics: metrics)
    check("an item at the right edge keeps the panel on screen", right.maxX == visible.maxX - 12, "\(right)")
    let left = MenuBarPanelPlacement.frame(contentHeight: 300, anchor: item(atX: 4), visibleFrame: visible, metrics: metrics)
    check("an item at the left edge keeps the panel on screen", left.minX == visible.minX + 12, "\(left)")
}

// MARK: Vertical clamping

do {
    let f = MenuBarPanelPlacement.frame(contentHeight: 5000, anchor: item(atX: 1000), visibleFrame: visible, metrics: metrics)
    check("a huge page is cut to the visible frame", f.minY == visible.minY + 12, "\(f)")
    check("a huge page still hangs from the menu bar", f.maxY == 876 - 6)
}

// MARK: Second screen

do {
    // A screen to the left of the main one, its own menu bar at the top.
    let side = CGRect(x: -1920, y: 0, width: 1920, height: 1056) // maxY 1056 = 1080 - 24
    let anchor = CGRect(x: -100, y: 1056, width: 24, height: 24)
    let f = MenuBarPanelPlacement.frame(contentHeight: 300, anchor: anchor, visibleFrame: side, metrics: metrics)
    check("placed on the status item's screen", side.contains(f), "\(f)")
    check("clamped to that screen's right edge", f.maxX == side.maxX - 12, "\(f)")
    check("hangs from that screen's menu bar", f.maxY == 1056 - 6)
}

// MARK: Menu bar auto-hide

do {
    // Auto-hidden menu bar: the visible frame reaches the top of the screen, but the status
    // item shows below it while the menu bar is revealed.
    let full = CGRect(x: 0, y: 70, width: 1440, height: 830) // maxY 900
    let shown = MenuBarPanelPlacement.frame(contentHeight: 300, anchor: item(atX: 1000), visibleFrame: full, metrics: metrics)
    check("under a revealed auto-hide menu bar", shown.maxY == 876 - 6, "\(shown)")
    // Menu bar hidden (e.g. opened from the Dock): the item sits above the screen.
    let hidden = MenuBarPanelPlacement.frame(contentHeight: 300, anchor: CGRect(x: 1000, y: 900, width: 24, height: 24), visibleFrame: full, metrics: metrics)
    check("at the top of the screen with the menu bar hidden", hidden.maxY == 900 - 6, "\(hidden)")
}

// MARK: No status item

do {
    let f = MenuBarPanelPlacement.frame(contentHeight: 300, anchor: nil, visibleFrame: visible, metrics: metrics)
    check("centred at the top without an anchor", f.midX == visible.midX && f.maxY == visible.maxY - 6, "\(f)")
}

// MARK: Pixel alignment

do {
    let f = MenuBarPanelPlacement.frame(contentHeight: 300.4, anchor: CGRect(x: 1000.25, y: 876, width: 24, height: 24), visibleFrame: visible, metrics: metrics)
    check("origin on whole points", f.minX == f.minX.rounded() && f.minY == f.minY.rounded(), "\(f)")
    check("height rounds up so content isn't cut", f.height == 301)
}

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All passed")
