import CoreGraphics
import Foundation

/// An active CGEvent tap that runs on its own thread and run loop. Every
/// event of interest waits on the callback, so a tap on the main run loop
/// stalls with the main thread: past the tap timeout macOS disables it and
/// the events queued behind it are lost (see
/// `RelayTests/esc-tap-stall-harness.swift`). Owns the tap's mach port,
/// run-loop source, and thread so creating and tearing them down stays in
/// one place (see `RelayTests/event-tap-harness.swift`).
///
/// The callback runs on the tap thread and must never wait on the main
/// thread; hop there asynchronously instead. The tap re-arms itself when
/// macOS disables it, then still forwards that event to the callback.
final class EventTap: @unchecked Sendable {
    private let lock = NSLock()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private let exited = DispatchSemaphore(value: 0)
    fileprivate let callback: CGEventTapCallBack
    fileprivate let userInfo: UnsafeMutableRawPointer?

    /// Create and enable a session-level tap at the head of the queue, served
    /// by a dedicated thread. Nil when the tap can't be created (no
    /// Accessibility access).
    init?(eventsOfInterest mask: CGEventMask, callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer?) {
        self.callback = callback
        self.userInfo = userInfo
        // Unretained: stop() (also run by deinit) joins the tap thread, so no
        // callback outlives this object.
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapTrampoline,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return nil
        }

        let handoff = TapThreadHandoff(source: source)
        let started = DispatchSemaphore(value: 0)
        let exited = self.exited
        let thread = Thread {
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, handoff.source, .commonModes)
            handoff.runLoop = loop
            started.signal()
            // Returns once stop() removes the source and stops the loop.
            CFRunLoopRun()
            exited.signal()
        }
        thread.name = "com.msllrs.relay.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()

        self.port = port
        self.source = source
        self.runLoop = handoff.runLoop
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// Re-arm the tap after macOS disables it for stalling. Safe from any
    /// thread.
    func reenable() {
        lock.lock()
        defer { lock.unlock() }
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// Stop delivering events, release the tap from the window server (which
    /// otherwise keeps it registered, disabled, for the life of the process),
    /// and wait for the tap thread to exit. Safe to call more than once; must
    /// not be called from the callback.
    func stop() {
        lock.lock()
        guard let port, let source, let runLoop else {
            lock.unlock()
            return
        }
        self.port = nil
        self.source = nil
        self.runLoop = nil
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        lock.unlock()

        // With its only source gone the loop exits even if it hasn't started
        // running yet; CFRunLoopStop wakes it if it has.
        CFRunLoopStop(runLoop)
        exited.wait()
    }

    deinit {
        stop()
    }
}

/// Hands the run-loop source to the tap thread and its run loop back.
/// Accesses are ordered by the `started` semaphore in `EventTap.init`.
private final class TapThreadHandoff: @unchecked Sendable {
    let source: CFRunLoopSource
    var runLoop: CFRunLoop?

    init(source: CFRunLoopSource) {
        self.source = source
    }
}

/// Re-arms the tap when macOS disables it, then forwards every event to the
/// caller's callback. Runs on the tap thread.
private func eventTapTrampoline(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        tap.reenable()
    }
    return tap.callback(proxy, type, event, tap.userInfo)
}
