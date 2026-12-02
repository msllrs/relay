// Standalone test harness: the menu bar panel must ease between heights the way the content it
// shows does, as one surface. Run with:
//   cat Relay/Views/PanelStyle.swift Relay/Views/GlassEdge.swift Relay/Views/PanelSurfaceView.swift \
//       Relay/MenuBarPanelPlacement.swift Relay/MenuBarPanel.swift \
//       RelayTests/panel-resize-easing-harness.swift > /tmp/pre-test.swift \
//     && swiftc -parse-as-library -swift-version 6 /tmp/pre-test.swift -o /tmp/pre-test && /tmp/pre-test
// Exits non-zero on failure. Puts a panel at the top of the main screen for a few seconds (no
// Screen Recording needed: it reads frames, not pixels).
//   PRE_LOG=1 prints every committed frame of every move.
//
// The bug: the panel ran its own 0.25s ease-in-out on a display link, started from a run loop hop
// after SwiftUI reported the content's final height, on its own clock. SwiftUI's animation of the
// same change starts a frame or two later and, for a spring (the transcript's `.snappy`), on
// another curve, so the window's edge and the content it reveals moved apart: a band of bare glass
// opening under the page as it grew, the page's bottom cut off as it shrank. The popover never had
// that: its glass and its content were one view.
//
// A real MenuBarPanelController shows content laid out as MenuBarPopover laid out its pages when
// Settings was one of them (both in a clipped ZStack, the inactive one collapsed to no height),
// and the harness changes the content's height the ways the app does:
//   a large change on a 0.25s ease-in-out and back, the old page morph to Settings: Settings is
//     a window of its own now, but a big change on that curve is still the hardest for the window
//     to keep up with, so it stays as the stress case,
//   the main page growing and shrinking on a spring (the transcript's and the chips'
//   `.snappy(duration: 0.25)`), and on the copied confirmation's 0.2s ease-in-out,
//   a growth and a shrink with no animation at all, which the content draws at once.
// What is sampled: at the end of each run loop pass (when Core Animation commits what is drawn),
// the window's frame and the content's height as SwiftUI is drawing it this frame (an AppKit view
// behind the content, whose frame SwiftUI animates with the content), the last pass of each
// display frame kept. For every move:
// (a) animated moves: the height passes through intermediate values over roughly the move's
//     duration;
// (b) animated moves: no frame jumps more than a fifth of the change (per 0.25s), or more than the
//     content itself steps;
// (c) it never reverses;
// (d) the top edge stays where it was;
// (e) on every frame the window is as tall as the content being drawn, within max(2pt, 4% of the
//     change). The window leading or trailing the content shows as bare glass under the page, or
//     the page cut off. A move with no animation lands in the frame the content does: the window
//     used to ease to it over 0.25s on its own display link, the content already at its new
//     height, cut off by the window or centred in the old height (the live transcript, a chip
//     wrapping to a new row; relay-dev-panel-resize-check measures the real app).
// (f) on every frame the content's top is at the window's top, within half a point. The page
//     morph in the app opened on a blank sheet of glass: the hosting view, pinned taller than the
//     content for the move, centres SwiftUI's animating root in itself (it never stretches to fill
//     it), so the content dropped half the move's height below the window's top at once, slid
//     back up as it grew, and slid down out of sight as it shrank.

import AppKit
import SwiftUI

let logFrames = ProcessInfo.processInfo.environment["PRE_LOG"] != nil

@MainActor
final class Model: ObservableObject {
    @Published var settings = false
    @Published var extra: CGFloat = 0
}

/// The content's height as drawn: SwiftUI sets this view's frame on every frame of an animation.
@MainActor
final class ContentProbeView: NSView {
    static var height: CGFloat = 0
    /// How far below the window's top edge the content's top is drawn.
    static var top: CGFloat = 0
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        Self.height = newSize.height
        recordTop()
    }
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        recordTop()
    }
    /// Read when sampled as well: the hosting view moving the content moves no frame of this view.
    func recordTop() {
        guard let window else { return }
        Self.top = window.frame.height - convert(bounds, to: nil).maxY
    }
    static weak var current: ContentProbeView?
}

struct ContentProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ContentProbeView {
        let view = ContentProbeView()
        ContentProbeView.current = view
        return view
    }
    func updateNSView(_ nsView: ContentProbeView, context: Context) {}
}

/// MenuBarPopover's arrangement: both pages exist, the inactive one collapsed to no height.
struct Pages: View {
    @ObservedObject var model: Model
    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                Color.red.frame(height: 140)
                Color.orange.frame(height: model.extra)
            }
            .frame(height: model.settings ? 0 : nil, alignment: .top)
            .clipped()
            .opacity(model.settings ? 0 : 1)

            Color.blue.frame(height: 420)
                .frame(height: model.settings ? nil : 0, alignment: .top)
                .clipped()
                .opacity(model.settings ? 1 : 0)
        }
        .frame(width: PanelStyle.width)
        .clipped()
        .background(ContentProbe())
    }
}

struct Sample {
    var frameIndex: Int
    var time: CFTimeInterval
    var window: NSRect
    var content: CGFloat
    var contentTop: CGFloat
}

/// Records what each run loop pass leaves committed, one sample per display frame.
@MainActor
final class Sampler: NSObject {
    let panel: NSWindow
    private(set) var samples: [Sample] = []
    private var frameIndex = 0
    private var link: CADisplayLink?
    private var observer: CFRunLoopObserver?
    var recording = false

    init(panel: NSWindow) {
        self.panel = panel
        super.init()
        let link = panel.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        // After the display link and SwiftUI's own update in the same pass, so it sees both.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.record() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    @objc private func tick(_ link: CADisplayLink) { frameIndex += 1 }

    private func record() {
        guard recording else { return }
        ContentProbeView.current?.recordTop()
        let sample = Sample(frameIndex: frameIndex, time: CACurrentMediaTime(), window: panel.frame, content: ContentProbeView.height,
                            contentTop: ContentProbeView.top)
        if let last = samples.last, last.frameIndex == frameIndex {
            samples[samples.count - 1] = sample
        } else {
            samples.append(sample)
        }
    }

    func begin() { samples = []; recording = true }
    func end() -> [Sample] { recording = false; return samples }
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
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            print("SKIP Reduce Motion is on: the panel lands at once by design")
            exit(0)
        }

        let model = Model()
        let controller = MenuBarPanelController(content: Pages(model: model))
        // A button outside any window: the panel hangs centred from the top of the main screen.
        let button = NSStatusBarButton(frame: .zero)
        controller.show(below: button)
        let sampler = Sampler(panel: controller.panel)
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        settle(0.5)

        struct Move {
            var name: String
            var animated: Bool
            var duration: TimeInterval
            var change: @MainActor () -> Void
        }
        let moves = [
            Move(name: "large ease-in-out growth (the old page morph)", animated: true, duration: 0.25) {
                withAnimation(.easeInOut(duration: 0.25)) { model.settings = true }
            },
            Move(name: "large ease-in-out shrink back", animated: true, duration: 0.25) {
                withAnimation(.easeInOut(duration: 0.25)) { model.settings = false }
            },
            Move(name: "transcript growing on a spring", animated: true, duration: 0.25) {
                withAnimation(.snappy(duration: 0.25)) { model.extra = 140 }
            },
            Move(name: "a chip removed on a spring", animated: true, duration: 0.25) {
                withAnimation(.snappy(duration: 0.25)) { model.extra = 40 }
            },
            Move(name: "the copied confirmation's 0.2s ease", animated: true, duration: 0.2) {
                withAnimation(.easeInOut(duration: 0.2)) { model.extra = 180 }
            },
            Move(name: "growth with no animation", animated: false, duration: 0) {
                model.extra = 320
            },
            Move(name: "shrink with no animation", animated: false, duration: 0) {
                model.extra = 0
            },
        ]

        for move in moves {
            let start = controller.panel.frame
            sampler.begin()
            move.change()
            settle(0.8)
            let samples = sampler.end()
            let end = controller.panel.frame
            let delta = end.height - start.height
            let heights = samples.map(\.window.height)
            if logFrames {
                print("--- \(move.name): \(start.height) -> \(end.height)")
                let t0 = samples.first?.time ?? 0
                for s in samples {
                    print(String(format: "  %6.1fms window %6.1f content %6.1f top %6.1f content top %6.1f",
                                 (s.time - t0) * 1000, s.window.height, s.content, s.window.maxY, s.contentTop))
                }
            }
            guard abs(delta) > 20 else {
                check("\(move.name): the panel changes height", false, "\(start.height) -> \(end.height)")
                continue
            }

            if move.animated {
                // (a) intermediate frames over roughly the duration
                let moving = samples.indices.filter { i in
                    i > 0 && abs(samples[i].window.height - samples[i - 1].window.height) > 0.25
                }
                let intermediates = heights.filter { h in
                    min(start.height, end.height) + 0.5 < h && h < max(start.height, end.height) - 0.5
                }
                let span = moving.isEmpty ? 0 : samples[moving.last!].time - samples[moving.first! - 1].time
                check("\(move.name): eases through intermediate heights", intermediates.count >= 6,
                      "\(intermediates.count) intermediate frames")
                check("\(move.name): over about its duration", span > move.duration * 0.6 && span < move.duration * 1.6,
                      String(format: "moved over %.0fms, expected about %.0fms", span * 1000, move.duration * 1000))

                // (b) no jump: a fifth of the change over a quarter second, proportionally more for a
                // shorter move; an animated move may step as far as its content does (a spring front-
                // loads its motion, and a frame the system drops is a long step for both).
                var maxStep: CGFloat = 0, maxContentStep: CGFloat = 0
                for i in heights.indices.dropFirst() {
                    maxStep = max(maxStep, abs(heights[i] - heights[i - 1]))
                    maxContentStep = max(maxContentStep, abs(samples[i].content - samples[i - 1].content))
                }
                let easeLimit = abs(delta) * 0.2 * (0.25 / move.duration)
                let stepLimit = move.animated ? max(easeLimit, maxContentStep + 2) : easeLimit
                check("\(move.name): no frame jumps more than a fifth of the change", maxStep <= stepLimit,
                      String(format: "largest step %.1fpt of %.1fpt (%.0f%%), limit %.1fpt", maxStep, abs(delta), maxStep / abs(delta) * 100, stepLimit))
            }

            // (c) monotonic
            let reversals = heights.indices.dropFirst().filter { i in (heights[i] - heights[i - 1]) * delta.sign.rawSign < -0.5 }
            check("\(move.name): never reverses", reversals.isEmpty, "\(reversals.count) reversals")

            // (d) top fixed
            let tops = samples.map(\.window.maxY)
            let topDrift = (tops.max() ?? 0) - (tops.min() ?? 0)
            check("\(move.name): the top edge stays put", topDrift < 0.5 && abs(end.maxY - start.maxY) < 0.5,
                  String(format: "top moved %.1fpt", max(topDrift, abs(end.maxY - start.maxY))))

            // (e) in step with the content
            do {
                let tolerance = max(2, abs(delta) * 0.04)
                var worst: (gap: CGFloat, window: CGFloat, content: CGFloat) = (0, 0, 0)
                for s in samples where abs(s.window.height - s.content) > abs(worst.gap) {
                    worst = (s.window.height - s.content, s.window.height, s.content)
                }
                check("\(move.name): the window is as tall as the content drawn on every frame", abs(worst.gap) <= tolerance,
                      String(format: "window %.1f vs content %.1f (%@%.1fpt, %.0f%% of the change; tolerance %.1fpt)",
                             worst.window, worst.content, worst.gap > 0 ? "+" : "", worst.gap,
                             abs(worst.gap) / abs(delta) * 100, tolerance))
            }

            // (f) the content hangs from the window's top
            let worstTop = samples.map(\.contentTop).max { abs($0) < abs($1) } ?? 0
            check("\(move.name): the content's top stays at the window's top", abs(worstTop) <= 0.5,
                  String(format: "content drawn %.1fpt below the window's top", worstTop))
            settle(0.2)
        }

        controller.close(.requested)
        _ = button
        print(failures == 0 ? "All passed" : "\(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}

extension FloatingPointSign {
    var rawSign: CGFloat { self == .minus ? -1 : 1 }
}
