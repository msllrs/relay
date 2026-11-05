// Standalone test harness for EventTap (XCTest needs Xcode, which this
// machine doesn't have). Run with:
//   cat Relay/Services/EventTap.swift RelayTests/event-tap-harness.swift > /tmp/et-test.swift && swift /tmp/et-test.swift
// Exits non-zero on failure.
//
// Counts this process's taps in the window server's tap list, so it checks
// what macOS actually still holds, not just what EventTap thinks. Uses a
// mouse-moved tap: the create/teardown path is the same as the Esc keyDown
// tap, without needing Accessibility access to run.

import CoreGraphics
import Foundation

var failures = 0
func check(_ name: String, _ actual: Int, _ expected: Int) {
    if actual == expected {
        print("PASS \(name)")
    } else {
        print("FAIL \(name): expected \(expected), got \(actual)")
        failures += 1
    }
}

/// Taps registered by this process, enabled or not.
func registeredTaps() -> Int {
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    return taps.prefix(Int(count)).filter { $0.tappingProcess == getpid() }.count
}

/// EventTap's threads still alive in this process, found by the name it
/// gives them.
func tapThreads() -> Int {
    var threads: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return -1 }
    defer {
        for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads[i]) }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
    }
    var found = 0
    for i in 0..<Int(count) {
        guard let pthread = pthread_from_mach_thread_np(threads[i]) else { continue }
        var name = [CChar](repeating: 0, count: 64)
        pthread_getname_np(pthread, &name, name.count)
        if String(cString: name) == "com.msllrs.relay.event-tap" { found += 1 }
    }
    return found
}

let passThrough: CGEventTapCallBack = { _, _, event, _ in Unmanaged.passUnretained(event) }
let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue)

let baseline = registeredTaps()

guard let tap = EventTap(eventsOfInterest: mask, callback: passThrough, userInfo: nil) else {
    print("FAIL could not create a tap")
    exit(1)
}
check("creating a tap registers it", registeredTaps(), baseline + 1)
tap.stop()
check("stopping a tap unregisters it", registeredTaps(), baseline)
tap.stop()
check("stopping twice is harmless", registeredTaps(), baseline)
tap.reenable()
check("re-enabling a stopped tap doesn't bring it back", registeredTaps(), baseline)

// One Esc tap per recording: many sessions must not pile up taps, or the
// threads that serve them. stop() returns once the tap thread leaves its run
// loop, so give exiting threads a moment before counting.
var live: [EventTap] = []
for _ in 0..<3 {
    if let tap = EventTap(eventsOfInterest: mask, callback: passThrough, userInfo: nil) { live.append(tap) }
}
check("each live tap has its own thread", tapThreads(), 3)
live.forEach { $0.stop() }
for _ in 0..<10 {
    EventTap(eventsOfInterest: mask, callback: passThrough, userInfo: nil)?.stop()
}
let settleBy = Date().addingTimeInterval(1)
while tapThreads() > 0, Date() < settleBy { usleep(10_000) }
check("ten start/stop cycles leave no taps behind", registeredTaps(), baseline)
check("ten start/stop cycles leave no threads behind", tapThreads(), 0)

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All event tap checks passed")
