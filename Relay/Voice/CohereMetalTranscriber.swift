import Foundation
import Metal
import Synchronization

// The engine is cohere-metal's (https://github.com/BradleyFarquharson/cohere-metal), MIT License,
// Copyright (c) 2026 Bradley Farquharson, vendored in CohereMetal/. The model is Cohere Transcribe
// 2 Nano (https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano), Apache License 2.0,
// Copyright Cohere, as cohere-metal's export writes it; not bundled (CohereMetalModelStore).

/// Cohere Transcribe 2 Nano on the GPU: cohere-metal's hand-written Metal 4 kernels, with the
/// decoder re-packed to 4 bits as it loads. About six times quicker than Core ML on an M5 Max
/// (13 ms against 85 ms for a 4.5 s clip) at the same word error rate.
///
/// The engine isn't thread-safe, so one piece runs at a time: a partial pass never runs
/// alongside the final one. Prompt and cuts are CohereTranscript's, as on Core ML.
@available(macOS 26, *)
final class CohereMetalTranscriber: CohereTranscribing, @unchecked Sendable {
    private let engine: CohereMetalEngine
    private let lock = NSLock()

    /// Compiles the kernels (a few seconds the first time on a Mac, cached by Metal after),
    /// maps the weights and packs the decoder.
    init(folder: URL, kernels: URL) throws {
        engine = try CohereMetalEngine(folder: folder, kernels: kernels)
    }

    func transcribePiece(_ piece: ArraySlice<Float>, language: CohereTranscript.Language, style: CohereTranscript.Style) throws -> String {
        guard piece.count >= CohereTranscript.shortestSamples else { return "" }
        lock.lock()
        defer { lock.unlock() }
        return try engine.transcribePiece(piece.prefix(CohereTranscript.windowSamples), prompt: CohereTranscript.prompt(language: language, style: style))
    }
}

/// Whether the Metal engine runs on this Mac: macOS 26 with a Metal 4 GPU and the kernels in
/// Relay's bundle, and the engine hasn't thrown while being made this run. Where it doesn't,
/// Settings offers Cohere on Core ML only and a saved Metal choice loads as Core ML.
enum CohereMetalSupport {
    private static let engineFailed = Atomic(false)

    static var kernelsURL: URL? { Bundle.relayResources.url(forResource: "Kernels", withExtension: "metal") }

    private static let gpuSupported: Bool = {
        guard #available(macOS 26, *) else { return false }
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return device.supportsFamily(.metal4) && kernelsURL != nil
    }()

    static var isSupported: Bool { gpuSupported && !engineFailed.load(ordering: .relaxed) }

    /// Making the engine threw (kernels that won't compile, a GPU it can't use): stop offering
    /// it until Relay next starts.
    static func markEngineFailed() { engineFailed.store(true, ordering: .relaxed) }
}

extension CohereBackend {
    /// Metal: the export is found (or, once hosted, downloaded) and checked against its pinned
    /// hashes, then the engine is made. Partials keep Core ML's cadence: a pass is a sixth of the
    /// time, but more passes keep the GPU busier for little a reader would notice.
    static let metal = CohereBackend(unavailableReason: { CohereMetalModelStore.unavailableReason }) { progress in
        guard #available(macOS 26, *), let kernels = CohereMetalSupport.kernelsURL else {
            throw CohereMetalUnsupported()
        }
        let folder = try await CohereMetalModelStore.prepare(progress: progress)
        progress(0.95)
        do {
            return try CohereMetalTranscriber(folder: folder, kernels: kernels)
        } catch {
            CohereMetalSupport.markEngineFailed()
            throw error
        }
    }
}

struct CohereMetalUnsupported: LocalizedError {
    var errorDescription: String? { "Cohere on the GPU needs macOS 26 or later." }
}
