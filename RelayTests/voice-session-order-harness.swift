// Standalone test harness for VoiceManager's session ordering (XCTest needs
// Xcode, which this machine doesn't have). Run with:
//   cat Relay/Voice/SpeechEngine.swift Relay/Models/SpeechEngineType.swift \
//       Relay/Voice/VoiceManager.swift RelayTests/voice-session-order-harness.swift \
//       > /tmp/vso-test.swift && swift /tmp/vso-test.swift
// Exits non-zero on failure.
//
// Reproduces two races on the shared engine instance, whose per-session state
// lives in instance fields (Native's recognition task, Parakeet's streaming
// manager, SpeechAnalyzer's finalized text):
// - A dictation started while the previous one is still finalizing: the new
//   start resets that state under the old stop, so the old dictation returns
//   the new one's words and the new one's stop finds nothing.
// - A stop or Esc that lands while a slow start is still awaiting: it finds
//   no capture, then the start resumes and leaves the mic running.
// - A start that fails after the user has already begun the next dictation:
//   its failure marked the newer one as stopped, so that one could never be
//   stopped and its capture kept running.
// - The capture hooks AppState holds AirPods in Stereo HFP with: the start
//   hook must finish before the engine opens the mic (btfo=1 is ignored once
//   the mic has the link in call mode), and every session's end, a failed
//   start included, must call the stop hook once its capture is off.

import AVFoundation
import CoreAudio
import Foundation

// MARK: - Stubs for VoiceManager's dependencies

/// What happened, in order: the engine's starts/stops and the capture hooks.
nonisolated(unsafe) var events: [String] = []
let eventsLock = NSLock()
func note(_ event: String) { eventsLock.withLock { events.append(event) } }

enum SpeechEngineError: LocalizedError {
    case engineUnavailable
    case microphonePermissionDenied
    case recordingFailed
}

enum SystemAudioHelper {
    nonisolated(unsafe) static var volume: Float = 0.5
    static func defaultInputDevice() -> AudioObjectID? { 42 }
    static func getInputVolume(deviceID: AudioDeviceID? = nil) -> Float? { volume }
    @discardableResult
    static func setInputVolume(_ volume: Float, deviceID: AudioDeviceID? = nil) -> Bool {
        self.volume = volume
        return true
    }
}

struct AudioDevice { let id: AudioDeviceID }
enum AudioDeviceManager {
    static func inputDevices() -> [AudioDevice] { [AudioDevice(id: 201)] }
}

/// An engine that keeps one session's state on the instance and reads it back
/// after its awaits, like the real engines do.
class FakeEngine: SpeechEngine, @unchecked Sendable {
    nonisolated(unsafe) static var current: FakeEngine!

    private let lock = NSLock()
    private var _session: String?
    private var _capturing = false
    private var _inFlight = 0
    private var _overlapped = false
    var labels: [String] = []
    var startDelay: Duration = .zero
    var stopDelay: Duration = .zero

    required init() { FakeEngine.current = self }

    var isAvailable: Bool { true }
    var needsModelDownload: Bool { false }
    var handlesPermissionInternally: Bool { true }
    var capturing: Bool { lock.withLock { _capturing } }
    var overlapped: Bool { lock.withLock { _overlapped } }

    private func enter() { lock.withLock { if _inFlight > 0 { _overlapped = true }; _inFlight += 1 } }
    private func leave() { lock.withLock { _inFlight -= 1 } }

    func downloadModel(progress: @escaping @Sendable (Double) -> Void) async throws {}

    func startStreaming(inputDeviceID: AudioDeviceID?, onPartialResult: @escaping @Sendable (String) -> Void, onAudioLevel: @escaping @Sendable (Float) -> Void) async throws {
        enter(); defer { leave() }
        note("engine start")
        let label = lock.withLock { labels.isEmpty ? "?" : labels.removeFirst() }
        lock.withLock { _session = label }
        try? await Task.sleep(for: startDelay)
        if label == "fail" {
            lock.withLock { _session = nil }
            throw SpeechEngineError.recordingFailed
        }
        lock.withLock { _capturing = true }
    }

    func stopAndTranscribe() async throws -> String {
        enter(); defer { leave() }
        lock.withLock { _capturing = false }
        note("engine stop")
        try? await Task.sleep(for: stopDelay)
        let text = lock.withLock { () -> String? in
            defer { _session = nil }
            return _session
        }
        guard let text else { throw SpeechEngineError.recordingFailed }
        return text
    }

    func cancel() async {
        enter(); defer { leave() }
        lock.withLock { _capturing = false; _session = nil }
        note("engine cancel")
    }
}

final class NativeSpeechEngine: FakeEngine, @unchecked Sendable {}
final class WhisperKitEngine: FakeEngine, @unchecked Sendable {}
final class FluidAudioEngine: FakeEngine, @unchecked Sendable {}
final class SpeechAnalyzerEngine: FakeEngine, @unchecked Sendable {
    static var isSupported: Bool { true }
}
final class CohereTranscribeEngine: FakeEngine, @unchecked Sendable {
    convenience init(backend: CohereBackend) { self.init() }
}
enum CohereBackend { case coreML, metal }
enum CohereModelStore {
    static let downloadSizeLabel = "448 MB"
}
enum CohereMetalSupport {
    static var isSupported: Bool { true }
}
enum CohereMetalModelStore {
    static let downloadSizeLabel: String? = nil
}

// MARK: - Cases

var failures = 0
func expect(_ name: String, _ got: Bool, _ detail: @autoclosure () -> String = "") {
    if got {
        print("PASS  \(name)")
    } else {
        let extra = detail()
        print("FAIL  \(name)\(extra.isEmpty ? "" : "\n      \(extra)")")
        failures += 1
    }
}

func settle(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

@MainActor
func run() async {
    UserDefaults.standard.removeObject(forKey: "selectedSpeechEngine")
    UserDefaults.standard.removeObject(forKey: "maxMicOnRecord")

    // 1. Push-to-talk in bursts: press again while the last release finalizes.
    do {
        let vm = VoiceManager()
        let engine = FakeEngine.current!
        engine.labels = ["first", "second"]
        engine.stopDelay = .milliseconds(300)

        var first: String?
        var second: String?
        vm.startRecording()
        await settle(50)
        vm.stopRecording { first = $0 }
        vm.startRecording()
        await settle(50)
        vm.stopRecording { second = $0 }
        await settle(1200)

        expect("dictation stopped mid-finalize keeps its own words", first == "first", "got \(first ?? "nil")")
        expect("dictation started during a finalize keeps its words", second == "second", "got \(second ?? "nil")")
        expect("engine never runs a start and a stop at once", !engine.overlapped)
    }

    // 2. A quick tap: stop lands while a slow start is still awaiting.
    do {
        SystemAudioHelper.volume = 0.5
        let vm = VoiceManager()
        let engine = FakeEngine.current!
        engine.labels = ["tap"]
        engine.startDelay = .milliseconds(300)

        var result: String?
        vm.startRecording()
        await settle(20)
        vm.stopRecording { result = $0 }
        await settle(800)

        expect("stop during a slow start leaves the mic off", !engine.capturing)
        expect("stop during a slow start still completes", result != nil)
        expect("stop during a slow start leaves the mic level alone",
               SystemAudioHelper.volume == 0.5, "volume \(SystemAudioHelper.volume)")
    }

    // 3. Esc right after starting.
    do {
        SystemAudioHelper.volume = 0.5
        let vm = VoiceManager()
        let engine = FakeEngine.current!
        engine.labels = ["esc"]
        engine.startDelay = .milliseconds(300)

        vm.startRecording()
        await settle(20)
        vm.cancelRecording()
        await settle(800)

        expect("cancel during a slow start leaves the mic off", !engine.capturing)
        expect("cancel during a slow start ends the recording", !vm.isRecording)
        expect("cancel during a slow start leaves the mic level alone",
               SystemAudioHelper.volume == 0.5, "volume \(SystemAudioHelper.volume)")
    }

    // 4. A slow start fails after the user stopped it and started again.
    do {
        SystemAudioHelper.volume = 0.5
        let vm = VoiceManager()
        let engine = FakeEngine.current!
        engine.labels = ["fail", "next"]
        engine.startDelay = .milliseconds(200)

        var failed = 0
        var next: String?
        vm.startRecording(onStartFailure: { failed += 1 })
        await settle(20)
        vm.stopRecording { _ in }
        vm.startRecording(onStartFailure: { failed += 1 })
        await settle(700)

        expect("a failed start reports only its own failure", failed == 1, "failures \(failed)")
        expect("a failed start leaves the next dictation recording", vm.isRecording)
        expect("a failed start leaves no error on the next dictation", vm.error == nil, vm.error ?? "")
        vm.stopRecording { next = $0 }
        await settle(300)
        expect("the next dictation can still be stopped", next == "next", "got \(next ?? "nil")")
        expect("the next dictation's stop turns the mic off", !engine.capturing)
    }

    // 5. The capture hooks around each session.
    do {
        let vm = VoiceManager()
        let engine = FakeEngine.current!
        engine.labels = ["one", "esc", "fail"]
        vm.inputDeviceID = 201
        var hookDevices: [AudioDeviceID?] = []
        vm.captureWillStart = { device in
            hookDevices.append(device)
            note("will start")
            // A Bluetooth profile switch takes a while.
            try? await Task.sleep(for: .milliseconds(200))
            note("will start done")
        }
        vm.captureDidStop = {
            note(engine.capturing ? "did stop while capturing" : "did stop")
        }
        eventsLock.withLock { events.removeAll() }

        vm.startRecording()
        await settle(400)
        vm.stopRecording { _ in }
        await settle(200)
        vm.startRecording()
        await settle(400)
        vm.cancelRecording()
        await settle(200)
        vm.startRecording()
        await settle(500)

        let log = eventsLock.withLock { events }
        expect("the start hook finishes before the engine opens the mic",
               log.prefix(3) == ["will start", "will start done", "engine start"], "\(log)")
        expect("the start hook gets the dictation's device", hookDevices.first == 201, "\(hookDevices)")
        expect("every session's end calls the stop hook, a failed start included",
               log.filter { $0 == "did stop" }.count == 3, "\(log)")
        expect("the stop hook comes after the capture is off",
               !log.contains("did stop while capturing"), "\(log)")
        expect("stop hook after the engine's stop and cancel",
               (log.firstIndex(of: "engine stop") ?? .max) < (log.firstIndex(of: "did stop") ?? -1), "\(log)")
    }
}

await run()

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
