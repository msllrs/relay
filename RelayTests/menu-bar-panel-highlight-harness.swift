// Standalone test harness: while the menu bar panel is open, its status item must show as pressed
// (the menu bar's highlight behind the icon), as it did under the popover, from the moment the
// panel opens to the moment it closes, whatever closes it. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ProgressiveBlurBackdrop.swift \
//       RelayTests/menu-bar-panel-highlight-harness.swift > /tmp/mbph-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/mbph-test.swift -o /tmp/mbph-test \
//     && /tmp/mbph-test
// Exits non-zero on failure. Needs nothing granted: it reads the status item's own state rather
// than the screen (a bare harness's item is often never placed on screen, see
// menu-bar-panel-activation-harness.swift).
//
// The bug: the icon showed nothing while the panel was open. On macOS 27 MenuBarAgent draws the
// status item, and the button's `state = .on` (with `.changeBackgroundCellMask`, which drew the
// pressed look in-process before) no longer reaches the screen, nor does `highlight(true)`. What
// the menu bar highlights is an item presenting content: NSPopover tells its status item with
// `-[NSStatusItem _willPresentContent:cancellationHandler:]` as it shows and
// `-_didPresentContent:` as it closes, which makes AppKit request a menu bar navigation session for
// the item (`requesting begin navigation` in the unified log) and end it. The panel told it nothing.
// So the check is the state that request comes from, `_isPresentingContent`: set by the time
// `show(below:)` returns (no frame of an open panel under a plain icon), held while the icon's image
// changes, and cleared by every close.

import AppKit
import SwiftUI

struct HarnessContent: View {
    var body: some View {
        Text("Highlight harness")
            .padding(20)
            .frame(width: PanelStyle.width)
    }
}

@main
struct Harness {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS \(name)" : "FAIL \(name) \(detail)")
            if !ok { failures += 1 }
        }
        func spin(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else { print("FAIL no status button"); exit(1) }
        let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        image?.isTemplate = true
        button.image = image

        let presentingKey = "_isPresentingContent"
        guard item.responds(to: NSSelectorFromString(presentingKey)) else {
            // Before macOS 27 the status bar draws in-process, and RelayApp's `state = .on` shows it.
            print("SKIP this macOS's status items don't present content (no \(presentingKey))")
            exit(0)
        }
        func presenting() -> Bool { (item.value(forKey: presentingKey) as? Bool) ?? false }

        let controller = MenuBarPanelController(content: HarnessContent())
        // Pinned, so a click or an app switch of the user's while it runs can't close the panel
        // under a check; each round closes it itself, for each reason.
        controller.isPinned = { true }
        var presentingAtDidShow: Bool?
        controller.onDidShow = { presentingAtDidShow = presenting() }
        var closes: [MenuBarPanelController.CloseReason] = []
        controller.onDidClose = { closes.append($0) }

        check("closed: the item isn't presenting", !presenting())

        let rounds: [(String, MenuBarPanelController.CloseReason)] = [
            ("requested", .requested), ("clicked outside", .clickedOutside), ("deactivated", .appDeactivated),
        ]
        for (round, reason) in rounds {
            presentingAtDidShow = nil
            closes = []
            controller.show(below: button)
            // No turn of the run loop in between: the first frame of the open panel has the highlight.
            check("\(round): presenting as show(below:) returns", controller.isShown && presenting(),
                  "shown \(controller.isShown)")
            check("\(round): presenting by the time onDidShow runs", presentingAtDidShow == true)
            spin(0.3)
            check("\(round): still presenting while open", presenting(), "shown \(controller.isShown)")

            // updateIcon() swapping the image (recording, the capture badge) keeps the highlight.
            let badge = NSImage(systemSymbolName: "waveform.badge.plus", accessibilityDescription: nil)
            button.image = badge
            spin(0.2)
            check("\(round): still presenting after the icon changes", presenting(),
                  "shown \(controller.isShown), closed with \(closes)")
            button.image = image

            // A second show (a drop on the icon while open, a Dock click) doesn't present twice.
            controller.show(below: button)
            controller.close(reason)
            check("\(round): not presenting as close returns", !controller.isShown && !presenting(),
                  "shown \(controller.isShown), closed with \(closes)")
            spin(0.3)
            check("\(round): still not presenting after closing", !presenting())
        }

        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
