import Foundation

enum SpeechEngineType: String, CaseIterable, Identifiable {
    case native
    case whisperKit
    case parakeet
    case speechAnalyzer
    /// Cohere Transcribe 2 Nano on the GPU (cohere-metal's kernels), macOS 26+.
    case cohereMetal
    /// Cohere Transcribe 2 Nano on Core ML. Keeps the id it had before the Metal engine came,
    /// so a choice saved then still means Core ML.
    case cohere

    var id: String { rawValue }

    var label: String {
        switch self {
        case .native: "Native"
        case .whisperKit: "Whisper"
        case .parakeet: "Parakeet"
        case .speechAnalyzer: "Apple v2"
        case .cohereMetal: "Cohere"
        case .cohere: "Cohere (Core ML)"
        }
    }

    var description: String {
        switch self {
        case .native: "macOS built-in (no download)"
        case .whisperKit: "WhisperKit (~142MB download)"
        case .parakeet: "Parakeet via FluidAudio (~download)"
        case .speechAnalyzer: "Apple SpeechAnalyzer (macOS 26+)"
        case .cohereMetal: "Cohere Transcribe 2 Nano on the GPU (macOS 26+)"
        case .cohere: "Cohere Transcribe 2 Nano on Core ML (~\(CohereModelStore.downloadSizeLabel) download)"
        }
    }

    /// The model's download size, for Settings to show before and while it downloads; nil
    /// where the engine's library doesn't say up front.
    var downloadSizeLabel: String? {
        switch self {
        case .cohere: CohereModelStore.downloadSizeLabel
        case .cohereMetal: CohereMetalModelStore.downloadSizeLabel
        case .native, .whisperKit, .parakeet, .speechAnalyzer: nil
        }
    }

    /// Cases usable on this system — SpeechAnalyzer needs macOS 26, and so does Cohere on Metal
    /// (which also needs a Metal 4 GPU, and not to have thrown while being made).
    static var availableCases: [SpeechEngineType] {
        available(analyzerSupported: SpeechAnalyzerEngine.isSupported, metalSupported: CohereMetalSupport.isSupported)
    }

    static func available(analyzerSupported: Bool, metalSupported: Bool) -> [SpeechEngineType] {
        allCases.filter {
            switch $0 {
            case .speechAnalyzer: analyzerSupported
            case .cohereMetal: metalSupported
            default: true
            }
        }
    }

    /// The engine to run for this choice: Cohere on Metal falls back to Core ML where it can't run.
    func resolved(metalSupported: Bool = CohereMetalSupport.isSupported) -> SpeechEngineType {
        self == .cohereMetal && !metalSupported ? .cohere : self
    }

    // MARK: - UserDefaults persistence

    private static let defaultsKey = "selectedSpeechEngine"

    /// The saved choice, resolved for this Mac. The saved value itself is left alone, so a Metal
    /// choice is Metal again wherever Metal runs.
    static func stored(in defaults: UserDefaults = .standard) -> SpeechEngineType {
        guard let raw = defaults.string(forKey: defaultsKey),
              let engine = SpeechEngineType(rawValue: raw) else {
            return .native
        }
        return engine.resolved()
    }

    static var stored: SpeechEngineType { stored() }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}
