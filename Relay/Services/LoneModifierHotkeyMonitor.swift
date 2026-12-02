import CoreGraphics
import Foundation

/// Watches the keyboard system-wide for a lone-modifier shortcut (Right ⌥,
/// fn, …) and turns what it sees into dictation actions through a
/// `LoneModifierHotkeyMachine`.
///
/// Rides an `EventTap`, so the callback runs on the tap's own thread and
/// never waits on the main thread: a stalled main thread can't get the tap
/// disabled and the user's keystrokes dropped (the Esc tap's lesson, see
/// `RelayTests/esc-tap-stall-harness.swift`). The callback only copies the
/// event out and hands it to the main thread asynchronously, and it passes
/// every event through untouched — the modifier, and every ⌥-shortcut typed
/// with it, must keep working in the frontmost app. One tap sees Relay's own
/// windows too, so no local monitor is needed.
@MainActor
final class LoneModifierHotkeyMonitor {
    typealias Mode = LoneModifierHotkeyMachine.Mode
    typealias Action = LoneModifierHotkeyMachine.Action

    private var machine: LoneModifierHotkeyMachine
    /// Read at every event; the machine latches it when the key goes down.
    private let mode: @MainActor () -> Mode
    private let onAction: @MainActor (Action) -> Void
    nonisolated(unsafe) private var tap: EventTap?
    /// Retained for the tap's lifetime; the tap callback reaches the monitor
    /// through it. Released only after `EventTap.stop()` has joined the tap
    /// thread, so the callback never sees it freed.
    nonisolated(unsafe) private var sink: Unmanaged<LoneModifierTapSink>?
    private var confirmation: DispatchWorkItem?
    private var confirmationDeadline: TimeInterval?

    /// Keys for the hotkey and for anything typed with it, plus clicks: an
    /// ⌥-click is the modifier in use, not dictation.
    private static let eventsOfInterest: CGEventMask = [
        CGEventType.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ].reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }

    init(
        key: ModifierKey,
        mode: @escaping @MainActor () -> Mode,
        onAction: @escaping @MainActor (Action) -> Void
    ) {
        self.machine = LoneModifierHotkeyMachine(key: key)
        self.mode = mode
        self.onAction = onAction
    }

    var key: ModifierKey { machine.key }
    var isRunning: Bool { tap != nil }

    /// Installs the tap. False when it can't be created (no Accessibility).
    @discardableResult
    func start() -> Bool {
        stop()
        let sink = LoneModifierTapSink { [weak self] item in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(item) }
            }
        }
        let retained = Unmanaged.passRetained(sink)
        guard let tap = EventTap(
            eventsOfInterest: Self.eventsOfInterest,
            callback: loneModifierTapCallback,
            userInfo: retained.toOpaque()
        ) else {
            retained.release()
            return false
        }
        self.tap = tap
        self.sink = retained
        return true
    }

    /// Removes the tap. A hold in progress is cancelled: its release would
    /// never be seen, leaving the recording running with no way to end it
    /// by key.
    func stop() {
        tap?.stop()
        tap = nil
        sink?.release()
        sink = nil
        cancelConfirmation()
        if let action = machine.reset() {
            onAction(action)
        }
    }

    private func receive(_ item: LoneModifierTapSink.Item) {
        // Events already queued when the tap was stopped.
        guard isRunning else { return }
        switch item {
        case .reset:
            // macOS switched the tap off and it re-armed itself; events may
            // have been missed, so key state can't be trusted.
            cancelConfirmation()
            if let action = machine.reset() { onAction(action) }
        case .event(let event):
            let actions = machine.handle(event, mode: mode())
            scheduleConfirmation()
            actions.forEach(onAction)
        }
    }

    /// Confirms a pending hold when its delay runs out, unless something
    /// spoils it first.
    private func scheduleConfirmation() {
        let deadline = machine.deadline
        guard deadline != confirmationDeadline else { return }
        cancelConfirmation()
        guard let deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.confirm() }
        }
        confirmation = work
        confirmationDeadline = deadline
        let wait = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func confirm() {
        confirmation = nil
        confirmationDeadline = nil
        if let action = machine.advance(to: ProcessInfo.processInfo.systemUptime) {
            onAction(action)
        } else {
            scheduleConfirmation() // woke a hair early
        }
    }

    private func cancelConfirmation() {
        confirmation?.cancel()
        confirmation = nil
        confirmationDeadline = nil
    }

    deinit {
        tap?.stop()
        sink?.release()
    }
}

/// What the tap thread hands to the main thread.
private final class LoneModifierTapSink: @unchecked Sendable {
    enum Item: Sendable {
        case event(LoneModifierEvent)
        case reset
    }

    let deliver: @Sendable (Item) -> Void

    init(deliver: @escaping @Sendable (Item) -> Void) {
        self.deliver = deliver
    }
}

/// Runs on EventTap's thread. Copies the event out, stamps it, and always
/// passes it on.
private func loneModifierTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let passThrough = Unmanaged.passUnretained(event)
    guard let refcon else { return passThrough }
    let sink = Unmanaged<LoneModifierTapSink>.fromOpaque(refcon).takeUnretainedValue()

    let kind: LoneModifierEvent.Kind
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        sink.deliver(.reset)
        return passThrough
    case .keyDown: kind = .keyDown
    case .keyUp: kind = .keyUp
    case .flagsChanged: kind = .flagsChanged
    case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
    default: return passThrough
    }
    sink.deliver(.event(LoneModifierEvent(
        kind: kind,
        keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
        flags: event.flags.rawValue,
        time: ProcessInfo.processInfo.systemUptime
    )))
    return passThrough
}
