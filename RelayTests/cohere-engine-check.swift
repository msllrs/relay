// End-to-end check of CohereTranscribeEngine as the app runs it (start,
// partials while the audio comes in, stop), with an audio file played into it
// in real time instead of the mic: no mic, no speakers, no app. Run with:
//   cat Relay/Voice/SpeechEngine.swift Relay/Voice/AudioCaptureSource.swift \
//       Relay/Voice/CohereTranscript.swift Relay/Voice/CohereTranscriber.swift \
//       Relay/Voice/CohereModelStore.swift Relay/Voice/CohereTranscribeEngine.swift \
//       RelayTests/cohere-engine-check.swift > /tmp/ce-check.swift \
//       && swiftc -O -parse-as-library /tmp/ce-check.swift -o /tmp/ce-check \
//       && /tmp/ce-check <audio file> <expected text file> [speed-up, default 1]
// Uses the model in CohereModelStore.folder, downloading it first if missing.
// Prints each partial as it arrives, the stop's latency and the final WER; exits
// non-zero if the final WER is over 15% or no partial arrived. Not a harness (it
// needs the ~450 MB model), so Scripts/run-harnesses.sh doesn't run it.

import AVFoundation
import CoreAudio
import Foundation

// The app's mic sources and warm pre-roll, which this check doesn't use. Stubs
// so AudioCaptureSourceFactory compiles without AUHAL and the pre-roll's
// workspace observers.
final class AUHALCaptureSource: AudioCaptureSource, @unchecked Sendable {
    func start(deviceID: AudioDeviceID?, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onLevel: @escaping @Sendable (Float) -> Void) throws {
        fatalError("the check never opens the mic")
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

/// Plays a file's 16 kHz mono samples to the engine in 100 ms buffers, at the speed of speech
/// (or `speed` times it), as the mic would.
final class FileCaptureSource: AudioCaptureSource, @unchecked Sendable {
    let samples: [Float]
    let speed: Double
    private var task: Task<Void, Never>?

    init(samples: [Float], speed: Double) {
        self.samples = samples
        self.speed = speed
    }

    func start(deviceID: AudioDeviceID?, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onLevel: @escaping @Sendable (Float) -> Void) throws {
        let samples = samples, speed = speed
        task = Task.detached {
            let step = 1_600
            var at = 0
            let start = Date()
            while at < samples.count, !Task.isCancelled {
                let end = min(samples.count, at + step)
                if let buffer = PCM16kMonoConverter.makeBuffer(from: Array(samples[at..<end])) {
                    onBuffer(buffer)
                    onLevel(PCM16kMonoConverter.rms(of: buffer))
                }
                at = end
                // Keep to the clock rather than sleeping a fixed 100 ms, so it doesn't drift slow.
                let due = Double(at) / 16_000 / speed
                let wait = due - Date().timeIntervalSince(start)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
        }
    }

    func switchDevice(to deviceID: AudioDeviceID?) {}

    func stop() { task?.cancel() }

    /// Waits until the whole file has been delivered.
    func finished() async { await task?.value }
}

final class Partials: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(Double, String)] = []
    func add(_ at: Double, _ text: String) { lock.withLock { list.append((at, text)) } }
    var all: [(Double, String)] { lock.withLock { list } }
}

@main
struct CohereEngineCheck {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else {
            print("usage: ce-check <audio> <expected.txt> [speed-up]")
            exit(2)
        }
        let samples = try readMono16k(URL(fileURLWithPath: arguments[0]))
        let expected = try String(contentsOfFile: arguments[1], encoding: .utf8)
        let speed = arguments.count > 2 ? Double(arguments[2]) ?? 1 : 1
        let source = FileCaptureSource(samples: samples, speed: speed)
        let engine = CohereTranscribeEngine(backend: .coreML, makeCapture: { source }, drainPreRoll: { [] })

        let loadStart = Date()
        try await engine.downloadModel { _ in }
        print(String(format: "model ready (download if needed, load, warm-up): %.2f s", Date().timeIntervalSince(loadStart)))

        let partials = Partials()
        let start = Date()
        try await engine.startStreaming(inputDeviceID: nil, onPartialResult: { text in
            let at = Date().timeIntervalSince(start)
            partials.add(at, text)
            print(String(format: "partial at %5.1f s: %@", at, text))
        }, onAudioLevel: { _ in })
        await source.finished()
        let stopAt = Date()
        let text = try await engine.stopAndTranscribe()
        let latency = Date().timeIntervalSince(stopAt)
        let seconds = Double(samples.count) / 16_000
        let wer = wordErrorRate(reference: expected, hypothesis: text)
        print("final:", text)
        print(String(format: "audio %.1f s at %.0fx  partials %d  stop latency %.3f s  WER %.1f%%", seconds, speed, partials.all.count, latency, wer * 100))
        guard wer <= 0.15, !partials.all.isEmpty else {
            print("FAIL")
            exit(1)
        }
        print("PASS")
    }

    /// Any file AVAudioFile reads, as 16 kHz mono floats.
    static func readMono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = PCM16kMonoConverter.makeTargetFormat()
        let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: source)
        let converter = AVAudioConverter(from: file.processingFormat, to: target)!
        let capacity = AVAudioFrameCount(Double(file.length) * 16_000 / file.processingFormat.sampleRate) + 1024
        let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)!
        nonisolated(unsafe) var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return source
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    /// Word-level edit distance over lowercased words without punctuation.
    static func wordErrorRate(reference: String, hypothesis: String) -> Double {
        func words(_ text: String) -> [String] {
            text.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }
        }
        let ref = words(reference), hyp = words(hypothesis)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        var previous = Array(0...hyp.count)
        for i in 1...ref.count {
            var current = [i] + Array(repeating: 0, count: hyp.count)
            for j in stride(from: 1, through: hyp.count, by: 1) {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return Double(previous[hyp.count]) / Double(ref.count)
    }
}
