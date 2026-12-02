// Standalone test harness: the main page's controls (the record pill, idle and recording, and the
// footer's Clear Stack and Copy Prompt) are drawn on Lilt's header-control glass, not the flat
// fills they had. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ControlGlass.swift \
//       Relay/Models/ModifierKey.swift Relay/Models/KeyboardShortcutModel.swift Relay/Views/WaveformBarsView.swift \
//       Relay/Views/PromptPillView.swift Relay/Views/FooterButtonsView.swift \
//       RelayTests/control-glass-harness.swift > /tmp/cg-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/cg-test.swift -o /tmp/cg-test && /tmp/cg-test
// Exits non-zero on failure. Needs Screen Recording for the terminal (glass is composited by the
// window server, so only the screen shows it). Puts a panel at the top of the main screen, over a
// window of bold colour blocks, for a couple of seconds.
//   CG_KEEP=<path> keeps the capture as a PNG.
// The last row is the footer after a copy: Clear Stack collapsed, Copy Prompt across the row as
// "Copied!", the glass tinted green.
//
// The real PromptPillView and FooterButtonsView go in a panel built by MenuBarPanelController, and
// under each a twin drawn the way the controls were before (Relay's flat `primary` fills), same
// label, same size. Captured from the screen, each control against its flat twin:
// (a) its surface isn't the flat fill: how much lighter or darker than the panel beside it the
//     control is (clear of its label) differs from the flat twin's by at least 0.02 (a flat
//     `primary` fill lifts the glass under it; Lilt's clear glass over it doesn't);
// (b) it has a rim: along its sides a line unlike both its inside and the panel outside it, at
//     least 0.05 stronger than any the flat twin shows (a flat fill is even to its edge).
// Drawn in dark appearance: in light the glass takes a shade (`PanelStyle.ControlGlass.lightShade`)
// that darkens it about as much as the flat fill does, so (a) can't tell them apart there; light
// mode is control-glass-appearance-harness's.
// Skipped (passes) under Reduce Transparency or before macOS 26, where the controls keep the flat
// fill by design.

import AppKit
import SwiftUI

let keepPath = ProcessInfo.processInfo.environment["CG_KEEP"]

@MainActor
final class Frames: ObservableObject {
    static let shared = Frames()
    var rects: [String: CGRect] = [:]
    /// Flipped once the panel is up, as copying a prompt does.
    @Published var copied = false
}

extension View {
    func record(_ name: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.rects[name] = $0 }
    }
}

/// A control as it was drawn before: Relay's flat fill under the same label.
struct FlatTwin: View {
    let label: String
    var fillOpacity: Double = 0.1
    var body: some View {
        Text(label)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.primary.opacity(0.8))
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(fillOpacity)))
    }
}

struct Controls: View {
    @ObservedObject private var frames = Frames.shared
    var body: some View {
        VStack(spacing: 12) {
            PromptPillView(isRecording: false, audioLevel: 0, shortcut: .default, onStart: {}, onStop: {})
                .record("pill")
            // The idle pill's twin: its label, its quieter fill.
            Text("\(KeyboardShortcutModel.default.startPrompt) to start recording")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.45))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.07)))
                .padding(.horizontal, 16)
                .record("pill-flat")
            PromptPillView(isRecording: true, audioLevel: 0.4, shortcut: .default, onStart: {}, onStop: {})
                .record("recording")
            FooterButtonsView(showCopied: false, hasContent: true, onCopy: {}, onClear: {})
                .padding(.horizontal, 16)
                .record("footer")
            HStack(spacing: 8) {
                FlatTwin(label: "Clear Stack")
                FlatTwin(label: "Copy Prompt")
            }
            .padding(.horizontal, 16)
            .record("footer-flat")
            // Copied!: Clear Stack collapsed away, Copy Prompt across the row, tinted green.
            FooterButtonsView(showCopied: frames.copied, hasContent: true, onCopy: {}, onClear: {})
                .padding(.horizontal, 16)
                .record("copied")
        }
        .padding(.vertical, 16)
        .frame(width: PanelStyle.width)
    }
}

/// Bold blocks of colour behind the panel, so glass shows something to bend and lift.
struct Backdrop: View {
    var body: some View {
        let colors: [Color] = [.red, .yellow, .blue, .green, .orange, .purple, .pink, .teal]
        VStack(spacing: 0) {
            ForEach(0..<8, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { col in colors[(row + col) % colors.count] }
                }
            }
        }
    }
}

@MainActor
func capture(_ rect: NSRect, keep: String?) -> CGImage? {
    let screen = NSScreen.screens[0].frame
    let path = NSTemporaryDirectory() + "cg-\(ProcessInfo.processInfo.processIdentifier).png"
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

    /// How much lighter (or, negative, darker) the control's surface is than the panel beside it:
    /// 4-12pt in from each side (clear of the label) against 4-8pt out, over its middle half.
    func lift(_ r: CGRect) -> Double {
        let y0 = r.minY + r.height / 4, h = r.height / 2
        let inside = (mean(CGRect(x: r.minX + 4, y: y0, width: 8, height: h)) + mean(CGRect(x: r.maxX - 12, y: y0, width: 8, height: h))) / 2
        let outside = (mean(CGRect(x: r.minX - 8, y: y0, width: 4, height: h)) + mean(CGRect(x: r.maxX + 4, y: y0, width: 4, height: h))) / 2
        return inside - outside
    }

    /// The strongest line along the control's sides that is unlike both what is inside it and what
    /// is outside: a rim. Half-point columns across each side's edge (4pt around its middle, where a
    /// fully rounded end meets it), each taken for the lesser of its distances from the inside
    /// (3-5pt in) and the outside (3-5pt out). An even fill is one or the other to its edge and
    /// scores nothing; glass draws a line of its own.
    func rim(_ r: CGRect) -> Double {
        let y0 = r.midY - 2, h: CGFloat = 4
        func column(_ x: CGFloat, _ w: CGFloat = 0.5) -> Double { mean(CGRect(x: x, y: y0, width: w, height: h)) }
        var best = 0.0
        for (edge, inward) in [(r.minX, CGFloat(1)), (r.maxX, CGFloat(-1))] {
            let inside = column(edge + inward * 3 - (inward < 0 ? 2 : 0), 2)
            let outside = column(edge - inward * 3 - (inward > 0 ? 2 : 0), 2)
            for step in -3...3 {
                let v = column(edge + CGFloat(step) * 0.5 - 0.25)
                best = max(best, min(abs(v - inside), abs(v - outside)))
            }
        }
        return best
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

        NSApp.appearance = NSAppearance(named: .darkAqua)
        let controller = MenuBarPanelController(content: Controls())
        controller.panel.appearance = NSAppearance(named: .darkAqua)
        let button = NSStatusBarButton(frame: .zero)
        controller.show(below: button)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let frame = controller.panel.frame
        let backdrop = NSWindow(contentRect: frame.insetBy(dx: -40, dy: -40), styleMask: [.borderless], backing: .buffered, defer: false)
        backdrop.level = .floating
        backdrop.contentView = NSHostingView(rootView: Backdrop())
        backdrop.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        Frames.shared.copied = true
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        guard let image = capture(frame, keep: keepPath) else {
            print("FAIL couldn't capture the panel (Screen Recording not granted?)")
            exit(1)
        }
        let picture = Picture(image, pointWidth: frame.width)
        let r = Frames.shared.rects
        guard let pill = r["pill"], let pillFlat = r["pill-flat"], let recording = r["recording"],
              let footer = r["footer"], let footerFlat = r["footer-flat"], let copied = r["copied"] else {
            print("FAIL the controls weren't laid out: \(r.keys.sorted())")
            exit(1)
        }
        // The pills and buttons inside their rows (16pt of padding either side).
        func inner(_ row: CGRect) -> CGRect { row.insetBy(dx: 16, dy: 0) }
        let half = (inner(footer).width - 8) / 2
        let clear = CGRect(x: inner(footer).minX, y: footer.minY, width: half, height: footer.height)
        let copy = CGRect(x: inner(footer).minX + half + 8, y: footer.minY, width: half, height: footer.height)
        let clearFlat = CGRect(x: inner(footerFlat).minX, y: footerFlat.minY, width: half, height: footerFlat.height)
        let copyFlat = CGRect(x: inner(footerFlat).minX + half + 8, y: footerFlat.minY, width: half, height: footerFlat.height)

        let pairs: [(String, CGRect, CGRect)] = [
            ("the record pill", inner(pill), inner(pillFlat)),
            ("the recording pill", inner(recording), inner(pillFlat)),
            ("Clear Stack", clear, clearFlat),
            ("Copy Prompt", copy, copyFlat),
            ("Copied!", inner(copied), inner(footerFlat)),
        ]
        for (name, glass, flat) in pairs {
            let difference = abs(picture.lift(glass) - picture.lift(flat))
            let edge = picture.rim(glass), flatEdge = picture.rim(flat)
            print(String(format: "  %@: lift %+.3f against the panel (flat %+.3f); rim %.3f (flat %.3f)",
                         name, picture.lift(glass), picture.lift(flat), edge, flatEdge))
            check("\(name) isn't the flat fill", difference >= 0.02, String(format: "lifts differ by %.3f", difference))
            check("\(name) has a glass rim", edge > flatEdge + 0.05, String(format: "rim %.3f vs flat %.3f", edge, flatEdge))
        }

        backdrop.orderOut(nil)
        controller.close(.requested)
        _ = button
        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
