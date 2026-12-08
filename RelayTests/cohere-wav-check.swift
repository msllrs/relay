// End-to-end check of the Cohere Transcribe 2 Nano engine on audio files,
// through the real Core ML models: no mic, no speakers, no app. Run with:
//   cat Relay/Voice/CohereTranscript.swift Relay/Voice/CohereTranscriber.swift \
//       RelayTests/cohere-wav-check.swift > /tmp/cw-check.swift \
//       && swiftc -O -parse-as-library /tmp/cw-check.swift -o /tmp/cw-check \
//       && /tmp/cw-check <model folder> <audio file> <expected text file> [...more pairs]
// Make audio with `say -o speech.aiff -f text.txt` and
// `afconvert -f WAVE -d LEI16@16000 -c 1 speech.aiff speech.wav`.
// Prints WER, load time, latency and real-time factor per file; exits non-zero
// if any file's WER is over 15%. Not a harness (it needs the ~450 MB model), so
// Scripts/run-harnesses.sh doesn't run it.

import AVFoundation
import CoreML
import Foundation

@main
struct CohereWavCheck {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 3, arguments.count % 2 == 1 else {
            print("usage: cw-check <model folder> (<audio> <expected.txt>)...")
            exit(2)
        }
        let folder = URL(fileURLWithPath: arguments[0])
        let loadStart = Date()
        // COHERE_DECODER_UNITS=cpu|ane|gpu pins the decoder's compute units, to compare them.
        let pinned: [String: MLComputeUnits] = ["cpu": .cpuOnly, "ane": .cpuAndNeuralEngine, "gpu": .cpuAndGPU]
        let units = ProcessInfo.processInfo.environment["COHERE_DECODER_UNITS"].flatMap { pinned[$0] }.map { [$0] }
        let transcriber = try CohereTranscriber(folder: folder, decoderUnits: units ?? CohereTranscriber.decoderUnitsPreference)
        print("decoder compute units:", pinned.first { $0.value == transcriber.decoderUnits }?.key ?? "?")
        // The first prediction compiles for the GPU; time it apart, as the app warms up on load.
        _ = try transcriber.transcribe([Float](repeating: 0, count: 16_000), language: .english, style: .verbatim)
        print(String(format: "load + warm-up: %.2f s", Date().timeIntervalSince(loadStart)))

        var worst = 0.0
        for pair in stride(from: 1, to: arguments.count, by: 2) {
            let samples = try readMono16k(URL(fileURLWithPath: arguments[pair]))
            let expected = try String(contentsOfFile: arguments[pair + 1], encoding: .utf8)
            let seconds = Double(samples.count) / 16_000
            let start = Date()
            let text = try transcriber.transcribe(samples, language: .english, style: .verbatim)
            let latency = Date().timeIntervalSince(start)
            let wer = wordErrorRate(reference: expected, hypothesis: text)
            worst = max(worst, wer)
            print("---", (arguments[pair] as NSString).lastPathComponent)
            print("heard:", text)
            print(String(format: "audio %.1f s  latency %.3f s  RTF %.4f  WER %.1f%%", seconds, latency, latency / seconds, wer * 100))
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
