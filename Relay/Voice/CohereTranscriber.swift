import CoreML
import Foundation

// The decoding loop and the seeded dither are ported from Dotspeak's Nano.swift
// (https://github.com/ysrdevs/dotspeak), MIT License, Copyright (c) 2026 ysrdevs.
// The model is Cohere Transcribe 2 Nano (https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano),
// Apache License 2.0, Copyright Cohere; the Core ML conversion
// (https://huggingface.co/ysrdevs/cohere-transcribe-2.0-nano-coreml) is under the same licence.
// Neither is bundled: the weights are downloaded by CohereModelStore.

/// Cohere Transcribe 2 Nano (Cohere, Apache 2.0) on Core ML, from ysrdevs' conversion (Apache
/// 2.0; its Swift reference, Dotspeak's `Nano.swift`, is MIT). Three models in a row: `Frontend`
/// turns up to 35 s of 16 kHz audio into log-mel features, `Encoder8` reads them into the
/// decoder's cross-attention keys and values, and `Decoder8` writes the text a token at a time,
/// greedily, keeping its self-attention cache in an `MLState`.
///
/// Batch only: the encoder takes a whole window, so there is no streaming. One transcription
/// runs at a time; the decoder's state and the arrays are per call, the models shared.
final class CohereTranscriber: @unchecked Sendable {
    /// The files a model folder needs at run time.
    static let requiredFiles = ["Frontend.mlmodelc", "Encoder8.mlmodelc", "Decoder8.mlmodelc", "vocab.json"]

    private let frontend: MLModel
    private let encoder: MLModel
    private let decoder: MLModel
    private let detokenizer: CohereDetokenizer
    /// Core ML models may be asked from any thread, but one decode at a time keeps the CPU
    /// for the decoder and a partial pass from racing the final one.
    private let lock = NSLock()

    /// Where the decoder runs, best first. The conversion recommends the CPU (it is slow on the
    /// GPU), but on macOS 27 the CPU can't build the stateful decoder's plan (Core ML error -14,
    /// with the shipped bundle and a fresh compile alike), so the next that loads is used.
    static let decoderUnitsPreference: [MLComputeUnits] = [.cpuOnly, .cpuAndNeuralEngine, .cpuAndGPU]

    /// The compute units the decoder loaded with.
    let decoderUnits: MLComputeUnits

    /// Loads the three models with the conversion's recommended compute units: the encoder is
    /// quickest on the GPU; the 8-bit decoder, stepping a token at a time, on the first of
    /// `decoderUnits` that loads.
    init(folder: URL, decoderUnits preference: [MLComputeUnits] = decoderUnitsPreference) throws {
        func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            return try MLModel(contentsOf: folder.appendingPathComponent(name + ".mlmodelc"), configuration: configuration)
        }
        frontend = try load("Frontend", .cpuOnly)
        encoder = try load("Encoder8", .cpuAndGPU)
        var loaded: (MLModel, MLComputeUnits)?
        var lastError: (any Error)?
        for units in preference where loaded == nil {
            do {
                loaded = (try load("Decoder8", units), units)
            } catch {
                lastError = error
            }
        }
        guard let loaded else { throw lastError ?? CohereTranscriberError.missingOutput("decoder") }
        (decoder, decoderUnits) = loaded
        let vocabulary = try JSONDecoder().decode([String].self, from: Data(contentsOf: folder.appendingPathComponent("vocab.json")))
        guard vocabulary.count > 511 else { throw CohereTranscriberError.badVocabulary }
        detokenizer = CohereDetokenizer(vocabulary: vocabulary)
    }

    /// A whole recording: cut into windows, each transcribed, the texts joined.
    func transcribe(_ samples: [Float], language: CohereTranscript.Language, style: CohereTranscript.Style) throws -> String {
        let texts = try CohereChunker.ranges(of: samples).map {
            try transcribePiece(samples[$0], language: language, style: style)
        }
        return CohereChunker.join(texts, language: language)
    }

    /// One piece of at most a window (anything past it is dropped). Too short to hold a word
    /// is no text.
    func transcribePiece(_ piece: ArraySlice<Float>, language: CohereTranscript.Language, style: CohereTranscript.Style) throws -> String {
        guard piece.count >= CohereTranscript.shortestSamples else { return "" }
        lock.lock()
        defer { lock.unlock() }

        let window = CohereTranscript.windowSamples
        let count = min(piece.count, window)
        let audio = try MLMultiArray(shape: [1, NSNumber(value: window)], dataType: .float32)
        audio.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            buffer.initialize(repeating: 0)
            piece.withUnsafeBufferPointer { source in
                _ = buffer.update(fromContentsOf: source.prefix(count))
            }
            Self.addDither(to: buffer, count: count)
        }
        let length = try MLMultiArray(shape: [1], dataType: .int32)
        length[0] = NSNumber(value: count)

        let features = try frontend.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio, "audio_length": length]))
        let encoded = try encoder.prediction(from: features)
        guard let crossK = encoded.featureValue(for: "cross_k"),
              let crossV = encoded.featureValue(for: "cross_v"),
              let crossMask = encoded.featureValue(for: "cross_mask") else {
            throw CohereTranscriberError.missingOutput("cross_k")
        }

        let state = decoder.makeState()
        let token = try MLMultiArray(shape: [1, 1], dataType: .int32)
        let position = try MLMultiArray(shape: [1], dataType: .int32)
        let prompt = CohereTranscript.prompt(language: language, style: style)
        var tokens = prompt
        var at = 0
        while tokens.count < CohereTranscript.maxTokens {
            token[0] = NSNumber(value: tokens[at])
            position[0] = NSNumber(value: at)
            let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "token": token, "position": position,
                "cross_k": crossK, "cross_v": crossV, "cross_mask": crossMask,
            ]), using: state)
            at += 1
            // Still handing over the prompt: what the decoder answers isn't wanted yet.
            if at < tokens.count { continue }
            guard let next = output.featureValue(for: "next_token")?.multiArrayValue?[0].intValue else {
                throw CohereTranscriberError.missingOutput("next_token")
            }
            if next == CohereTranscript.endOfTextToken { break }
            tokens.append(next)
        }
        return detokenizer.text(for: Array(tokens.dropFirst(prompt.count)))
    }

    /// Standard normal noise at 1e-5 under the valid samples (Box–Muller over SplitMix64),
    /// seeded by the length so the same audio always gives the same text: partials over a
    /// growing recording don't flicker on noise alone.
    private static func addDither(to buffer: UnsafeMutableBufferPointer<Float>, count: Int) {
        var seed = UInt64(count) &+ 0x9E37_79B9_7F4A_7C15
        func uniform() -> Float {
            seed = seed &+ 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return (Float(z >> 40) + 0.5) / Float(1 << 24)
        }
        var i = 0
        while i < count {
            let radius = (-2 * log(uniform())).squareRoot() * CohereTranscript.dither
            let angle = 2 * Float.pi * uniform()
            buffer[i] += radius * cos(angle)
            if i + 1 < count { buffer[i + 1] += radius * sin(angle) }
            i += 2
        }
    }
}

enum CohereTranscriberError: LocalizedError {
    case badVocabulary
    case missingOutput(String)

    var errorDescription: String? {
        switch self {
        case .badVocabulary: "The Cohere model's vocabulary is damaged. Download it again."
        case .missingOutput(let name): "The Cohere model gave no \(name)."
        }
    }
}
