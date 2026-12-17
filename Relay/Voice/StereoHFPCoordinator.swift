// Adapted from Airband (https://tangled.org/kaeden.codes/airband), Sources/Airband/Audio/
// AirbandController.swift (its queue, lifecycle observers and termination cleanup). Airband is MIT
// licensed; Copyright (c) 2026 Kaeden Murphy. The full notice is in StereoHFPHardware.swift, and it
// applies to this file too.

import AppKit
import CoreAudio
import Foundation

/// The app's one `StereoHFPController`, on its own serial queue with the real HAL and clock, wired
/// to the things that end an engagement from outside: sleep, device changes, quit.
///
/// Callers:
/// - `VoiceManager` (through AppState) acquires `.recording` before a dictation's capture starts
///   and relinquishes it once the capture has stopped;
/// - `PreRollAudioService` acquires `.warmCapture` before its warm capture starts and relinquishes
///   it once that has stopped, and restarts its capture when asked (`onWarmCaptureShouldRestart`):
///   the setting changed, or a playback pause lets a 24 kHz engagement go up to 48 kHz;
/// - AppState shows the setting only when `eligibleHeadsetName` finds the input can do it.
///
/// No CoreAudio call here runs on the main thread (Airband's rule: they're XPC round trips, and a
/// switch blocks for up to 1.5 s).
final class StereoHFPCoordinator: @unchecked Sendable {
    static let shared = StereoHFPCoordinator()

    /// Relay's own writes to the output volume land here (`SystemAudioHelper.setOutputVolume`).
    let volumeIntent = StereoHFPVolumeIntent()

    /// Called on the coordinator's queue when warm capture should stop and start again.
    var onWarmCaptureShouldRestart: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "com.msllrs.relay.stereo-hfp", qos: .userInitiated)
    private let hardware: StereoHFPHardware = CoreAudioStereoHFPHardware.shared
    private let controller: StereoHFPController
    private var observers: [NSObjectProtocol] = []

    /// Watches the engaged headset's output IO, for the Low → High cycle at a playback pause.
    private var outputListener: (deviceID: AudioDeviceID, block: AudioObjectPropertyListenerBlock)?

    private init() {
        controller = StereoHFPController(
            hardware: hardware,
            clock: DispatchQueueStereoHFPClock(queue: queue),
            marker: UserDefaultsStereoHFPMarker(),
            volumeIntent: volumeIntent
        )
        controller.onChange = { [weak self] in self?.watchEngagedOutput() }
        queue.async { [controller] in controller.recoverStaleEngagement() }

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [queue, controller] _ in
            queue.async { controller.suspend() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [queue, controller] _ in
            queue.async { controller.resume() }
        })
    }

    // MARK: - Holders

    /// Before a dictation's capture starts. Returns once the headset is in `'tsco'` (or it isn't
    /// one, or the switch gave up), never on the main thread.
    @discardableResult
    func acquire(_ holder: StereoHFPHolder, inputDeviceID: AudioDeviceID?) async -> StereoHFPOutcome {
        await withCheckedContinuation { continuation in
            queue.async { [controller] in
                continuation.resume(returning: controller.acquire(holder, inputDeviceID: inputDeviceID))
            }
        }
    }

    /// Blocking `acquire`, for warm capture's own background queue.
    @discardableResult
    func acquireSynchronously(_ holder: StereoHFPHolder, inputDeviceID: AudioDeviceID?) -> StereoHFPOutcome {
        queue.sync { controller.acquire(holder, inputDeviceID: inputDeviceID) }
    }

    /// Once the holder's capture has stopped (so its IO no longer blocks btfo=0).
    func relinquish(_ holder: StereoHFPHolder) {
        queue.async { [controller] in controller.relinquish(holder) }
    }

    /// Blocking `relinquish`: returns once any release it starts has gone out.
    func relinquishSynchronously(_ holder: StereoHFPHolder) {
        queue.sync { controller.relinquish(holder) }
    }

    /// A holder's capture moved to another input mid-session.
    func holderMoved(_ holder: StereoHFPHolder, toInput inputDeviceID: AudioDeviceID?) {
        queue.async { [controller] in controller.holderMoved(holder, toInput: inputDeviceID) }
    }

    // MARK: - Settings and lifecycle

    func setEnabled(_ enabled: Bool) {
        queue.async { [self] in
            guard controller.isEnabled != enabled else { return }
            controller.setEnabled(enabled)
            // Warm capture holds the mic open, so the switch needs it reopened: btfo=1 has to go
            // out before the mic opens, and btfo=0 waits for it to close.
            onWarmCaptureShouldRestart?()
        }
    }

    /// Devices came or went.
    func devicesChanged() {
        queue.async { [controller] in controller.devicesChanged() }
    }

    /// Quit: blocks until a held headset is released. Call after every capture has stopped.
    func shutdownSynchronously() {
        queue.sync {
            stopWatchingOutput()
            controller.shutdown()
        }
    }

    /// The headset name for the Settings row when this input (nil: the system default) can be held
    /// in Stereo HFP, else nil. Answers on the main actor.
    func eligibleHeadsetName(forInput inputDeviceID: AudioDeviceID?, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        queue.async { [hardware] in
            let inputID = inputDeviceID ?? hardware.defaultInputDeviceID()
            let headset = hardware.headset(forInput: inputID)
            let name = headset?.isEligible == true ? headset?.name : nil
            DispatchQueue.main.async { completion(name) }
        }
    }

    // MARK: - Low → High at a pause (warm capture)

    /// Keep a listener on the engaged headset's output IO while one is engaged. Runs on the queue.
    private func watchEngagedOutput() {
        let outputID = controller.engaged?.outputID
        guard outputListener?.deviceID != outputID else { return }
        stopWatchingOutput()
        guard let outputID else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.controller.takeUpgradeOpportunity() else { return }
            self.onWarmCaptureShouldRestart?()
        }
        if AudioObjectAddPropertyListenerBlock(outputID, &address, queue, block) == noErr {
            outputListener = (outputID, block)
        }
    }

    private func stopWatchingOutput() {
        guard let listener = outputListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(listener.deviceID, &address, queue, listener.block)
        outputListener = nil
    }
}

/// Real time for the controller: sleeps block its queue, timers fire on it.
final class DispatchQueueStereoHFPClock: StereoHFPClock {
    private let queue: DispatchQueue

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func sleep(_ seconds: TimeInterval) {
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
    }

    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> StereoHFPTimer {
        let timer = DispatchStereoHFPTimer(work: work)
        queue.asyncAfter(deadline: .now() + delay, execute: timer.item)
        return timer
    }
}

private final class DispatchStereoHFPTimer: StereoHFPTimer {
    let item: DispatchWorkItem
    init(work: @escaping () -> Void) { item = DispatchWorkItem(block: work) }
    func cancel() { item.cancel() }
}

/// The headset Relay holds in Stereo HFP, kept in UserDefaults so a relaunch after a crash can
/// put it back on A2DP.
final class UserDefaultsStereoHFPMarker: StereoHFPMarkerStore {
    private static let key = "stereoHFPEngagedOutputUID"

    var engagedOutputUID: String? {
        get { UserDefaults.standard.string(forKey: Self.key) }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }
}
