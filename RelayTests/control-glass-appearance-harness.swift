// Standalone test harness: the main page's controls (the record pill, Clear Stack, Copy Prompt, and
// Copied!) read as glass in light mode as they do in dark, not as opaque white slabs. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ControlGlass.swift \
//       Relay/Models/ModifierKey.swift Relay/Models/KeyboardShortcutModel.swift Relay/Views/WaveformBarsView.swift \
//       Relay/Views/PromptPillView.swift Relay/Views/FooterButtonsView.swift \
//       RelayTests/control-glass-appearance-harness.swift > /tmp/cga-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/cga-test.swift -o /tmp/cga-test && /tmp/cga-test
// Exits non-zero on failure. Needs Screen Recording for the terminal (glass is composited by the
// window server, so only the screen shows it). Puts a panel at the top of the main screen for a
// few seconds, in light and then dark appearance, over a light app window and then the desktop
// picture.
//   CGA_KEEP=<dir> keeps the captures as <dir>/<light|dark>-<window|desktop>.png.
//
// The bug: in light mode the record pill was a flat, opaque white rounded rect on the panel's
// light grey glass with almost no edge, a text field rather than glass; in dark mode the same
// pill is clear glass with a lit bevel along its top. The panel is drawn as the key window it is
// when the user looks at it (a window that isn't key gets the system's quieter inactive glass,
// which hides the problem); a harness process can't take activation from the terminal, so the
// panel answers that it is key.
//
// Captured from the screen over the light window (where the panel's own glass is lightest), in
// each appearance, for each control:
// (a) it isn't blown out: under half of its surface (clear of its label) is at full white;
// (b) it shows its bevel: the brightest line along its top edge is at least 0.04 brighter than
//     its surface (the system's lit rim; on a surface already at white there is nothing to see);
// (c) it stands apart from the panel: its surface is at least 0.02 lighter or darker than the
//     panel beside it.
// Skipped (passes) under Reduce Transparency or before macOS 26, where the controls keep the flat
// fill by design.

import AppKit
import ObjectiveC
import SwiftUI

let keepDir = ProcessInfo.processInfo.environment["CGA_KEEP"]

@MainActor
final class Frames: ObservableObject {
    static let shared = Frames()
    var rects: [String: CGRect] = [:]
    @Published var copied = false
}

extension View {
    func record(_ name: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.rects[name] = $0 }
    }
}

struct Controls: View {
    @ObservedObject private var frames = Frames.shared
    var body: some View {
        VStack(spacing: 12) {
            PromptPillView(isRecording: false, audioLevel: 0, shortcut: .default, onStart: {}, onStop: {})
                .record("pill")
            FooterButtonsView(showCopied: false, hasContent: true, onCopy: {}, onClear: {})
                .padding(.horizontal, 16)
                .record("footer")
            FooterButtonsView(showCopied: frames.copied, hasContent: true, onCopy: {}, onClear: {})
                .padding(.horizontal, 16)
                .record("copied")
        }
        .padding(.vertical, 16)
        .frame(width: PanelStyle.width)
    }
}

/// What sits behind the panel: a light app window (blank page, a few lines of text), or the
/// desktop picture.
struct Backdrop: View {
    let desktop: Bool
    var body: some View {
        if desktop, let url = NSScreen.main.flatMap({ NSWorkspace.shared.desktopImageURL(for: $0) }), let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(0..<6, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.8))
                        .frame(width: CGFloat(160 + (i * 67) % 220), height: 8)
                }
            }
            .padding(.top, 260)
            .padding(.leading, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(white: 0.94))
        }
    }
}

/// The panel draws as the key window (see the header).
@MainActor
func drawPanelAsKey() {
    let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
    for name in ["isKeyWindow", "_hasActiveAppearance"] {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(MenuBarPanel.self, selector) else { continue }
        class_replaceMethod(MenuBarPanel.self, selector, imp_implementationWithBlock(yes), method_getTypeEncoding(method))
    }
}

@MainActor
func capture(_ rect: NSRect, keep: String?) -> CGImage? {
    let screen = NSScreen.screens[0].frame
    let path = NSTemporaryDirectory() + "cga-\(ProcessInfo.processInfo.processIdentifier).png"
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(screen.maxY - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))", path]
    try? task.run()
    task.waitUntilExit()
    defer {
        if let keep { try? FileManager.default.removeItem(atPath: keep); try? FileManager.default.moveItem(atPath: path, toPath: keep) }
        else { try? FileManager.default.removeItem(atPath: path) }
    }
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}

/// Luminance (0...1) of every pixel, rows top down, addressed in the panel's points.
struct Picture {
    let lum: [Double]
    let width: Int
    let height: Int
    let scale: Double

    init(_ image: CGImage, pointWidth: CGFloat) {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        lum = (0..<(w * h)).map { i in
            (0.299 * Double(bytes[i * 4]) + 0.587 * Double(bytes[i * 4 + 1]) + 0.114 * Double(bytes[i * 4 + 2])) / 255
        }
        width = w
        height = h
        scale = Double(w) / Double(pointWidth)
    }

    func px(_ pt: CGFloat) -> Int { min(max(Int((Double(pt) * scale).rounded()), 0), width - 1) }

    func values(_ r: CGRect) -> [Double] {
        var out: [Double] = []
        for y in px(r.minY)..<max(px(r.maxY), px(r.minY) + 1) where y < height {
            for x in px(r.minX)..<max(px(r.maxX), px(r.minX) + 1) { out.append(lum[y * width + x]) }
        }
        return out
    }

    func mean(_ r: CGRect) -> Double { let v = values(r); return v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }

    /// The control's surface clear of its label: 4-12pt in from each side, over its middle half.
    func surface(_ r: CGRect) -> [Double] {
        let y0 = r.minY + r.height / 4, h = r.height / 2
        return values(CGRect(x: r.minX + 4, y: y0, width: 8, height: h)) + values(CGRect(x: r.maxX - 12, y: y0, width: 8, height: h))
    }

    /// The panel beside the control: 4-8pt out from each side, over its middle half.
    func panel(_ r: CGRect) -> Double {
        let y0 = r.minY + r.height / 4, h = r.height / 2
        return (mean(CGRect(x: r.minX - 8, y: y0, width: 4, height: h)) + mean(CGRect(x: r.maxX + 4, y: y0, width: 4, height: h))) / 2
    }

    /// The brightest half-point line along the control's top edge (its middle, from a point
    /// outside to two in), less its surface.
    func bevel(_ r: CGRect) -> Double {
        let surface = surface(r)
        let inside = surface.reduce(0, +) / Double(max(surface.count, 1))
        var brightest = 0.0
        for step in -2...4 {
            brightest = max(brightest, mean(CGRect(x: r.minX + 16, y: r.minY + CGFloat(step) * 0.5, width: r.width - 32, height: 0.5)))
        }
        return brightest - inside
    }
}

@main
struct Harness {
    @MainActor static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS \(name)" : "FAIL \(name) \(detail)")
            if !ok { failures += 1 }
        }
        guard ControlGlass<Capsule>.usesGlass(reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency) else {
            print("SKIP the controls keep their flat fill here (Reduce Transparency, or before macOS 26)")
            exit(0)
        }
        drawPanelAsKey()

        for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for desktop in [false, true] {
                NSApp.appearance = NSAppearance(named: appearance)
                Frames.shared.copied = false
                let controller = MenuBarPanelController(content: Controls())
                controller.panel.appearance = NSAppearance(named: appearance)
                let button = NSStatusBarButton(frame: .zero)
                controller.show(below: button)
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let frame = controller.panel.frame
                let backdrop = NSWindow(contentRect: frame.insetBy(dx: -60, dy: -60), styleMask: [.borderless], backing: .buffered, defer: false)
                backdrop.level = .floating
                backdrop.contentView = NSHostingView(rootView: Backdrop(desktop: desktop))
                backdrop.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                Frames.shared.copied = true
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))

                let name = "\(scheme)-\(desktop ? "desktop" : "window")"
                let image = capture(frame, keep: keepDir.map { "\($0)/\(name).png" })
                backdrop.orderOut(nil)
                controller.close(.requested)
                _ = button
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                guard let image else {
                    print("FAIL couldn't capture the panel (Screen Recording not granted?)")
                    exit(1)
                }
                // The checks are over the light window: the panel's glass is lightest there, where
                // clear glass over it blows out. The desktop captures are for looking at.
                if desktop { continue }

                let picture = Picture(image, pointWidth: frame.width)
                let r = Frames.shared.rects
                guard let pill = r["pill"], let footer = r["footer"], let copied = r["copied"] else {
                    print("FAIL the controls weren't laid out: \(r.keys.sorted())")
                    exit(1)
                }
                func inner(_ row: CGRect) -> CGRect { row.insetBy(dx: 16, dy: 0) }
                let buttons = inner(footer), half = (buttons.width - 8) / 2
                let controls: [(String, CGRect)] = [
                    ("the record pill", inner(pill)),
                    ("Clear Stack", CGRect(x: buttons.minX, y: buttons.minY, width: half, height: buttons.height)),
                    ("Copy Prompt", CGRect(x: buttons.minX + half + 8, y: buttons.minY, width: half, height: buttons.height)),
                    ("Copied!", inner(copied)),
                ]
                for (control, rect) in controls {
                    let surface = picture.surface(rect)
                    let mean = surface.reduce(0, +) / Double(max(surface.count, 1))
                    let white = Double(surface.filter { $0 >= 254.0 / 255 }.count) / Double(max(surface.count, 1))
                    let bevel = picture.bevel(rect), lift = mean - picture.panel(rect)
                    print(String(format: "  %@ %@: surface %.3f (%.0f%% white), panel %.3f, bevel %+.3f", scheme, control, mean, white * 100, picture.panel(rect), bevel))
                    check("\(scheme): \(control) isn't blown out to white", white < 0.5, String(format: "%.0f%% of its surface is white", white * 100))
                    check("\(scheme): \(control) shows its bevel", bevel >= 0.04, String(format: "top edge %+.3f over its surface", bevel))
                    check("\(scheme): \(control) stands apart from the panel", abs(lift) >= 0.02, String(format: "%+.3f against the panel", lift))
                }
            }
        }

        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
