// Adapted from Airband (https://tangled.org/kaeden.codes/airband), Sources/Airband/Audio/
// HighStereoTransitionEngine.swift, AirbandController.swift and StereoHFPVolumeController.swift.
// Airband is MIT licensed; Copyright (c) 2026 Kaeden Murphy. The full notice is in
// StereoHFPHardware.swift, and it applies to this file too.

import CoreAudio
import Foundation

/// How long each step of a switch waits, and how long Relay holds Stereo HFP after a recording.
/// Airband's delays, which stay clear of races in BTAudioHALPlugin, plus Relay's linger and retry.
struct StereoHFPTiming: Sendable {
    /// After btfo=1, poll `'avcp'` for `'tsco'` this often, for at most this long: the plugin
    /// reconfigures the link asynchronously, and opening the mic before it lands races it.
    var scoPollInterval: TimeInterval = 0.025
    var scoWaitTimeout: TimeInterval = 1.5
    /// Settle once `'tsco'` reads, before the caller opens the mic.
    var postSCOSettle: TimeInterval = 0.060
    /// Before btfo=0, wait for the mic's IO to stop (the plugin ignores btfo=0 while it runs)...
    var inputIdlePollInterval: TimeInterval = 0.020
    var inputIdleTimeout: TimeInterval = 0.300
    /// ...and settle this long after it has.
    var postInputIdleSettle: TimeInterval = 0.060
    /// After btfo=0, wait this long for `'tacl'` before calling it ignored and retrying later.
    var a2dpPollInterval: TimeInterval = 0.020
    var a2dpWaitTimeout: TimeInterval = 1.0
    /// On quit, a shorter wait for `'tacl'`: long enough to know whether to remember the headset.
    var shutdownA2DPWaitTimeout: TimeInterval = 0.300
    /// After a recording, hold Stereo HFP this long before going back to A2DP, so dictations in a
    /// row reuse it: no flapping between profiles, and the next one's mic opens with no switch.
    var releaseLinger: TimeInterval = 10
    /// While a btfo=0 didn't take (another app's mic was open), try again this often.
    var releaseRetryInterval: TimeInterval = 2
    /// After `'tsco'`, look at the volume again at these delays, through bluetoothd's settle.
    var volumeReassertDelays: [TimeInterval] = [0.15, 0.45, 0.90]
    /// Any change this soon after `'tsco'` is bluetoothd pushing its cached HFP level, never the user.
    var volumeSpikeWindow: TimeInterval = 0.40
    /// A level at or below this is bluetoothd's stale cache, never a level someone chose.
    var staleVolumeCeiling: Float = 0.06
    /// Never save or put back a level quieter than this.
    var minimumRestorableVolume: Float = 0.02
    /// Levels this close count as the same.
    var volumeTolerance: Float = 0.01

    static let `default` = StereoHFPTiming()
}

/// Who has the headset's mic open, and so needs `'tsco'` held.
enum StereoHFPHolder: String, Sendable {
    /// A dictation. Lingers when it lets go, so the next one in a row reuses Stereo HFP.
    case recording
    /// Instant start's warm capture. Lets go only to stop for good (sleep, lock, a device change,
    /// the setting off), so it releases at once.
    case warmCapture

    var lingersOnRelease: Bool { self == .recording }
}

/// What `acquire` did, for the caller and the log.
enum StereoHFPOutcome: Equatable, Sendable {
    /// The setting is off, or the Mac is going to sleep.
    case off
    /// The input isn't a headset that can do Stereo HFP.
    case notEligible
    /// The link was already in `'tsco'` before Relay asked (another app's call); btfo=1 would be
    /// ignored, so the mic opens in whatever mode that is.
    case inCallMode
    /// btfo=1 sent and `'tsco'` reached, in this mode (nil when it didn't read in time).
    case engaged(StereoHFPMode?)
    /// Stereo HFP was already held (a lingering release, or warm capture), so no switch.
    case alreadyEngaged(StereoHFPMode?)
    case failed(OSStatus)
}

/// Where the headset Relay holds in Stereo HFP is remembered across launches, so one Relay left in
/// `'tsco'` by crashing is put back on A2DP when it starts again.
protocol StereoHFPMarkerStore: AnyObject {
    var engagedOutputUID: String? { get set }
}

/// Relay's own writes to the output volume (ducking while recording), noted as they happen from
/// any thread, so the controller takes them as the level to keep rather than undoing them as
/// bluetoothd's.
final class StereoHFPVolumeIntent: @unchecked Sendable {
    private let lock = NSLock()
    private var version = 0
    private var level: Float = 0
    private var deviceID: AudioDeviceID = 0

    func relayWillSet(_ volume: Float, on deviceID: AudioDeviceID) {
        lock.withLock {
            version += 1
            level = volume
            self.deviceID = deviceID
        }
    }

    /// The newest write since `seen`, if it was to `deviceID`.
    fileprivate func take(since seen: inout Int, for deviceID: AudioDeviceID) -> Float? {
        lock.withLock {
            guard version != seen else { return nil }
            seen = version
            return self.deviceID == deviceID ? level : nil
        }
    }
}

/// Holds an AirPods-class headset in 48 kHz Stereo HFP while Relay has its mic open, and puts it
/// back on A2DP after: Airband's engine, reshaped for a mic that opens on a shortcut rather than
/// always.
///
/// The order every switch keeps (Airband's, from BTAudioHALPlugin's logs):
/// - btfo=1 goes out *before* the mic opens: once Relay's capture has the link in `'tsco'` (the
///   plain call mode), the plugin ignores btfo=1;
/// - the mic opens only once `'avcp'` reads `'tsco'`;
/// - btfo=0 goes out only once the mic's IO has stopped (it's ignored before), and a btfo=1 never
///   goes out until the last btfo=0 has landed on `'tacl'`.
///
/// Not thread-safe (hence `@unchecked Sendable`, to hand it to that queue): confine it to one serial queue (`StereoHFPCoordinator`'s). Its waits block that
/// queue, as Airband's do, so a release always finishes before the next engage starts.
final class StereoHFPController: @unchecked Sendable {
    private let hardware: StereoHFPHardware
    private let clock: StereoHFPClock
    private let timing: StereoHFPTiming
    private let marker: StereoHFPMarkerStore
    private let volumeIntent: StereoHFPVolumeIntent

    private(set) var isEnabled = true
    private(set) var isSuspended = false
    /// The headset Relay sent btfo=1 to and hasn't released.
    private(set) var engaged: StereoHFPHeadset?
    /// Who has the engaged headset's mic open.
    private(set) var holders: Set<StereoHFPHolder> = []
    /// Whether the engagement started while output was playing (so it's in Low Stereo).
    private var engagedWhileOutputBusy = false
    /// One Low → High cycle per wake or switch-on, as Airband allows one per enable.
    private var upgradeUsed = false

    private var lingerTimer: StereoHFPTimer?
    private var retryTimer: StereoHFPTimer?
    /// A headset whose btfo=0 didn't land (another app had the mic), retried until it does.
    private var pendingRelease: StereoHFPHeadset?

    // Volume
    private var volumeTimers: [StereoHFPTimer] = []
    /// The level to keep on the headset: the A2DP level from before btfo=1, or Relay's own.
    private var volumeTarget: Float?
    private var scoReachedAt: TimeInterval = 0
    private var userTookVolume = false
    private var intentSeen = 0

    /// Called whenever what's engaged, or its holders, changes.
    var onChange: (() -> Void)?

    init(
        hardware: StereoHFPHardware,
        clock: StereoHFPClock,
        timing: StereoHFPTiming = .default,
        marker: StereoHFPMarkerStore,
        volumeIntent: StereoHFPVolumeIntent
    ) {
        self.hardware = hardware
        self.clock = clock
        self.timing = timing
        self.marker = marker
        self.volumeIntent = volumeIntent
    }

    // MARK: - Holders

    /// Before a holder opens the mic: put its headset in Stereo HFP, blocking until `'tsco'`
    /// reads (or the timeout). `nil` is the system default input.
    func acquire(_ holder: StereoHFPHolder, inputDeviceID: AudioDeviceID?) -> StereoHFPOutcome {
        guard isEnabled, !isSuspended else { return .off }
        let inputID = inputDeviceID ?? hardware.defaultInputDeviceID()
        guard let headset = hardware.headset(forInput: inputID), headset.isEligible else {
            // A holder moving to another mic lets the old headset go.
            if engaged != nil, holders.subtracting([holder]).isEmpty {
                holders.removeAll()
                release(reason: "input moved off the headset")
            }
            return .notEligible
        }

        if let current = engaged, current.outputID != headset.outputID {
            guard holders.subtracting([holder]).isEmpty else { return .notEligible }
            holders.removeAll()
            release(reason: "switching headsets")
        }

        cancelLinger()

        let profile = hardware.currentAudioProfile(headset.outputID)
        if engaged?.outputID == headset.outputID {
            if profile == StereoHFPProfile.sco.rawValue {
                holders.insert(holder)
                notify()
                return .alreadyEngaged(currentMode(headset))
            }
            // Dropped out of 'tsco' under us (the headset reset): start over.
            forget()
        }

        // Our own earlier btfo=1 that never released: take it back rather than calling it a call.
        if pendingRelease?.outputID == headset.outputID, profile == StereoHFPProfile.sco.rawValue {
            cancelRetry()
            engaged = headset
            holders.insert(holder)
            notify()
            return .alreadyEngaged(currentMode(headset))
        }

        // The plugin ignores btfo=1 in 'tsco' ("HFP->HFP change format, ignore").
        if profile == StereoHFPProfile.sco.rawValue {
            return .inCallMode
        }

        // Unlike Airband, no waiting for playback to pause: Relay's mic is wanted now, and with
        // music on there'd be no pause. btfo=1 with output running lands in 24 kHz Low Stereo,
        // still stereo, and still better than the 16 kHz mono macOS picks on its own.
        let outputBusy = hardware.isRunningSomewhere(headset.outputID)
        snapshotVolume(headset)

        let status = hardware.setBluetoothFormat(headset.outputID, format: StereoHFPProperty.formatStereoHFP)
        guard status == noErr else { return .failed(status) }
        engaged = headset
        engagedWhileOutputBusy = outputBusy
        holders.insert(holder)
        marker.engagedOutputUID = headset.outputUID
        log("btfo=1 on \(headset.name) for \(holder.rawValue)\(outputBusy ? " (output playing: expect 24 kHz)" : "")")

        let reachedSCO = poll(every: timing.scoPollInterval, for: timing.scoWaitTimeout) {
            self.hardware.currentAudioProfile(headset.outputID) == StereoHFPProfile.sco.rawValue
        }
        notify()
        guard reachedSCO else {
            log("\(headset.name) didn't read 'tsco' within \(Int(timing.scoWaitTimeout * 1000)) ms of btfo=1")
            return .engaged(nil)
        }
        restoreVolumeOnSCO(headset)
        clock.sleep(timing.postSCOSettle)
        let mode = currentMode(headset)
        log("\(headset.name) in 'tsco', \(mode.map { "\($0)" } ?? "unknown mode")")
        return .engaged(mode)
    }

    /// After a holder's capture has stopped. The last one out releases: a recording after the
    /// linger, warm capture (and anything while asleep or switched off) at once.
    func relinquish(_ holder: StereoHFPHolder) {
        guard holders.remove(holder) != nil else { return }
        notify()
        guard holders.isEmpty, engaged != nil else { return }
        if holder.lingersOnRelease, isEnabled, !isSuspended {
            cancelLinger()
            lingerTimer = clock.schedule(after: timing.releaseLinger) { [weak self] in
                guard let self else { return }
                self.lingerTimer = nil
                guard self.holders.isEmpty else { return }
                self.release(reason: "linger over")
            }
        } else {
            release(reason: "\(holder.rawValue) let go")
        }
    }

    /// A holder's capture moved to another input mid-session (a device switch). Off the engaged
    /// headset, it lets go, as if it had stopped. Moving onto one can't engage it: the mic is
    /// already open, so btfo=1 would be ignored.
    func holderMoved(_ holder: StereoHFPHolder, toInput inputDeviceID: AudioDeviceID?) {
        guard holders.contains(holder), let current = engaged else { return }
        let inputID = inputDeviceID ?? hardware.defaultInputDeviceID()
        if hardware.headset(forInput: inputID)?.outputID != current.outputID {
            relinquish(holder)
        }
    }

    // MARK: - Lifecycle

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            upgradeUsed = false
        } else {
            releaseIfFree(reason: "setting off")
        }
    }

    /// The Mac is going to sleep: release now, or as soon as the last holder lets go.
    func suspend() {
        isSuspended = true
        releaseIfFree(reason: "sleep")
    }

    func resume() {
        isSuspended = false
        upgradeUsed = false
    }

    /// Devices came or went: drop a headset that's gone without writing to it.
    func devicesChanged() {
        if let current = engaged, !hardware.isAlive(current.outputID) {
            log("\(current.name) disconnected while in Stereo HFP")
            holders.removeAll()
            forget()
            marker.engagedOutputUID = nil
            notify()
        }
        if let pending = pendingRelease, !hardware.isAlive(pending.outputID) {
            cancelRetry()
            marker.engagedOutputUID = nil
        }
    }

    /// Quit: release whatever is held now, linger or not. Waits only briefly for `'tacl'`; if it
    /// doesn't read, the headset stays remembered and the next launch puts it back.
    func shutdown() {
        cancelLinger()
        cancelRetry()
        holders.removeAll()
        if let current = engaged {
            performRelease(current, reason: "quit", a2dpWait: timing.shutdownA2DPWaitTimeout, retry: false)
        } else if pendingRelease != nil {
            pendingRelease = nil
        }
        cancelVolumeTimers()
    }

    /// At launch: a headset remembered from a Relay that never released it (it crashed or was
    /// killed) and is still in `'tsco'` goes back on A2DP. One already back is just forgotten, and
    /// a `'tsco'` Relay didn't leave is never touched.
    func recoverStaleEngagement() {
        guard let uid = marker.engagedOutputUID else { return }
        guard let outputID = hardware.outputDevice(uid: uid),
              hardware.currentAudioProfile(outputID) == StereoHFPProfile.sco.rawValue
        else {
            marker.engagedOutputUID = nil
            return
        }
        let headset = StereoHFPHeadset(
            inputID: 0,
            outputID: outputID,
            outputUID: uid,
            name: hardware.deviceName(outputID) ?? "Headset",
            isEligible: true
        )
        log("\(headset.name) left in 'tsco' by an earlier Relay; putting it back on A2DP")
        performRelease(headset, reason: "left by an earlier launch", a2dpWait: timing.a2dpWaitTimeout, retry: true)
    }

    // MARK: - Low → High

    /// Whether to cycle the engagement now to get from 24 kHz to 48 kHz: only when warm capture
    /// alone holds it (a recording would lose its mic), it's in Low Stereo, output has paused (or
    /// the cycle lands in 24 kHz again), and the one cycle hasn't been used. Taking it uses it up;
    /// the caller then stops warm capture (releasing at once) and starts it again.
    func takeUpgradeOpportunity() -> Bool {
        guard let current = engaged, holders == [.warmCapture], !upgradeUsed,
              currentMode(current) == .lowStereo,
              !hardware.isRunningSomewhere(current.outputID)
        else { return false }
        upgradeUsed = true
        log("Output paused on \(current.name) in 24 kHz; cycling btfo 1 → 0 → 1 for 48 kHz")
        return true
    }

    /// The engaged headset's mode now, for the UI and the log.
    var engagedMode: StereoHFPMode? {
        engaged.flatMap(currentMode)
    }

    // MARK: - Release

    private func releaseIfFree(reason: String) {
        cancelLinger()
        guard holders.isEmpty, engaged != nil else { return }
        release(reason: reason)
    }

    private func release(reason: String) {
        cancelLinger()
        guard let current = engaged else { return }
        performRelease(current, reason: reason, a2dpWait: timing.a2dpWaitTimeout, retry: true)
    }

    private func performRelease(_ headset: StereoHFPHeadset, reason: String, a2dpWait: TimeInterval, retry: Bool) {
        let wasEngaged = engaged?.outputID == headset.outputID
        forget()
        notify()
        guard hardware.isAlive(headset.outputID) else {
            marker.engagedOutputUID = nil
            return
        }

        // The level to carry back to A2DP: Relay's own if it set one, else whatever HFP is at now
        // (the user's, if they changed it) unless that's bluetoothd's stale near-zero, else the level
        // from before.
        absorbIntent(headset)
        let current = hardware.outputVolume(headset.outputID)
        let carry: Float? = if wasEngaged, let current, current > timing.staleVolumeCeiling {
            current
        } else {
            volumeTarget
        }

        // The plugin drops btfo=0 ("Transit out of HFP profile ignored") while the mic still runs.
        let inputID = headset.inputID != 0 ? headset.inputID : (pairedInput(headset) ?? 0)
        if inputID != 0 {
            let idle = poll(every: timing.inputIdlePollInterval, for: timing.inputIdleTimeout) {
                !self.hardware.isRunningSomewhere(inputID)
            }
            if !idle {
                log("\(headset.name)'s mic still running \(Int(timing.inputIdleTimeout * 1000)) ms on (another app?); btfo=0 may be ignored")
            }
            clock.sleep(timing.postInputIdleSettle)
        }

        log("btfo=0 on \(headset.name) (\(reason))")
        hardware.setBluetoothFormat(headset.outputID, format: StereoHFPProperty.formatA2DP)
        let back = poll(every: timing.a2dpPollInterval, for: a2dpWait) {
            !self.hardware.isAlive(headset.outputID)
                || self.hardware.currentAudioProfile(headset.outputID) == StereoHFPProfile.a2dp.rawValue
        }

        if back {
            marker.engagedOutputUID = nil
            if wasEngaged, let carry, hardware.isAlive(headset.outputID),
               let a2dp = hardware.outputVolume(headset.outputID), abs(a2dp - carry) > timing.volumeTolerance {
                hardware.setOutputVolume(headset.outputID, volume: carry)
            }
            volumeTarget = nil
        } else if retry {
            log("\(headset.name) not back on 'tacl' \(Int(a2dpWait * 1000)) ms after btfo=0; retrying every \(Int(timing.releaseRetryInterval)) s")
            pendingRelease = headset
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        retryTimer?.cancel()
        retryTimer = clock.schedule(after: timing.releaseRetryInterval) { [weak self] in
            self?.retryRelease()
        }
    }

    private func retryRelease() {
        retryTimer = nil
        guard let headset = pendingRelease, engaged == nil else {
            pendingRelease = nil
            return
        }
        guard hardware.isAlive(headset.outputID) else {
            pendingRelease = nil
            marker.engagedOutputUID = nil
            return
        }
        guard hardware.currentAudioProfile(headset.outputID) == StereoHFPProfile.sco.rawValue else {
            pendingRelease = nil
            marker.engagedOutputUID = nil
            return
        }
        // Don't fight the app whose mic is open; it'd be ignored anyway.
        if let inputID = pairedInput(headset), hardware.isRunningSomewhere(inputID) {
            scheduleRetry()
            return
        }
        hardware.setBluetoothFormat(headset.outputID, format: StereoHFPProperty.formatA2DP)
        let back = poll(every: timing.a2dpPollInterval, for: timing.a2dpWaitTimeout) {
            self.hardware.currentAudioProfile(headset.outputID) == StereoHFPProfile.a2dp.rawValue
        }
        if back {
            log("\(headset.name) back on A2DP after a retry")
            pendingRelease = nil
            marker.engagedOutputUID = nil
        } else {
            scheduleRetry()
        }
    }

    /// Drop the engagement's bookkeeping without writing anything.
    private func forget() {
        engaged = nil
        engagedWhileOutputBusy = false
        cancelVolumeTimers()
    }

    private func cancelLinger() {
        lingerTimer?.cancel()
        lingerTimer = nil
    }

    private func cancelRetry() {
        retryTimer?.cancel()
        retryTimer = nil
        pendingRelease = nil
    }

    // MARK: - Volume
    //
    // bluetoothd brings 'tsco' up at its own cached HFP level (Airband saw it near 0, or loud), and
    // can push it again while the link settles. So: note the A2DP level before btfo=1, put it back
    // on 'tsco', and put it back again at each look through the settle window, unless someone else
    // changed it after the window (the user), in which case theirs stands and goes back to A2DP.
    // Airband also fades and clamps around the switch and keeps L/R balance by channel; Relay sets
    // the device's main volume, which keeps the balance, and doesn't fade.

    private func snapshotVolume(_ headset: StereoHFPHeadset) {
        cancelVolumeTimers()
        userTookVolume = false
        absorbIntent(headset)
        if let level = hardware.outputVolume(headset.outputID), level >= timing.minimumRestorableVolume {
            volumeTarget = level
        }
    }

    private func restoreVolumeOnSCO(_ headset: StereoHFPHeadset) {
        scoReachedAt = clock.now
        reassertVolume(headset)
        for delay in timing.volumeReassertDelays {
            volumeTimers.append(clock.schedule(after: delay) { [weak self] in
                guard let self, self.engaged?.outputID == headset.outputID else { return }
                self.reassertVolume(headset)
            })
        }
    }

    private func reassertVolume(_ headset: StereoHFPHeadset) {
        guard !userTookVolume else { return }
        absorbIntent(headset)
        guard let target = volumeTarget, let level = hardware.outputVolume(headset.outputID) else { return }
        guard abs(level - target) > timing.volumeTolerance else { return }
        let settling = clock.now - scoReachedAt <= timing.volumeSpikeWindow
        if settling || level <= timing.staleVolumeCeiling {
            hardware.setOutputVolume(headset.outputID, volume: target)
        } else {
            userTookVolume = true
            volumeTarget = level
        }
    }

    /// Take Relay's newest write to this headset's volume as the level to keep.
    private func absorbIntent(_ headset: StereoHFPHeadset) {
        if let level = volumeIntent.take(since: &intentSeen, for: headset.outputID) {
            volumeTarget = level
        }
    }

    private func cancelVolumeTimers() {
        volumeTimers.forEach { $0.cancel() }
        volumeTimers.removeAll()
    }

    // MARK: - Helpers

    private func currentMode(_ headset: StereoHFPHeadset) -> StereoHFPMode? {
        StereoHFPMode.classify(
            profile: hardware.currentAudioProfile(headset.outputID),
            sampleRate: hardware.nominalSampleRate(headset.outputID)
        )
    }

    private func pairedInput(_ headset: StereoHFPHeadset) -> AudioDeviceID? {
        if headset.inputID != 0 { return headset.inputID }
        return hardware.allDevices().first { hardware.headset(forInput: $0)?.outputID == headset.outputID }
    }

    private func poll(every interval: TimeInterval, for timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = clock.now + timeout
        while true {
            if condition() { return true }
            if clock.now >= deadline { return false }
            clock.sleep(interval)
        }
    }

    private func notify() {
        onChange?()
    }

    private func log(_ message: String) {
        NSLog("StereoHFP: %@", message)
    }
}
