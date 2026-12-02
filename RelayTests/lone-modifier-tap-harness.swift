// Standalone test harness: a lone-modifier shortcut fed by real events.
// Run with:
//   cat Relay/Services/EventTap.swift Relay/Models/ModifierKey.swift \
//       Relay/Services/LoneModifierHotkeyMachine.swift Relay/Services/LoneModifierHotkeyMonitor.swift \
//       RelayTests/lone-modifier-tap-harness.swift > /tmp/lmt-test.swift && swift /tmp/lmt-test.swift
// Exits non-zero on failure. Needs Accessibility for the terminal: it posts
// synthetic Right ⌥ / Left ⌥ / ⌘ / ⇧ flagsChanged events and ⌥F19 and ⌥⌘⇧F19
// presses (which no app acts on), always releasing every modifier it pressed. Typing while it
// runs can make it fail.
//
// Installs the same monitor Relay does for a Right ⌥ shortcut and checks
// what it reports for holds, taps, the other side, ⌥F19 typed inside the
// start delay, and a ⌘⇧F19 combo typed mid-recording — and, from a listen-only tap further down the chain, that every
// event it saw still reached the session: the modifier must keep working
// in other apps. A main-thread stall mid-hold must not lose the release.

import CoreGraphics
import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok {
        print("PASS \(name)")
    } else {
        print("FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
        failures += 1
    }
}

let marker: Int64 = 0x4C4F4E45 // "LONE", so only our events are counted
let f19: CGKeyCode = 0x50
let source = CGEventSource(stateID: .privateState)

/// Counts our marked events as they leave the tap chain.
final class Observer: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    func record() { lock.lock(); seen += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return seen }
}
let observer = Observer()
let observerCallback: CGEventTapCallBack = { _, _, event, refcon in
    if event.getIntegerValueField(.eventSourceUserData) == marker, let refcon {
        Unmanaged<Observer>.fromOpaque(refcon).takeUnretainedValue().record()
    }
    return Unmanaged.passUnretained(event)
}
let ready = DispatchSemaphore(value: 0)
Thread {
    let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        | CGEventMask(1 << CGEventType.keyUp.rawValue)
        | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
    guard let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: mask, callback: observerCallback,
        userInfo: Unmanaged.passUnretained(observer).toOpaque()
    ) else {
        print("FAIL could not create the observer tap (grant the terminal Accessibility / Input Monitoring)")
        exit(1)
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    ready.signal()
    CFRunLoopRun()
}.start()
ready.wait()

var posted = 0
func post(_ event: CGEvent) {
    event.setIntegerValueField(.eventSourceUserData, value: marker)
    event.post(tap: .cgSessionEventTap)
    posted += 1
}
func modifier(_ key: ModifierKey, down: Bool, alsoHeld: UInt64 = 0) {
    let e = CGEvent(keyboardEventSource: source, virtualKey: key.rawValue, keyDown: down)!
    e.type = .flagsChanged
    e.flags = CGEventFlags(rawValue: (down ? key.genericMask | (key.deviceMask ?? 0) : 0) | alsoHeld | 0x100)
    post(e)
}
func f19Press(flags: UInt64) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: source, virtualKey: f19, keyDown: down)!
        e.flags = CGEventFlags(rawValue: flags | 0x100)
        post(e)
    }
}
/// Never leave a modifier down, whatever happens.
func releaseAll() {
    for key in [ModifierKey.rightOption, .leftOption, .leftCommand, .leftShift] {
        modifier(key, down: false)
    }
}
atexit { releaseAll() }

func run(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

// The monitor is main-actor bound, like the rest of HotkeyManager.
MainActor.assumeIsolated {
    var mode = LoneModifierHotkeyMachine.Mode.hold
    var actions: [LoneModifierHotkeyMachine.Action] = []
    let monitor = LoneModifierHotkeyMonitor(key: .rightOption, mode: { mode }) { actions.append($0) }
    guard monitor.start() else {
        print("FAIL could not create the hotkey tap (grant the terminal Accessibility)")
        exit(1)
    }
    let rightOption = ModifierKey.rightOption
    let optionHeld = rightOption.genericMask | rightOption.deviceMask!
    let hold = LoneModifierHotkeyMachine.holdDelay

    func scenario(_ name: String, _ expected: [LoneModifierHotkeyMachine.Action], _ body: () -> Void) {
        actions = []
        body()
        run(0.2) // let the last events reach the main thread
        check(name, actions == expected, "got \(actions)")
    }

    scenario("holding Right ⌥ begins after the delay and ends on release", [.begin, .end]) {
        modifier(.rightOption, down: true)
        run(hold + 0.25)
        modifier(.rightOption, down: false)
    }

    scenario("a quick Right ⌥ tap in hold mode does nothing", []) {
        modifier(.rightOption, down: true)
        run(0.05)
        modifier(.rightOption, down: false)
        run(hold + 0.1)
    }

    scenario("Right ⌥ + F19 typed inside the delay never starts", []) {
        modifier(.rightOption, down: true)
        run(0.05)
        f19Press(flags: optionHeld)
        run(hold + 0.2)
        modifier(.rightOption, down: false)
    }

    // A screenshot-style combo mid-dictation (⌘⇧ + F19 standing in for 4,
    // so nothing real is captured): the recording runs on to the release.
    scenario("⌘⇧F19 typed while recording doesn't cancel", [.begin, .end]) {
        let cmd = ModifierKey.leftCommand.genericMask | ModifierKey.leftCommand.deviceMask!
        let shift = ModifierKey.leftShift.genericMask | ModifierKey.leftShift.deviceMask!
        modifier(.rightOption, down: true)
        run(hold + 0.15)
        modifier(.leftCommand, down: true, alsoHeld: optionHeld)
        modifier(.leftShift, down: true, alsoHeld: optionHeld | cmd)
        f19Press(flags: optionHeld | cmd | shift)
        modifier(.leftShift, down: false, alsoHeld: optionHeld | cmd)
        modifier(.leftCommand, down: false, alsoHeld: optionHeld)
        run(0.1)
        modifier(.rightOption, down: false)
    }

    scenario("holding Left ⌥ does nothing", []) {
        modifier(.leftOption, down: true)
        run(hold + 0.2)
        modifier(.leftOption, down: false)
    }

    // The release lands while the main thread is stalled past the tap timeout.
    // The tap must not wait on main, so nothing is lost: the release is seen
    // late and the hold still ends.
    scenario("a main-thread stall mid-hold still ends the hold", [.begin, .end]) {
        modifier(.rightOption, down: true)
        run(hold + 0.15)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { modifier(.rightOption, down: false) }
        usleep(1_500_000)
    }

    mode = .toggle
    scenario("a clean Right ⌥ tap toggles with push-to-talk off", [.toggle]) {
        modifier(.rightOption, down: true)
        run(0.05)
        modifier(.rightOption, down: false)
    }

    scenario("Right ⌥ + F19 doesn't toggle", []) {
        modifier(.rightOption, down: true)
        f19Press(flags: optionHeld)
        modifier(.rightOption, down: false)
    }

    run(0.3)
    check("every event passed through to the session", observer.count == posted, "saw \(observer.count) of \(posted)")

    mode = .hold
    modifier(.rightOption, down: true)
    run(hold + 0.15)
    actions = []
    monitor.stop()
    check("stopping mid-hold cancels it", actions == [.cancel], "got \(actions)")
    releaseAll()
    run(0.2)
    check("a stopped monitor reports nothing", actions == [.cancel], "got \(actions)")
}

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All lone-modifier tap checks passed")
