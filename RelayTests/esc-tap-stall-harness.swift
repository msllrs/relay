// Standalone test harness: the Esc-cancel tap must not drop key events when
// the main thread stalls.
// Run with:
//   cat Relay/Services/EventTap.swift RelayTests/esc-tap-stall-harness.swift > /tmp/ets-test.swift && swift /tmp/ets-test.swift
// Exits non-zero on failure. Needs Accessibility for the terminal (it posts
// synthetic F19 presses, which no app acts on).
//
// The bug: while recording, holding ⌘ and tapping Tab raced the app switcher
// through every app. The Esc tap is active, so every keyDown waits on its
// callback. When the main thread stalls past the tap timeout (~1s), macOS
// disables the tap and the key events queued behind it are lost — Tab's
// keyUp never arrives and the switcher treats Tab as held. Without the tap
// the same stall loses nothing.
//
// This installs the same tap Relay does, stalls the main thread, and counts
// what reaches the session from a listen-only tap further down the chain.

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

let f19: Int64 = 0x50
let marker: Int64 = 0x52454C4159 // "RELAY", so only our events are counted

// Same callback shape as Relay's escTapCallback: swallow Esc, pass the rest.
let escLikeCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 { return nil }
    return Unmanaged.passUnretained(event)
}

// Observer on its own thread so it never waits on the main thread.
final class Observer: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(CGEventType, Int64)] = []
    func record(_ type: CGEventType, _ seq: Int64) { lock.lock(); log.append((type, seq)); lock.unlock() }
    var events: [(CGEventType, Int64)] { lock.lock(); defer { lock.unlock() }; return log }
}
let observer = Observer()
let observerCallback: CGEventTapCallBack = { _, type, event, refcon in
    if (type == .keyDown || type == .keyUp),
       event.getIntegerValueField(.keyboardEventKeycode) == f19,
       event.getIntegerValueField(.eventSourceUserData) >> 16 == marker,
       let refcon {
        let seq = event.getIntegerValueField(.eventSourceUserData) & 0xFFFF
        Unmanaged<Observer>.fromOpaque(refcon).takeUnretainedValue().record(type, seq)
    }
    return Unmanaged.passUnretained(event)
}

let ready = DispatchSemaphore(value: 0)
let observerThread = Thread {
    let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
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
}
observerThread.start()
ready.wait()

guard let escTap = EventTap(
    eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
    callback: escLikeCallback, userInfo: nil
) else {
    print("FAIL could not create the Esc tap (grant the terminal Accessibility)")
    exit(1)
}

// Post press/release pairs from a background thread while the main thread
// stalls past the tap timeout.
let presses = 20
let source = CGEventSource(stateID: .hidSystemState)
DispatchQueue.global().async {
    for seq in 0..<Int64(presses) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(f19), keyDown: down)!
            e.setIntegerValueField(.eventSourceUserData, value: marker << 16 | seq)
            e.post(tap: .cgSessionEventTap)
        }
        usleep(30_000)
    }
}
let busyUntil = Date().addingTimeInterval(4)
while Date() < busyUntil {
    usleep(1_500_000) // main thread stalled past the tap timeout
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
}
RunLoop.main.run(until: Date().addingTimeInterval(3)) // let anything late arrive
escTap.stop()

let events = observer.events
check("every press and release was observed", events.count == presses * 2, "saw \(events.count) of \(presses * 2)")

var seenDown = Set<Int64>()
var inverted: [Int64] = []
for (type, seq) in events {
    if type == .keyDown { seenDown.insert(seq) }
    else if !seenDown.contains(seq) { inverted.append(seq) }
}
check("no key is released before it is pressed", inverted.isEmpty, "keyUp beat keyDown for presses \(inverted)")

let order = events.map { "\($0.0 == .keyDown ? "↓" : "↑")\($0.1)" }.joined(separator: " ")
print("order: \(order)")

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All Esc tap ordering checks passed")
