// End-to-end check of Cohere Transcribe 2 Nano on audio files, through either
// engine's real model (Core ML, or Metal on macOS 26): no mic, no speakers, no
// app. Run with:
//   swift build && cat Relay/Voice/CohereTranscript.swift Relay/Voice/CohereTranscriber.swift \
//       Relay/Voice/CohereModelStore.swift Relay/Voice/CohereMetalModelStore.swift \
//       Relay/Voice/CohereMetalTranscriber.swift Relay/Voice/CohereTranscribeEngine.swift \
//       Relay/Voice/SpeechEngine.swift Relay/Voice/AudioCaptureSource.swift \
//       Relay/Voice/CohereMetal/*.swift RelayTests/cohere-wav-check.swift > /tmp/cw-check.swift \
//       && swiftc -O -parse-as-library /tmp/cw-check.swift -o /tmp/cw-check \
//       && /tmp/cw-check coreml|metal <audio file> <expected text file> [...more pairs]
// Core ML reads CohereModelStore.folder; Metal the export CohereMetalModelStore
// finds and verifies, and the kernels from the built resource bundle
// (.build/debug/Relay_Relay.bundle, or RELAY_RESOURCES).
// Make audio with `say -o speech.aiff -f text.txt` and
// `afconvert -f WAVE -d LEI16@16000 -c 1 speech.aiff speech.wav`.
// Prints WER, load time, latency (cold, then the median of five warm runs) and
// real-time factor per file; exits non-zero if any file's WER is over 15%. Not
// a harness (it needs a model of 448 or 886 MB), so Scripts/run-harnesses.sh
// doesn't run it.

import AVFoundation
import CoreAudio
import CoreML
import Foundation

// What the engines' files reach for in the app, which this check doesn't use.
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

@main
struct CohereWavCheck {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 3, arguments.count % 2 == 1, ["coreml", "metal"].contains(arguments[0]) else {
            print("usage: cw-check coreml|metal (<audio> <expected.txt>)...")
            exit(2)
        }
        let loadStart = Date()
        let transcriber: any CohereTranscribing
        if arguments[0] == "metal" {
            guard #available(macOS 26, *), CohereMetalSupport.isSupported, let kernels = CohereMetalSupport.kernelsURL else {
                print("FAIL  Metal doesn't run here (macOS 26, a Metal 4 GPU and the kernels in the resource bundle)")
                exit(1)
            }
            let folder = try CohereMetalModelStore.verifiedFolder()
            print("weights:", folder.path, String(format: "(found and verified in %.2f s)", Date().timeIntervalSince(loadStart)))
            let made = Date()
            transcriber = try CohereMetalTranscriber(folder: folder, kernels: kernels)
            print(String(format: "engine made in %.2f s", Date().timeIntervalSince(made)))
        } else {
            // COHERE_DECODER_UNITS=cpu|ane|gpu pins the decoder's compute units, to compare them.
            let pinned: [String: MLComputeUnits] = ["cpu": .cpuOnly, "ane": .cpuAndNeuralEngine, "gpu": .cpuAndGPU]
            let units = ProcessInfo.processInfo.environment["COHERE_DECODER_UNITS"].flatMap { pinned[$0] }.map { [$0] }
            let coreML = try CohereTranscriber(folder: CohereModelStore.folder, decoderUnits: units ?? CohereTranscriber.decoderUnitsPreference)
            print("decoder compute units:", pinned.first { $0.value == coreML.decoderUnits }?.key ?? "?")
            transcriber = coreML
        }
        // The first prediction compiles for the GPU; time it apart, as the app warms up on load.
        _ = try transcriber.transcribe([Float](repeating: 0, count: 16_000), language: .english, style: .verbatim)
        print(String(format: "load + warm-up: %.2f s", Date().timeIntervalSince(loadStart)))

        var worst = 0.0
        for pair in stride(from: 1, to: arguments.count, by: 2) {
            let samples = try readMono16k(URL(fileURLWithPath: arguments[pair]))
            let expected = try String(contentsOfFile: arguments[pair + 1], encoding: .utf8)
            let seconds = Double(samples.count) / 16_000
            var start = Date()
            let text = try transcriber.transcribe(samples, language: .english, style: .verbatim)
            let cold = Date().timeIntervalSince(start)
            var warm: [Double] = []
            for _ in 0..<5 {
                start = Date()
                _ = try transcriber.transcribe(samples, language: .english, style: .verbatim)
                warm.append(Date().timeIntervalSince(start))
            }
            let latency = warm.sorted()[2]
            let wer = wordErrorRate(reference: expected, hypothesis: text)
            worst = max(worst, wer)
            print("---", (arguments[pair] as NSString).lastPathComponent)
            print("heard:", text)
            print(String(format: "audio %.1f s  first %.3f s  warm %.3f s  RTF %.4f  WER %.1f%%", seconds, cold, latency, latency / seconds, wer * 100))
        }
        if worst > 0.15 {
            print("FAIL  worst WER \(worst)")
            exit(1)
        }
        print("PASS  worst WER \(String(format: "%.1f%%", worst * 100))")
    }

    /// Any file AVAudioFile reads, as 16 kHz mono floats.
    static func readMono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: source)
        let converter = AVAudioConverter(from: file.processingFormat, to: target)!
        let capacity = AVAudioFrameCount(Double(file.length) * 16_000 / file.processingFormat.sampleRate) + 1024
        let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)!
        var fed = false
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
