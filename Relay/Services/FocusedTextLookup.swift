import AppKit
import os.log

/// Why Next to Text put the overlay where it did: decisions only, never the text or where it is.
let nextToTextLog = Logger(subsystem: "com.msllrs.relay", category: "NextToText")

// Ported from Voiced's PillTextLookup (Voiced/Indicator/PillTextLookup.swift),
// MIT License, Copyright (c) 2026 Eric Zakariasson. https://github.com/ericzakariasson/voiced

/// One recording's question to the app being typed into: where is its text cursor?
///
/// Asked when the overlay is about to show, off the main thread so a slow app delays nothing
/// (each Accessibility call has `FocusedTextLocator.timeout`). An answer for an earlier
/// recording is dropped.
///
/// One exception to "one question": a Chromium or Electron app with its accessibility off has
/// nothing to say the first time. It gets the role read that switches its tree on (each time it
/// has gone quiet, as Chromium switches the tree off again; see `AccessibilityWake`), is asked
/// again a few times while the recording continues, and the first answer with a caret or field
/// is handed on as a later answer, so the overlay can move to the text.
///
/// Nothing asked is stored or sent; the geometry only places the overlay.
@MainActor
final class FocusedTextLookup {
    /// Each answer for the recording under way: the first, and at most one later one.
    var onAnswer: (_ geometry: FocusedTextGeometry, _ isLater: Bool) -> Void = { _, _ in }

    /// One run of an app: a process identifier can be handed out again after the app quits.
    private struct Run: Hashable {
        var pid: pid_t
        var launched: Date?
    }

    private var generation = 0
    private var isActive = false
    /// What each running app is built on, found from its bundle once per run.
    private var kinds: [Run: AppKind] = [:]
    /// More apps than anyone runs at once; past it the cache starts over.
    private static let cacheLimit = 64

    /// Asks `app` where its text is. Without the Accessibility permission nothing is asked and
    /// the answer is empty, so the overlay goes under the status item.
    func begin(app: NSRunningApplication) {
        generation += 1
        isActive = true
        let generation = generation
        // Accessibility measures from the top of the primary display, AppKit from its bottom.
        let isTrusted = AXIsProcessTrusted()
        guard isTrusted, !app.isTerminated, app.processIdentifier != getpid(),
              let primaryDisplayHeight = NSScreen.screens.first?.frame.height else {
            if !isTrusted {
                // A debug build's grant stops matching when its signature changes (see build-app.sh).
                nextToTextLog.notice("No Accessibility permission: the overlay goes under the status item")
            }
            onAnswer(FocusedTextGeometry(), false)
            return
        }
        let pid = app.processIdentifier
        let run = Run(pid: pid, launched: app.launchDate)
        let knownKind = kinds[run]
        let bundle = app.bundleURL

        Task.detached(priority: .userInitiated) { [weak self] in
            let answer = FocusedTextLocator.locate(pid: pid, primaryDisplayHeight: primaryDisplayHeight)
            // The answer first: the overlay doesn't wait for the read below.
            await self?.receive(answer.geometry, isLater: false, for: generation)

            // Only bundles in the standard application folders are looked into (see AppKind).
            let kind = knownKind ?? AppKind.of(bundle: bundle)
            await self?.remember(kind, of: run)
            guard AccessibilityWake.isCalledFor(kind: kind, focusResult: answer.focusResult) else { return }
            let began = ContinuousClock.now
            guard FocusedTextLocator.readApplicationRole(pid: pid) == 0 else { return }

            // The app builds its tree now. Ask the same questions again while recording.
            for delay in AccessibilityWake.askAgainAfter {
                try? await Task.sleep(until: began + delay, clock: .continuous)
                guard await self?.isCurrent(generation) == true else { return }
                let later = FocusedTextLocator.locate(pid: pid, primaryDisplayHeight: primaryDisplayHeight)
                if later.geometry.insertionPoint != nil || later.geometry.field != nil {
                    await self?.receive(later.geometry, isLater: true, for: generation)
                    return
                }
            }
        }
    }

    /// The recording ended or the overlay hid: nothing more is asked or handed on for it.
    func end() {
        isActive = false
    }

    private func isCurrent(_ generation: Int) -> Bool {
        isActive && self.generation == generation
    }

    private func receive(_ geometry: FocusedTextGeometry, isLater: Bool, for generation: Int) {
        guard isCurrent(generation) else { return }
        onAnswer(geometry, isLater)
    }

    private func remember(_ kind: AppKind, of run: Run) {
        if kinds.count >= Self.cacheLimit { kinds.removeAll() }
        kinds[run] = kind
    }
}
