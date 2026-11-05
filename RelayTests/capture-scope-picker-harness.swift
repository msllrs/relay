// Standalone test harness: the Capture scope picker must fit its settings
// row. Run with:
//   cat Relay/Services/CaptureScope.swift RelayTests/capture-scope-picker-harness.swift > /tmp/csp-test.swift && swiftc -parse-as-library /tmp/csp-test.swift -o /tmp/csp-test && /tmp/csp-test
// Exits non-zero on failure.
//
// The bug: adding the Window scope made the segmented picker wider than
// the row, and SwiftUI squeezed the "Capture" label into a one-letter
// column. This lays the row out the way SettingsRow does, at the row's real
// width, and checks the label keeps its one-line width.

import AppKit
import SwiftUI

/// Popover width (MenuBarPopover) minus the settings page's 16pt horizontal
/// padding on each side.
let rowWidth: CGFloat = 360 - 16 * 2

/// Mirrors SettingsRow's layout: label, spacer, control.
struct CaptureRow: View {
    @State var scope: CaptureScope = .crop
    var body: some View {
        HStack(spacing: 4) {
            Text("Capture")
                .font(.system(size: 12))
                .fixedSize()
                .background(GeometryReader { geo in
                    Color.clear.onAppear { measuredLabel = geo.size }
                })
            Spacer()
            Picker("Capture", selection: $scope) {
                ForEach(CaptureScope.allCases) { scope in
                    Text(scope.label).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

nonisolated(unsafe) var measuredLabel: CGSize = .zero
nonisolated(unsafe) var naturalLabel: CGSize = .zero

@main
struct Harness {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            var failures = 0
            func check(_ name: String, _ ok: Bool, _ detail: String) {
                print(ok ? "PASS \(name)" : "FAIL \(name): \(detail)")
                if !ok { failures += 1 }
            }

            // Measure the unconstrained label the same way as the row's label
            // (GeometryReader, laid out in a window). fittingSize rounds up to
            // whole points, so a 45.5pt label would never reach its 46pt
            // fittingSize even with nothing squeezing it.
            let naturalHost = NSHostingView(rootView: Text("Capture")
                .font(.system(size: 12))
                .fixedSize()
                .background(GeometryReader { geo in
                    Color.clear.onAppear { naturalLabel = geo.size }
                }))
            let naturalWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: rowWidth, height: 40),
                                         styleMask: .borderless, backing: .buffered, defer: false)
            naturalWindow.contentView = naturalHost
            naturalHost.frame = NSRect(x: 0, y: 0, width: rowWidth, height: 40)
            naturalHost.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let natural = naturalLabel

            let host = NSHostingView(rootView: CaptureRow())
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: rowWidth, height: 40),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: rowWidth, height: 40)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            check("label keeps its full width", measuredLabel.width >= natural.width,
                  "label squeezed to \(measuredLabel.width)pt of \(natural.width)pt")
            check("label stays on one line", measuredLabel.height <= natural.height,
                  "label wrapped to \(measuredLabel.height)pt tall (one line is \(natural.height)pt)")

            if failures > 0 {
                print("\(failures) failure(s)")
                exit(1)
            }
            print("All capture scope picker checks passed")
        }
    }
}
