// Standalone test harness: on its glass, the recording pill's stop button and waveform must read at
// least as strongly as they did on the flat fill before it. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ControlGlass.swift \
//       Relay/Models/ModifierKey.swift Relay/Models/KeyboardShortcutModel.swift Relay/Views/WaveformBarsView.swift \
//       Relay/Views/PromptPillView.swift Relay/Views/FooterButtonsView.swift Relay/Models/ContentType.swift \
//       Relay/Models/ContentType+ChipColor.swift Relay/Views/RefChipView.swift \
//       RelayTests/record-pill-contrast-harness.swift > /tmp/rpc-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/rpc-test.swift -o /tmp/rpc-test && /tmp/rpc-test
// Exits non-zero on failure. Needs Screen Recording for the terminal (glass is composited by the
// window server, so only the screen shows it). Puts a panel at the top of the main screen for a
// couple of seconds, in dark and then light appearance.
//   RPC_KEEP=<dir> keeps the captures as <dir>/<dark|light>.png.
//
// The bug: since the pill went on glass, the stop button (a `primary` circle) and the waveform's
// bars read grey and washed out. The glass wrapped the pill's content (`.glassEffect` on it), and
// SwiftUI draws the content of a glass effect vibrant: blended with the glass under it rather than
// laid over it, so the white circle came out grey (dark) and the black one grey (light). In dark
// mode the clear glass is also far lighter than the flat fill was, which takes more off a white
// circle's contrast.
//
// The real recording PromptPillView goes in a panel built by MenuBarPanelController, and under it
// a twin drawn the way the pill was before (the same stop button and bars on Relay's flat
// `primary` fill, its recording strength). Captured from the screen, in each appearance:
// (a) the stop circle's contrast: how far its ring (between the square and its edge) is from the
//     pill's surface just beside it, clear of the bars;
// (b) the bars' contrast at silence (level 0, where every bar is drawn alike): how far the bars
//     along the pill's middle are from the surface just above them;
// (c) the bars' contrast while speaking (level 0.4, the bars at full height and their strongest):
//     how far the strongest bars along the pill's middle are from the surface beside the circle;
// each on glass at least the flat twin's, less 0.01. The footer's Copy Prompt label and a chip's
// label are held to the same rule against flat twins of theirs: the label's strokes against the
// middle value of the box around it.
// Drawn as the key window, as the panel is when the user looks at it (see
// control-glass-appearance-harness.swift). Skipped (passes) under Reduce Transparency or before
// macOS 26, where the controls keep the flat fill by design.

import AppKit
import ObjectiveC
import SwiftUI

let keepDir = ProcessInfo.processInfo.environment["RPC_KEEP"]
/// A speaking level: past the waveform's full scale (1/6), so every bar is at its seed's height and
/// strength.
let speaking: Float = 0.4

@MainActor
final class Frames {
    static let shared = Frames()
    var rects: [String: CGRect] = [:]
}

extension View {
    func record(_ name: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.rects[name] = $0 }
    }
}

/// The recording pill as it was drawn before the glass: the same stop button and bars on Relay's
/// flat fill at its recording strength, in a 10pt rounded rect.
struct FlatRecordingPill: View {
    var level: Float = 0
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.primary)
                    .frame(width: 20, height: 20)
                RoundedRectangle(cornerRadius: 2)
                    .fill(colorScheme == .dark ? Color.black : Color.white)
                    .frame(width: 8, height: 8)
            }
            .opacity(0.999)
            WaveformBarsView(level: level)
                .frame(height: 20)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.1)))
        .padding(.horizontal, 16)
    }
}

/// A footer button as it was drawn before: Relay's flat fill under the same label.
struct FlatButton: View {
    let label: String
    var body: some View {
        Text(label)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.primary.opacity(0.8))
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.1)))
    }
}

/// A chip as it was drawn before: its colour's flat fill under the same label.
struct FlatChip: View {
    let label: String
    let type: ContentType
    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(type.chipColor)
            .padding(.vertical, 2)
            .padding(.horizontal, 8)
            .background(Capsule().fill(type.chipColor.opacity(0.12)))
    }
}

struct Controls: View {
    var body: some View {
        VStack(spacing: 12) {
            PromptPillView(isRecording: true, audioLevel: 0, shortcut: .default, onStart: {}, onStop: {})
                .record("pill")
            FlatRecordingPill()
                .record("pill-flat")
            PromptPillView(isRecording: true, audioLevel: speaking, shortcut: .default, onStart: {}, onStop: {})
                .record("pill-loud")
            FlatRecordingPill(level: speaking)
                .record("pill-loud-flat")
            FooterButtonsView(showCopied: false, hasContent: true, onCopy: {}, onClear: {})
                .padding(.horizontal, 16)
                .record("footer")
            HStack(spacing: 8) {
                FlatButton(label: "Clear Stack")
                FlatButton(label: "Copy Prompt")
            }
            .padding(.horizontal, 16)
            .record("footer-flat")
            HStack(spacing: 24) {
                RefChipView(label: "Terminal 1", contentType: .terminal)
                    .record("chip")
                FlatChip(label: "Terminal 1", type: .terminal)
                    .record("chip-flat")
            }
        }
        .padding(.vertical, 16)
        .frame(width: PanelStyle.width)
    }
}

/// Bold blocks of colour behind the panel (control-glass-harness.swift's), so the glass has
/// something to lift.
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
    let path = NSTemporaryDirectory() + "rpc-\(ProcessInfo.processInfo.processIdentifier).png"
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

    /// How far the marks in `r` stand from `surface`: the mean of the `share` of its pixels
    /// farthest from it (the marks' cores, clear of their antialiased edges and the gaps between).
    func ink(_ r: CGRect, against surface: Double, share: Double) -> Double {
        let distances = values(r).map { abs($0 - surface) }.sorted(by: >)
        let count = max(1, Int(Double(distances.count) * share))
        return distances.prefix(count).reduce(0, +) / Double(count)
    }

    /// The stop circle and the bars against the pill's surface; `row` is the pill's row (16pt of
    /// padding either side), laid out as PromptPillView lays out its recording controls: 12pt in,
    /// the 20pt circle, 10pt, then the bars to 12pt from the end.
    func pill(_ row: CGRect) -> (circle: Double, bars: Double, loudBars: Double, ring: Double, surface: Double) {
        let pill = row.insetBy(dx: 16, dy: 0)
        let cx = pill.minX + 12 + 10, cy = row.midY
        // The gap between the circle and the bars, over the pill's middle.
        let surface = mean(CGRect(x: cx + 12, y: cy - 6, width: 6, height: 12))
        // The circle's ring, 7pt out from its centre: clear of the 8pt square and the edge.
        let ring = [CGPoint(x: cx - 7, y: cy), CGPoint(x: cx + 7, y: cy), CGPoint(x: cx, y: cy - 7), CGPoint(x: cx, y: cy + 7)]
            .map { mean(CGRect(x: $0.x - 1, y: $0.y - 1, width: 2, height: 2)) }
        let ringMean = ring.reduce(0, +) / Double(ring.count)
        let circle = abs(ringMean - surface)
        // At silence every bar is 3pt tall about the middle: a line through them, against the
        // surface 5-8pt above.
        let barsX = cx + 24, barsWidth = pill.maxX - 16 - barsX
        let barSurface = mean(CGRect(x: barsX, y: cy - 8, width: barsWidth, height: 3))
        let bars = ink(CGRect(x: barsX, y: cy - 0.5, width: barsWidth, height: 1), against: barSurface, share: 0.4)
        // Speaking, the bars stand 11pt and more about the middle, so against the gap's surface;
        // their strongest tenth (each bar's strength is its own random seed).
        let loudBars = ink(CGRect(x: barsX, y: cy - 2, width: barsWidth, height: 4), against: surface, share: 0.1)
        return (circle, bars, loudBars, ringMean, surface)
    }

    /// A label against its control's surface: the surface the middle value of the box around the
    /// label (the strokes are the fewer pixels), its ink in the same box.
    func label(_ label: CGRect) -> Double {
        let sorted = values(label).sorted()
        return ink(label, against: sorted[sorted.count / 2], share: 0.1)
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
        let tolerance = 0.01

        for (scheme, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            Frames.shared.rects = [:]
            let controller = MenuBarPanelController(content: Controls())
            controller.panel.appearance = NSAppearance(named: appearance)
            let button = NSStatusBarButton(frame: .zero)
            controller.show(below: button)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let frame = controller.panel.frame
            let backdrop = NSWindow(contentRect: frame.insetBy(dx: -40, dy: -40), styleMask: [.borderless], backing: .buffered, defer: false)
            backdrop.level = .floating
            backdrop.contentView = NSHostingView(rootView: Backdrop())
            backdrop.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))

            let image = capture(frame, keep: keepDir.map { "\($0)/\(scheme).png" })
            backdrop.orderOut(nil)
            controller.close(.requested)
            _ = button
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            guard let image else {
                print("FAIL couldn't capture the panel (Screen Recording not granted?)")
                exit(1)
            }
            let picture = Picture(image, pointWidth: frame.width)
            let r = Frames.shared.rects
            guard let pill = r["pill"], let pillFlat = r["pill-flat"], let loud = r["pill-loud"], let loudFlat = r["pill-loud-flat"], let footer = r["footer"],
                  let footerFlat = r["footer-flat"], let chip = r["chip"], let chipFlat = r["chip-flat"] else {
                print("FAIL the controls weren't laid out: \(r.keys.sorted())")
                exit(1)
            }

            let glass = picture.pill(pill), flat = picture.pill(pillFlat)
            print(String(format: "  %@: stop circle %.3f, ring %.3f on surface %.3f (flat %.3f, ring %.3f on %.3f); bars %.3f (flat %.3f)",
                         scheme, glass.circle, glass.ring, glass.surface, flat.circle, flat.ring, flat.surface, glass.bars, flat.bars))
            check("\(scheme): the stop circle stands out as it did on the flat fill", glass.circle >= flat.circle - tolerance,
                  String(format: "%.3f on glass, %.3f flat", glass.circle, flat.circle))
            check("\(scheme): the waveform's bars stand out at silence as they did on the flat fill", glass.bars >= flat.bars - tolerance,
                  String(format: "%.3f on glass, %.3f flat", glass.bars, flat.bars))
            let glassLoud = picture.pill(loud).loudBars, flatLoud = picture.pill(loudFlat).loudBars
            print(String(format: "  %@: bars speaking %.3f (flat %.3f)", scheme, glassLoud, flatLoud))
            check("\(scheme): the waveform's bars stand out while speaking as they did on the flat fill", glassLoud >= flatLoud - tolerance,
                  String(format: "%.3f on glass, %.3f flat", glassLoud, flatLoud))

            // Copy Prompt: the footer's second half (8pt between the two), its label across the middle.
            func copyButton(_ row: CGRect) -> CGRect {
                let inner = row.insetBy(dx: 16, dy: 0), half = (inner.width - 8) / 2
                return CGRect(x: inner.minX + half + 8, y: row.minY, width: half, height: row.height)
            }
            func copyLabel(_ button: CGRect) -> CGRect { CGRect(x: button.midX - 40, y: button.midY - 6, width: 80, height: 12) }
            let copy = copyButton(footer), copyFlat = copyButton(footerFlat)
            let copyGlass = picture.label(copyLabel(copy)), copyFlatInk = picture.label(copyLabel(copyFlat))
            // A chip's label: inside its 8pt and 2pt of padding.
            func chipLabel(_ chip: CGRect) -> CGRect { chip.insetBy(dx: 8, dy: 3) }
            let chipGlass = picture.label(chipLabel(chip)), chipFlatInk = picture.label(chipLabel(chipFlat))
            print(String(format: "  %@: Copy Prompt label %.3f (flat %.3f); chip label %.3f (flat %.3f)", scheme, copyGlass, copyFlatInk, chipGlass, chipFlatInk))
            check("\(scheme): Copy Prompt's label stands out as it did on the flat fill", copyGlass >= copyFlatInk - tolerance,
                  String(format: "%.3f on glass, %.3f flat", copyGlass, copyFlatInk))
            check("\(scheme): a chip's label stands out as it did on the flat fill", chipGlass >= chipFlatInk - tolerance,
                  String(format: "%.3f on glass, %.3f flat", chipGlass, chipFlatInk))
        }

        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
