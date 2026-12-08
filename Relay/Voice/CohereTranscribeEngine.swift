import AVFoundation
import CoreAudio
import Foundation
import Synchronization

/// What one of Cohere's two engines brings: how it gets its model ready, and how often its
/// partials can run. Core ML (`CohereBackend.coreML`) and Metal (`CohereBackend.metal`) share
/// everything else.
struct CohereBackend: Sendable {
    /// Between partial passes: often enough to read as live, rarely enough to leave the CPU
    /// and GPU to everything else.
    var partialInterval: Duration = .milliseconds(700)
    /// New audio a partial pass needs before it runs again (0.4 s).
    var partialMinimumNewSamples = 6_400
    /// Why the engine can't run on this Mac now, short enough for Settings; nil when it can, or
    /// when `load` can fetch what it lacks.
    var unavailableReason: @Sendable () -> String? = { nil }
    /// Fetches what this Mac lacks, if it can, reporting the share done (0…1), and loads the model.
    var load: @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async throws -> any CohereTranscribing
}

/// Cohere Transcribe 2 Nano (Cohere, Apache 2.0): a 450M-parameter encoder–decoder, low on
/// hallucination, on Core ML (ysrdevs' 448 MB conversion, `CohereTranscriber`) or on the GPU
/// (cohere-metal's kernels, `CohereMetalTranscriber`), as `backend` says. English, verbatim, as
/// the other engines transcribe.
///
/// The model is batch only, so partials come from transcribing again: every `partialInterval`
/// the audio since the last cut (at most 35 s) is transcribed and shown after the texts of the
/// pieces already cut off. A piece is cut, as the batch chunker would, once the recording runs
/// past a window, and is transcribed once. Stopping transcribes only the tail, so the wait
/// after the shortcut is bounded by one window (about 0.4 s for 35 s on Core ML on an M5 Max)
/// however long the dictation was.
final class CohereTranscribeEngine: SpeechEngine, @unchecked Sendable {
    static let language: CohereTranscript.Language = .english
    static let style: CohereTranscript.Style = .verbatim

    private let backend: CohereBackend
    private let transcriber = Mutex<(any CohereTranscribing)?>(nil)
    private let loading = Mutex<Task<any CohereTranscribing, any Error>?>(nil)
    private var capture: (any AudioCaptureSource)?
    /// 16 kHz mono audio since the last cut. Appended on the capture queue.
    private let tail = Mutex<[Float]>([])
    /// The pieces cut off so far and their texts. Only the partial loop and, after it has
    /// finished, the stop touch it.
    private let live = Mutex(CohereLiveTranscript(language: CohereTranscribeEngine.language))
    private let isRecording = Atomic(false)
    private var partialTask: Task<Void, Never>?
    private let makeCapture: @Sendable () -> any AudioCaptureSource
    private let drainPreRoll: @Sendable () -> [Float]

    /// The app records from the mic with the warm pre-roll; `cohere-engine-check` feeds an
    /// audio file instead, to run this engine headless.
    init(
        backend: CohereBackend,
        makeCapture: @escaping @Sendable () -> any AudioCaptureSource = { AudioCaptureSourceFactory.make() },
        drainPreRoll: @escaping @Sendable () -> [Float] = { PreRollAudioService.shared.drainPreRoll() }
    ) {
        self.backend = backend
        self.makeCapture = makeCapture
        self.drainPreRoll = drainPreRoll
    }

    var isAvailable: Bool { unavailableReason == nil }

    /// Once loaded the model is in memory, so nothing on disk can make it unavailable.
    var unavailableReason: String? { needsModelDownload ? backend.unavailableReason() : nil }

    var needsModelDownload: Bool { transcriber.withLock { $0 == nil } }

    var handlesPermissionInternally: Bool { false }

    /// Gets the model ready as the backend does (fetching it if this Mac lacks it and it can),
    /// then runs one silent second through it so the first dictation doesn't pay for a compile.
    func downloadModel(progress: @escaping @Sendable (Double) -> Void) async throws {
        if !needsModelDownload { return progress(1) }
        let task = loading.withLock { current in
            if let current { return current }
            let load = backend.load
            let task = Task.detached(priority: .userInitiated) {
                let loaded = try await load(progress)
                _ = try loaded.transcribe([Float](repeating: 0, count: CohereTranscript.sampleRate), language: Self.language, style: Self.style)
                return loaded
            }
            current = task
            return task
        }
        do {
            let loaded = try await task.value
            transcriber.withLock { $0 = loaded }
            loading.withLock { $0 = nil }
            progress(1)
        } catch {
            loading.withLock { $0 = nil }
            throw error
        }
    }

    func startStreaming(inputDeviceID: AudioDeviceID?, onPartialResult: @escaping @Sendable (String) -> Void, onAudioLevel: @escaping @Sendable (Float) -> Void) async throws {
        guard let transcriber = transcriber.withLock({ $0 }) else {
            throw SpeechEngineError.engineUnavailable
        }

        // Warm-capture pre-roll: audio from just before the hotkey landed.
        let preRoll = drainPreRoll()
        tail.withLock { $0 = preRoll }
        live.withLock { $0 = CohereLiveTranscript(language: Self.language) }
        isRecording.store(true, ordering: .sequentiallyConsistent)

        let capture = makeCapture()
        self.capture = capture
        try capture.start(deviceID: inputDeviceID, onBuffer: { [weak self] buffer in
            guard let self, self.isRecording.load(ordering: .relaxed), let floats = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            self.tail.withLock { $0.append(contentsOf: UnsafeBufferPointer(start: floats, count: count)) }
        }, onLevel: onAudioLevel)

        partialTask = Task.detached(priority: .userInitiated) { [weak self] in
            var lastPassSamples = 0
            var lastText = ""
            while true {
                try? await Task.sleep(for: self?.backend.partialInterval ?? .zero)
                guard let self, self.isRecording.load(ordering: .sequentiallyConsistent), !Task.isCancelled else { break }
                do {
                    let (committed, tailSamples) = self.cutCommittedPieces()
                    for piece in committed {
                        let text = try transcriber.transcribe(piece, language: Self.language, style: Self.style)
                        self.live.withLock { $0.commit(text) }
                        lastPassSamples = 0
                    }
                    guard tailSamples.count - lastPassSamples >= self.backend.partialMinimumNewSamples || !committed.isEmpty else { continue }
                    lastPassSamples = tailSamples.count
                    let tailText = try transcriber.transcribePiece(tailSamples[...], language: Self.language, style: Self.style)
                    let text = self.live.withLock { $0.text(tail: tailText) }
                    if !text.isEmpty, text != lastText {
                        lastText = text
                        onPartialResult(text)
                    }
                } catch {
                    NSLog("CohereTranscribeEngine: partial pass failed: %@", error.localizedDescription)
                }
            }
        }
    }

    /// Takes the pieces that became final off the front of the tail, returning them and a copy
    /// of what's left.
    private func cutCommittedPieces() -> (pieces: [[Float]], tail: [Float]) {
        tail.withLock { buffer in
            let pieces = live.withLock { $0.takeCommittedPieces(from: &buffer) }
            return (pieces, buffer)
        }
    }

    /// Move capture to the new device; the audio so far and the partial loop carry on.
    func restartAudioCapture(inputDeviceID: AudioDeviceID?) async {
        guard isRecording.load(ordering: .sequentiallyConsistent) else { return }
        capture?.switchDevice(to: inputDeviceID)
    }

    func stopAndTranscribe() async throws -> String {
        isRecording.store(false, ordering: .sequentiallyConsistent)
        capture?.stop()
        capture = nil
        // Let a pass in flight finish (it can't be interrupted mid-prediction) so the stop
        // has the model to itself and no committed piece is lost.
        partialTask?.cancel()
        await partialTask?.value
        partialTask = nil

        guard let transcriber = transcriber.withLock({ $0 }) else {
            throw SpeechEngineError.transcriptionFailed("No recording available")
        }
        let (committed, tailSamples) = cutCommittedPieces()
        tail.withLock { $0 = [] }
        do {
            for piece in committed {
                let text = try transcriber.transcribe(piece, language: Self.language, style: Self.style)
                live.withLock { $0.commit(text) }
            }
            let tailText = try transcriber.transcribePiece(tailSamples[...], language: Self.language, style: Self.style)
            return live.withLock { $0.text(tail: tailText) }
        } catch {
            throw SpeechEngineError.transcriptionFailed(error.localizedDescription)
        }
    }

    func cancel() async {
        isRecording.store(false, ordering: .sequentiallyConsistent)
        capture?.stop()
        capture = nil
        partialTask?.cancel()
        await partialTask?.value
        partialTask = nil
        tail.withLock { $0 = [] }
        live.withLock { $0 = CohereLiveTranscript(language: Self.language) }
    }
}
