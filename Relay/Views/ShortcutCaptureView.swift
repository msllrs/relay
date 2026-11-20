import SwiftUI

// MARK: - Shortcut Capture

/// NSViewRepresentable that captures the next keyDown event with modifier flags.
struct ShortcutCaptureView: NSViewRepresentable {
    /// Whether a modifier pressed and released on its own records as a
    /// lone-modifier shortcut ("Right ⌥").
    var allowsLoneModifier = false
    let onCapture: (KeyboardShortcutModel) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> ShortcutCaptureNSView {
        let view = ShortcutCaptureNSView()
        view.allowsLoneModifier = allowsLoneModifier
        view.onCapture = onCapture
        view.onCancel = onCancel
        return view
    }

    func updateNSView(_ nsView: ShortcutCaptureNSView, context: Context) {}
}

final class ShortcutCaptureNSView: NSView {
    var onCapture: ((KeyboardShortcutModel) -> Void)?
    var onCancel: (() -> Void)?
    var allowsLoneModifier = false
    /// Unrestricted: whichever modifier gets double-tapped becomes the shortcut.
    private var doubleTap = ModifierDoubleTapDetector()
    /// The single modifier down since everything was last released, if
    /// nothing else has been pressed with it.
    private var loneCandidate: ModifierKey?
    /// Something besides one modifier went down; wait for every key to lift
    /// before a lone press can count again.
    private var sawOtherInput = false
    /// A lone modifier released and waiting out the double-tap window: a
    /// second press inside it makes a double-tap instead.
    private var pendingLone: DispatchWorkItem?

    override var acceptsFirstResponder: Bool { true }

    /// A modifier tapped twice on its own records a double-tap shortcut; one
    /// pressed and released on its own records a lone modifier, side and all
    /// (the recorder pattern is Voiced's HotkeyRecorder, MIT, Copyright (c)
    /// 2026 Eric Zakariasson).
    override func flagsChanged(with event: NSEvent) {
        if let modifier = doubleTap.flagsChanged(event.modifierFlags, at: event.timestamp) {
            dropPendingLone()
            onCapture?(.doubleTap(modifier))
            return
        }
        guard allowsLoneModifier else { return }

        let flags = UInt64(event.modifierFlags.rawValue)
        if flags & EventFlagMask.allGeneric != 0 {
            dropPendingLone()
            if loneCandidate == nil, !sawOtherInput, let key = ModifierKey(rawValue: event.keyCode) {
                loneCandidate = key
            } else {
                // A second modifier joined: the start of a chord, not a lone key.
                loneCandidate = nil
                sawOtherInput = true
            }
        } else if let key = loneCandidate {
            loneCandidate = nil
            let commit = DispatchWorkItem { [weak self] in
                self?.pendingLone = nil
                self?.onCapture?(.loneModifier(key))
            }
            pendingLone = commit
            DispatchQueue.main.asyncAfter(deadline: .now() + ModifierDoubleTapDetector.window, execute: commit)
        } else {
            sawOtherInput = false
        }
    }

    private func dropPendingLone() {
        pendingLone?.cancel()
        pendingLone = nil
    }

    /// Claim first responder the moment we land in a window. SwiftUI gives no
    /// guarantee about when it attaches the NSView to its window relative to
    /// makeNSView (on Sequoia it happened *after* a deferred main-queue block
    /// had already run against a nil window, leaving the recorder unfocused
    /// and stuck on "Press shortcut..."). Hooking the attach itself works for
    /// every ordering.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Closed with a lone tap still pending: it must not land afterwards.
        if window == nil { dropPendingLone() }
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        doubleTap.keyDown()
        dropPendingLone()
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // A key typed with a modifier makes that modifier part of a chord.
        loneCandidate = nil
        sawOtherInput = !modifiers.isEmpty

        // Escape cancels
        if event.keyCode == 53 {
            onCancel?()
            return
        }

        // Require at least one modifier
        guard modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) else {
            return
        }

        let shortcut = KeyboardShortcutModel(
            keyCode: event.keyCode,
            modifiers: modifiers.rawValue
        )
        onCapture?(shortcut)
    }
}
