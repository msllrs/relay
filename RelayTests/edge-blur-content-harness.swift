// Standalone test harness: the scroll edge blur must blur the panel's own content where it
// covers it, not leave it sharp and only dimmed. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ProgressiveBlurBackdrop.swift \
//       Relay/Views/PanelScrollBars.swift RelayTests/edge-blur-content-harness.swift > /tmp/ebc-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/ebc-test.swift -o /tmp/ebc-test && /tmp/ebc-test
// Exits non-zero on failure. Needs Screen Recording for the terminal: the backdrop is composited
// by the window server, so the only honest picture of it is the screen. Puts a window in the
// middle of the main screen for about a second.
//   EBC_LAYOUT=lilt   mounts Lilt's header backdrop arrangement instead (a bar the content scrolls
//                     under, the backdrop in its background), as the reference that looks right.
//   EBC_CONTENT=text  settings-like rows instead of stripes, to look at (EBC_KEEP=<png> keeps the
//                     capture).
//
// The bug: at the bottom of Settings the rows under the edge blur stayed sharp, only dimmed. The
// backdrop does sample the content (a half-white, half-clear page blurs across its seam at the
// edge), but the band faded the whole effect out by opacity above its bottom 30% on top of the
// blur's own radius ramp. Over most of the band what showed was the sharp content crossfaded
// with a weaker, darker blur of it: sharp and dimmed. Only the last ~11pt blurred, where thin
// text just vanishes.
//
// The window is built the way MenuBarPanelController builds the panel (glass surface and hosting
// view side by side, the content root with its panel shape) and holds a scroll view of white
// lines two points tall on clear, text on glass at its most regular, with the edge blur at its
// bottom as Settings has it. The measure is the lines' contrast: the mean difference between
// vertically adjacent pixels over the middle of the panel's width, in 6pt slices down the band,
// against the unblurred middle of the scroll view. Pass: every slice below the band's top 6pt
// is under a third of the middle's contrast. A layer faded to opacity a over sharp content
// leaves (1 - a) of its contrast, so a third means the content there is at least two thirds
// blurred, not crossfaded; a blur of a few points already flattens a 4pt pattern to a few
// percent.
//
// Settings has since moved out of the panel into its own window; the main page keeps the same
// bars, so the arrangement stays the measure. Since Settings' header and footer became bars the
// content scrolls under (see
// panel-bar-blur-harness.swift), "relay" mounts the production bars (`panelScrollBars`) with a
// bottom bar as tall as Lilt's header bar, and both layouts are judged the same way: the band is
// the bar and the reach past it, and the slices under the bar must be blurred. The reach itself
// crossfades by design, as Lilt's does; it reads as a blur because full blur sits under the bar
// right beside it, and the other harness checks it rises without a step.

import AppKit
import SwiftUI

let env = ProcessInfo.processInfo.environment
let layout = env["EBC_LAYOUT"] ?? "relay"
let contentKind = env["EBC_CONTENT"] ?? "stripes"

/// The scroll view's height and the bottom band's: Lilt's 52pt header bar (row 32, insets 12 and
/// 8) and the 32pt reach past it.
let scrollHeight: CGFloat = 300
let liltBar: CGFloat = 52, liltReach: CGFloat = PanelStyle.EdgeBlur.reach
let bandHeight: CGFloat = liltBar + liltReach
let footerHeight: CGFloat = 40

struct ScrollContent: View {
    var body: some View {
        if contentKind == "text" {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<40, id: \.self) { i in
                    HStack {
                        Text("Voice note row \(i)").font(.system(size: 13))
                        Spacer()
                        // Settings' rows alternate pickers and switches; a bright, saturated
                        // switch is what blooms into a smear under a blur.
                        if i.isMultiple(of: 2) {
                            Picker("", selection: .constant(0)) { Text("Auto").tag(0); Text("Manual").tag(1) }
                                .pickerStyle(.segmented).frame(width: 140)
                        } else {
                            // Drawn, not a Toggle: this window is never key, so a real switch
                            // would render in its grey inactive look.
                            Capsule().fill(Color.pink).frame(width: 26, height: 15)
                                .overlay(alignment: .trailing) { Circle().fill(.white).padding(1.5) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        } else {
            VStack(spacing: 0) {
                ForEach(0..<400, id: \.self) { i in
                    Rectangle().fill(i.isMultiple(of: 2) ? Color.clear : Color.white).frame(height: 2)
                }
            }
        }
    }
}

/// Settings' arrangement: the production bars, a bottom bar the content scrolls under.
struct RelayLayout: View {
    var body: some View {
        VStack(spacing: 0) {
            ScrollView { ScrollContent() }
                .scrollIndicators(.never)
                .panelScrollBars(maxContentHeight: scrollHeight - liltBar) {
                    // No header. A sized view, not EmptyView: modifiers on an EmptyView measure
                    // the backdrop behind it instead, which grows with what it measures.
                    Color.clear.frame(height: 0)
                } bottom: {
                    Color.clear.frame(height: liltBar)
                }
                .frame(height: scrollHeight)
            Color.clear.frame(height: footerHeight)
        }
        .frame(width: PanelStyle.width)
    }
}

/// Lilt's arrangement (HeaderBackdrop on BrowseScreen's safe-area bar) turned to the bottom: a
/// bar the content scrolls under, with the backdrop in the bar's background reaching past it.
struct LiltLayout: View {
    var body: some View {
        VStack(spacing: 0) {
            ScrollView { ScrollContent() }
                .scrollIndicators(.never)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: liltBar)
                        .background(alignment: .bottom) {
                            ProgressiveBlurBackdrop(
                                radius: PanelStyle.EdgeBlur.radius, saturation: 1, brightness: 0,
                                fadeStart: liltBar / (liltBar + liltReach), flipped: true
                            )
                            .frame(height: liltBar + liltReach)
                            .allowsHitTesting(false)
                        }
                }
                .frame(height: scrollHeight)
            Color.clear.frame(height: footerHeight)
        }
        .frame(width: PanelStyle.width)
    }
}

@MainActor
func capture(windowID: CGWindowID, rect: CGRect) -> CGImage? {
    let path = NSTemporaryDirectory() + "ebc-\(windowID).png"
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    if ProcessInfo.processInfo.environment["EBC_MODE"] == "window" {
        task.arguments = ["-x", "-o", "-l", "\(windowID)", path]
    } else {
        task.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", path]
    }
    try? task.run()
    task.waitUntilExit()
    defer { if let keep = ProcessInfo.processInfo.environment["EBC_KEEP"] { try? FileManager.default.removeItem(atPath: keep); try? FileManager.default.moveItem(atPath: path, toPath: keep) } else { try? FileManager.default.removeItem(atPath: path) } }
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    // Decoded now: the file goes when this returns, and an image source decodes lazily.
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}

/// Luminance (0...1) of every pixel, rows top down.
func luminance(_ image: CGImage) -> [Double] {
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpaceCreateDeviceRGB()
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (0..<(w * h)).map { i in
        (0.299 * Double(bytes[i * 4]) + 0.587 * Double(bytes[i * 4 + 1]) + 0.114 * Double(bytes[i * 4 + 2])) / 255
    }
}

/// Mean |difference| between vertically adjacent pixels in rows `y0..<y1`, columns `x0..<x1`.
func contrast(_ lum: [Double], width: Int, x0: Int, x1: Int, y0: Int, y1: Int) -> Double {
    var sum = 0.0, n = 0
    for y in y0..<(y1 - 1) {
        for x in x0..<x1 {
            sum += abs(lum[y * width + x] - lum[(y + 1) * width + x]); n += 1
        }
    }
    return n > 0 ? sum / Double(n) : 0
}

@main
struct Harness {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS \(name) \(detail)" : "FAIL \(name) \(detail)")
            if !ok { failures += 1 }
        }
        guard ProgressiveBlurBackdrop.isAvailable else {
            print("FAIL the backdrop blur is unavailable on this OS"); exit(1)
        }

        // The panel as MenuBarPanelController builds it.
        let panel = MenuBarPanel()
        let radius = panel.applyCornerRadius(PanelStyle.cornerRadius)
        let surface = PanelSurfaceView(cornerRadius: radius)
        let geometry = PanelGeometry()
        let hosting = NSHostingView(rootView: MenuBarPanelRoot(geometry: geometry, content: layout == "lilt" ? AnyView(LiltLayout()) : AnyView(RelayLayout())))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.safeAreaRegions = []
        let height = scrollHeight + footerHeight
        let screen = NSScreen.main!.visibleFrame
        panel.setFrame(NSRect(x: screen.midX - PanelStyle.width / 2, y: screen.midY - height / 2, width: PanelStyle.width, height: height), display: false)
        let container = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        container.addSubview(surface)
        panel.contentView = container
        geometry.shape = PanelShape(size: panel.frame.size, cornerRadius: radius, hasGlassRim: surface.isGlass)
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.orderFrontRegardless()

        // Let SwiftUI lay out, the band measure itself and the window server composite it.
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        guard let image = capture(windowID: CGWindowID(panel.windowNumber), rect: CGRect(x: panel.frame.minX, y: NSScreen.screens[0].frame.maxY - panel.frame.maxY, width: panel.frame.width, height: panel.frame.height)) else {
            print("FAIL couldn't capture the window (Screen Recording not granted?)"); exit(1)
        }
        panel.orderOut(nil)
        let scale = Double(image.width) / Double(PanelStyle.width)
        let lum = luminance(image)
        func px(_ pt: CGFloat) -> Int { Int((Double(pt) * scale).rounded()) }
        // Middle 60% of the width, clear of the corners and the rim down the sides.
        let x0 = px(PanelStyle.width * 0.2), x1 = px(PanelStyle.width * 0.8)
        let middle = contrast(lum, width: image.width, x0: x0, x1: x1, y0: px(60), y1: px(160))
        print(String(format: "[%@] middle contrast %.4f; band slices from its top down (ratio to middle):", layout, middle))
        var worst = 0.0
        let slice: CGFloat = 6
        var top = scrollHeight - bandHeight
        while top < scrollHeight - 0.5 {
            let bottom = min(top + slice, scrollHeight)
            let c = contrast(lum, width: image.width, x0: x0, x1: x1, y0: px(top), y1: px(bottom))
            let ratio = middle > 0 ? c / middle : 1
            let judged = top >= scrollHeight - liltBar - 0.5
            if judged { worst = max(worst, ratio) }
            print(String(format: "  %5.1f-%5.1fpt  %.3f%@", Double(top), Double(bottom), ratio, judged ? "" : "  (reach, not judged)"))
            top = bottom
        }
        if contentKind == "stripes" {
            check("the lines are sharp in the middle", middle > 0.1, String(format: "%.4f", middle))
            check("the lines are blurred, not faded, under the bar", worst < 1.0 / 3, String(format: "worst ratio %.3f", worst))
        }
        exit(failures == 0 ? 0 : 1)
    }
}
