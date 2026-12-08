// End-to-end check of CohereTranscribeEngine as the app runs it (start,
// partials while the audio comes in, stop), with an audio file played into it
// in real time instead of the mic: no mic, no speakers, no app. Either model
// behind it: Core ML, or Metal on macOS 26. Run with:
//   swift build && cat Relay/Voice/SpeechEngine.swift Relay/Voice/AudioCaptureSource.swift \
//       Relay/Voice/CohereTranscript.swift Relay/Voice/CohereTranscriber.swift \
//       Relay/Voice/CohereModelStore.swift Relay/Voice/CohereMetalModelStore.swift \
//       Relay/Voice/CohereMetalTranscriber.swift Relay/Voice/CohereTranscribeEngine.swift \
//       Relay/Voice/CohereMetal/*.swift RelayTests/cohere-engine-check.swift > /tmp/ce-check.swift \
//       && swiftc -O -parse-as-library /tmp/ce-check.swift -o /tmp/ce-check \
//       && /tmp/ce-check coreml|metal <audio file> <expected text file> [speed-up, default 1]
// Core ML uses the model in CohereModelStore.folder, downloading it first if
// missing; Metal the export CohereMetalModelStore finds, and the kernels from
// the built resource bundle (.build/debug/Relay_Relay.bundle, or
// RELAY_RESOURCES). COHERE_PARTIAL_MS overrides the partial cadence, to compare.
// Prints each partial as it arrives, the stop's latency and the final WER; exits
// non-zero if the final WER is over 15% or no partial arrived. Not a harness (it
// needs the ~450 MB model), so Scripts/run-harnesses.sh doesn't run it.

import AVFoundation
import CoreAudio
import Foundation

// The app's mic sources, warm pre-roll and resource bundle, which this check
// doesn't use. Stubs so AudioCaptureSourceFactory compiles without AUHAL and
// the pre-roll's workspace observers.
extension Bundle {
    static let relayResources = Bundle(path: ProcessInfo.processInfo.environment["RELAY_RESOURCES"] ?? ".build/debug/Relay_Relay.bundle")!
}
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
        guard arguments.count >= 3, ["coreml", "metal"].contains(arguments[0]) else {
            print("usage: ce-check coreml|metal <audio> <expected.txt> [speed-up]")
            exit(2)
        }
        let samples = try readMono16k(URL(fileURLWithPath: arguments[1]))
        let expected = try String(contentsOfFile: arguments[2], encoding: .utf8)
        let speed = arguments.count > 3 ? Double(arguments[3]) ?? 1 : 1
        let source = FileCaptureSource(samples: samples, speed: speed)
        var backend = arguments[0] == "metal" ? CohereBackend.metal : CohereBackend.coreML
        if let ms = ProcessInfo.processInfo.environment["COHERE_PARTIAL_MS"].flatMap(Int.init) {
            backend.partialInterval = .milliseconds(ms)
            backend.partialMinimumNewSamples = ms * 16 * 4 / 7
        }
        if arguments[0] == "metal", !CohereMetalSupport.isSupported {
            print("FAIL  Metal doesn't run here (macOS 26, a Metal 4 GPU and the kernels in the resource bundle)")
            exit(1)
        }
        let engine = CohereTranscribeEngine(backend: backend, makeCapture: { source }, drainPreRoll: { [] })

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
        let gaps = zip(partials.all.dropFirst(), partials.all).map { $0.0 - $1.0 }
        let firstPartial = partials.all.first?.0 ?? 0
        print(String(format: "audio %.1f s at %.0fx  partials %d (first at %.2f s, median gap %.2f s)  stop latency %.3f s  WER %.1f%%",
                     seconds, speed, partials.all.count, firstPartial, gaps.sorted().dropFirst(gaps.count / 2).first ?? 0, latency, wer * 100))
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
