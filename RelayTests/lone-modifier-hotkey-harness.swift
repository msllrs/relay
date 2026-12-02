// Standalone test harness for LoneModifierHotkeyMachine (XCTest needs Xcode,
// which this machine doesn't have). Run with:
//   cat Relay/Models/ModifierKey.swift Relay/Services/LoneModifierHotkeyMachine.swift \
//       RelayTests/lone-modifier-hotkey-harness.swift > /tmp/lm-test.swift && swift /tmp/lm-test.swift
// Exits non-zero on failure.
//
// A lone modifier (Right ⌥, fn, …) as the dictation shortcut. Hold mode:
// held alone past the start delay begins and release ends; anything else
// inside the delay spoils it, but once recording, keys pass through and the
// recording carries on (screenshots, ⌘C into the stack, notes) until the
// release. Toggle mode: a clean press and release toggles. Either way
// ⌥-shortcuts typed in other apps must never start a recording. Cases are
// adapted from Voiced's HotkeyStateMachineTests (MIT, Copyright (c) 2026
// Eric Zakariasson); unlike Voiced, keys don't cancel a running recording.

import Foundation

var failures = 0
func expect<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
    if actual == expected {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name): expected \(expected), got \(actual)")
        failures += 1
    }
}

typealias Machine = LoneModifierHotkeyMachine
typealias Event = LoneModifierEvent

enum Flags {
    static let none: UInt64 = 0x100 // NX_NONCOALSESCEDMASK, set on real events
    static let rightOption: UInt64 = none | EventFlagMask.option | EventFlagMask.rightOption
    static let leftOption: UInt64 = none | EventFlagMask.option | EventFlagMask.leftOption
    static let bothOptions: UInt64 = rightOption | leftOption
    static let leftCommand: UInt64 = none | EventFlagMask.command | EventFlagMask.leftCommand
    static let rightCommand: UInt64 = none | EventFlagMask.command | EventFlagMask.rightCommand
    static let commandAndRightOption: UInt64 = leftCommand | rightOption
    static let function: UInt64 = none | EventFlagMask.function
    static let capsLock: UInt64 = 0x0001_0000
}

let letterA: UInt16 = 0
let digitTwo: UInt16 = 19
let escape: UInt16 = 53
let delay = Machine.holdDelay

func flags(_ key: ModifierKey, _ f: UInt64, at t: TimeInterval) -> Event {
    Event(kind: .flagsChanged, keyCode: key.rawValue, flags: f, time: t)
}
func keyDown(_ code: UInt16, _ f: UInt64 = Flags.none, at t: TimeInterval) -> Event {
    Event(kind: .keyDown, keyCode: code, flags: f, time: t)
}
func keyUp(_ code: UInt16, _ f: UInt64 = Flags.none, at t: TimeInterval) -> Event {
    Event(kind: .keyUp, keyCode: code, flags: f, time: t)
}
func mouseDown(_ f: UInt64, at t: TimeInterval) -> Event {
    Event(kind: .mouseDown, keyCode: 0, flags: f, time: t)
}

// MARK: - Hold mode

// The headline case: hold Right ⌥ past the delay to begin, release to end.
do {
    var m = Machine(key: .rightOption)
    expect("hold: press alone does nothing yet", m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold), [])
    expect("hold: start is scheduled after the delay", m.deadline, delay)
    expect("hold: too early to begin", m.advance(to: delay / 2), nil)
    expect("hold: begins once held past the delay", m.advance(to: delay), .begin)
    expect("hold: active while held", m.isActive, true)
    expect("hold: nothing left scheduled", m.deadline, nil)
    expect("hold: advancing again does nothing", m.advance(to: 1), nil)
    expect("hold: release ends", m.handle(flags(.rightOption, Flags.none, at: 2), mode: .hold), [.end])
    expect("hold: idle after release", m.isActive, false)
}

// A quick tap in hold mode is dropped silently, as in Voiced's minimum hold.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("hold: quick tap does nothing", m.handle(flags(.rightOption, Flags.none, at: 0.1), mode: .hold), [])
    expect("hold: quick tap leaves nothing scheduled", m.deadline, nil)
    expect("hold: and nothing fires later", m.advance(to: 1), nil)
}

// The timer that confirms the hold can be late (main thread busy). A release
// stamped past the delay was a real hold: begin and end together.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("hold: late timer, release past the delay begins and ends",
           m.handle(flags(.rightOption, Flags.none, at: delay + 0.1), mode: .hold), [.begin, .end])
}

// Right ⌥ + letter (a shortcut or a special character like @ on some layouts)
// inside the delay passes through and never starts a recording.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("hold: ⌥A inside the delay does nothing", m.handle(keyDown(letterA, Flags.rightOption, at: 0.1), mode: .hold), [])
    expect("hold: and cancels the scheduled start", m.deadline, nil)
    expect("hold: the delay passing doesn't begin", m.advance(to: 1), nil)
    expect("hold: key up ignored", m.handle(keyUp(letterA, Flags.rightOption, at: 1.1), mode: .hold), [])
    expect("hold: second character ignored", m.handle(keyDown(digitTwo, Flags.rightOption, at: 1.2), mode: .hold), [])
    expect("hold: release after a shortcut does nothing", m.handle(flags(.rightOption, Flags.none, at: 1.5), mode: .hold), [])
    // The next hold on its own dictates again.
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 2), mode: .hold)
    expect("hold: next clean hold begins", m.advance(to: 2 + delay), .begin)
    expect("hold: and ends", m.handle(flags(.rightOption, Flags.none, at: 3), mode: .hold), [.end])
}

// Once recording, a key typed with the modifier passes through and the
// recording carries on until the release (unlike Voiced, which cancels).
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    expect("hold: a key while recording doesn't cancel", m.handle(keyDown(digitTwo, Flags.rightOption, at: 1), mode: .hold), [])
    expect("hold: still active after the key", m.isActive, true)
    expect("hold: repeats ignored", m.handle(keyDown(digitTwo, Flags.rightOption, at: 1.1), mode: .hold), [])
    expect("hold: key up ignored", m.handle(keyUp(digitTwo, Flags.rightOption, at: 1.2), mode: .hold), [])
    expect("hold: release still ends", m.handle(flags(.rightOption, Flags.none, at: 2), mode: .hold), [.end])
}

// Esc is left to Relay's Esc tap, which cancels the dictation itself.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    expect("hold: Esc while recording is left to the Esc tap", m.handle(keyDown(escape, Flags.rightOption, at: 1), mode: .hold), [])
}

// ⌘⇧4 while holding Right ⌥: a screenshot mid-dictation. ⌘ and ⇧ join and
// leave, 4 goes down and up; the recording runs until Right ⌥ lifts.
do {
    var m = Machine(key: .rightOption)
    let cmdShift = EventFlagMask.command | EventFlagMask.leftCommand | EventFlagMask.shift | EventFlagMask.leftShift
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    var fired: [Machine.Action] = []
    fired += m.handle(flags(.leftCommand, Flags.rightOption | EventFlagMask.command | EventFlagMask.leftCommand, at: 1), mode: .hold)
    fired += m.handle(flags(.leftShift, Flags.rightOption | cmdShift, at: 1.05), mode: .hold)
    fired += m.handle(keyDown(21, Flags.rightOption | cmdShift, at: 1.1), mode: .hold)
    fired += m.handle(keyUp(21, Flags.rightOption | cmdShift, at: 1.2), mode: .hold)
    fired += m.handle(flags(.leftShift, Flags.rightOption | EventFlagMask.command | EventFlagMask.leftCommand, at: 1.3), mode: .hold)
    fired += m.handle(flags(.leftCommand, Flags.rightOption, at: 1.35), mode: .hold)
    expect("screenshot: ⌘⇧4 while recording does nothing", fired, [])
    expect("screenshot: still active", m.isActive, true)
    expect("screenshot: release ends", m.handle(flags(.rightOption, Flags.none, at: 3), mode: .hold), [.end])
}

// Right ⌘ as the hotkey: ⇧4 while holding it makes ⌘⇧4 for the system.
// The release ends the recording whether ⇧ lifts first or last.
do {
    let shift = EventFlagMask.shift | EventFlagMask.leftShift
    var m = Machine(key: .rightCommand)
    _ = m.handle(flags(.rightCommand, Flags.rightCommand, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    var fired = m.handle(flags(.leftShift, Flags.rightCommand | shift, at: 1), mode: .hold)
    fired += m.handle(keyDown(21, Flags.rightCommand | shift, at: 1.1), mode: .hold)
    fired += m.handle(keyUp(21, Flags.rightCommand | shift, at: 1.2), mode: .hold)
    fired += m.handle(flags(.leftShift, Flags.rightCommand, at: 1.3), mode: .hold)
    expect("Right ⌘: ⇧4 while recording does nothing", fired, [])
    expect("Right ⌘: release ends", m.handle(flags(.rightCommand, Flags.none, at: 2), mode: .hold), [.end])

    var n = Machine(key: .rightCommand)
    _ = n.handle(flags(.rightCommand, Flags.rightCommand, at: 0), mode: .hold)
    _ = n.advance(to: delay)
    _ = n.handle(flags(.leftShift, Flags.rightCommand | shift, at: 1), mode: .hold)
    _ = n.handle(keyDown(21, Flags.rightCommand | shift, at: 1.1), mode: .hold)
    expect("Right ⌘: released before ⇧ still ends", n.handle(flags(.rightCommand, Flags.none | shift, at: 1.2), mode: .hold), [.end])
    expect("Right ⌘: ⇧ lifting after is nothing", n.handle(flags(.leftShift, Flags.none, at: 1.3), mode: .hold), [])
}

// Fast typing: a letter still down when the modifier goes down only comes up
// afterwards. Its key-up must not spoil the hold.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(keyDown(letterA, at: 0), mode: .hold)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0.05), mode: .hold)
    expect("hold: earlier key's release doesn't spoil", m.handle(keyUp(letterA, Flags.rightOption, at: 0.1), mode: .hold), [])
    expect("hold: still begins", m.advance(to: 0.05 + delay), .begin)
}

// Another modifier joining makes it a chord, not dictation.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("hold: ⌘ joining inside the delay does nothing",
           m.handle(flags(.leftCommand, Flags.commandAndRightOption, at: 0.1), mode: .hold), [])
    expect("hold: and nothing begins", m.advance(to: 1), nil)
    expect("hold: releases do nothing", m.handle(flags(.rightOption, Flags.leftCommand, at: 1.1), mode: .hold), [])

    var n = Machine(key: .rightOption)
    _ = n.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = n.advance(to: delay)
    expect("hold: ⌘ joining while recording doesn't cancel",
           n.handle(flags(.leftCommand, Flags.commandAndRightOption, at: 1), mode: .hold), [])
    expect("hold: ⌘ leaving doesn't end it", n.handle(flags(.leftCommand, Flags.rightOption, at: 1.1), mode: .hold), [])
    expect("hold: still active with ⌘ gone", n.isActive, true)
}

// Already holding another modifier when the hotkey goes down: a chord.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.leftCommand, Flags.leftCommand, at: 0), mode: .hold)
    expect("hold: ⌘ then Right ⌥ does nothing", m.handle(flags(.rightOption, Flags.commandAndRightOption, at: 0.1), mode: .hold), [])
    expect("hold: nothing scheduled", m.deadline, nil)
    expect("hold: release does nothing", m.handle(flags(.rightOption, Flags.leftCommand, at: 1), mode: .hold), [])
}

// Left vs right: the other side is a different key.
do {
    var m = Machine(key: .rightOption)
    expect("side: Left ⌥ down does nothing", m.handle(flags(.leftOption, Flags.leftOption, at: 0), mode: .hold), [])
    expect("side: Left ⌥ schedules nothing", m.deadline, nil)
    expect("side: Left ⌥ up does nothing", m.handle(flags(.leftOption, Flags.none, at: 1), mode: .hold), [])
    expect("side: Left ⌥ tap doesn't toggle", m.handle(flags(.leftOption, Flags.leftOption, at: 2), mode: .toggle)
           + m.handle(flags(.leftOption, Flags.none, at: 2.1), mode: .toggle), [])

    var l = Machine(key: .leftOption)
    _ = l.handle(flags(.leftOption, Flags.leftOption, at: 0), mode: .hold)
    expect("side: Left ⌥ as the hotkey begins", l.advance(to: delay), .begin)

    var c = Machine(key: .rightCommand)
    _ = c.handle(flags(.leftCommand, Flags.leftCommand, at: 0), mode: .hold)
    expect("side: Left ⌘ doesn't start Right ⌘", c.advance(to: 1), nil)
    _ = c.handle(flags(.leftCommand, Flags.none, at: 1), mode: .hold)
    _ = c.handle(flags(.rightCommand, Flags.rightCommand, at: 2), mode: .hold)
    expect("side: Right ⌘ does", c.advance(to: 2 + delay), .begin)
}

// Holding the other side first, then the hotkey: both down, so a chord.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.leftOption, Flags.leftOption, at: 0), mode: .hold)
    _ = m.handle(flags(.rightOption, Flags.bothOptions, at: 0.1), mode: .hold)
    expect("side: Left ⌥ held then Right ⌥ doesn't begin", m.advance(to: 1), nil)
}

// flagsChanged ordering quirk: with Left ⌥ still down, Right ⌥'s release
// keeps the generic ⌥ bit set. Only the device bit shows it's up.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    expect("quirk: Left ⌥ joining doesn't cancel", m.handle(flags(.leftOption, Flags.bothOptions, at: 1), mode: .hold), [])
    expect("quirk: Right ⌥ up with ⌥ still set is a release", m.handle(flags(.rightOption, Flags.leftOption, at: 1.1), mode: .hold), [.end])
    _ = m.handle(flags(.leftOption, Flags.none, at: 1.2), mode: .hold)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 2), mode: .hold)
    expect("quirk: the next hold begins (release was seen)", m.advance(to: 2 + delay), .begin)
}

// Synthetic events (other apps, remapping tools) carry no device bits; each
// flagsChanged for the key toggles it.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, EventFlagMask.option, at: 0), mode: .hold)
    expect("quirk: no device bits still begins", m.advance(to: delay), .begin)
    expect("quirk: no device bits still ends", m.handle(flags(.rightOption, 0, at: 1), mode: .hold), [.end])
}

// Caps Lock being on sets alphaShift on every event. It isn't a held modifier.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption | Flags.capsLock, at: 0), mode: .hold)
    expect("quirk: Caps Lock on doesn't block", m.advance(to: delay), .begin)
}

// A repeated flagsChanged for the key while it's down changes nothing.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("quirk: duplicate press is ignored", m.handle(flags(.rightOption, Flags.rightOption, at: 0.1), mode: .hold), [])
    expect("quirk: duplicate press keeps the original deadline", m.deadline, delay)
}

// A missed release (the tap was briefly disabled, secure input) must not
// leave the machine thinking the key is still down forever: the next event
// without the modifier's bit shows it's up, and the recording ends as the
// release would have ended it.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    expect("quirk: a key without ⌥ after a lost release ends", m.handle(keyDown(letterA, Flags.none, at: 5), mode: .hold), [.end])
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 6), mode: .hold)
    expect("quirk: and the next press works", m.advance(to: 6 + delay), .begin)

    var n = Machine(key: .rightOption)
    _ = n.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = n.advance(to: delay)
    expect("quirk: ⌘ going down with no ⌥ left after a lost release ends",
           n.handle(flags(.leftCommand, Flags.leftCommand, at: 5), mode: .hold), [.end])
}

// Clicking with the modifier held (⌥-click) inside the delay is a click, not
// dictation. Once recording, clicks are fine: capture-on-click relies on them.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("mouse: ⌥-click inside the delay does nothing", m.handle(mouseDown(Flags.rightOption, at: 0.1), mode: .hold), [])
    expect("mouse: and nothing begins", m.advance(to: 1), nil)

    var n = Machine(key: .rightOption)
    _ = n.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = n.advance(to: delay)
    expect("mouse: a click while recording doesn't cancel", n.handle(mouseDown(Flags.rightOption, at: 1), mode: .hold), [])
    expect("mouse: still active", n.isActive, true)
    expect("mouse: release still ends", n.handle(flags(.rightOption, Flags.none, at: 2), mode: .hold), [.end])
}

// fn has no sides and no device bit.
do {
    var m = Machine(key: .function)
    _ = m.handle(flags(.function, Flags.function, at: 0), mode: .hold)
    expect("fn: hold begins", m.advance(to: delay), .begin)
    expect("fn: release ends", m.handle(flags(.function, Flags.none, at: 1), mode: .hold), [.end])

    var t = Machine(key: .function)
    _ = t.handle(flags(.function, Flags.function, at: 0), mode: .hold)
    // fn + arrow: the arrow's keyDown carries the fn bit itself.
    expect("fn: fn+arrow inside the delay does nothing", t.handle(keyDown(123, Flags.function, at: 0.1), mode: .hold), [])
    expect("fn: and nothing begins", t.advance(to: 1), nil)
}

// Reset (tap disabled by the system, shortcut changed) cancels a hold.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    _ = m.advance(to: delay)
    expect("reset: cancels an active hold", m.reset(), .cancel)
    expect("reset: idle again", m.reset(), nil)
    expect("reset: the release of the reset hold does nothing", m.handle(flags(.rightOption, Flags.none, at: 1), mode: .hold), [])

    var p = Machine(key: .rightOption)
    _ = p.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .hold)
    expect("reset: before the delay just forgets", p.reset(), nil)
    expect("reset: drops the scheduled start", p.deadline, nil)
}

// MARK: - Toggle mode

// With push-to-talk off a clean tap toggles, on release — firing on press
// would start a recording for every ⌥-shortcut.
do {
    var m = Machine(key: .rightOption)
    expect("toggle: press does nothing", m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .toggle), [])
    expect("toggle: nothing scheduled", m.deadline, nil)
    expect("toggle: clean release toggles", m.handle(flags(.rightOption, Flags.none, at: 0.1), mode: .toggle), [.toggle])
    expect("toggle: never active", m.isActive, false)

    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 1), mode: .toggle)
    expect("toggle: a longer clean press still toggles", m.handle(flags(.rightOption, Flags.none, at: 2), mode: .toggle), [.toggle])
}

// Fast taps each toggle.
do {
    var m = Machine(key: .rightOption)
    var fired: [Machine.Action] = []
    for i in 0..<3 {
        let t = Double(i) * 0.08
        fired += m.handle(flags(.rightOption, Flags.rightOption, at: t), mode: .toggle)
        fired += m.handle(flags(.rightOption, Flags.none, at: t + 0.03), mode: .toggle)
    }
    expect("toggle: three fast taps toggle three times", fired, [.toggle, .toggle, .toggle])
}

// Anything else during the press spoils the tap.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .toggle)
    _ = m.handle(keyDown(letterA, Flags.rightOption, at: 0.05), mode: .toggle)
    expect("toggle: ⌥A doesn't toggle", m.handle(flags(.rightOption, Flags.none, at: 0.1), mode: .toggle), [])

    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 1), mode: .toggle)
    _ = m.handle(flags(.leftCommand, Flags.commandAndRightOption, at: 1.05), mode: .toggle)
    _ = m.handle(flags(.leftCommand, Flags.rightOption, at: 1.1), mode: .toggle)
    expect("toggle: ⌘ joined and left, still no toggle", m.handle(flags(.rightOption, Flags.none, at: 1.2), mode: .toggle), [])

    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 2), mode: .toggle)
    _ = m.handle(mouseDown(Flags.rightOption, at: 2.05), mode: .toggle)
    expect("toggle: ⌥-click doesn't toggle", m.handle(flags(.rightOption, Flags.none, at: 2.1), mode: .toggle), [])

    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 3), mode: .toggle)
    expect("toggle: a clean tap after all that toggles", m.handle(flags(.rightOption, Flags.none, at: 3.1), mode: .toggle), [.toggle])
}

// The mode is taken when the key goes down, so flipping push-to-talk
// mid-press doesn't leave a half-finished hold.
do {
    var m = Machine(key: .rightOption)
    _ = m.handle(flags(.rightOption, Flags.rightOption, at: 0), mode: .toggle)
    expect("mode: latched at press", m.handle(flags(.rightOption, Flags.none, at: 0.1), mode: .hold), [.toggle])
}

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll passed")
