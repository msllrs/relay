// Standalone test harness for keeping AirPods in Stereo HFP while Relay records. Run with:
//   cat Relay/Voice/StereoHFPHardware.swift Relay/Voice/StereoHFPController.swift \
//       RelayTests/stereo-hfp-harness.swift > /tmp/shfp-test.swift && swift /tmp/shfp-test.swift
// Exits non-zero on failure. Headless: no CoreAudio writes, no devices, no windows.
//
// Drives StereoHFPController against a fake headset that behaves the way Airband found Apple's
// BTAudioHALPlugin to (its HighStereoTransitionTests' ScriptedHeadsetHardware, MIT):
// - btfo=1 while output IO is running lands in 24 kHz Low Stereo, not 48 kHz High Stereo;
// - btfo=1 is ignored while the link is already in 'tsco';
// - btfo=0 is ignored while the input device still has IO running;
// - 'avcp' changes a while after a btfo write, not at once;
// - bluetoothd brings 'tsco' up at its own cached HFP volume, and can push it again while settling.
// Time is virtual: the controller's waits advance the clock, and timers fire on `advance`.

import CoreAudio
import Foundation

// MARK: - Virtual time

final class FakeTimer: StereoHFPTimer {
    let at: TimeInterval
    let work: () -> Void
    var cancelled = false
    init(at: TimeInterval, work: @escaping () -> Void) { self.at = at; self.work = work }
    func cancel() { cancelled = true }
}

final class FakeClock: StereoHFPClock {
    var now: TimeInterval = 0
    var timers: [FakeTimer] = []
    func sleep(_ seconds: TimeInterval) { now += max(0, seconds) }
    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> StereoHFPTimer {
        let timer = FakeTimer(at: now + max(0, delay), work: work)
        timers.append(timer)
        return timer
    }
    /// Move time on, firing due timers in order (as the controller's queue would, one at a time).
    func advance(by seconds: TimeInterval) {
        let end = now + seconds
        while let next = timers.filter({ !$0.cancelled && $0.at <= end }).min(by: { $0.at < $1.at }) {
            now = max(now, next.at)
            next.cancelled = true
            next.work()
        }
        now = end
    }
    var pendingTimers: Int { timers.filter { !$0.cancelled }.count }
}

// MARK: - Fake headsets

final class FakeHeadsets: StereoHFPHardware, @unchecked Sendable {
    static let airpodsIn: AudioDeviceID = 201
    static let airpodsOut: AudioDeviceID = 200
    static let boseIn: AudioDeviceID = 301
    static let boseOut: AudioDeviceID = 300
    static let builtInMic: AudioDeviceID = 73

    let clock: FakeClock
    init(clock: FakeClock) { self.clock = clock }

    // Script
    var scoDelay: TimeInterval = 0.3
    var a2dpDelay: TimeInterval = 0.2
    var neverReachesSCO = false
    var cachedHFPVolume: Float = 0.9
    var connected = true
    var defaultInput: AudioDeviceID = airpodsIn

    // State
    private var profile: StereoHFPProfile = .a2dp
    private var rate: Double = 48_000
    var outputRunning = false
    /// Relay's own capture on the AirPods' mic; stops `inputStopDelay` after `stopRelayInput`.
    private var relayInputUntil: TimeInterval? = nil
    var otherAppInput = false
    var volume: Float = 0.5
    private var pending: [(at: TimeInterval, apply: () -> Void)] = []
    private(set) var log: [String] = []

    var btfoWrites: [UInt32] {
        log.compactMap { $0 == "btfo=1" ? 1 : ($0 == "btfo=0" ? 0 : nil) }
    }
    var profileNow: StereoHFPProfile { settle(); return profile }
    var rateNow: Double { settle(); return rate }

    func startRelayInput() { relayInputUntil = .infinity }
    func stopRelayInput(after delay: TimeInterval = 0.04) { relayInputUntil = clock.now + delay }
    func putInSCO(rate: Double) { profile = .sco; self.rate = rate }
    /// bluetoothd pushing its cached HFP volume again at `at` seconds from now.
    func pushVolume(_ level: Float, after delay: TimeInterval) {
        pending.append((clock.now + delay, { [unowned self] in self.volume = level; self.log.append("bluetoothd volume=\(level)") }))
    }

    private var relayInputRunning: Bool {
        guard let until = relayInputUntil else { return false }
        return clock.now < until
    }
    private var inputRunning: Bool { relayInputRunning || otherAppInput }

    private func settle() {
        pending.sort { $0.at < $1.at }
        while let first = pending.first, first.at <= clock.now {
            pending.removeFirst()
            first.apply()
        }
    }

    private func isAirPods(_ id: AudioDeviceID) -> Bool { id == Self.airpodsIn || id == Self.airpodsOut }
    private func isBose(_ id: AudioDeviceID) -> Bool { id == Self.boseIn || id == Self.boseOut }

    func allDevices() -> [AudioDeviceID] {
        (connected ? [Self.airpodsIn, Self.airpodsOut] : []) + [Self.boseIn, Self.boseOut, Self.builtInMic]
    }
    func defaultInputDeviceID() -> AudioDeviceID { defaultInput }
    func isAlive(_ id: AudioDeviceID) -> Bool { allDevices().contains(id) }
    func isRunningSomewhere(_ id: AudioDeviceID) -> Bool {
        settle()
        if id == Self.airpodsOut { return outputRunning }
        if id == Self.airpodsIn { return inputRunning }
        return false
    }
    func transportType(_ id: AudioDeviceID) -> UInt32? {
        id == Self.builtInMic ? kAudioDeviceTransportTypeBuiltIn : kAudioDeviceTransportTypeBluetooth
    }
    func deviceName(_ id: AudioDeviceID) -> String? {
        isAirPods(id) ? "Matt's AirPods Pro" : (isBose(id) ? "msQC" : "MacBook Pro Microphone")
    }
    func deviceUID(_ id: AudioDeviceID) -> String? {
        switch id {
        case Self.airpodsIn: "AA-BB:input"
        case Self.airpodsOut: "AA-BB:output"
        case Self.boseIn: "68-F2:input"
        case Self.boseOut: "68-F2:output"
        default: "BuiltInMicrophoneDevice"
        }
    }
    func nominalSampleRate(_ id: AudioDeviceID) -> Double { settle(); return isAirPods(id) ? rate : 16_000 }
    func streamCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        let isInput = id == Self.airpodsIn || id == Self.boseIn || id == Self.builtInMic
        return (scope == kAudioDevicePropertyScopeInput) == isInput ? 1 : 0
    }
    /// AirPods name their output as related; the Bose pair only matches by UID.
    func relatedDevices(_ id: AudioDeviceID) -> [AudioDeviceID] {
        isAirPods(id) ? [Self.airpodsIn, Self.airpodsOut] : []
    }
    func stereoHFPSupported(_ id: AudioDeviceID) -> Bool { id == Self.airpodsOut }
    func stereoHFPEnabled(_ id: AudioDeviceID) -> Bool { id == Self.airpodsOut }
    func isFormatSettable(_ id: AudioDeviceID) -> Bool { id == Self.airpodsOut || id == Self.boseOut }
    func currentAudioProfile(_ id: AudioDeviceID) -> UInt32? {
        settle()
        return id == Self.airpodsOut ? profile.rawValue : (id == Self.boseOut ? StereoHFPProfile.a2dp.rawValue : nil)
    }

    @discardableResult
    func setBluetoothFormat(_ id: AudioDeviceID, format: UInt32) -> OSStatus {
        settle()
        log.append("btfo=\(format)")
        guard id == Self.airpodsOut, connected else { return kAudioHardwareBadDeviceError }
        if format == StereoHFPProperty.formatStereoHFP {
            if profile == .sco {
                log.append("btfo=1 ignored (already tsco)")
                return noErr
            }
            guard !neverReachesSCO else { return noErr }
            let low = outputRunning
            pending.append((clock.now + scoDelay, { [unowned self] in
                self.profile = .sco
                self.rate = low ? 24_000 : 48_000
                self.volume = self.cachedHFPVolume
                self.log.append("avcp=tsco@\(Int(self.rate / 1000))k")
            }))
        } else {
            if inputRunning {
                log.append("btfo=0 ignored (input IO running)")
                return noErr
            }
            let a2dpVolumeBefore = volume
            pending.append((clock.now + a2dpDelay, { [unowned self] in
                self.profile = .a2dp
                self.rate = 48_000
                // A2DP comes back at its own remembered level, not the HFP one.
                self.volume = self.a2dpRemembered ?? a2dpVolumeBefore
                self.log.append("avcp=tacl")
            }))
        }
        return noErr
    }
    var a2dpRemembered: Float? = 0.5

    func outputVolume(_ id: AudioDeviceID) -> Float? { settle(); return id == Self.airpodsOut ? volume : nil }
    @discardableResult
    func setOutputVolume(_ id: AudioDeviceID, volume: Float) -> OSStatus {
        settle()
        self.volume = volume
        log.append(String(format: "volume=%.2f", volume))
        return noErr
    }
}

final class MemoryMarker: StereoHFPMarkerStore {
    var engagedOutputUID: String?
}

// MARK: - Checks

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0
func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition {
        passes += 1
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail())")
    }
}

struct Rig {
    let clock = FakeClock()
    let hw: FakeHeadsets
    let marker = MemoryMarker()
    let intent = StereoHFPVolumeIntent()
    let controller: StereoHFPController
    init(timing: StereoHFPTiming = .default) {
        hw = FakeHeadsets(clock: clock)
        controller = StereoHFPController(hardware: hw, clock: clock, timing: timing, marker: marker, volumeIntent: intent)
    }
    /// A recording as VoiceManager runs one: acquire, then Relay's capture opens the mic.
    @discardableResult
    func startRecording(_ holder: StereoHFPHolder = .recording, input: AudioDeviceID? = FakeHeadsets.airpodsIn) -> StereoHFPOutcome {
        let outcome = controller.acquire(holder, inputDeviceID: input)
        hw.startRelayInput()
        return outcome
    }
    func stopRecording(_ holder: StereoHFPHolder = .recording) {
        hw.stopRelayInput()
        controller.relinquish(holder)
    }
}

func approx(_ a: Float?, _ b: Float) -> Bool { a.map { abs($0 - b) < 0.011 } ?? false }

let timing = StereoHFPTiming.default

// Pairing and eligibility
do {
    let rig = Rig()
    let airpods = rig.hw.headset(forInput: FakeHeadsets.airpodsIn)
    check(airpods?.outputID == FakeHeadsets.airpodsOut, "pairing: AirPods' mic pairs with their output through related devices", "\(String(describing: airpods))")
    check(airpods?.isEligible == true, "eligibility: shsp + shen + settable btfo is eligible")
    let bose = rig.hw.headset(forInput: FakeHeadsets.boseIn)
    check(bose?.outputID == FakeHeadsets.boseOut, "pairing: a headset without related devices pairs by :input → :output UID", "\(String(describing: bose))")
    check(bose?.isEligible == false, "eligibility: settable btfo without shsp/shen (a Bose QC) is not eligible")
    check(rig.hw.headset(forInput: FakeHeadsets.builtInMic) == nil, "pairing: the built-in mic is no headset")
}

// Mode classification
do {
    let sco = StereoHFPProfile.sco.rawValue
    check(StereoHFPMode.classify(profile: sco, sampleRate: 48_000) == .highStereo, "mode: 48 kHz tsco is High Stereo")
    check(StereoHFPMode.classify(profile: sco, sampleRate: 44_100) == .highStereo, "mode: 44.1 kHz tsco is High Stereo")
    check(StereoHFPMode.classify(profile: sco, sampleRate: 24_000) == .lowStereo, "mode: 24 kHz tsco is Low Stereo")
    check(StereoHFPMode.classify(profile: sco, sampleRate: 16_000) == .mono, "mode: 16 kHz tsco is mono call mode")
    check(StereoHFPMode.classify(profile: StereoHFPProfile.a2dp.rawValue, sampleRate: 48_000) == nil, "mode: tacl is no HFP mode")
}

// Engage at recording start, nothing playing: 48 kHz before the mic opens.
do {
    let rig = Rig()
    let outcome = rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn)
    check(outcome == .engaged(.highStereo), "engage idle: lands in 48 kHz High Stereo", "\(outcome)")
    check(rig.hw.btfoWrites == [1], "engage idle: one btfo=1", "\(rig.hw.log)")
    check(rig.hw.profileNow == .sco, "engage idle: avcp reads tsco before acquire returns, so the mic opens on it")
    check(rig.clock.now < timing.scoWaitTimeout, "engage idle: returns as soon as tsco lands, not at the timeout", "\(rig.clock.now)")
    check(rig.marker.engagedOutputUID == "AA-BB:output", "engage: remembers the engaged headset in case Relay dies holding it")
}

// Music playing at the hotkey: no waiting for a pause that won't come.
do {
    let rig = Rig()
    rig.hw.outputRunning = true
    let outcome = rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn)
    check(outcome == .engaged(.lowStereo), "engage playing: sends btfo=1 anyway and lands in 24 kHz Low Stereo", "\(outcome)")
    check(rig.clock.now < 1.0, "engage playing: the mic isn't held back waiting for a pause", "\(rig.clock.now)")
}

// Default input (System Default selected)
do {
    let rig = Rig()
    let outcome = rig.controller.acquire(.recording, inputDeviceID: nil)
    check(outcome == .engaged(.highStereo), "engage: System Default resolves to the default input", "\(outcome)")
}

// Already in tsco: another app's call has the mic.
do {
    let rig = Rig()
    rig.hw.putInSCO(rate: 16_000)
    let outcome = rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn)
    check(outcome == .inCallMode, "in call: already tsco, so btfo=1 would be ignored", "\(outcome)")
    check(rig.hw.btfoWrites.isEmpty, "in call: nothing written", "\(rig.hw.log)")
}

// Not eligible / off
do {
    let rig = Rig()
    check(rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.boseIn) == .notEligible, "not eligible: a Bose QC is left alone")
    check(rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.builtInMic) == .notEligible, "not eligible: the built-in mic")
    rig.controller.setEnabled(false)
    check(rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn) == .off, "off: the setting off engages nothing")
    check(rig.hw.btfoWrites.isEmpty, "not eligible / off: nothing written", "\(rig.hw.log)")
}

// Release lingers after a recording, then goes back to A2DP.
do {
    let rig = Rig()
    rig.startRecording()
    rig.clock.advance(by: 3)
    rig.stopRecording()
    check(rig.hw.btfoWrites == [1], "linger: no btfo=0 as the recording stops", "\(rig.hw.log)")
    rig.clock.advance(by: timing.releaseLinger - 0.5)
    check(rig.hw.btfoWrites == [1], "linger: still held just before the linger ends", "\(rig.hw.log)")
    rig.clock.advance(by: 1)
    check(rig.hw.btfoWrites == [1, 0], "linger: btfo=0 once it ends", "\(rig.hw.log)")
    check(!rig.hw.log.contains("btfo=0 ignored (input IO running)"), "linger: btfo=0 went out after the mic's IO stopped", "\(rig.hw.log)")
    check(rig.hw.profileNow == .a2dp, "linger: back on A2DP")
    check(rig.marker.engagedOutputUID == nil, "linger: forgets the headset once back on A2DP")
}

// Back-to-back dictations reuse the engagement.
do {
    let rig = Rig()
    rig.startRecording()
    rig.stopRecording()
    rig.clock.advance(by: timing.releaseLinger / 2)
    let second = rig.startRecording()
    check(second == .alreadyEngaged(.highStereo), "back to back: the next dictation inside the linger reuses tsco", "\(second)")
    rig.clock.advance(by: timing.releaseLinger)
    check(rig.hw.btfoWrites == [1], "back to back: no flapping, and the first linger was called off", "\(rig.hw.log)")
    rig.stopRecording()
    rig.clock.advance(by: timing.releaseLinger + 1.5)
    check(rig.hw.btfoWrites == [1, 0], "back to back: released after the last one's linger", "\(rig.hw.log)")
}

// Release waits for the mic's IO to stop (btfo=0 is ignored before then).
do {
    let rig = Rig()
    rig.startRecording(.warmCapture)
    rig.hw.stopRelayInput(after: 0.15)
    rig.controller.relinquish(.warmCapture)
    check(rig.hw.btfoWrites == [1, 0], "warm capture: releases at once, no linger", "\(rig.hw.log)")
    check(!rig.hw.log.contains("btfo=0 ignored (input IO running)"), "release: waits out the input IO before btfo=0", "\(rig.hw.log)")
    check(rig.hw.profileNow == .a2dp, "release: back on A2DP")
}

// Another app holds the mic as Relay lets go: btfo=0 is retried until it takes.
do {
    let rig = Rig()
    rig.startRecording(.warmCapture)
    rig.hw.otherAppInput = true
    rig.stopRecording(.warmCapture)
    check(rig.hw.profileNow == .sco, "retry: btfo=0 was ignored while another app's mic runs")
    check(rig.marker.engagedOutputUID == "AA-BB:output", "retry: still remembered while not back on A2DP")
    rig.clock.advance(by: timing.releaseRetryInterval * 3)
    check(rig.hw.profileNow == .sco, "retry: no fighting the other app while its mic runs")
    rig.hw.otherAppInput = false
    rig.clock.advance(by: timing.releaseRetryInterval + 1.5)
    check(rig.hw.profileNow == .a2dp, "retry: back on A2DP once the other app lets go", "\(rig.hw.log)")
    check(rig.marker.engagedOutputUID == nil, "retry: forgotten once back")
    let writes = rig.hw.btfoWrites.count
    rig.clock.advance(by: timing.releaseRetryInterval * 3)
    check(rig.hw.btfoWrites.count == writes && rig.clock.pendingTimers == 0, "retry: stops retrying once back", "\(rig.hw.log)")
}

// Two holders: the recording ending doesn't pull tsco from under warm capture.
do {
    let rig = Rig()
    rig.startRecording(.warmCapture)
    let rec = rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn)
    check(rec == .alreadyEngaged(.highStereo), "two holders: a recording during warm capture is already in tsco", "\(rec)")
    rig.controller.relinquish(.recording)
    rig.clock.advance(by: timing.releaseLinger + 2)
    check(rig.hw.btfoWrites == [1], "two holders: warm capture keeps it after the recording's linger", "\(rig.hw.log)")
}

// A recording's capture moving to another mic mid-dictation
do {
    let rig = Rig()
    rig.startRecording()
    rig.controller.holderMoved(.recording, toInput: FakeHeadsets.airpodsIn)
    rig.clock.advance(by: timing.releaseLinger + 2)
    check(rig.hw.btfoWrites == [1], "move: staying on the AirPods keeps tsco", "\(rig.hw.log)")
    rig.hw.stopRelayInput()
    rig.controller.holderMoved(.recording, toInput: FakeHeadsets.builtInMic)
    check(rig.controller.holders.isEmpty, "move: moving to the built-in mic lets the AirPods go")
    rig.clock.advance(by: timing.releaseLinger + 2)
    check(rig.hw.btfoWrites == [1, 0], "move: and they go back to A2DP after the linger", "\(rig.hw.log)")
}

// Sleep
do {
    let rig = Rig()
    rig.startRecording()
    rig.stopRecording()
    rig.clock.advance(by: 1)
    rig.controller.suspend()
    check(rig.hw.btfoWrites == [1, 0], "sleep: releases mid-linger at once", "\(rig.hw.log)")
    check(rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn) == .off, "sleep: nothing engages while asleep")
    rig.controller.resume()
    check(rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn) == .engaged(.highStereo), "wake: engages again")
}
do {
    let rig = Rig()
    rig.startRecording()
    rig.controller.suspend()
    check(rig.hw.btfoWrites == [1], "sleep while recording: held until the recording lets go")
    rig.stopRecording()
    check(rig.hw.btfoWrites == [1, 0], "sleep while recording: released as it lets go, without the linger", "\(rig.hw.log)")
}

// Turning the setting off
do {
    let rig = Rig()
    rig.startRecording()
    rig.stopRecording()
    rig.controller.setEnabled(false)
    check(rig.hw.btfoWrites == [1, 0], "setting off: releases a lingering engagement at once", "\(rig.hw.log)")
}

// Disconnect
do {
    let rig = Rig()
    rig.startRecording()
    rig.hw.connected = false
    rig.controller.devicesChanged()
    check(rig.hw.btfoWrites == [1], "disconnect: nothing written to a gone device", "\(rig.hw.log)")
    check(rig.marker.engagedOutputUID == nil, "disconnect: forgotten")
    rig.stopRecording()
    rig.clock.advance(by: timing.releaseLinger + 2)
    check(rig.hw.btfoWrites == [1], "disconnect: no release later either", "\(rig.hw.log)")
}

// Quit
do {
    let rig = Rig()
    rig.startRecording()
    rig.stopRecording()
    rig.controller.shutdown()
    check(rig.hw.btfoWrites == [1, 0], "quit: releases a lingering engagement", "\(rig.hw.log)")
    check(rig.hw.profileNow == .a2dp && rig.marker.engagedOutputUID == nil, "quit: back on A2DP and forgotten")
    check(rig.clock.pendingTimers == 0, "quit: nothing left scheduled")
}

// Launch after Relay died holding the AirPods in tsco
do {
    let rig = Rig()
    rig.hw.putInSCO(rate: 48_000)
    rig.marker.engagedOutputUID = "AA-BB:output"
    rig.controller.recoverStaleEngagement()
    check(rig.hw.btfoWrites == [0] && rig.hw.profileNow == .a2dp, "relaunch: puts a headset Relay left in tsco back on A2DP", "\(rig.hw.log)")
    check(rig.marker.engagedOutputUID == nil, "relaunch: forgotten once back")
}
do {
    let rig = Rig()
    rig.marker.engagedOutputUID = "AA-BB:output"
    rig.controller.recoverStaleEngagement()
    check(rig.hw.btfoWrites.isEmpty && rig.marker.engagedOutputUID == nil, "relaunch: a headset already on A2DP is left alone", "\(rig.hw.log)")
}
do {
    let rig = Rig()
    rig.hw.putInSCO(rate: 16_000)
    check(rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn) == .inCallMode, "relaunch: without a marker, tsco is someone else's")
    rig.controller.recoverStaleEngagement()
    check(rig.hw.btfoWrites.isEmpty, "relaunch: someone else's tsco is never released", "\(rig.hw.log)")
}

// 'tsco' that never comes
do {
    let rig = Rig()
    rig.hw.neverReachesSCO = true
    let outcome = rig.controller.acquire(.recording, inputDeviceID: FakeHeadsets.airpodsIn)
    check(outcome == .engaged(nil), "no tsco: gives up waiting at the timeout and lets the mic open", "\(outcome)")
    check(rig.clock.now <= timing.scoWaitTimeout + timing.scoPollInterval * 2, "no tsco: waits no longer than the timeout", "\(rig.clock.now)")
    rig.stopRecording()
    rig.clock.advance(by: timing.releaseLinger + 2)
    check(rig.hw.btfoWrites.last == 0, "no tsco: still sends btfo=0 after", "\(rig.hw.log)")
}

// Low → High upgrade at a pause, only for warm capture
do {
    let rig = Rig()
    rig.hw.outputRunning = true
    rig.startRecording(.warmCapture)
    check(!rig.controller.takeUpgradeOpportunity(), "upgrade: not while output still plays")
    rig.hw.outputRunning = false
    check(rig.controller.takeUpgradeOpportunity(), "upgrade: warm capture in Low Stereo, output paused: cycle it")
    check(!rig.controller.takeUpgradeOpportunity(), "upgrade: only once")
    // The cycle: warm capture stops, lets go, and starts again.
    rig.stopRecording(.warmCapture)
    let again = rig.startRecording(.warmCapture)
    check(again == .engaged(.highStereo), "upgrade: the cycle lands in 48 kHz", "\(again)")
    check(rig.hw.btfoWrites == [1, 0, 1], "upgrade: btfo 1 → 0 → 1", "\(rig.hw.log)")
}
do {
    let rig = Rig()
    rig.hw.outputRunning = true
    rig.startRecording()
    rig.hw.outputRunning = false
    check(!rig.controller.takeUpgradeOpportunity(), "upgrade: never during a recording (it would cut the mic)")
    let idle = Rig()
    idle.startRecording(.warmCapture)
    check(!idle.controller.takeUpgradeOpportunity(), "upgrade: nothing to do in High Stereo")
}

// Volume: bluetoothd's cached HFP level doesn't stick, the user's changes do.
do {
    let rig = Rig()
    rig.hw.volume = 0.5
    rig.hw.cachedHFPVolume = 0.9
    rig.startRecording()
    check(approx(rig.hw.volume, 0.5), "volume: the A2DP level is put back over bluetoothd's cached HFP level", "\(rig.hw.volume)")
    rig.hw.pushVolume(0.9, after: 0.1)
    rig.clock.advance(by: 0.2)
    check(approx(rig.hw.volume, 0.5), "volume: bluetoothd's push while settling is undone", "\(rig.hw.volume) \(rig.hw.log)")
    rig.clock.advance(by: 0.3)
    rig.hw.setOutputVolume(FakeHeadsets.airpodsOut, volume: 0.3) // the user, on the keyboard
    rig.clock.advance(by: 1)
    check(approx(rig.hw.volume, 0.3), "volume: the user's change in HFP is kept", "\(rig.hw.volume)")
    rig.stopRecording()
    rig.clock.advance(by: timing.releaseLinger + 2)
    check(rig.hw.profileNow == .a2dp && approx(rig.hw.volume, 0.3), "volume: and carried back to A2DP", "\(rig.hw.volume) \(rig.hw.log)")
}
do {
    let rig = Rig()
    rig.hw.volume = 0.5
    rig.startRecording()
    // Relay ducks the output while bluetoothd is still settling the link.
    rig.clock.advance(by: 0.05)
    rig.intent.relayWillSet(0.1, on: FakeHeadsets.airpodsOut)
    rig.hw.setOutputVolume(FakeHeadsets.airpodsOut, volume: 0.1)
    rig.clock.advance(by: 1)
    check(approx(rig.hw.volume, 0.1), "volume: Relay's own ducking isn't undone as bluetoothd's", "\(rig.hw.volume) \(rig.hw.log)")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
