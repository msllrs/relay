import Foundation

// Hold semantics ported from Voiced (https://github.com/ericzakariasson/voiced),
// MIT License, Copyright (c) 2026 Eric Zakariasson: HotkeyStateMachine's
// modifier-only path and DictationController's minimum hold.

/// A keyboard or mouse event reduced to what the lone-modifier hotkey needs,
/// stamped with the time it was seen (`ProcessInfo.systemUptime`, the clock
/// `advance(to:)` is driven with).
struct LoneModifierEvent: Equatable, Sendable {
    enum Kind: Sendable {
        case keyDown
        case keyUp
        case flagsChanged
        case mouseDown
    }

    var kind: Kind
    var keyCode: UInt16
    /// Raw `CGEventFlags`, device bits included.
    var flags: UInt64
    var time: TimeInterval
}

/// Turns a stream of events into dictation actions for a shortcut that is a
/// single modifier key on its own (Right ⌥, fn, …). Carbon hotkeys can't
/// express a bare modifier, so this is fed from a pass-through event tap.
///
/// The modifier must keep working normally everywhere else: nothing here
/// ever consumes an event, and anything pressed with the modifier (⌥A, ⌥@,
/// ⌘ joining, ⌥-click) means the user is using it as a modifier, not
/// dictating.
///
/// - Hold (push-to-talk): held alone for `holdDelay` begins, release ends.
///   Anything else inside the delay quietly passes through and spoils the
///   hold. Once recording, keys, modifiers and clicks pass through and the
///   recording carries on until the release: Relay captures while dictating
///   (⌘⇧4 screenshots, ⌘C into the stack, capture-on-click, a typed note).
///   Voiced cancels on any key instead; here Esc is the cancel, handled by
///   Relay's own Esc tap.
/// - Toggle: a clean press and release toggles. It fires on release, not
///   press, because only then is it known nothing was typed with it.
struct LoneModifierHotkeyMachine: Sendable {
    enum Mode: Sendable {
        case hold
        case toggle
    }

    enum Action: Equatable, Sendable {
        case begin
        case end
        case cancel
        case toggle
    }

    /// How long the modifier must be held alone before a hold begins.
    /// Voiced's minimum hold: long enough that the modifier half of a typed
    /// ⌥-shortcut never gets there, short enough not to feel laggy. Relay's
    /// pre-roll keeps the first words when the mic stays armed.
    static let holdDelay: TimeInterval = 0.25

    let key: ModifierKey

    private enum State: Sendable {
        case idle
        /// Down on its own; `mode` latched at the press.
        case pressed(Mode, at: TimeInterval)
        /// A hold that began and hasn't ended.
        case active
        /// Down, but used with something else. Waits for the release.
        case spoiled
    }

    private var state = State.idle
    private var modifierIsDown = false

    init(key: ModifierKey) {
        self.key = key
    }

    var isActive: Bool {
        if case .active = state { return true }
        return false
    }

    /// When a pending hold should be confirmed: call `advance(to:)` then.
    var deadline: TimeInterval? {
        if case .pressed(.hold, let at) = state { return at + Self.holdDelay }
        return nil
    }

    /// Feed one event. `mode` only matters for a press of the key, where it
    /// is latched for that press. Usually returns at most one action; a
    /// release seen after the delay whose confirmation hadn't run yet
    /// returns `[.begin, .end]`.
    mutating func handle(_ event: LoneModifierEvent, mode: Mode) -> [Action] {
        if event.kind == .flagsChanged, event.keyCode == key.rawValue {
            return handleOwnKey(event, mode: mode)
        }

        // Every real event reports the modifiers held right now. If ours is
        // missing, its release was lost (the tap was disabled, secure input
        // hid it): don't stay "down" forever, and end the recording as the
        // release would have. Other modifiers joining or leaving mid-hold
        // still carry our bit, so they never land here. Clicks are left out.
        if modifierIsDown, event.kind != .keyUp, event.kind != .mouseDown,
           event.flags & key.genericMask == 0 {
            let wasActive = isActive
            modifierIsDown = false
            state = .idle
            return wasActive ? [.end] : []
        }

        switch (event.kind, state) {
        case (.keyUp, _):
            // A key that was already down when the modifier went down.
            return []
        case (.mouseDown, .pressed):
            state = .spoiled
            return []
        case (.mouseDown, _):
            return []
        case (_, .pressed):
            // Typed with the modifier inside the delay: a shortcut or a
            // character, never dictation. A late-running confirmation would
            // begin and cancel at once, so drop it the same way.
            state = .spoiled
            return []
        case (_, .active):
            // A screenshot, a copy, a note: let it through and keep going.
            return []
        default:
            return []
        }
    }

    /// Confirm a pending hold once the delay has passed.
    mutating func advance(to time: TimeInterval) -> Action? {
        guard let deadline, time >= deadline else { return nil }
        state = .active
        return .begin
    }

    /// Forget all key state, e.g. when the tap was switched off and events
    /// may have been missed. Returns `.cancel` when a hold was in progress.
    /// (`.cancel` comes only from here: nothing typed during a hold cancels.)
    mutating func reset() -> Action? {
        let wasActive = isActive
        state = .idle
        modifierIsDown = false
        return wasActive ? .cancel : nil
    }

    private mutating func handleOwnKey(_ event: LoneModifierEvent, mode: Mode) -> [Action] {
        let pressed = key.isPressed(flags: event.flags, wasPressed: modifierIsDown)
        if pressed, !modifierIsDown {
            modifierIsDown = true
            state = key.otherModifiersHeld(flags: event.flags)
                ? .spoiled
                : .pressed(mode, at: event.time)
            return []
        }
        if !pressed, modifierIsDown {
            modifierIsDown = false
            let was = state
            state = .idle
            switch was {
            case .pressed(.hold, let at):
                // Held long enough; the confirmation just hadn't had its turn.
                return event.time - at >= Self.holdDelay ? [.begin, .end] : []
            case .pressed(.toggle, _):
                return [.toggle]
            case .active:
                return [.end]
            case .idle, .spoiled:
                return []
            }
        }
        return []
    }
}
