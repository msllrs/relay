import ApplicationServices
import AVFoundation
import CoreAudio
import Foundation
import SwiftUI

/// Manages the active speech engine, recording state, and engine switching.
@MainActor
final class VoiceManager: ObservableObject {
    @Published var selectedEngineType: SpeechEngineType {
        didSet {
            if !isFallingBack { selectedEngineType.save() }
            updateActiveEngine()
        }
    }

    /// Set while switching to the engine a choice falls back to, which mustn't replace the
    /// saved choice: a Metal choice is Metal again wherever Metal runs.
    private var isFallingBack = false

    @Published var isRecording = false
    @Published var partialTranscription = ""
    @Published var audioLevel: Float = 0
    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var downloadComplete = false
    @Published var error: String?

    /// The input device to use for recording. `nil` means system default.
    var inputDeviceID: AudioDeviceID?

    /// Runs before each dictation's capture starts, and is awaited: AppState puts AirPods into
    /// Stereo HFP here, which has to land before the mic opens (once the mic has the link in call
    /// mode, the switch is ignored).
    var captureWillStart: (@MainActor (AudioDeviceID?) async -> Void)?
    /// Runs once each dictation's capture is off: after its stop or cancel, or its start failing.
    var captureDidStop: (@MainActor () -> Void)?
    /// Runs when a recording's capture moved to another device mid-dictation.
    var captureDidMove: (@MainActor (AudioDeviceID?) -> Void)?

    private nonisolated(unsafe) var activeEngine: any SpeechEngine
    private var previousInputVolume: (volume: Float, deviceID: AudioDeviceID?)?

    /// Cached engine instances so downloaded models survive engine switching.
    private var engineCache: [SpeechEngineType: any SpeechEngine] = [:]

    init() {
        let type = SpeechEngineType.stored
        self.selectedEngineType = type
        let engine = Self.createEngine(for: type)
        self.activeEngine = engine
        self.engineCache[type] = engine

        // Load a previously-downloaded model as soon as the app launches, and
        // again after wake/unlock (long sleeps can evict CoreML state), so the
        // first dictation never pays the cold-start.
        Task { @MainActor [weak self] in
            self?.prewarmIfPossible()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        prewarmObservers.append(workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prewarmIfPossible() }
        })
        prewarmObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prewarmIfPossible() }
        })
    }

    private var prewarmObservers: [NSObjectProtocol] = []

    private static func primedKey(for type: SpeechEngineType) -> String {
        "modelPrimed.\(type.rawValue)"
    }

    /// Silently load an already-downloaded model into memory. Never triggers a
    /// first download — only engines the user has downloaded before qualify.
    func prewarmIfPossible() {
        guard currentEngineNeedsDownload,
              UserDefaults.standard.bool(forKey: Self.primedKey(for: selectedEngineType)),
              !isDownloading
        else { return }
        let engine = activeEngine
        Task.detached(priority: .utility) { [weak self] in
            do {
                try await engine.downloadModel { _ in }
            } catch {
                await self?.fallBackIfUnsupported()
            }
        }
    }

    /// When the selected engine can no longer run here (making Cohere's Metal engine threw),
    /// switch to the one its choice falls back to, keeping the saved choice.
    private func fallBackIfUnsupported() {
        let resolved = selectedEngineType.resolved()
        guard resolved != selectedEngineType, !isRecording else { return }
        isFallingBack = true
        selectedEngineType = resolved
        isFallingBack = false
    }

    /// Why the selected engine can't run, for Settings to show in place of its download button.
    var currentEngineUnavailableReason: String? {
        activeEngine.unavailableReason
    }

    var currentEngineNeedsDownload: Bool {
        activeEngine.needsModelDownload
    }

    func downloadModelIfNeeded() async {
        guard activeEngine.needsModelDownload else { return }
        isDownloading = true
        downloadProgress = 0
        error = nil

        let engine = activeEngine
        do {
            try await engine.downloadModel { [weak self] progress in
                Task { @MainActor in
                    self?.downloadProgress = progress
                }
            }
        } catch {
            self.error = error.localizedDescription
            isDownloading = false
            fallBackIfUnsupported()
            return
        }

        isDownloading = false
        downloadComplete = true
        // Remember the download succeeded so future launches prewarm this engine.
        UserDefaults.standard.set(true, forKey: Self.primedKey(for: selectedEngineType))
        try? await Task.sleep(for: .seconds(1.5))
        downloadComplete = false
    }

    /// Fake download cycle for tuning the animation in demo mode.
    func simulateDownload() async {
        isDownloading = true
        downloadProgress = 0
        error = nil
        downloadComplete = false

        try? await Task.sleep(for: .seconds(2))

        isDownloading = false
        downloadComplete = true
        try? await Task.sleep(for: .seconds(1.5))
        downloadComplete = false
    }

    /// The last start/stop/cancel queued on the engine. Engines keep a
    /// session's state on the instance, so each call waits for the one before
    /// it: a start during a slow finalize would reset the old session under
    /// its stop, and a stop during a slow start would find no capture to end.
    private var engineOperation: Task<Void, Never>?

    /// Bumped by each start. Engine work runs later in the chain, so a slow
    /// start or stop checks this before touching state that may by then
    /// belong to a newer dictation.
    private var recordingSession = 0

    func startRecording(onStartFailure: (@MainActor () -> Void)? = nil) {
        guard !isRecording else { return }

        recordingSession += 1
        let session = recordingSession
        error = nil
        partialTranscription = ""
        withAnimation(.easeInOut(duration: 0.25)) {
            isRecording = true
        }

        let engine = activeEngine
        // Fall back to system default if the selected device is no longer available
        var deviceID = inputDeviceID
        if let id = deviceID, !AudioDeviceManager.inputDevices().contains(where: { $0.id == id }) {
            deviceID = nil
        }
        let previous = engineOperation
        engineOperation = Task {
            await previous?.value
            do {
                // Request mic permission before engines that don't handle it internally.
                // WhisperKit and NativeSpeechEngine call requestRecordPermission themselves;
                // calling it again from here causes a crash (double CheckedContinuation resume on macOS 26).
                if !engine.handlesPermissionInternally {
                    let micGranted = await AVAudioApplication.requestRecordPermission()
                    guard micGranted else {
                        throw SpeechEngineError.microphonePermissionDenied
                    }
                }

                await self.captureWillStart?(deviceID)
                try await engine.startStreaming(inputDeviceID: deviceID, onPartialResult: { [weak self] partial in
                    Task { @MainActor in
                        self?.partialTranscription = partial
                    }
                }, onAudioLevel: { [weak self] level in
                    Task { @MainActor in
                        self?.audioLevel = level
                    }
                })
            } catch {
                // Once a newer dictation has started, isRecording and error
                // are its own; clearing them would leave it unstoppable.
                if session == self.recordingSession {
                    self.error = error.localizedDescription
                    withAnimation(.easeInOut(duration: 0.25)) {
                        self.isRecording = false
                    }
                }
                self.captureDidStop?()
                onStartFailure?()
                return
            }

            // Max mic volume after engine starts (so it doesn't interfere with audio session setup).
            // A stop that landed during the start's awaits has already run the
            // restore; maxing now would leave the mic at 100% and the next
            // session would save 100% as the level to return to. A newer
            // session recording doesn't count: this one was still stopped.
            if session == self.recordingSession, self.isRecording,
               UserDefaults.standard.object(forKey: "maxMicOnRecord") == nil || UserDefaults.standard.bool(forKey: "maxMicOnRecord") {
                // Pin the restore to a concrete device: saved against "the
                // default", a device switch mid-recording would restore the
                // old mic's level onto the new one and leave the old at 100%.
                let volumeDevice = deviceID ?? SystemAudioHelper.defaultInputDevice()
                if let volume = SystemAudioHelper.getInputVolume(deviceID: volumeDevice) {
                    self.previousInputVolume = (volume, volumeDevice)
                }
                SystemAudioHelper.setInputVolume(1.0, deviceID: volumeDevice)
            }
        }
    }

    func stopRecording(onComplete: @escaping @MainActor (String) -> Void) {
        guard isRecording else { return }

        withAnimation(.easeInOut(duration: 0.25)) {
            isRecording = false
        }
        audioLevel = 0

        let session = recordingSession
        let engine = activeEngine
        let previous = engineOperation
        engineOperation = Task {
            await previous?.value
            do {
                let transcription = try await engine.stopAndTranscribe()
                self.captureDidStop?()
                self.restoreInputVolume()
                self.partialTranscription = ""
                onComplete(transcription)
            } catch {
                self.captureDidStop?()
                self.restoreInputVolume()
                // Don't show this stop's error over a newer dictation.
                if session == self.recordingSession {
                    self.error = error.localizedDescription
                }
                onComplete("")
            }
        }
    }

    func cancelRecording() {
        guard isRecording else { return }

        let engine = activeEngine
        let previous = engineOperation
        engineOperation = Task {
            await previous?.value
            await engine.cancel()
            self.captureDidStop?()
            self.restoreInputVolume()
            withAnimation(.easeInOut(duration: 0.25)) {
                self.isRecording = false
            }
            self.partialTranscription = ""
            self.audioLevel = 0
        }
    }

    // MARK: - Device change handling

    /// The system default input changed (e.g. AirPods connected). If we're
    /// recording on the default device, restart capture so it follows.
    func defaultInputDeviceChanged() {
        guard isRecording, inputDeviceID == nil else { return }
        scheduleCaptureRestart()
    }

    /// The effective input device changed mid-recording — the selection was
    /// re-pointed (picker, system-default follow) or the pinned device
    /// disappeared. Move the live capture over to the new device.
    func inputDeviceSwitched() {
        guard isRecording else { return }
        scheduleCaptureRestart()
    }

    private var captureRestartTask: Task<Void, Never>?

    /// Restart capture after a short debounce — device hotplug tends to fire
    /// several CoreAudio notifications in a burst.
    private func scheduleCaptureRestart() {
        captureRestartTask?.cancel()
        let engine = activeEngine
        captureRestartTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, self.isRecording else { return }
            await engine.restartAudioCapture(inputDeviceID: self.inputDeviceID)
            self.captureDidMove?(self.inputDeviceID)
        }
    }

    func restoreInputVolume() {
        if let previous = previousInputVolume {
            SystemAudioHelper.setInputVolume(previous.volume, deviceID: previous.deviceID)
            previousInputVolume = nil
        }
    }

    private func updateActiveEngine() {
        if let cached = engineCache[selectedEngineType] {
            activeEngine = cached
        } else {
            let engine = Self.createEngine(for: selectedEngineType)
            engineCache[selectedEngineType] = engine
            activeEngine = engine
        }
        prewarmIfPossible()
    }

    private static func createEngine(for type: SpeechEngineType) -> any SpeechEngine {
        switch type {
        case .native: NativeSpeechEngine()
        case .whisperKit: WhisperKitEngine()
        case .parakeet: FluidAudioEngine()
        case .speechAnalyzer: SpeechAnalyzerEngine()
        case .cohereMetal: CohereTranscribeEngine(backend: .metal)
        case .cohere: CohereTranscribeEngine(backend: .coreML)
        }
    }
}
