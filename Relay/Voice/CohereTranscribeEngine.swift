import AVFoundation
import CoreAudio
import Foundation
import Synchronization

/// Cohere Transcribe 2 Nano (Cohere, Apache 2.0) on Core ML: a 450M-parameter encoder–decoder,
/// low on hallucination, run from ysrdevs' 448 MB conversion (`CohereModelStore`,
/// `CohereTranscriber`). English, verbatim, as the other engines transcribe.
///
/// The model is batch only, so partials come from transcribing again: every `partialInterval`
/// the audio since the last cut (at most 35 s) is transcribed and shown after the texts of the
/// pieces already cut off. A piece is cut, as the batch chunker would, once the recording runs
/// past a window, and is transcribed once. Stopping transcribes only the tail, so the wait
/// after the shortcut is bounded by one window (about 0.4 s for 35 s on an M5 Max) however long
/// the dictation was.
final class CohereTranscribeEngine: SpeechEngine, @unchecked Sendable {
    static let language: CohereTranscript.Language = .english
    static let style: CohereTranscript.Style = .verbatim
    /// Between partial passes: often enough to read as live, rarely enough to leave the CPU
    /// to everything else.
    static let partialInterval: Duration = .milliseconds(700)
    /// New audio a partial pass needs before it runs again (0.4 s).
    static let partialMinimumNewSamples = 6_400

    private let transcriber = Mutex<CohereTranscriber?>(nil)
    private let loading = Mutex<Task<CohereTranscriber, any Error>?>(nil)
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
        makeCapture: @escaping @Sendable () -> any AudioCaptureSource = { AudioCaptureSourceFactory.make() },
        drainPreRoll: @escaping @Sendable () -> [Float] = { PreRollAudioService.shared.drainPreRoll() }
    ) {
        self.makeCapture = makeCapture
        self.drainPreRoll = drainPreRoll
    }

    var isAvailable: Bool { true }

    var needsModelDownload: Bool { transcriber.withLock { $0 == nil } }

    var handlesPermissionInternally: Bool { false }

    /// Fetches the model if this Mac doesn't have it (90% of the bar), then loads it and runs
    /// one silent second through it so the first dictation doesn't pay Core ML's compile.
    func downloadModel(progress: @escaping @Sendable (Double) -> Void) async throws {
        if !needsModelDownload { return progress(1) }
        let task = loading.withLock { current in
            if let current { return current }
            let task = Task.detached(priority: .userInitiated) {
                if !CohereModelStore.isDownloaded {
                    try await CohereModelStore.download { progress($0 * 0.9) }
                }
                progress(0.92)
                let loaded = try CohereTranscriber(folder: CohereModelStore.folder)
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
                try? await Task.sleep(for: Self.partialInterval)
                guard let self, self.isRecording.load(ordering: .sequentiallyConsistent), !Task.isCancelled else { break }
                do {
                    let (committed, tailSamples) = self.cutCommittedPieces()
                    for piece in committed {
                        let text = try transcriber.transcribe(piece, language: Self.language, style: Self.style)
                        self.live.withLock { $0.commit(text) }
                        lastPassSamples = 0
                    }
                    guard tailSamples.count - lastPassSamples >= Self.partialMinimumNewSamples || !committed.isEmpty else { continue }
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
