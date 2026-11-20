import CoreGraphics

// The placement rule is ported from Voiced's `PillNearText` (VoicedKit/Presentation/PillNearText.swift),
// MIT License, Copyright (c) 2026 Eric Zakariasson. https://github.com/ericzakariasson/voiced

/// Where the focused app says its text is being edited. Geometry only: nothing here is, or is
/// derived from, the text itself. Rectangles are in AppKit screen coordinates (origin at the
/// bottom left of the primary display, y up).
struct FocusedTextGeometry: Equatable, Sendable {
    struct InsertionPoint: Equatable, Sendable {
        /// The insertion point (zero width), or the selection when there is one.
        var rect: CGRect
        /// The rectangle may be that of the line above the insertion point. Accessibility only
        /// gives the box of a stretch of text; at the very end of a text there is no character
        /// after the caret to ask about, and the box AppKit gives for an empty stretch (or the
        /// character before, when that is a line break) can sit one line too high.
        var mayBeOneLineUp: Bool
    }

    var insertionPoint: InsertionPoint?
    /// The frame of the focused text element.
    var field: CGRect?
    /// The frame of the app's focused window. Asked for only when the app gave neither of the
    /// above, as Chromium and Electron apps don't until their accessibility is switched on.
    var window: CGRect?

    var isEmpty: Bool { insertionPoint == nil && field == nil && window == nil }

    /// Accessibility measures from the top left of the primary display; AppKit from its bottom left.
    static func appKitRect(fromTopLeft rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Where the recording overlay goes when it's set to sit next to the text being edited, and what
/// decided it. Pure geometry in AppKit screen coordinates, so it can be checked without a window
/// or another app (see `RelayTests/recording-overlay-placement-harness.swift`).
///
/// Below the line being edited, centred on the caret, the way the system's own dictation
/// indicator sits; above it when there's no room below; never over the line itself. Sideways it
/// stays within the field, so at the start of an empty chat box it doesn't hang over the box's
/// left edge and cover what's beside it. Without a caret, by the focused field; without that,
/// along the bottom of the focused window (at least on the display being looked at); without
/// that, under the status item, as when the setting is Under Menu Bar Icon.
enum RecordingOverlayPlacement {
    struct Metrics: Equatable {
        /// The overlay's visible circle; the panel around it adds its shadow padding.
        var size: CGFloat
        /// Air between the circle and the line of text it sits by.
        var textGap: CGFloat
        /// The least the circle keeps from the edges of the visible frame (and, in the window
        /// fallback, from the window's bottom).
        var screenMargin: CGFloat
        /// How far outside its field a caret may be and still count as inside it (insets and
        /// rounding differ between apps).
        var fieldSlack: CGFloat
        /// A field up to this tall is a line or a few (a search field, a chat box), so the
        /// circle may go above it. Above a whole document is too far from where the eye is.
        var tallestSmallField: CGFloat

        var halfSize: CGFloat { size / 2 }
    }

    struct Display: Equatable {
        /// The whole screen: which screen a caret is on.
        var frame: CGRect
        /// What the overlay is kept inside of (no menu bar, no Dock).
        var visibleFrame: CGRect
    }

    enum Source: String, Equatable {
        case insertionPoint = "caret"
        case field
        case window
        /// Under the status item: no geometry, or none usable.
        case statusItem = "status item"
    }

    struct Placement: Equatable {
        var source: Source
        /// The circle's frame on screen; nil for `.statusItem`, which the controller places
        /// from the status item's button.
        var frame: CGRect?
        /// The circle sits above what it's placed by, so it grows upward from its bottom edge.
        var isAbove = false
    }

    /// Where the circle goes for `geometry`, trying caret → field → window → status item.
    static func place(geometry: FocusedTextGeometry?, displays: [Display], metrics: Metrics) -> Placement {
        guard let geometry else { return Placement(source: .statusItem) }
        if let caret = geometry.insertionPoint,
           let placed = beside(caret, field: geometry.field, displays: displays, metrics: metrics) {
            return placed
        }
        if let field = geometry.field, let placed = beside(field: field, displays: displays, metrics: metrics) {
            return placed
        }
        if let window = geometry.window, let placed = inside(window: window, displays: displays, metrics: metrics) {
            return placed
        }
        return Placement(source: .statusItem)
    }

    /// Whether an answer that arrives after the overlay is already showing is worth moving it
    /// for. Only from a stand-in (the window, the status item) to the text itself: an overlay
    /// that's already by the text stays put, and nothing moves it away from the text.
    static func isWorthMoving(from shown: Source, to found: Source) -> Bool {
        (shown == .window || shown == .statusItem) && (found == .insertionPoint || found == .field)
    }

    // MARK: - Each place

    private static func beside(
        _ caret: FocusedTextGeometry.InsertionPoint,
        field: CGRect?,
        displays: [Display],
        metrics: Metrics
    ) -> Placement? {
        let rect = caret.rect
        guard isFinite(rect), rect.height >= 2, rect.width >= 0 else { return nil }
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        guard let display = displays.first(where: { $0.frame.contains(middle) }) else { return nil }
        let visible = display.visibleFrame
        // A selection of many lines says little about where the words will go.
        guard rect.height <= visible.height / 2 else { return nil }
        // A caret outside its field is text scrolled out of view, or an app answering nonsense.
        // A box that may be one line up may sit just above the field, on its first line.
        if let field, isFinite(field) {
            let reach = field.insetBy(dx: -metrics.fieldSlack, dy: -metrics.fieldSlack)
            let oneLineDown = CGPoint(x: middle.x, y: middle.y - rect.height)
            guard reach.contains(middle) || (caret.mayBeOneLineUp && reach.contains(oneLineDown)) else { return nil }
        }

        // Room for one more line when the box may be that of the line above.
        let lineBelow = caret.mayBeOneLineUp ? rect.height : 0
        let below = rect.minY - lineBelow - metrics.textGap - metrics.size
        let above = rect.maxY + metrics.textGap
        let y: CGFloat
        let isAbove: Bool
        if below >= visible.minY + metrics.screenMargin {
            (y, isAbove) = (below, false)
        } else if above + metrics.size <= visible.maxY - metrics.screenMargin {
            (y, isAbove) = (above, true)
        } else {
            return nil
        }
        let x = centred(on: withinField(rect.midX, field: field, metrics: metrics), within: visible, metrics: metrics)
        return Placement(source: .insertionPoint, frame: circle(centreX: x, minY: y, metrics: metrics), isAbove: isAbove)
    }

    private static func beside(field: CGRect, displays: [Display], metrics: Metrics) -> Placement? {
        guard isFinite(field), field.width >= metrics.halfSize, field.height >= metrics.halfSize,
              let (visible, part) = showing(field, on: displays) else { return nil }
        let below = field.minY - metrics.textGap - metrics.size
        let above = field.maxY + metrics.textGap
        let y: CGFloat
        let isAbove: Bool
        if field.minY >= visible.minY, below >= visible.minY + metrics.screenMargin {
            (y, isAbove) = (below, false)
        } else if field.height <= metrics.tallestSmallField, field.maxY <= visible.maxY,
                  above + metrics.size <= visible.maxY - metrics.screenMargin {
            (y, isAbove) = (above, true)
        } else if part.height >= metrics.size + 2 * metrics.screenMargin {
            // No room around it: along the bottom of the part of the field that's on screen.
            (y, isAbove) = (part.minY + metrics.screenMargin, true)
        } else {
            return nil
        }
        let x = centred(on: part.midX, within: visible, metrics: metrics)
        return Placement(source: .field, frame: circle(centreX: x, minY: y, metrics: metrics), isAbove: isAbove)
    }

    /// Inside the window, at the bottom centre of the part of it that's on screen.
    private static func inside(window: CGRect, displays: [Display], metrics: Metrics) -> Placement? {
        guard isFinite(window), let (visible, part) = showing(window, on: displays) else { return nil }
        // The circle must fit inside the part that shows, or it would sit over another window.
        guard part.width >= metrics.size + 2 * metrics.screenMargin,
              part.height >= metrics.size + 2 * metrics.screenMargin else { return nil }
        let x = centred(on: part.midX, within: visible, metrics: metrics)
        return Placement(source: .window, frame: circle(centreX: x, minY: part.minY + metrics.screenMargin, metrics: metrics), isAbove: true)
    }

    // MARK: - Helpers

    /// Where the circle's centre goes along the line: on `x`, moved no further than it takes to
    /// stay between the field's left and right edges (which it may touch). A field narrower than
    /// the circle gets it centred on the field. Without a field, `x` as it is.
    static func withinField(_ x: CGFloat, field: CGRect?, metrics: Metrics) -> CGFloat {
        guard let field, isFinite(field) else { return x }
        let minX = field.minX + metrics.halfSize
        let maxX = field.maxX - metrics.halfSize
        return minX <= maxX ? min(max(x, minX), maxX) : field.midX
    }

    /// As near to `x` as the circle can be centred while staying inside the visible frame.
    private static func centred(on x: CGFloat, within visible: CGRect, metrics: Metrics) -> CGFloat {
        let minX = visible.minX + metrics.halfSize + metrics.screenMargin
        let maxX = visible.maxX - metrics.halfSize - metrics.screenMargin
        return minX <= maxX ? min(max(x, minX), maxX) : visible.midX
    }

    /// The visible frame of the display that shows most of `rect`, and the part of `rect` there.
    private static func showing(_ rect: CGRect, on displays: [Display]) -> (visible: CGRect, part: CGRect)? {
        displays
            .map { (visible: $0.visibleFrame, part: rect.intersection($0.visibleFrame)) }
            .filter { !$0.part.isNull && !$0.part.isEmpty }
            .max { $0.part.width * $0.part.height < $1.part.width * $1.part.height }
    }

    private static func circle(centreX: CGFloat, minY: CGFloat, metrics: Metrics) -> CGRect {
        CGRect(x: (centreX - metrics.halfSize).rounded(), y: minY.rounded(), width: metrics.size, height: metrics.size)
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite
            && [rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite)
    }
}
