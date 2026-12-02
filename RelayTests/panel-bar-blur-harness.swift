// Standalone test harness: Settings' header and footer must be see-through bars the content
// scrolls under, with the blur behind the bars (Lilt's header arrangement), not solid regions of
// glass with a blur strip beside each. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift Relay/Views/ProgressiveBlurBackdrop.swift \
//       Relay/Views/PanelScrollBars.swift RelayTests/panel-bar-blur-harness.swift > /tmp/pbb-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/pbb-test.swift -o /tmp/pbb-test && /tmp/pbb-test
// Exits non-zero on failure. Needs Screen Recording for the terminal (the backdrop is composited by
// the window server, so only the screen shows it). Puts a window in the middle of the main screen
// for a few seconds.
//   PBB_CONTENT=text  Settings-like rows with bright pink switches instead of stripes, to look at.
//   PBB_KEEP=<prefix> keeps the captures as <prefix>-top.png, -middle.png and -bottom.png.
//
// The bug (build 307): the header and footer were opaque regions of glass with the scroll view
// between them, so the content stopped at a hard line under the header and above the footer, and
// a 36pt blur band just inside the scroll view at each edge read as a lighter strip with a hard
// inner edge (full strength over 80% of it), bright controls blooming into smears in it.
//
// The page is laid out as the popover's Settings page laid itself out (header, the sections'
// scroller, footer, with the production edge treatment). Settings is a window of its own now;
// the main page floats its header, pill and footer over the transcript with the same bars
// (`panelScrollBars`), so the arrangement is kept as their measure. It sits inside a panel built the way MenuBarPanelController builds
// built the way MenuBarPanelController builds it. The scroller holds white lines two points tall on clear; the measure is their contrast (the
// mean difference between vertically adjacent pixels), as a ratio to the contrast in the middle
// of the scroller, plus the mean luminance, which tells content showing through from bare glass.
// Captured three times: at rest at the top, scrolled to the middle, at rest at the bottom.
// (a) Scrolled to the middle, the region of each bar clear of its text and buttons (the backdrop
//     behind the bar) shows the content, blurred: its luminance is at least half way from bare
//     glass to the content's, and its contrast under a third of the middle's.
// (b) No hard step where the bar ends: through the bar and its reach, the contrast of a 4pt window
//     never climbs by more than 0.35 of the middle's within 4pt. A blur cut off at a line climbs
//     the whole way within the window's own width.
// (c) At rest at the top nothing is under the header, so the rows just below it are untouched (no
//     blur reaching out from an empty bar): every 4pt slice of the reach keeps 80% of the middle's
//     contrast. Likewise above the footer at rest at the bottom.
// (d) The page's height still follows its content up to the cap (the panel's morph reads it).
// (e) The bars' buttons take clicks over the content scrolled beneath them.

import AppKit
import SwiftUI

let env = ProcessInfo.processInfo.environment
let contentKind = env["PBB_CONTENT"] ?? "stripes"

/// How far the blur reaches past a bar (Lilt's glass `headerBlur.reach`).
let reach = PanelStyle.EdgeBlur.reach
/// The scroller's cap, as Settings' `maxScrollHeight`.
let maxContentHeight: CGFloat = 300

/// Where the bars are, in the panel's coordinates, as laid out.
@MainActor final class Frames: ObservableObject {
    static let shared = Frames()
    var header: CGRect = .zero
    var footer: CGRect = .zero
    /// The close button and Quit, which must take clicks over the content scrolled beneath.
    var close: CGRect = .zero
    var quit: CGRect = .zero
    /// Where the harness has the scroller go.
    @Published var position = ScrollPosition(edge: .top)
}

struct ScrollContent: View {
    var rows: Int = 400
    var body: some View {
        if contentKind == "text" {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<40, id: \.self) { i in
                    HStack {
                        Text("Voice note row \(i)").font(.system(size: 13))
                        Spacer()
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
                ForEach(0..<rows, id: \.self) { i in
                    Rectangle().fill(i.isMultiple(of: 2) ? Color.clear : Color.white).frame(height: 2)
                }
            }
        }
    }
}

/// Settings' header: the title and the close button.
struct Header: View {
    var body: some View {
        HStack {
            Text("Settings").font(.system(size: 14, weight: .semibold)).offset(y: 1)
            Spacer()
            Button {} label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.close = $0 }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.header = $0 }
    }
}

/// Settings' footer: divider, links and Check for Updates, Quit.
struct Footer: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Color(white: 0.624).opacity(0.14)).frame(height: 1)
            HStack(spacing: 4) {
                Text("v1.4.0").font(.caption).foregroundStyle(.secondary)
                Text("·").font(.caption).foregroundStyle(.quaternary)
                Text("@msllrs").font(.caption).foregroundStyle(.secondary)
                Text("·").font(.caption).foregroundStyle(.quaternary)
                Text("GitHub").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Check for Updates") {}.font(.caption).controlSize(.small)
            }
            Button("Quit Relay") {}.font(.caption).controlSize(.small)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.quit = $0 }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelShape.coordinateSpace)) } action: { Frames.shared.footer = $0 }
    }
}

/// SettingsPage's arrangement.
struct Page: View {
    var rows: Int = 400
    @ObservedObject private var frames = Frames.shared

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) { ScrollContent(rows: rows) }
            .scrollPosition($frames.position)
            .scrollBounceBehavior(.basedOnSize)
            .panelScrollBars(maxContentHeight: maxContentHeight) { Header() } bottom: { Footer() }
            .frame(width: PanelStyle.width)
    }
}

@MainActor
func capture(_ panel: NSWindow, keep: String?) -> CGImage? {
    let rect = CGRect(x: panel.frame.minX, y: NSScreen.screens[0].frame.maxY - panel.frame.maxY, width: panel.frame.width, height: panel.frame.height)
    let path = NSTemporaryDirectory() + "pbb-\(panel.windowNumber).png"
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", path]
    try? task.run()
    task.waitUntilExit()
    defer {
        if let keep { try? FileManager.default.removeItem(atPath: keep); try? FileManager.default.moveItem(atPath: path, toPath: keep) }
        else { try? FileManager.default.removeItem(atPath: path) }
    }
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}

/// Luminance (0...1) of every pixel, rows top down.
struct Picture {
    let lum: [Double]
    let width: Int
    let scale: Double

    init(_ image: CGImage) {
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
        scale = Double(w) / Double(PanelStyle.width)
    }

    func px(_ pt: CGFloat) -> Int { Int((Double(pt) * scale).rounded()) }

    /// Mean |difference| between vertically adjacent pixels over the rect (points): one pair per
    /// pixel row, each row with the one below it, so a window a whole number of stripe periods
    /// tall sees every edge in it whatever its phase.
    func contrast(x0: CGFloat, x1: CGFloat, y0: CGFloat, y1: CGFloat) -> Double {
        var sum = 0.0, n = 0
        for y in px(y0)..<px(y1) {
            for x in px(x0)..<px(x1) { sum += abs(lum[y * width + x] - lum[(y + 1) * width + x]); n += 1 }
        }
        return n > 0 ? sum / Double(n) : 0
    }

    func mean(x0: CGFloat, x1: CGFloat, y0: CGFloat, y1: CGFloat) -> Double {
        var sum = 0.0, n = 0
        for y in px(y0)..<px(y1) { for x in px(x0)..<px(x1) { sum += lum[y * width + x]; n += 1 } }
        return n > 0 ? sum / Double(n) : 0
    }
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

        // (d) The page sizes to its content up to the cap.
        func fittingHeight(rows: Int) -> CGFloat {
            let host = NSHostingView(rootView: MenuBarPanelRoot(geometry: PanelGeometry(), content: AnyView(Page(rows: rows))))
            host.sizingOptions = [.intrinsicContentSize]
            host.safeAreaRegions = []
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let short = fittingHeight(rows: 50), long = fittingHeight(rows: 400)
        if contentKind == "stripes" { check("the page grows with short content", abs((long - short) - (maxContentHeight - 100)) < 1, String(format: "100pt of rows %.1f, 800pt %.1f", short, long)) }

        // The panel as MenuBarPanelController builds it.
        let panel = MenuBarPanel()
        let radius = panel.applyCornerRadius(PanelStyle.cornerRadius)
        let surface = PanelSurfaceView(cornerRadius: radius)
        let geometry = PanelGeometry()
        let hosting = NSHostingView(rootView: MenuBarPanelRoot(geometry: geometry, content: AnyView(Page())))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.safeAreaRegions = []
        let height = long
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
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        let keep = env["PBB_KEEP"]
        func shot(_ name: String) -> Picture? {
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            guard let image = capture(panel, keep: keep.map { "\($0)-\(name).png" }) else { return nil }
            return Picture(image)
        }
        Frames.shared.position.scrollTo(edge: .top)
        guard let top = shot("top") else { print("FAIL couldn't capture the window (Screen Recording not granted?)"); exit(1) }
        // Half way down the 800pt of rows.
        Frames.shared.position.scrollTo(y: 250)
        guard let middle = shot("middle") else { exit(1) }
        // (e) With content under the bars, a click on a bar's button lands on the bar, not on
        // the scroll view beneath it.
        func landsOnBar(_ rect: CGRect) -> Bool {
            let point = NSPoint(x: rect.midX, y: hosting.bounds.height - rect.midY)
            guard let hit = hosting.hitTest(point) else { return false }
            var view: NSView? = hit
            while let v = view { if v is NSScrollView { return false }; view = v.superview }
            return true
        }
        check("the close button takes clicks over the content", landsOnBar(Frames.shared.close))
        check("Quit takes clicks over the content", landsOnBar(Frames.shared.quit))
        // The control: the probe does find the scroll view where nothing covers it.
        check("a click between the bars lands on the scroller", !landsOnBar(CGRect(x: 180, y: 200, width: 0, height: 0)))
        Frames.shared.position.scrollTo(edge: .bottom)
        guard let bottom = shot("bottom") else { exit(1) }
        panel.orderOut(nil)

        let header = Frames.shared.header, footer = Frames.shared.footer
        let w = PanelStyle.width
        let x0 = w * 0.2, x1 = w * 0.8
        print(String(format: "header %.1f-%.1fpt, footer %.1f-%.1fpt, panel %.1fpt", header.minY, header.maxY, footer.minY, footer.maxY, height))
        let midTop = header.maxY + reach + 8, midBottom = footer.minY - reach - 8
        let ref = middle.contrast(x0: x0, x1: x1, y0: midTop, y1: midBottom)
        let refLum = middle.mean(x0: x0, x1: x1, y0: midTop, y1: midBottom)
        guard contentKind == "stripes" else { exit(0) }
        check("the lines are sharp in the middle", ref > 0.1, String(format: "%.4f", ref))

        // (a) Behind each bar, clear of its text and buttons.
        let bars: [(name: String, rect: CGRect, glass: Picture)] = [
            ("header", CGRect(x: w * 0.3, y: header.minY + 2, width: w * 0.4, height: header.height - 4), top),
            ("footer", CGRect(x: w * 0.5, y: footer.minY + 3, width: w * 0.15, height: footer.height - 6), bottom),
        ]
        for bar in bars {
            let r = bar.rect
            // At rest nothing is under the bar (the content starts below it), so that capture
            // shows the bare glass there.
            let glass = bar.glass.mean(x0: r.minX, x1: r.maxX, y0: r.minY, y1: r.maxY)
            let lum = middle.mean(x0: r.minX, x1: r.maxX, y0: r.minY, y1: r.maxY)
            let share = (lum - glass) / max(refLum - glass, 0.001)
            let ratio = middle.contrast(x0: r.minX, x1: r.maxX, y0: r.minY, y1: r.maxY) / ref
            check("content shows under the \(bar.name)", share > 0.5, String(format: "luminance %.3f, bare glass %.3f, content %.3f: %.2f of the way", lum, glass, refLum, share))
            check("and is blurred there", ratio < 1.0 / 3, String(format: "contrast ratio %.3f", ratio))
        }

        // (b) and (c): 4pt windows stepped by 1pt through each bar and its reach.
        func profile(_ picture: Picture, from y0: CGFloat, to y1: CGFloat) -> [(y: CGFloat, ratio: Double)] {
            stride(from: y0, to: y1 - 4, by: 1).map { y in (y, picture.contrast(x0: x0, x1: x1, y0: y, y1: y + 4) / ref) }
        }
        func steepest(_ values: [(y: CGFloat, ratio: Double)]) -> (y: CGFloat, rise: Double) {
            var worst: (CGFloat, Double) = (0, 0)
            for i in 0..<max(values.count - 4, 0) {
                let rise = abs(values[i + 4].ratio - values[i].ratio)
                if rise > worst.1 { worst = (values[i].y, rise) }
            }
            return worst
        }
        let headerProfile = profile(middle, from: header.minY + header.height / 2, to: header.maxY + reach + 16)
        let footerProfile = profile(middle, from: footer.minY - reach - 16, to: footer.minY + footer.height / 2)
        for (name, values) in [("header", headerProfile), ("footer", footerProfile)] {
            print("  \(name) edge, scrolled to the middle (4pt windows):")
            for v in values where Int(v.y) % 4 == 0 { print(String(format: "    %5.1fpt  %.3f", Double(v.y), v.ratio)) }
            let s = steepest(values)
            check("no hard step at the \(name)'s edge", s.rise < 0.35, String(format: "steepest rise %.3f over 4pt at %.1fpt", s.rise, Double(s.y)))
        }
        let restHeader = stride(from: header.maxY, to: header.maxY + reach, by: 4).map { top.contrast(x0: x0, x1: x1, y0: $0, y1: $0 + 4) / ref }
        let restFooter = stride(from: footer.minY - reach, to: footer.minY, by: 4).map { bottom.contrast(x0: x0, x1: x1, y0: $0, y1: $0 + 4) / ref }
        check("no blur below the header at rest at the top", (restHeader.min() ?? 0) > 0.8, "ratios " + restHeader.map { String(format: "%.2f", $0) }.joined(separator: " "))
        check("no blur above the footer at rest at the bottom", (restFooter.min() ?? 0) > 0.8, "ratios " + restFooter.map { String(format: "%.2f", $0) }.joined(separator: " "))
        exit(failures == 0 ? 0 : 1)
    }
}
