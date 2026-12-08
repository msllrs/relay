// Standalone test harness for the transcriber protocol both Cohere engines share, and the live
// partials CohereTranscribeEngine builds on it (XCTest needs Xcode, which this machine doesn't
// have). Run with:
//   cat Relay/Voice/SpeechEngine.swift Relay/Voice/AudioCaptureSource.swift \
//       Relay/Voice/CohereTranscript.swift Relay/Voice/CohereTranscribeEngine.swift \
//       RelayTests/cohere-transcriber-harness.swift > /tmp/ctr-test.swift \
//       && swiftc -parse-as-library -swift-version 6 /tmp/ctr-test.swift -o /tmp/ctr-test && /tmp/ctr-test
// Exits non-zero on failure.
//
// A fake transcriber stands in for Core ML and Metal: it answers each piece with its length, so
// what was transcribed can be read back from the text. What has to hold, whichever model is
// behind it: a whole recording is cut as the chunker cuts it; the model loads once, however many
// ask, and is warmed with a silent second; a failed load can be tried again; partials arrive
// while audio comes in; a piece cut off a long recording is transcribed once; two passes never
// run at once; the stop transcribes only what's left; and the warm pre-roll is heard.
// No model, mic or speakers.

import AVFoundation
import CoreAudio
import Foundation

// The app's mic sources and warm pre-roll, which this harness doesn't use.
final class AUHALCaptureSource: AudioCaptureSource, @unchecked Sendable {
    func start(deviceID: AudioDeviceID?, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onLevel: @escaping @Sendable (Float) -> Void) throws {
        fatalError("the harness never opens the mic")
    }
    func switchDevice(to deviceID: AudioDeviceID?) {}
    func stop() {}
}
typealias AVAudioEngineCaptureSource = AUHALCaptureSource
final class PreRollAudioService: Sendable {
    static let shared = PreRollAudioService()
    func drainPreRoll() -> [Float] { [] }
}
enum SpeechEngineError: Error {
    case engineUnavailable
    case transcriptionFailed(String)
}

/// Answers every piece with "p<samples>", slowly enough that overlapping passes would show.
final class FakeTranscriber: CohereTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private(set) var mostAtOnce = 0
    private(set) var calls: [Int] = []

    func transcribePiece(_ piece: ArraySlice<Float>, language: CohereTranscript.Language, style: CohereTranscript.Style) throws -> String {
        lock.withLock {
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            calls.append(piece.count)
        }
        usleep(3_000)
        lock.withLock { running -= 1 }
        return "p\(piece.count)"
    }

    var callCounts: [Int] { lock.withLock { calls } }
}

/// The mic, fed by hand.
final class FakeCapture: AudioCaptureSource, @unchecked Sendable {
    private let lock = NSLock()
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?

    func start(deviceID: AudioDeviceID?, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onLevel: @escaping @Sendable (Float) -> Void) throws {
        lock.withLock { self.onBuffer = onBuffer }
    }
    func switchDevice(to deviceID: AudioDeviceID?) {}
    func stop() { lock.withLock { onBuffer = nil } }

    /// `samples` as the mic would send them, 100 ms at a time.
    func feed(_ samples: [Float]) {
        var at = 0
        while at < samples.count {
            let end = min(samples.count, at + 1_600)
            if let buffer = PCM16kMonoConverter.makeBuffer(from: Array(samples[at..<end])) {
                lock.withLock { onBuffer }?(buffer)
            }
            at = end
        }
    }
}

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// Speech-like audio: noise, with a quiet stretch where a cut should land.
func audio(seconds: Double, quietAt: Int? = nil) -> [Float] {
    var seed: UInt64 = 42
    var samples = (0..<Int(seconds * 16_000)).map { _ -> Float in
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: seed >> 11) % 2000) / 10_000
    }
    if let quietAt { for i in quietAt..<(quietAt + 1_600) { samples[i] = 0 } }
    return samples
}

@main
struct Harness {
    static func main() async throws {
        var failures = 0
        func expect<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
            if got == expected {
                print("PASS  \(name)")
            } else {
                print("FAIL  \(name): expected \(expected), got \(got)")
                failures += 1
            }
        }

        // MARK: A whole recording, through the protocol

        let whole = audio(seconds: 80, quietAt: 540_000)
        let fake = FakeTranscriber()
        let ranges = CohereChunker.ranges(of: whole)
        expect("a whole recording is cut as the chunker cuts it",
               try fake.transcribe(whole, language: .english, style: .verbatim),
               ranges.map { "p\($0.count)" }.joined(separator: " "))
        expect("…one pass per piece", fake.callCounts, ranges.map(\.count))

        // MARK: Loading

        let loads = Box(0)
        let transcriber = FakeTranscriber()
        let reason = Box<String?>(nil)
        let failNextLoad = Box(true)
        let backend = CohereBackend(
            partialInterval: .milliseconds(10),
            partialMinimumNewSamples: 1_600,
            unavailableReason: { reason.value },
            load: { progress in
                loads.value += 1
                try await Task.sleep(for: .milliseconds(30))
                if failNextLoad.value {
                    failNextLoad.value = false
                    throw CancellationError()
                }
                progress(0.5)
                return transcriber
            }
        )
        let capture = FakeCapture()
        let preRoll = Box<[Float]>([])
        let engine = CohereTranscribeEngine(backend: backend, makeCapture: { capture }, drainPreRoll: { preRoll.value })

        expect("available while the backend has nothing against it", engine.isAvailable, true)
        reason.value = "Model not installed"
        expect("unavailable with the backend's reason", engine.isAvailable, false)
        expect("…which it passes on", engine.unavailableReason, "Model not installed")
        reason.value = nil

        expect("needs loading before the first dictation", engine.needsModelDownload, true)
        var startedEarly = false
        do {
            try await engine.startStreaming(inputDeviceID: nil, onPartialResult: { _ in }, onAudioLevel: { _ in })
            startedEarly = true
        } catch {}
        expect("won't record before it has loaded", startedEarly, false)

        let failed: Bool
        do { try await engine.downloadModel { _ in }; failed = false } catch { failed = true }
        expect("a failed load throws", failed, true)
        expect("…and still needs loading", engine.needsModelDownload, true)

        let lastProgress = Box(0.0)
        async let first: Void = engine.downloadModel { lastProgress.value = $0 }
        async let second: Void = engine.downloadModel { _ in }
        _ = try await (first, second)
        expect("loads once however many ask (after the failure)", loads.value, 2)
        expect("ready afterwards", engine.needsModelDownload, false)
        expect("progress ends full", lastProgress.value, 1)
        expect("warmed with one silent second", transcriber.callCounts, [16_000])

        // MARK: A short dictation

        preRoll.value = [Float](repeating: 0.01, count: 8_000)
        let partials = Box<[String]>([])
        try await engine.startStreaming(inputDeviceID: nil, onPartialResult: { partials.value.append($0) }, onAudioLevel: { _ in })
        capture.feed(audio(seconds: 2))
        try await Task.sleep(for: .milliseconds(150))
        expect("a partial arrives while it records, the pre-roll in it", partials.value.last, "p40000")
        expect("short: the stop's text is everything heard", try await engine.stopAndTranscribe(), "p40000")

        // MARK: A long dictation

        let long = audio(seconds: 42, quietAt: 540_000)
        let longRanges = CohereChunker.ranges(of: long)
        preRoll.value = []
        partials.value = []
        let before = transcriber.callCounts.count
        try await engine.startStreaming(inputDeviceID: nil, onPartialResult: { partials.value.append($0) }, onAudioLevel: { _ in })
        for second in 0..<42 {
            capture.feed(Array(long[(second * 16_000)..<((second + 1) * 16_000)]))
            try await Task.sleep(for: .milliseconds(15))
        }
        let final = try await engine.stopAndTranscribe()
        let passes = Array(transcriber.callCounts.dropFirst(before))
        expect("long: cut where the chunker cuts", longRanges.count, 2)
        expect("long: the stop's text is the cut piece's and the tail's", final, longRanges.map { "p\($0.count)" }.joined(separator: " "))
        expect("the cut piece is transcribed once", passes.filter { $0 == longRanges[0].count }.count, 1)
        expect("no pass is longer than a window", passes.allSatisfy { $0 <= CohereTranscript.windowSamples }, true)
        expect("partials showed the cut piece's text before the stop", partials.value.contains { $0.hasPrefix("p\(longRanges[0].count) ") }, true)
        expect("two passes never ran at once", transcriber.mostAtOnce, 1)

        // MARK: Cancelling

        try await engine.startStreaming(inputDeviceID: nil, onPartialResult: { _ in }, onAudioLevel: { _ in })
        capture.feed(audio(seconds: 1))
        await engine.cancel()
        try await engine.startStreaming(inputDeviceID: nil, onPartialResult: { _ in }, onAudioLevel: { _ in })
        capture.feed(audio(seconds: 0.5))
        expect("a cancelled dictation leaves nothing behind", try await engine.stopAndTranscribe(), "p8000")

        if failures > 0 {
            print("\(failures) failure(s)")
            exit(1)
        }
        print("All passed")
    }
}
