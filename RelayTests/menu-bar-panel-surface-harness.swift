// Standalone test harness for the menu bar panel's surface and sizing (XCTest needs Xcode,
// which this machine doesn't have). Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ProgressiveBlurBackdrop.swift \
//       RelayTests/menu-bar-panel-surface-harness.swift > /tmp/mbps-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/mbps-test.swift -o /tmp/mbps-test && /tmp/mbps-test
// Exits non-zero on failure. Orders a window in far off screen, as Lilt's tests do.
//
// What the panel relies on that AppKit and SwiftUI don't promise:
// - the private window corner setter and the backdrop classes exist on this OS (without them
//   the panel falls back, which these checks would flag as a change in the look);
// - the window follows the content's height, which needs SwiftUI to report a change on its
//   own (an NSHostingView placed by autoresizing never invalidates its intrinsic size);
// - the measured height is the content's, even while the hosting view is pinned taller than
//   it during a shrink, and fresh when the content is reattached on show.

import AppKit
import SwiftUI

final class Model: ObservableObject { @Published var tall = false }

struct Probe: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(spacing: 0) {
            Color.red.frame(height: 120)
            if model.tall { Color.blue.frame(height: 200) }
        }
        .frame(width: PanelStyle.width)
    }
}

@main
struct Harness {
    @MainActor static func main() {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS \(name)" : "FAIL \(name) \(detail)")
            if !ok { failures += 1 }
        }

        let panel = MenuBarPanel()
        check("the private corner setter takes the panel radius", panel.applyCornerRadius(PanelStyle.cornerRadius) == PanelStyle.cornerRadius)
        let surface = PanelSurfaceView(cornerRadius: PanelStyle.cornerRadius)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            check("Reduce Transparency mounts the material", !surface.isGlass && surface.subviews.first is NSVisualEffectView)
        } else {
            check("the glass surface is mounted", surface.isGlass && surface.subviews.first is NSGlassEffectView, "\(surface.subviews)")
        }
        check("the backdrop blur is available", ProgressiveBlurBackdrop.isAvailable)

        let model = Model()
        let geometry = PanelGeometry()
        let hosting = NSHostingView(rootView: MenuBarPanelRoot(geometry: geometry, content: AnyView(Probe(model: model))))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.safeAreaRegions = []
        var reports = 0
        geometry.onContentHeightChange = { _ in reports += 1 }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: PanelStyle.width, height: 600))
        panel.contentView = container
        panel.setFrame(NSRect(x: -10_000, y: -10_000, width: PanelStyle.width, height: 600), display: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        container.addSubview(hosting)
        hosting.frame = container.bounds
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        check("the ideal height, in a taller hosting view", hosting.intrinsicContentSize.height == 120, "\(hosting.intrinsicContentSize)")
        let before = reports
        model.tall = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("a height change is reported without anyone asking", reports > before, "\(reports)")
        check("the new height is measured", hosting.intrinsicContentSize.height == 320, "\(hosting.intrinsicContentSize)")

        // Closed, changed while closed, opened again: what show() measures.
        hosting.removeFromSuperview()
        model.tall = false
        container.addSubview(hosting)
        hosting.layoutSubtreeIfNeeded()
        check("a fresh height on reattach", hosting.intrinsicContentSize.height == 120, "\(hosting.intrinsicContentSize)")

        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
