import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import ServiceManagement
import SwiftUI

/// A line in the rolling capture history shown in settings.
struct CaptureHistoryEntry: Identifiable, Equatable, Codable {
    var id = UUID()
    let contentType: ContentType
    /// Single-line summary for the settings list.
    let preview: String
    let textContent: String?
    let imagePath: String?
    let timestamp: Date
    /// For voice notes: the app that was focused when dictation happened.
    var sourceAppName: String?
}

@MainActor
final class AppState: ObservableObject {
    @Published var stack = ContextStack()
    @Published var isMonitoring = false
    @Published var showCopiedConfirmation = false
    @Published var clearStackOnCopy: Bool {
        didSet { UserDefaults.standard.set(clearStackOnCopy, forKey: "clearStackOnCopy") }
    }
    @Published var alwaysOnMonitoring: Bool {
        didSet { UserDefaults.standard.set(alwaysOnMonitoring, forKey: "alwaysOnMonitoring") }
    }
    @Published var maxMicOnRecord: Bool {
        didSet { UserDefaults.standard.set(maxMicOnRecord, forKey: "maxMicOnRecord") }
    }
    /// Opt-out (default on): short chirps when recording starts and stops.
    @Published var recordingSounds: Bool {
        didSet { UserDefaults.standard.set(recordingSounds, forKey: "recordingSounds") }
    }
    @Published var recordingSoundTheme: RecordingSoundTheme {
        didSet {
            UserDefaults.standard.set(recordingSoundTheme.rawValue, forKey: "recordingSoundTheme")
            soundFeedback.setTheme(recordingSoundTheme)
            // Immediate audition when picking from the settings menu
            if recordingSounds {
                soundFeedback.playStart()
            }
        }
    }
    /// Opt-in: lower the system output volume while recording so music or
    /// video audio doesn't bleed into the transcript.
    @Published var duckAudioOnRecord: Bool {
        didSet { UserDefaults.standard.set(duckAudioOnRecord, forKey: "duckAudioOnRecord") }
    }
    /// Output volume before ducking, for restore. Nil when not ducked.
    private var preDuckOutputVolume: Float?
    /// Opt-in: end the dictation automatically after ~3s of silence, once
    /// some speech has been transcribed. Ignored in push-to-talk (the held
    /// key already defines the session length).
    @Published var autoStopOnSilence: Bool {
        didSet { UserDefaults.standard.set(autoStopOnSilence, forKey: "autoStopOnSilence") }
    }
    /// Seconds of sustained silence before auto-stop ends the session.
    @Published var autoStopSilenceDuration: Double {
        didSet { UserDefaults.standard.set(autoStopSilenceDuration, forKey: "autoStopSilenceDuration") }
    }
    /// Loudest level seen this session — silence is judged relative to it,
    /// so the detector adapts to mic gain and distance.
    private var sessionPeakLevel: Float = 0
    private var silenceGate = SilenceGate()
    /// Whether the in-flight session is ended by a key release. Latched at
    /// start: a URL-triggered session holds no key even when push-to-talk is
    /// on, so the silence gate must stay armed for it.
    private var sessionUsesPushToTalk = false
    /// Set by cancelDictation so the recording-end chirp stays quiet — an
    /// eyes-free user should be able to tell a discard from a kept stop.
    private var suppressStopChirp = false
    @Published var hotkeyStartsDictation: Bool {
        didSet { UserDefaults.standard.set(hotkeyStartsDictation, forKey: "hotkeyStartsDictation") }
    }
    @Published var pushToTalk: Bool {
        didSet { UserDefaults.standard.set(pushToTalk, forKey: "pushToTalk") }
    }
    @Published var captureClipboardOnStart: Bool {
        didSet { UserDefaults.standard.set(captureClipboardOnStart, forKey: "captureClipboardOnStart") }
    }
    /// Opt-out (default on): screenshots taken while recording are added to
    /// the stack automatically, saving users from needing to know that ⌃
    /// sends a capture to the clipboard.
    @Published var captureScreenshotsWhileRecording: Bool {
        didSet {
            UserDefaults.standard.set(captureScreenshotsWhileRecording, forKey: "captureScreenshotsWhileRecording")
            // Turning the toggle on mid-recording should start ingesting now,
            // matching how turning it off stops ingestion immediately.
            if captureScreenshotsWhileRecording, voiceManager.isRecording {
                screenshotWatcher.start()
            }
        }
    }
    @Published var autoCopy: Bool {
        didSet { UserDefaults.standard.set(autoCopy, forKey: "autoCopy") }
    }
    @Published var autoPasteAfterCopy: Bool {
        didSet {
            UserDefaults.standard.set(autoPasteAfterCopy, forKey: "autoPasteAfterCopy")
            if autoPasteAfterCopy {
                if !AXIsProcessTrusted() {
                    promptForAccessibility()
                } else if !CGPreflightPostEventAccess() {
                    // Accessibility can be granted while the post-event gate
                    // holds a stale silent deny (typical after an update).
                    _ = CGRequestPostEventAccess()
                }
            }
        }
    }
    /// Opt-in: holding ⇧ while the auto-paste lands also presses Return,
    /// submitting the pasted prompt (e.g. into a chat input).
    @Published var sendAfterPasteWithShift: Bool {
        didSet { UserDefaults.standard.set(sendAfterPasteWithShift, forKey: "sendAfterPasteWithShift") }
    }
    /// Opt-in: put whatever was on the clipboard before dictation back after
    /// the auto-paste lands. Off by default — keeping the prompt on the
    /// clipboard is Relay's normal contract.
    @Published var restoreClipboardAfterPaste: Bool {
        didSet { UserDefaults.standard.set(restoreClipboardAfterPaste, forKey: "restoreClipboardAfterPaste") }
    }
    @Published var pinPopover: Bool {
        didSet { UserDefaults.standard.set(pinPopover, forKey: "pinPopover") }
    }
    @Published var showRecordingOverlay: Bool {
        didSet { UserDefaults.standard.set(showRecordingOverlay, forKey: "showRecordingOverlay") }
    }
    /// Where the recording overlay appears: next to the text cursor (default) or under the menu
    /// bar icon.
    @Published var recordingOverlayPosition: RecordingOverlayPosition {
        didSet { UserDefaults.standard.set(recordingOverlayPosition.rawValue, forKey: "recordingOverlayPosition") }
    }
    /// Opt-out (default on): close the popover shortly after copying, once the
    /// Copied confirmation has had a moment to flash.
    @Published var closePopoverOnCopy: Bool {
        didSet { UserDefaults.standard.set(closePopoverOnCopy, forKey: "closePopoverOnCopy") }
    }
    /// Signals the app delegate to close the popover (it owns the NSPopover).
    let popoverCloseRequests = PassthroughSubject<Void, Never>()
    /// Signals the app delegate to bring up the Settings window (it owns it), on a page (inside
    /// the pages in `path`) or, with none, on the one it was left on.
    let settingsRequests = PassthroughSubject<(page: SettingsPage, path: [SettingsSubpage])?, Never>()

    /// Brings up the Settings window, closing the menu bar panel.
    func openSettings(_ page: SettingsPage? = nil, _ path: [SettingsSubpage] = []) {
        settingsRequests.send(page.map { ($0, path) })
    }
    /// Opt-in: show Relay in the Dock and app switcher. Off means menu bar only
    /// (the LSUIElement default).
    @Published var showInDock: Bool {
        didSet {
            UserDefaults.standard.set(showInDock, forKey: "showInDock")
            applyDockVisibility()
        }
    }
    /// Opt-in: left-clicking the menu bar icon starts/stops recording instead of
    /// opening the popover (right-click still opens it).
    @Published var startRecordingOnMenubarClick: Bool {
        didSet { UserDefaults.standard.set(startRecordingOnMenubarClick, forKey: "startRecordingOnMenubarClick") }
    }
    /// Opt-in: register as a login item. The SMAppService registration is the
    /// source of truth (visible in System Settings > General > Login Items),
    /// so this isn't persisted to UserDefaults.
    @Published var launchAtLogin: Bool {
        didSet {
            // Guard against the revert-on-failure below re-entering didSet.
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("Launch at login toggle failed: %@", error.localizedDescription)
                launchAtLoginErrorMessage = error.localizedDescription
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }
    /// Why the last launch-at-login toggle was reverted, for the settings row.
    @Published var launchAtLoginErrorMessage: String?
    /// True while a shortcut recorder is capturing — the popover's own key
    /// shortcuts step aside so the keystroke reaches the recorder.
    @Published var shortcutRecorderArmed = false
    /// The active dictation shortcut, mirrored from HotkeyManager so views
    /// re-render when it changes. The popover's idle pill used to seed a
    /// @State from disk once and never refresh, so a newly recorded shortcut
    /// kept showing the old keys until the view happened to be rebuilt.
    @Published var dictationShortcut: KeyboardShortcutModel = KeyboardShortcutModel.load()
    @Published var promptFormat: PromptFormat {
        didSet { UserDefaults.standard.set(promptFormat.rawValue, forKey: "promptFormat") }
    }
    @Published var voiceNotePosition: VoiceNotePosition {
        didSet { UserDefaults.standard.set(voiceNotePosition.rawValue, forKey: "voiceNotePosition") }
    }
    @Published var transcriptEnhancement: TranscriptEnhancement {
        didSet { UserDefaults.standard.set(transcriptEnhancement.rawValue, forKey: "transcriptEnhancement") }
    }
    /// Opt-in: resolve spoken self-corrections ("…20 pixels, scratch that,
    /// 8 pixels") in finished transcripts. Heuristic on-device pass
    /// everywhere; Apple's on-device model handles fuzzier phrasing when
    /// available. Entirely local either way.
    @Published var resolveSelfCorrections: Bool {
        didSet { UserDefaults.standard.set(resolveSelfCorrections, forKey: "resolveSelfCorrections") }
    }
    /// Custom dictionary: user-defined filler removals and word replacements,
    /// applied to every finished transcript before enhancement.
    @Published var wordRemovals: [WordRemovalRule] = WordRules.loadRemovals() {
        didSet { WordRules.save(removals: wordRemovals) }
    }
    @Published var wordRemappings: [WordRemappingRule] = WordRules.loadRemappings() {
        didSet { WordRules.save(remappings: wordRemappings) }
    }
    /// Terms the speech engines are biased toward recognizing.
    @Published var vocabularyTerms: [String] = VocabularyStore.load() {
        didSet { VocabularyStore.save(vocabularyTerms) }
    }
    /// Opt-in: after auto-paste, watch the target field and learn vocabulary
    /// from words the user manually corrects. Entirely on-device.
    @Published var learnFromCorrections: Bool {
        didSet {
            UserDefaults.standard.set(learnFromCorrections, forKey: "learnFromCorrections")
            CorrectionLearner.shared.isEnabled = learnFromCorrections
        }
    }
    @Published var selectedInputDeviceID: UInt32 {
        didSet {
            UserDefaults.standard.set(selectedInputDeviceID, forKey: "selectedInputDeviceID")
            let deviceID = selectedInputDeviceID == 0 ? nil : selectedInputDeviceID
            voiceManager.inputDeviceID = deviceID
            voiceManager.inputDeviceSwitched()
            PreRollAudioService.shared.deviceChanged(to: deviceID)
            refreshStereoHFPEligibility()
        }
    }
    /// Opt-in: keep the mic warm while idle so recordings include ~0.45s of
    /// audio from before the hotkey landed. Shows the mic-in-use indicator
    /// permanently, hence off by default.
    @Published var warmCapturePreRoll: Bool {
        didSet {
            UserDefaults.standard.set(warmCapturePreRoll, forKey: "warmCapturePreRoll")
            PreRollAudioService.shared.setEnabled(
                warmCapturePreRoll,
                deviceID: selectedInputDeviceID == 0 ? nil : selectedInputDeviceID
            )
        }
    }
    /// Opt-out (default on): while recording from AirPods that can do it, hold them in Apple's
    /// 48 kHz Stereo HFP instead of the muffled call mode, and put them back after
    /// (`StereoHFPCoordinator`). Only offered when `stereoHFPHeadsetName` is set.
    @Published var keepAirPodsInStereo: Bool {
        didSet {
            UserDefaults.standard.set(keepAirPodsInStereo, forKey: "keepAirPodsInStereo")
            StereoHFPCoordinator.shared.setEnabled(keepAirPodsInStereo)
        }
    }
    /// The selected input's headset when it can be held in Stereo HFP, else nil.
    @Published private(set) var stereoHFPHeadsetName: String?
    /// Live list of input devices, refreshed on hotplug so the settings picker never goes stale.
    @Published var availableInputDevices: [AudioDevice] = AudioDeviceManager.inputDevices()
    private let audioDeviceMonitor = AudioDeviceMonitor()
    @Published var mcpBridgeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(mcpBridgeEnabled, forKey: "mcpBridgeEnabled")
            if mcpBridgeEnabled {
                mcpBridgeWriter?.start()
            } else {
                mcpBridgeWriter?.stop()
            }
        }
    }
    private var mcpBridgeWriter: MCPBridgeWriter?
    /// Opt-in: allow relay:// URL commands (used by Siri Shortcuts) to control recording.
    @Published var siriActivationEnabled: Bool {
        didSet { UserDefaults.standard.set(siriActivationEnabled, forKey: "siriActivationEnabled") }
    }
    @Published var annotationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(annotationEnabled, forKey: "annotationEnabled")
            updateClickCaptureMonitor()
        }
    }
    @Published var annotateWhileRecording: Bool {
        didSet { UserDefaults.standard.set(annotateWhileRecording, forKey: "annotateWhileRecording") }
    }
    @Published var annotationCaptureScope: CaptureScope {
        didSet { UserDefaults.standard.set(annotationCaptureScope.rawValue, forKey: "annotationCaptureScope") }
    }
    @Published var annotationAllowMultiple: Bool {
        didSet { UserDefaults.standard.set(annotationAllowMultiple, forKey: "annotationAllowMultiple") }
    }
    /// Opt-in: saying a cue like "look at this" while recording captures the
    /// window under the cursor, inline with the dictation.
    @Published var captureOnSpokenCue: Bool {
        didSet { UserDefaults.standard.set(captureOnSpokenCue, forKey: "captureOnSpokenCue") }
    }
    /// Opt-in: each click while recording captures the window clicked in, with
    /// the click marked, inline with the dictation.
    @Published var captureOnClick: Bool {
        didSet {
            UserDefaults.standard.set(captureOnClick, forKey: "captureOnClick")
            updateClickCaptureMonitor()
        }
    }
    /// Rolling history of the last 20 captures, newest first. In-memory only —
    /// clipboard contents can include secrets, so this is deliberately never
    /// persisted to disk.
    /// Loaded from disk at launch and saved on every change, so history
    /// survives quits and updates.
    @Published private(set) var captureHistory: [CaptureHistoryEntry] = CaptureHistoryStore.default.load() {
        didSet { CaptureHistoryStore.default.save(captureHistory) }
    }
    /// Rolling history of composed prompt outputs — what actually left Relay
    /// via copy or auto-paste — newest first, capped at 20.
    @Published private(set) var outputHistory: [CaptureHistoryEntry] = CaptureHistoryStore.outputs.load() {
        didSet { CaptureHistoryStore.outputs.save(outputHistory) }
    }
    @Published var itemJustAdded = false
    @Published var isRecording = false

    @Published var displayTranscription = ""
    /// True when accessibility permission appears granted in TCC but global NSEvent
    /// monitors are silently broken — happens after an app update invalidates the binary hash.
    @Published var accessibilityBroken = false
    @Published var accessibilityNotGranted = false
    @Published var needsScreenRecordingPermission = false
    /// Screenshot ingestion watches TCC-protected folders; Spotlight silently
    /// filters unreadable ones, so an explicit check is the only signal.
    @Published var needsFilesPermission = false

    /// Undo session-scoped system changes before the process goes away —
    /// nothing else runs on quit, and ducked output or a maxed mic would
    /// otherwise stay that way.
    func prepareForTermination() {
        if let restore = preDuckOutputVolume {
            SystemAudioHelper.setOutputVolume(restore)
            preDuckOutputVolume = nil
        }
        // AirPods held in Stereo HFP go back to A2DP, and that's ignored while a mic is open:
        // close warm capture and any dictation first.
        PreRollAudioService.shared.stopForTermination()
        AudioCaptureSourceFactory.stopAllForTermination()
        StereoHFPCoordinator.shared.shutdownSynchronously()
        voiceManager.restoreInputVolume()
        if mcpBridgeEnabled {
            mcpBridgeWriter?.stop()
        }
    }

    /// Sync the activation policy with the Show in Dock setting. LSUIElement
    /// already makes the app accessory at launch, so this only matters when the
    /// user has opted in or toggles the setting.
    func applyDockVisibility() {
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
        // Dropping back to accessory deactivates the app, which would send the
        // Settings window the switch is in behind the app before — re-activate.
        if !showInDock {
            NSApp.activate()
        }
    }

    /// Request accessibility with the system prompt. Unlike manually adding the
    /// app in System Settings, this registers a proper TCC entry for the app's
    /// current code signature.
    func promptForAccessibility() {
        // Literal key instead of kAXTrustedCheckOptionPrompt — the global var
        // isn't concurrency-safe under Swift 6 strict checking.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        // Event posting (the ⌘V fallback and ⇧-send Return) is a separate TCC
        // gate that can hold a stale silent deny even while accessibility is
        // granted — request it explicitly.
        if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
    }

    /// Re-check AXIsProcessTrusted() and update the published flag.
    /// Call this when the settings view appears so the banner clears
    /// promptly after the user grants permission.
    func refreshAccessibilityStatus() {
        accessibilityNotGranted = !AXIsProcessTrusted()
        if !accessibilityNotGranted {
            hotkeyManager?.retryLoneModifierTapIfNeeded()
        }
    }

    /// Whether the selected input can be held in Stereo HFP, for the Settings row. Asked off the
    /// main thread; a newer answer always wins.
    private func refreshStereoHFPEligibility() {
        let deviceID = selectedInputDeviceID == 0 ? nil : selectedInputDeviceID
        StereoHFPCoordinator.shared.eligibleHeadsetName(forInput: deviceID) { [weak self] name in
            guard let self, self.selectedInputDeviceID == (deviceID ?? 0) else { return }
            self.stereoHFPHeadsetName = name
        }
    }

    /// Refresh the input-device list on hotplug. If the selected device
    /// disappeared, fall back to System Default so the picker never shows
    /// an empty selection — and recover any in-flight recording.
    private func handleAudioDevicesChanged() {
        let devices = AudioDeviceManager.inputDevices()
        availableInputDevices = devices
        StereoHFPCoordinator.shared.devicesChanged()
        refreshStereoHFPEligibility()
        if selectedInputDeviceID != 0, !devices.contains(where: { $0.id == selectedInputDeviceID }) {
            // didSet moves any in-flight recording over to the default.
            selectedInputDeviceID = 0
        }
    }
    let isDemo = ProcessInfo.processInfo.environment["RELAY_DEMO"] == "1"
    private var demoScenarioIndex = 0
    private static let demoScenarioCount = 2

    /// Accumulated transcription text from previous dictation sessions (before the current one).
    private var frozenTranscription = ""

    /// Bumped whenever the dictation world changes under a pending finalize
    /// (new session started, stack cleared). Finalize Tasks capture the value
    /// at stop and compare on landing to detect that they're stale.
    private var dictationGeneration = 0

    /// Number of characters in `partialTranscription` to skip (set when clearing mid-recording).
    private var transcriptionTrimOffset = 0

    /// ID of the placeholder voice note added when recording starts.
    private var activeVoiceNoteID: UUID?

    /// Tracks clipboard items that arrived during an active dictation session.
    private struct PendingRef {
        let itemID: UUID
        /// Seconds since recording started when this ref was captured.
        let timeOffset: TimeInterval
    }
    private var pendingRefs: [PendingRef] = []
    /// Spoken "look at this" cues already acted on in the current session.
    private var spokenCaptureCue = SpokenCaptureCue()
    /// Global left-click monitor, installed only while recording with click
    /// capture on. Global monitors never see clicks in Relay's own windows.
    private var clickCaptureMonitor: Any?
    private var lastClickCapture: Date?
    /// Clicks closer together than this share one capture, so a double-click
    /// or a burst of clicking doesn't flood the 20-item stack.
    private let clickCaptureMinInterval: TimeInterval = 1.0
    private var recordingStartTime: Date?
    private var copiedConfirmationTask: Task<Void, Never>?
    private var clearAfterCopyTask: Task<Void, Never>?
    private var screenshotStopTask: Task<Void, Never>?

    let voiceManager = VoiceManager()
    /// Strike-then-remove treatment for live self-corrections (display only).
    private let liveCorrectionAnimator = LiveCorrectionAnimator()
    let updaterManager = UpdaterManager()
    private let screenshotWatcher = ScreenshotWatcher()
    private let soundFeedback = SoundFeedback()
    private var clipboardMonitor: ClipboardMonitor?
    private(set) var hotkeyManager: HotkeyManager?
    private(set) var annotationManager: AnnotationManager?
    private var cancellables = Set<AnyCancellable>()

    /// The change count to ignore (set after we write to the pasteboard)
    var lastWrittenChangeCount: Int?

    /// Last frontmost app other than Relay — the auto-paste target, and where
    /// focus returns after the popover closes. `NSApp.deactivate()` alone
    /// doesn't reliably restore focus (popover, Siri/URL activation), so we
    /// re-activate this app explicitly.
    private(set) var lastExternalApp: NSRunningApplication?

    init() {
        self.clearStackOnCopy = UserDefaults.standard.bool(forKey: "clearStackOnCopy")
        self.alwaysOnMonitoring = UserDefaults.standard.bool(forKey: "alwaysOnMonitoring")
        if UserDefaults.standard.object(forKey: "hotkeyStartsDictation") == nil {
            self.hotkeyStartsDictation = true
        } else {
            self.hotkeyStartsDictation = UserDefaults.standard.bool(forKey: "hotkeyStartsDictation")
        }
        self.pushToTalk = UserDefaults.standard.bool(forKey: "pushToTalk")
        self.captureClipboardOnStart = UserDefaults.standard.bool(forKey: "captureClipboardOnStart")
        if UserDefaults.standard.object(forKey: "captureScreenshotsWhileRecording") == nil {
            self.captureScreenshotsWhileRecording = true
        } else {
            self.captureScreenshotsWhileRecording = UserDefaults.standard.bool(forKey: "captureScreenshotsWhileRecording")
        }
        if UserDefaults.standard.object(forKey: "autoCopy") != nil {
            self.autoCopy = UserDefaults.standard.bool(forKey: "autoCopy")
        } else {
            // Migrate: enable if either old toggle was on
            self.autoCopy = UserDefaults.standard.bool(forKey: "autoCopyDictation")
                || UserDefaults.standard.bool(forKey: "autoCopyComposedPrompt")
        }
        self.autoPasteAfterCopy = UserDefaults.standard.bool(forKey: "autoPasteAfterCopy")
        self.sendAfterPasteWithShift = UserDefaults.standard.bool(forKey: "sendAfterPasteWithShift")
        self.restoreClipboardAfterPaste = UserDefaults.standard.bool(forKey: "restoreClipboardAfterPaste")
        self.warmCapturePreRoll = UserDefaults.standard.bool(forKey: "warmCapturePreRoll")
        // Before warm capture starts below: it switches AirPods only with this on.
        let keepAirPodsInStereo = UserDefaults.standard.object(forKey: "keepAirPodsInStereo") as? Bool ?? true
        self.keepAirPodsInStereo = keepAirPodsInStereo
        StereoHFPCoordinator.shared.setEnabled(keepAirPodsInStereo)
        self.learnFromCorrections = UserDefaults.standard.bool(forKey: "learnFromCorrections")
        CorrectionLearner.shared.isEnabled = UserDefaults.standard.bool(forKey: "learnFromCorrections")
        self.pinPopover = UserDefaults.standard.bool(forKey: "pinPopover")
        self.showInDock = UserDefaults.standard.bool(forKey: "showInDock")
        self.startRecordingOnMenubarClick = UserDefaults.standard.bool(forKey: "startRecordingOnMenubarClick")
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        if UserDefaults.standard.object(forKey: "showRecordingOverlay") == nil {
            self.showRecordingOverlay = true
        } else {
            self.showRecordingOverlay = UserDefaults.standard.bool(forKey: "showRecordingOverlay")
        }
        self.recordingOverlayPosition = RecordingOverlayPosition(
            rawValue: UserDefaults.standard.string(forKey: "recordingOverlayPosition") ?? ""
        ) ?? .nextToText
        if UserDefaults.standard.object(forKey: "closePopoverOnCopy") == nil {
            self.closePopoverOnCopy = true
        } else {
            self.closePopoverOnCopy = UserDefaults.standard.bool(forKey: "closePopoverOnCopy")
        }
        if UserDefaults.standard.object(forKey: "maxMicOnRecord") == nil {
            self.maxMicOnRecord = true
        } else {
            self.maxMicOnRecord = UserDefaults.standard.bool(forKey: "maxMicOnRecord")
        }
        if UserDefaults.standard.object(forKey: "recordingSounds") == nil {
            self.recordingSounds = true
        } else {
            self.recordingSounds = UserDefaults.standard.bool(forKey: "recordingSounds")
        }
        self.recordingSoundTheme = RecordingSoundTheme(
            rawValue: UserDefaults.standard.string(forKey: "recordingSoundTheme") ?? ""
        ) ?? .circuit
        self.duckAudioOnRecord = UserDefaults.standard.bool(forKey: "duckAudioOnRecord")
        self.autoStopOnSilence = UserDefaults.standard.bool(forKey: "autoStopOnSilence")
        let storedSilenceDuration = UserDefaults.standard.double(forKey: "autoStopSilenceDuration")
        self.autoStopSilenceDuration = storedSilenceDuration > 0 ? storedSilenceDuration : 3.0
        self.promptFormat = PromptFormat(rawValue: UserDefaults.standard.string(forKey: "promptFormat") ?? "") ?? .markdown
        self.voiceNotePosition = VoiceNotePosition(rawValue: UserDefaults.standard.string(forKey: "voiceNotePosition") ?? "") ?? .top
        self.transcriptEnhancement = TranscriptEnhancement(rawValue: UserDefaults.standard.string(forKey: "transcriptEnhancement") ?? "") ?? .off
        self.resolveSelfCorrections = UserDefaults.standard.bool(forKey: "resolveSelfCorrections")
        self.mcpBridgeEnabled = UserDefaults.standard.bool(forKey: "mcpBridgeEnabled")
        self.siriActivationEnabled = UserDefaults.standard.bool(forKey: "siriActivationEnabled")
        self.annotationEnabled = UserDefaults.standard.bool(forKey: "annotationEnabled")
        if UserDefaults.standard.object(forKey: "annotateWhileRecording") == nil {
            self.annotateWhileRecording = true
        } else {
            self.annotateWhileRecording = UserDefaults.standard.bool(forKey: "annotateWhileRecording")
        }
        self.annotationCaptureScope = CaptureScope(rawValue: UserDefaults.standard.string(forKey: "annotationCaptureScope") ?? "") ?? .crop
        self.annotationAllowMultiple = UserDefaults.standard.bool(forKey: "annotationAllowMultiple")
        self.captureOnSpokenCue = UserDefaults.standard.bool(forKey: "captureOnSpokenCue")
        self.captureOnClick = UserDefaults.standard.bool(forKey: "captureOnClick")
        let storedDeviceID = UInt32(UserDefaults.standard.integer(forKey: "selectedInputDeviceID"))
        // Reset to system default if the stored device is no longer available
        if storedDeviceID != 0 && !AudioDeviceManager.inputDevices().contains(where: { $0.id == storedDeviceID }) {
            self.selectedInputDeviceID = 0
        } else {
            self.selectedInputDeviceID = storedDeviceID
            if storedDeviceID != 0 {
                voiceManager.inputDeviceID = storedDeviceID
            }
        }
        // Track device hotplug and default-input changes so the selection and
        // any in-flight recording stay valid when devices come and go.
        audioDeviceMonitor.onDevicesChanged = { [weak self] in
            self?.handleAudioDevicesChanged()
        }
        audioDeviceMonitor.onDefaultInputDeviceChanged = { [weak self] in
            guard let self else { return }
            // The selection always follows the system default — including from
            // "System Default" (0) — so external switches (System Settings,
            // Raycast's "Set Input Device", AirPods auto-switch) snap the picker
            // to the new concrete device. didSet handles persistence, the
            // picker, and moving any in-flight recording and warm capture over.
            if let newDefault = SystemAudioHelper.defaultInputDevice(),
               newDefault != self.selectedInputDeviceID,
               self.availableInputDevices.contains(where: { $0.id == newDefault }) {
                self.selectedInputDeviceID = newDefault
            } else {
                self.refreshStereoHFPEligibility()
                self.voiceManager.defaultInputDeviceChanged()
                // Warm capture on the system default follows it too.
                if self.selectedInputDeviceID == 0 {
                    PreRollAudioService.shared.deviceChanged(to: UInt32?.none)
                }
            }
        }
        audioDeviceMonitor.start()
        refreshStereoHFPEligibility()

        // Hold AirPods in Stereo HFP around each dictation's capture: switched before the mic
        // opens, let go (after a linger) once it's closed.
        voiceManager.captureWillStart = { deviceID in
            await StereoHFPCoordinator.shared.acquire(.recording, inputDeviceID: deviceID)
        }
        voiceManager.captureDidStop = {
            StereoHFPCoordinator.shared.relinquish(.recording)
        }
        voiceManager.captureDidMove = { deviceID in
            StereoHFPCoordinator.shared.holderMoved(.recording, toInput: deviceID)
        }

        if warmCapturePreRoll {
            PreRollAudioService.shared.setEnabled(
                true,
                deviceID: selectedInputDeviceID == 0 ? nil : selectedInputDeviceID
            )
        }

        // Track the frontmost non-Relay app so auto-paste can hand focus back
        // to it. Observer lives for the app's lifetime (AppState never deallocates).
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApp = frontmost
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated {
                self.lastExternalApp = app
            }
        }

        clipboardMonitor = ClipboardMonitor(appState: self)
        hotkeyManager = HotkeyManager(appState: self)
        annotationManager = AnnotationManager(appState: self)
        mcpBridgeWriter = MCPBridgeWriter(appState: self)
        if mcpBridgeEnabled { mcpBridgeWriter?.start() }

        // Forward stack changes so SwiftUI picks them up
        stack.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Forward voiceManager changes so SwiftUI picks them up
        voiceManager.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Forward annotationManager changes (e.g. session active state)
        annotationManager?.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Stop the annotation key-up monitor whenever a session ends (covers the
        // Return/Esc finish paths that don't go through the release callback).
        annotationManager?.$isSessionActive
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in self?.hotkeyManager?.stopAnnotateKeyUpMonitor() }
            .store(in: &cancellables)

        // Mirror voiceManager.isRecording so SwiftUI can track it
        voiceManager.$isRecording
            .assign(to: &$isRecording)

        // Rebuild display transcription as partial results stream in
        voiceManager.$partialTranscription
            .sink { [weak self] _ in
                self?.rebuildDisplayTranscription()
                self?.captureOnNewSpokenCue()
            }
            .store(in: &cancellables)

        // Live self-correction strikethrough: rebuild when a strike hold
        // expires (there may be no new partial to trigger it), and start
        // each session with a clean slate.
        liveCorrectionAnimator.onNeedsRefresh = { [weak self] in
            self?.rebuildDisplayTranscription()
        }
        voiceManager.$isRecording
            .dropFirst()
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.liveCorrectionAnimator.reset() }
            .store(in: &cancellables)

        // Click capture listens only while recording.
        voiceManager.$isRecording
            .removeDuplicates()
            .sink { [weak self] _ in
                // @Published fires before the value lands; read it next turn.
                DispatchQueue.main.async { self?.updateClickCaptureMonitor() }
            }
            .store(in: &cancellables)

        // Stop Esc/keyUp monitors when recording ends
        voiceManager.$isRecording
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                self?.hotkeyManager?.stopEscMonitor()
                self?.hotkeyManager?.stopKeyUpMonitor()
            }
            .store(in: &cancellables)

        // didSet doesn't fire during init — apply the persisted theme now.
        soundFeedback.setTheme(recordingSoundTheme)

        // Start/stop chirps for eyes-free confirmation (Siri, Dock, hotkey).
        // Ducking is sequenced around them so the chirps stay audible: duck
        // shortly AFTER the start chirp, restore BEFORE the stop chirp.
        voiceManager.$isRecording
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] recording in
                guard let self else { return }
                if recording {
                    if self.recordingSounds {
                        self.soundFeedback.playStart()
                    }
                    if self.duckAudioOnRecord, let current = SystemAudioHelper.getOutputVolume() {
                        self.preDuckOutputVolume = current
                        Task { [weak self] in
                            try? await Task.sleep(for: .milliseconds(250))
                            guard let self, self.voiceManager.isRecording else { return }
                            SystemAudioHelper.setOutputVolume(current * 0.2)
                        }
                    }
                } else {
                    if let restore = self.preDuckOutputVolume {
                        SystemAudioHelper.setOutputVolume(restore)
                        self.preDuckOutputVolume = nil
                    }
                    if self.recordingSounds && !self.suppressStopChirp {
                        self.soundFeedback.playStop()
                    }
                    self.suppressStopChirp = false
                }
            }
            .store(in: &cancellables)

        // Auto-stop after sustained silence. Armed only once speech has been
        // transcribed, thresholded relative to the session's peak level, and
        // skipped for push-to-talk where the held key ends the session.
        voiceManager.$audioLevel
            .sink { [weak self] level in
                guard let self,
                      self.autoStopOnSilence,
                      !self.sessionUsesPushToTalk,
                      self.voiceManager.isRecording else {
                    self?.silenceGate.reset()
                    return
                }
                self.sessionPeakLevel = max(self.sessionPeakLevel, level)
                // Arm only once something has been transcribed *this* session —
                // text spoken before a mid-session clear doesn't count.
                guard self.voiceManager.partialTranscription.count > self.transcriptionTrimOffset else { return }

                let threshold = max(0.015, self.sessionPeakLevel * 0.15)
                let silentFor = self.silenceGate.process(isQuiet: level < threshold)
                if silentFor > self.autoStopSilenceDuration {
                    self.silenceGate.reset()
                    self.finishDictationAndStop()
                }
            }
            .store(in: &cancellables)

        // Ingest screenshots taken during a recording session
        screenshotWatcher.onScreenshot = { [weak self] url in
            guard let self, self.captureScreenshotsWhileRecording else { return }
            self.addItem(.fromFileURL(url))
        }
        screenshotWatcher.onScopeUnreadable = { [weak self] in
            self?.needsFilesPermission = true
        }
        voiceManager.$isRecording
            .removeDuplicates()
            .sink { [weak self] recording in
                guard let self else { return }
                if recording {
                    self.screenshotStopTask?.cancel()
                    self.screenshotStopTask = nil
                    if self.captureScreenshotsWhileRecording {
                        self.screenshotWatcher.start()
                    }
                } else {
                    // Keep watching for a few seconds past the stop — the
                    // screenshot thumbnail delay plus Spotlight indexing lag
                    // means shots taken at the end of a session land late.
                    self.screenshotStopTask?.cancel()
                    self.screenshotStopTask = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled, let self, !self.voiceManager.isRecording else { return }
                        self.screenshotWatcher.stop()
                    }
                }
            }
            .store(in: &cancellables)

        if ProcessInfo.processInfo.environment["RELAY_DEMO"] == "1" {
            populateDemoStack()
            startMonitoring()
        } else if alwaysOnMonitoring {
            startMonitoring()
        }
        #if DEBUG
        installTestHooks()
        #endif
    }

    func populateDemoStack() {
        let scenario = demoScenarioIndex % Self.demoScenarioCount
        demoScenarioIndex += 1

        switch scenario {
        case 0: populateDemoShort()
        case 1: populateDemoLong()
        default: break
        }
    }

    private func populateDemoShort() {
        let items: [ClipboardItem] = [
            ClipboardItem(contentType: .agentation, textContent: """
                The page transition feels abrupt — the hero section snaps in without easing. Try a staggered fade-in with 60ms delay between elements and ease-out-cubic over 400ms. The SVG logo also pops in at full scale which feels jarring, consider scaling from 0.9 with opacity.
                """),
            ClipboardItem(contentType: .error, textContent: """
                TypeError: Cannot read properties of undefined (reading 'getBBox')
                    at SVGAnimator.init (src/lib/animator.ts:47:28)
                    at MountTransition.onMount (src/components/Hero.svelte:12:9)
                    at flush (node_modules/svelte/internal/index.js:89:5)
                """),
            ClipboardItem(contentType: .diff, textContent: """
                @@ -8,7 +8,11 @@ export function stagger(node, { delay = 60 }) {
                   return {
                     duration: 400,
                -    easing: linear,
                +    easing: cubicOut,
                     css: (t) => `
                -      opacity: ${t}
                +      opacity: ${t};
                +      transform: translateY(${(1 - t) * 12}px)
                     `
                """),
            ClipboardItem(contentType: .file, textContent: "src/components/Hero.svelte"),
            ClipboardItem(contentType: .image),
            ClipboardItem(contentType: .terminal, textContent: """
                $ npm run build
                vite v5.4.2 building for production...
                ✓ 43 modules transformed
                dist/assets/index-Dk4zR91e.js  24.8 kB │ gzip: 8.12 kB
                ✓ built in 820ms
                """),
            ClipboardItem(contentType: .voiceNote, textContent: "OK so agentation flagged the page transition as too abrupt and the SVG logo pop-in, I've got the stagger fix with cubic easing in this diff but the animator is throwing a getBBox error on mount, need to defer the SVG init until after the DOM is ready"),
        ]
        for item in items {
            stack.add(item)
        }

        let demoTranscription = "OK so [ref:1] the transition feels way too abrupt and the SVG logo just pops in, I've got this diff [ref:3] with a stagger fix using cubic easing but [ref:2] it's throwing a getBBox error when it tries to mount so I need to update [ref:4] to defer the SVG init until the DOM is ready, here's the current state [ref:5] and yeah [ref:6] build is clean so we're good there"
        frozenTranscription = demoTranscription
        displayTranscription = demoTranscription
    }

    private func populateDemoLong() {
        let items: [ClipboardItem] = [
            ClipboardItem(contentType: .code, textContent: """
                func handleAuth(_ request: Request) async throws -> Response {
                    guard let token = request.headers.bearerAuthorization else {
                        throw Abort(.unauthorized)
                    }
                    let payload = try request.jwt.verify(token.token, as: UserPayload.self)
                    let user = try await User.find(payload.userID, on: request.db)
                    return try await user.toResponse()
                }
                """),
            ClipboardItem(contentType: .error, textContent: """
                FATAL: password authentication failed for user "relay_prod"
                    at Connection.parseE (node_modules/pg/lib/connection.js:614:13)
                    at Connection.parseMessage (node_modules/pg/lib/connection.js:413:19)
                """),
            ClipboardItem(contentType: .url, textContent: "https://developer.apple.com/documentation/authenticationservices"),
            ClipboardItem(contentType: .file, textContent: "Sources/App/Controllers/AuthController.swift"),
            ClipboardItem(contentType: .json, textContent: """
                {
                  "access_token": "eyJhbGciOiJIUzI1NiIs...",
                  "token_type": "bearer",
                  "expires_in": 3600,
                  "refresh_token": "dGhpcyBpcyBhIHJlZnJl..."
                }
                """),
            ClipboardItem(contentType: .diff, textContent: """
                @@ -12,6 +12,8 @@ struct AuthController {
                     func login(_ req: Request) async throws -> TokenResponse {
                +        let rateLimiter = req.application.rateLimiter
                +        try await rateLimiter.check(req.remoteAddress)
                         let credentials = try req.content.decode(LoginRequest.self)
                         guard let user = try await User.query(on: req.db)
                """),
            ClipboardItem(contentType: .terminal, textContent: """
                $ swift test --filter AuthTests
                Test Suite 'AuthTests' started at 2026-03-09 10:42:18
                Test Case 'testLoginSuccess' passed (0.234 seconds)
                Test Case 'testLoginInvalidPassword' passed (0.112 seconds)
                Test Case 'testTokenRefresh' FAILED (0.089 seconds)
                Test Case 'testRateLimiting' passed (1.203 seconds)
                """),
            ClipboardItem(contentType: .image),
            ClipboardItem(contentType: .text, textContent: "Need to rotate the prod DB credentials before deploying the auth changes — current password was last rotated 90+ days ago."),
            ClipboardItem(contentType: .voiceNote, textContent: "Walking through the auth refactor with rate limiting and JWT refresh token rotation"),
        ]
        for item in items {
            stack.add(item)
        }

        let demoTranscription = "Alright so I'm working on this auth refactor [ref:4] and the main issue is the login handler [ref:1] needs rate limiting before we go to prod, I've added that in this diff [ref:6] with the rate limiter middleware. But we're also hitting [ref:2] this postgres auth failure in staging which is a separate issue, [ref:9] we need to rotate those credentials before deploying. I've been reading through [ref:3] the Apple auth services docs for the SSO integration that's coming next sprint. The JWT response shape [ref:5] looks good but [ref:7] the token refresh test is failing, need to dig into that. Here's the current test output and [ref:8] a screenshot of the auth flow diagram I sketched out. Overall the rate limiting and credential rotation are the blockers, the refresh token bug is lower priority but should be fixed before merge. Actually let me walk through the flow in more detail. So when a user hits the login endpoint [ref:1] we first check the rate limiter [ref:6] which tracks attempts per IP address using a sliding window of 60 seconds. If they exceed 10 attempts we return a 429 with a retry-after header. Then we validate credentials against the database and if everything checks out we mint a new JWT [ref:5] with a 1 hour expiry plus a refresh token that lasts 30 days. The refresh flow is where things get tricky because [ref:7] the test expects the old refresh token to be invalidated after use but right now we're not doing token rotation properly so the same refresh token works multiple times which is a security issue. I need to add a token family tracking mechanism so we can detect reuse and invalidate the whole family if someone tries to replay an old token. Also [ref:3] the Apple SSO integration is going to need a separate auth provider abstraction because right now everything assumes username and password but with Sign in with Apple we get an identity token that we need to verify against Apple's public keys and then create or link a local user account"
        frozenTranscription = demoTranscription
        displayTranscription = demoTranscription
    }

    func startMonitoring() {
        isMonitoring = true
        if captureClipboardOnStart {
            clipboardMonitor?.captureCurrentClipboard()
        }
        clipboardMonitor?.start()
    }

    func stopMonitoring() {
        isMonitoring = false
        clipboardMonitor?.stop()
    }

    func toggleMonitoring() {
        if isMonitoring {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    /// Called by HotkeyManager when the annotation shortcut is pressed.
    /// Push-to-draw: begin a session and end (or commit) it when released.
    func annotateHotkeyTriggered() {
        guard annotationEnabled else { return }
        if voiceManager.isRecording && !annotateWhileRecording { return }
        let wasActive = annotationManager?.isSessionActive == true
        annotationManager?.beginHold()
        guard annotationManager?.isSessionActive == true else { return }
        // Install the release monitor once per session. In multi mode it stays
        // armed across holds; each release commits a mark and the session lives
        // on until Return/Esc, so we only stop the monitor when the session ends.
        if !wasActive {
            hotkeyManager?.startAnnotateKeyUpMonitor { [weak self] in
                guard let self else { return }
                self.annotationManager?.finishHold()
                if self.annotationManager?.isSessionActive != true {
                    self.hotkeyManager?.stopAnnotateKeyUpMonitor()
                }
            }
        }
    }

    /// Called by HotkeyManager when the keyboard shortcut is pressed.
    func hotkeyTriggered() {
        if voiceManager.isRecording {
            // Already recording → stop, save transcription, stop monitoring
            finishDictationAndStop()
        } else if hotkeyStartsDictation {
            startDictation()
        } else {
            toggleMonitoring()
        }
    }

    /// Start monitoring and begin a dictation session. Shared by the hotkey
    /// path and external triggers (relay:// URL commands).
    /// - Parameter installPushToTalkMonitor: push-to-talk only makes sense when
    ///   a key is physically held, so URL-triggered sessions pass false.
    func startDictation(installPushToTalkMonitor: Bool = true) {
        // Re-entrancy guard on the synchronous placeholder, not on
        // voiceManager.isRecording (which flips true only after the async
        // engine start): rapid triggers — e.g. queued URL commands delivered
        // in a burst — would otherwise stack placeholders and restart the
        // engine mid-session, killing the recording.
        guard activeVoiceNoteID == nil else { return }
        dictationGeneration += 1
        if !isMonitoring {
            startMonitoring()
        }
        pendingRefs = []
        transcriptionTrimOffset = 0
        spokenCaptureCue.reset()
        recordingStartTime = Date()
        sessionPeakLevel = 0
        silenceGate.reset()
        sessionUsesPushToTalk = installPushToTalkMonitor && pushToTalk
        // Reserve a placeholder in the stack so the voice note keeps its position
        let placeholder = ClipboardItem(contentType: .voiceNote, textContent: "")
        activeVoiceNoteID = placeholder.id
        stack.add(placeholder)
        voiceManager.startRecording(onStartFailure: { [weak self] in
            // The engine never started (permission denied, model missing):
            // release the reservation so the next start trigger works.
            guard let self, self.activeVoiceNoteID == placeholder.id else { return }
            self.stack.remove(id: placeholder.id)
            self.activeVoiceNoteID = nil
            self.hotkeyManager?.stopEscMonitor()
            self.hotkeyManager?.stopKeyUpMonitor()
            if !self.alwaysOnMonitoring {
                self.stopMonitoring()
            }
        })
        // Install Esc monitor to cancel. The tap consumes every Esc while
        // recording, so the annotation overlay never sees one — an Esc meant
        // to drop a mark drawn mid-dictation must end that session instead.
        hotkeyManager?.startEscMonitor { [weak self] in
            if let annotation = self?.annotationManager, annotation.isSessionActive {
                annotation.endSession()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                self?.cancelDictation()
            }
        }
        // Install keyUp monitor for push-to-talk
        if installPushToTalkMonitor && pushToTalk {
            hotkeyManager?.startKeyUpMonitor { [weak self] in
                self?.finishDictationAndStop()
            }
        }
    }

    /// Handle a relay:// URL command (Siri Shortcuts, Raycast, scripts).
    /// Ignored unless the user has opted in via the Siri activation setting.
    func handleURLCommand(_ url: URL) {
        guard siriActivationEnabled else {
            NSLog("Ignoring URL command %@ — Siri activation is disabled in settings", url.absoluteString)
            return
        }
        switch url.host() {
        case "start-recording":
            guard !voiceManager.isRecording else { return }
            startDictation(installPushToTalkMonitor: false)
        case "stop-recording":
            guard voiceManager.isRecording else { return }
            finishDictationAndStop()
        case "toggle-recording":
            if voiceManager.isRecording {
                finishDictationAndStop()
            } else {
                startDictation(installPushToTalkMonitor: false)
            }
        case "paste-last-transcript":
            pasteLastTranscript()
        default:
            NSLog("Unknown URL command: %@", url.absoluteString)
        }
    }

    /// Re-copy the most recent dictation and paste it into the focused input.
    /// The recovery path when a paste failed or landed in the wrong window.
    func pasteLastTranscript() {
        guard let entry = captureHistory.first(where: { $0.contentType == .voiceNote }),
              let text = entry.textContent, !text.isEmpty else { return }
        writeToClipboard(text)
        if AXIsProcessTrusted() {
            autoPasteToFocusedInput()
        }
    }

    /// A lone-modifier hold's key state was lost (its tap was switched off or
    /// removed mid-hold), so its release will never be seen: drop the
    /// recording that hold started, as Esc would (what was said is still kept
    /// in capture history). Keys typed during a hold never land here.
    func cancelLoneModifierHold() {
        withAnimation(.easeInOut(duration: 0.25)) {
            cancelDictation()
        }
    }

    func finishDictationAndStop() {
        hotkeyManager?.stopEscMonitor()
        hotkeyManager?.stopKeyUpMonitor()
        let refs = pendingRefs
        pendingRefs = []
        let voiceNoteID = activeVoiceNoteID
        activeVoiceNoteID = nil
        let trimOffset = transcriptionTrimOffset
        transcriptionTrimOffset = 0
        let generationAtStop = dictationGeneration
        // Measure the session length now — the engine's final transcription
        // below can take seconds, and an inflated denominator would slide
        // every ref chip toward the start of the transcript.
        let elapsedAtStop = recordingStartTime.map { Date().timeIntervalSince($0) }
        recordingStartTime = nil
        voiceManager.stopRecording { [weak self] fullTranscription in
            guard let self else { return }
            let transcription = trimOffset > 0
                ? String(fullTranscription.dropFirst(min(trimOffset, fullTranscription.count)))
                    .trimmingCharacters(in: .whitespaces)
                : fullTranscription

            // Nothing was said (or nothing new after a clear) — remove the empty placeholder
            if transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let id = voiceNoteID {
                self.stack.remove(id: id)
                return
            }

            let markedRaw = self.insertRefMarkers(into: transcription, refs: refs, elapsed: elapsedAtStop)
            Task { @MainActor [weak self] in
                guard let self else { return }
                var working = markedRaw
                // Self-corrections resolve before word rules and filler
                // stripping, which would otherwise eat cue words like
                // "actually". Gated on a cue so ordinary dictations skip it.
                if self.resolveSelfCorrections, SelfCorrectionResolver.containsCue(working) {
                    // AI Polish resolves corrections itself; when it is about
                    // to run, skip pre-resolution entirely — the heuristic's
                    // blunter edits would otherwise be baked in before the
                    // model ever sees the text.
                    if self.transcriptEnhancement == .aiPolish, FoundationModelsEnhancer.isAvailable {
                        // leave corrections to the polish pass
                    } else {
                        let resolved = await FoundationModelsEnhancer.resolveCorrections(working)
                        working = resolved ?? SelfCorrectionResolver.resolve(working)
                    }
                }
                let markedInput = WordRules.apply(
                    working,
                    removals: self.wordRemovals,
                    remappings: self.wordRemappings
                )
                let markedText = await TranscriptEnhancer.enhanceAsync(
                    markedInput,
                    level: self.transcriptEnhancement
                )
                // The awaits above can take seconds; the world may have moved
                // on (new recording, stack cleared). A stale finalize must not
                // re-freeze old text into the display or fire the auto-copy
                // chain against a half-finished new session.
                let stillPresent = voiceNoteID.map { id in self.stack.items.contains { $0.id == id } } ?? true
                let action = DictationFinalizePolicy.decide(.init(
                    generationAtStop: generationAtStop,
                    generationNow: self.dictationGeneration,
                    isRecording: self.voiceManager.isRecording,
                    placeholderStillInStack: stillPresent
                ))

                switch action {
                case .historyOnly:
                    // The item was cleared away mid-finalize — putting it back
                    // would undo the clear. History keeps the text recoverable.
                    self.recordInHistory(ClipboardItem(contentType: .voiceNote, textContent: markedText))
                case .accumulate:
                    // A newer session owns delivery: keep the text and the
                    // accumulated transcript current, but no freeze/auto-copy.
                    if let id = voiceNoteID {
                        self.stack.update(id: id, textContent: markedText)
                    } else {
                        self.stack.add(ClipboardItem(contentType: .voiceNote, textContent: markedText))
                    }
                    self.recordInHistory(ClipboardItem(contentType: .voiceNote, textContent: markedText))
                    self.appendToFrozenTranscription(markedText)
                case .deliver:
                    if let id = voiceNoteID {
                        self.stack.update(id: id, textContent: markedText)
                        self.recordInHistory(ClipboardItem(contentType: .voiceNote, textContent: markedText))
                    } else {
                        let item = ClipboardItem(contentType: .voiceNote, textContent: markedText)
                        self.stack.add(item)
                        self.recordInHistory(item)
                    }
                    self.freezeCurrentSession(markedText)
                }
            }
        }
        if !alwaysOnMonitoring {
            stopMonitoring()
        }
    }

    func cancelDictation() {
        hotkeyManager?.stopEscMonitor()
        hotkeyManager?.stopKeyUpMonitor()
        // The world changed under any pending finalize from an older session.
        dictationGeneration += 1
        saveCancelledSessionToHistory()
        pendingRefs = []
        recordingStartTime = nil
        // Restore display to frozen text (discard current session only)
        displayTranscription = frozenTranscription
        if let id = activeVoiceNoteID {
            stack.remove(id: id)
            activeVoiceNoteID = nil
        }
        if voiceManager.isRecording {
            suppressStopChirp = true
        }
        voiceManager.cancelRecording()
        if !alwaysOnMonitoring {
            stopMonitoring()
        }
    }

    /// Keep what was said before an Esc cancel in capture history, so an Esc
    /// meant for another app doesn't lose a long dictation. Uses the live
    /// partial text: the engine's final pass never runs for a cancel.
    private func saveCancelledSessionToHistory() {
        guard voiceManager.isRecording, let start = recordingStartTime else { return }
        let full = voiceManager.partialTranscription
        let session = full.count > transcriptionTrimOffset ? String(full.dropFirst(transcriptionTrimOffset)) : ""
        guard let text = CancelledDictationPolicy.textToKeep(
            transcript: session,
            elapsed: Date().timeIntervalSince(start)
        ) else { return }
        recordInHistory(ClipboardItem(contentType: .voiceNote, textContent: text))
    }

    /// Session ID of the most recent clipboard write, for restore ownership checks.
    private var pasteSessionID: String = ""
    /// Clipboard contents captured just before an auto-paste write, restored
    /// after the paste lands when `restoreClipboardAfterPaste` is on.
    private var preWriteSnapshot: PasteboardHelper.Snapshot?

    private func writeToClipboard(_ text: String) {
        if restoreClipboardAfterPaste, autoCopy, autoPasteAfterCopy {
            preWriteSnapshot = PasteboardHelper.snapshot()
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteSessionID = UUID().uuidString
        pasteboard.setString(text, forType: .string)
        pasteboard.setString(pasteSessionID, forType: PasteboardHelper.sessionMarkerType)
        lastWrittenChangeCount = pasteboard.changeCount
    }

    private func flashCopiedConfirmation() {
        copiedConfirmationTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            showCopiedConfirmation = true
        }
        copiedConfirmationTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showCopiedConfirmation = false
            }
        }
    }

    private nonisolated func simulatePaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cgSessionEventTap)
        keyUp?.post(tap: .cgSessionEventTap)
    }

    private func insertRefMarkers(into text: String, refs: [PendingRef], elapsed: TimeInterval? = nil) -> String {
        guard !refs.isEmpty else { return text }

        // Build a map of non-voice-note indices (1-based)
        var nonVoiceIndex = 0
        var indexByID: [UUID: Int] = [:]
        for item in stack.items {
            if item.contentType != .voiceNote {
                nonVoiceIndex += 1
                indexByID[item.id] = nonVoiceIndex
            }
        }

        // Convert time offsets to character positions proportionally.
        // This works for all engines: Native streams text continuously so the
        // proportion is accurate, while Parakeet delivers text in chunks so
        // time-based positioning distributes chips correctly.
        let totalElapsed = elapsed ?? recordingStartTime.map { Date().timeIntervalSince($0) } ?? 1
        let textLength = text.count

        var markers: [(charOffset: Int, refText: String)] = []
        for ref in refs {
            if let idx = indexByID[ref.itemID] {
                let charOffset: Int
                if totalElapsed > 0 && textLength > 0 {
                    charOffset = min(Int((ref.timeOffset / totalElapsed) * Double(textLength)), textLength)
                } else {
                    charOffset = textLength
                }
                markers.append((charOffset, " [ref:\(idx)]"))
            }
        }

        guard !markers.isEmpty else { return text }

        // Sort by offset descending so insertions don't shift earlier positions
        markers.sort { $0.charOffset > $1.charOffset }

        var result = text
        for marker in markers {
            let clampedOffset = min(marker.charOffset, result.count)
            let insertionOffset = snapToWordBoundary(in: result, near: clampedOffset)
            let insertionIndex = result.index(result.startIndex, offsetBy: insertionOffset)
            result.insert(contentsOf: marker.refText, at: insertionIndex)
        }
        return result
    }

    /// Snap a character offset to the nearest word boundary, preferring the end of the current word.
    private func snapToWordBoundary(in text: String, near offset: Int) -> Int {
        guard !text.isEmpty, offset > 0, offset < text.count else { return offset }

        let index = text.index(text.startIndex, offsetBy: offset)

        // If we're already at a space, we're at a boundary
        if text[index] == " " { return offset }

        // Scan forward to find the end of the current word
        var end = index
        while end < text.endIndex, text[end] != " " {
            end = text.index(after: end)
        }
        return text.distance(from: text.startIndex, to: end)
    }

    /// Add an item to the stack, record a ref marker if recording, and flash the badge.
    func addItem(_ item: ClipboardItem) {
        insertIntoStack(item)
        notifyItemAdded()
        recordInHistory(item)
    }

    /// The stack's half of `addItem`: what the popover shows change. (Also
    /// driven by the DEBUG test hooks, which leave the capture history alone.)
    func insertIntoStack(_ item: ClipboardItem) {
        renumberRefsForImpendingEviction()
        let wasEmpty = displayTranscription.isEmpty && !stack.hasNonVoiceItems
        if wasEmpty {
            withAnimation(.easeInOut(duration: 0.25)) {
                stack.add(item)
            }
        } else {
            stack.add(item)
        }
        recordRefMarker(for: item.id)
    }

    /// Adding to a full stack silently evicts the oldest item; markers already
    /// frozen into transcripts would keep its number and point at the wrong
    /// item. Strip and renumber for the evicted item the way removeRef does.
    private func renumberRefsForImpendingEviction() {
        guard stack.isAtLimit, let evicted = stack.items.first else { return }
        pendingRefs.removeAll { $0.itemID == evicted.id }
        guard evicted.contentType != .voiceNote else { return }
        let nonVoiceItems = stack.items.filter { $0.contentType != .voiceNote }
        guard let index = nonVoiceItems.firstIndex(where: { $0.id == evicted.id }) else { return }
        let refIndex = index + 1
        frozenTranscription = stripAndRenumberRef(in: frozenTranscription, removedIndex: refIndex)
        for item in stack.items where item.contentType == .voiceNote {
            if let text = item.textContent {
                stack.update(id: item.id, textContent: stripAndRenumberRef(in: text, removedIndex: refIndex))
            }
        }
        if voiceManager.isRecording {
            rebuildDisplayTranscription()
        } else if !displayTranscription.isEmpty {
            displayTranscription = frozenTranscription
        }
    }

    /// Append a capture to the rolling history (newest first, capped at 20).
    private func recordInHistory(_ item: ClipboardItem) {
        let trimmed = item.textContent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview: String
        if let trimmed, !trimmed.isEmpty {
            let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
            preview = String(firstLine.prefix(100))
        } else if let path = item.imagePath {
            preview = "Image — \((path as NSString).lastPathComponent)"
        } else {
            return
        }
        let entry = CaptureHistoryEntry(
            contentType: item.contentType,
            preview: preview,
            textContent: item.textContent,
            imagePath: item.imagePath.flatMap(Self.stabilizeImageForHistory),
            timestamp: item.timestamp,
            sourceAppName: item.contentType == .voiceNote ? lastExternalApp?.localizedName : nil
        )
        captureHistory.insert(entry, at: 0)
        if captureHistory.count > 20 {
            captureHistory.removeLast(captureHistory.count - 20)
        }
        pruneHistoryImages()
    }

    private static let historyImagesDirectory = AppSupport.current
        .appendingPathComponent("history-images", isDirectory: true)

    /// History persists across reboots, but captured images live in the temp
    /// directory that macOS purges. Copy the file somewhere as durable as the
    /// history that references it.
    private static func stabilizeImageForHistory(_ path: String) -> String? {
        let source = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        try? FileManager.default.createDirectory(at: historyImagesDirectory, withIntermediateDirectories: true)
        let destination = historyImagesDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension.isEmpty ? "png" : source.pathExtension)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            return destination.path
        } catch {
            NSLog("recordInHistory: could not stabilize image %@: %@", path, error.localizedDescription)
            return path
        }
    }

    /// Delete stabilized images no history entry references any more.
    private func pruneHistoryImages() {
        let referenced = Set(captureHistory.compactMap(\.imagePath) + outputHistory.compactMap(\.imagePath))
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: Self.historyImagesDirectory, includingPropertiesForKeys: nil
        )) ?? []
        for url in contents where !referenced.contains(url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Append a composed prompt to the output history (newest first, capped
    /// at 20). Copying the same prompt twice keeps one entry.
    private func recordOutputInHistory(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, outputHistory.first?.textContent != prompt else { return }
        // Prefer the first content line over structural markup (<context>, ## …)
        // so the preview reads as what was said, not how it was wrapped.
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let previewLine = lines.first { !$0.isEmpty && !$0.hasPrefix("<") && !$0.hasPrefix("#") }
            ?? lines.first ?? trimmed
        let entry = CaptureHistoryEntry(
            contentType: .text,
            preview: String(previewLine.prefix(100)),
            textContent: prompt,
            imagePath: nil,
            timestamp: Date(),
            sourceAppName: lastExternalApp?.localizedName
        )
        outputHistory.insert(entry, at: 0)
        if outputHistory.count > 20 {
            outputHistory.removeLast(outputHistory.count - 20)
        }
    }

    /// Erase one of the rolling history lists (and any images only it kept).
    func clearHistory(outputs: Bool) {
        if outputs {
            outputHistory.removeAll()
        } else {
            captureHistory.removeAll()
        }
        pruneHistoryImages()
    }

    /// Copy a history entry back to the clipboard. Returns false — leaving the
    /// clipboard untouched — when the entry has nothing copyable left (for
    /// example an image file that no longer exists).
    @discardableResult
    func copyHistoryEntry(_ entry: CaptureHistoryEntry) -> Bool {
        // Resolve what would be written before clearing anything.
        let image = entry.imagePath.flatMap { NSImage(contentsOfFile: $0) }
        let text = entry.textContent
        guard image != nil || (text?.isEmpty == false) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let image {
            pasteboard.writeObjects([image])
        } else if let text {
            pasteboard.setString(text, forType: .string)
        }
        // Skip the monitor's next poll so the copy doesn't re-capture itself
        lastWrittenChangeCount = pasteboard.changeCount
        return true
    }

#if DEBUG
    /// Phase-0 debug hook: fabricate an annotation item from a generated test PNG
    /// to verify the annotation flows through the stack, prompt, and MCP bridge
    /// without any capture/overlay code.
    func debugAddTestAnnotation() {
        let size = NSSize(width: 200, height: 120)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.systemOrange.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor.white.set()
        let path = NSBezierPath(ovalIn: NSRect(x: 20, y: 20, width: 160, height: 80))
        path.lineWidth = 6
        path.stroke()
        image.unlockFocus()

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(UUID().uuidString + ".png")
        guard (try? png.write(to: url)) != nil else { return }

        addItem(ClipboardItem(
            contentType: .annotation,
            textContent: AnnotationShape.circle.intentLabel,
            imagePath: url.path
        ))
    }

    /// Phase-1 debug hook: capture the real main screen and crop a fixed
    /// centered rect, exercising ScreenCaptureKit + the crop/save + coordinate
    /// math. Triggers the TCC prompt on first use.
    func debugCaptureScreenAnnotation() {
        let service = ScreenCaptureService()
        guard service.requestPermission() else {
            debugAddTestAnnotation() // fall back so the rest of the path is still testable
            return
        }
        guard let screen = NSScreen.main else { return }
        // A 400x300pt rect centered on screen, expressed in panel/screen-local points.
        let w: CGFloat = 400, h: CGFloat = 300
        let rectInPanel = CGRect(
            x: (screen.frame.width - w) / 2,
            y: (screen.frame.height - h) / 2,
            width: w, height: h
        )
        let pixelRect = ScreenCaptureService.toPixelRect(rectInPanel, screen: screen)
        Task {
            do {
                let full = try await service.captureFullScreen(of: screen)
                guard let path = service.cropAndSave(full, pixelRect: pixelRect) else { return }
                addItem(ClipboardItem(
                    contentType: .annotation,
                    textContent: AnnotationShape.circle.intentLabel,
                    imagePath: path
                ))
            } catch {
                NSLog("debugCaptureScreenAnnotation failed: \(error)")
            }
        }
    }
#endif

    func notifyItemAdded() {
        itemJustAdded = true
        Task {
            try? await Task.sleep(for: .seconds(2.0))
            itemJustAdded = false
        }
    }

    /// Append a finished session's text to the accumulated transcription and
    /// refresh the display without triggering delivery — used when the session
    /// finalized after a newer one already took over.
    private func appendToFrozenTranscription(_ markedText: String) {
        if frozenTranscription.isEmpty {
            frozenTranscription = markedText
        } else {
            frozenTranscription += " " + markedText
        }
        if voiceManager.isRecording {
            rebuildDisplayTranscription()   // splice live partial after the frozen text
        } else {
            displayTranscription = frozenTranscription
        }
    }

    /// Freeze the completed session text into the accumulated transcription.
    private func freezeCurrentSession(_ markedText: String) {
        appendToFrozenTranscription(markedText)
        displayTranscription = frozenTranscription

        // Auto-copy after dictation
        if autoCopy {
            copyPromptToClipboard()
        }

        if autoCopy && autoPasteAfterCopy {
            if AXIsProcessTrusted() {
                autoPasteToFocusedInput()
            } else {
                // Surface the missing permission instead of skipping silently —
                // the settings banner explains why nothing pasted.
                accessibilityNotGranted = true
            }
        }
    }

    /// Insert text by replacing the focused element's selection via the
    /// Accessibility API — superwhisper's primary technique. No clipboard or
    /// keystroke involved. Returns false when the focused element rejects
    /// AXSelectedText writes (some Electron apps and web views).
    private static func insertTextViaAccessibility(_ text: String) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return false
        }
        let element = focused as! AXUIElement
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            return false
        }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    /// Owning process of the system-wide focused UI element, or nil when there
    /// is no readable focused element.
    private static func focusedElementPID() -> pid_t? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(focused as! AXUIElement, &pid) == .success else { return nil }
        return pid
    }

    /// Hand focus back to the previously focused app, then insert the clipboard
    /// text into its focused input — direct AX insertion first, ⌘V fallback.
    private func autoPasteToFocusedInput() {
        // Re-activate the last external app explicitly — `deactivate()` alone
        // doesn't restore focus when recording was stopped from the popover or
        // Relay was activated by a Siri/URL command.
        if let target = lastExternalApp, !target.isTerminated {
            target.activate()
        } else {
            NSApp.deactivate()
        }
        Task { [weak self] in
            // Wait for focus to return to the previous app
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            // Make sure the pasteboard server has published our write before
            // any synthesized ⌘V can fire — pasting stale contents otherwise.
            if let target = self.lastWrittenChangeCount {
                await PasteboardHelper.waitForCommit(target: target)
            }
            // Secure input (a password field, or an app holding the secure
            // input session) silently swallows both the AX write and a
            // synthesized ⌘V — skip and leave the prompt on the clipboard.
            if IsSecureEventInputEnabled() {
                self.preWriteSnapshot = nil
                NSLog("autoPaste: skipped — secure input is active")
                return
            }
            let verdict = AutoPasteGuard.decide(focusedElementPID: Self.focusedElementPID(), ownPID: getpid())
            guard verdict == .proceed else {
                // Leave the prompt on the clipboard so the user can ⌘V manually, and
                // drop the pre-write snapshot so a later restore can't clobber it.
                self.preWriteSnapshot = nil
                NSLog("autoPaste: skipped (%@) — focused element is not an external app", String(describing: verdict))
                return
            }
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            if text.isEmpty || !Self.insertTextViaAccessibility(text) {
                self.simulatePaste()
            }
            if !text.isEmpty {
                CorrectionLearner.shared.observePaste(text: text)
            }
            // Holding ⇧ when the paste lands submits it (opt-in): give the
            // target a beat to process the insertion, then press Return.
            // CGEventSource, not NSEvent.modifierFlags — the latter is derived
            // from the app's own event stream, which is stale while Relay is a
            // backgrounded menu bar app.
            if self.sendAfterPasteWithShift,
               CGEventSource.flagsState(.combinedSessionState).contains(.maskShift) {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self.simulateReturn()
            }
            self.restoreClipboardIfRequested()
        }
    }

    /// Put the pre-dictation clipboard back after the paste has landed —
    /// but only if the pasteboard still carries our session marker. If the
    /// user copied something new while the paste was in flight, theirs wins.
    private func restoreClipboardIfRequested() {
        guard restoreClipboardAfterPaste, let snapshot = preWriteSnapshot else { return }
        preWriteSnapshot = nil
        let sessionID = pasteSessionID
        Task { [weak self] in
            // Give slower apps a window to read the pasted text before we
            // swap the previous contents back in.
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            guard PasteboardHelper.carriesSession(sessionID) else { return }
            // Skip the monitor's next poll so the restore isn't re-captured.
            self.lastWrittenChangeCount = PasteboardHelper.restore(snapshot)
        }
    }

    private nonisolated func simulateReturn() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: false)
        // Clear flags so the physically held ⇧ doesn't turn this into
        // Shift+Return — a newline instead of a send in most chat inputs.
        keyDown?.flags = []
        keyUp?.flags = []
        keyDown?.post(tap: .cgSessionEventTap)
        keyUp?.post(tap: .cgSessionEventTap)
    }

    /// Capture the window under the cursor when the live transcript gains a
    /// spoken cue ("look at this"). The capture lands as a ref at the moment
    /// it's taken, right after the cue in the transcript.
    private func captureOnNewSpokenCue() {
        guard voiceManager.isRecording, captureOnSpokenCue, annotationEnabled else { return }
        let full = voiceManager.partialTranscription
        let session = full.count > transcriptionTrimOffset ? String(full.dropFirst(transcriptionTrimOffset)) : ""
        // Several cues in one partial still describe the same cursor position,
        // so they get one capture between them.
        guard spokenCaptureCue.newCues(in: session) > 0,
              annotationManager?.isSessionActive != true else { return }
        annotationManager?.snapshotWindow(
            at: NSEvent.mouseLocation,
            label: "User pointed here while saying \"look\" — the ring marks the cursor."
        )
    }

    /// Install or remove the global click monitor to match the setting and
    /// recording state.
    private func updateClickCaptureMonitor() {
        let wanted = captureOnClick && annotationEnabled && voiceManager.isRecording
        if wanted, clickCaptureMonitor == nil {
            lastClickCapture = nil
            clickCaptureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                // Read the location now: by the time the capture runs the
                // pointer may have moved on.
                let location = NSEvent.mouseLocation
                MainActor.assumeIsolated { self?.captureClick(at: location) }
            }
        } else if !wanted, let monitor = clickCaptureMonitor {
            NSEvent.removeMonitor(monitor)
            clickCaptureMonitor = nil
        }
    }

    private func captureClick(at location: CGPoint) {
        guard voiceManager.isRecording, annotationManager?.isSessionActive != true else { return }
        let now = Date()
        if let last = lastClickCapture, now.timeIntervalSince(last) < clickCaptureMinInterval { return }
        lastClickCapture = now
        annotationManager?.snapshotWindow(
            at: location,
            label: "User clicked here while dictating — the ring marks the click."
        )
    }

    /// Record a reference marker for a clipboard item captured during dictation.
    func recordRefMarker(for itemID: UUID) {
        guard voiceManager.isRecording else { return }
        let elapsed = recordingStartTime.map { Date().timeIntervalSince($0) } ?? 0
        pendingRefs.append(PendingRef(itemID: itemID, timeOffset: elapsed))
        rebuildDisplayTranscription()
    }

    /// Rebuild `displayTranscription` by splicing pending ref markers into live partial text.
    private func rebuildDisplayTranscription() {
        guard voiceManager.isRecording else { return }
        let full = voiceManager.partialTranscription
        let trimmed = full.count > transcriptionTrimOffset
            ? String(full.dropFirst(transcriptionTrimOffset)).trimmingCharacters(in: .whitespaces)
            : ""
        var currentSession = insertRefMarkers(into: trimmed, refs: pendingRefs)
        if resolveSelfCorrections {
            currentSession = liveCorrectionAnimator.process(currentSession)
        }
        let newText = frozenTranscription.isEmpty
            ? currentSession
            : frozenTranscription + " " + currentSession
        showLiveTranscription(newText)
    }

    /// Shows the live transcription as it streams in: what the popover draws
    /// while recording. (Also driven by the DEBUG test hooks, which simulate a
    /// session without the microphone.)
    func showLiveTranscription(_ newText: String) {
        // Animate the structural transition when content first appears,
        // so the popover height grows smoothly instead of snapping.
        let wasEmpty = displayTranscription.isEmpty
        if wasEmpty && !newText.isEmpty {
            withAnimation(.easeInOut(duration: 0.25)) {
                displayTranscription = newText
            }
        } else {
            displayTranscription = newText
        }
    }

    /// Remove a ref by its 1-based index: strip the marker from transcription text,
    /// remove the stack item, and renumber remaining refs.
    func removeRef(_ refIndex: Int) {
        let nonVoiceItems = stack.items.filter { $0.contentType != .voiceNote }
        guard refIndex >= 1, refIndex <= nonVoiceItems.count else { return }
        let itemToRemove = nonVoiceItems[refIndex - 1]
        // Removing the last of the page's content takes it away on the curve the page's own
        // content transition uses (MenuBarPopover's `.animation(_:value: hasContent)`, the same
        // ease Clear Stack and the first capture use). On the chips' spring the page shrank
        // faster than the scroll view inside it, which overflowed and was centred: the header and
        // pill rode up 24pt out of the top and back.
        let emptiesPage = nonVoiceItems.count == 1
            && stripAndRenumberRef(in: displayTranscription, removedIndex: refIndex).trimmingCharacters(in: .whitespaces).isEmpty

        withAnimation(emptiesPage ? .easeInOut(duration: 0.25) : .snappy(duration: 0.25)) {
            stack.remove(id: itemToRemove.id)

            // Remove from pending refs if still recording
            pendingRefs.removeAll { $0.itemID == itemToRemove.id }

            // Strip the [ref:N] marker and renumber higher refs
            frozenTranscription = stripAndRenumberRef(in: frozenTranscription, removedIndex: refIndex)
            // Also update voice note textContent that contains ref markers
            for item in stack.items where item.contentType == .voiceNote {
                if let text = item.textContent {
                    stack.update(id: item.id, textContent: stripAndRenumberRef(in: text, removedIndex: refIndex))
                }
            }

            // Rebuild display: if recording, include live session; otherwise use frozen text
            if voiceManager.isRecording {
                rebuildDisplayTranscription()
            } else {
                displayTranscription = frozenTranscription
            }
        }
    }

    /// Remove `[ref:N]` for the given index and decrement all higher ref numbers.
    private func stripAndRenumberRef(in text: String, removedIndex: Int) -> String {
        // Single-pass replacement: match any [ref:N], remove if N == removedIndex, decrement if N > removedIndex
        let pattern = /\ ?\[ref:(\d+)\]/
        var result = ""
        var remaining = text[...]

        while let match = remaining.firstMatch(of: pattern) {
            // Append text before the match
            result += remaining[remaining.startIndex..<match.range.lowerBound]

            if let n = Int(match.output.1) {
                if n == removedIndex {
                    // Strip this ref entirely
                } else if n > removedIndex {
                    result += " [ref:\(n - 1)]"
                } else {
                    result += String(remaining[match.range])
                }
            }

            remaining = remaining[match.range.upperBound...]
        }
        // Append any remaining text
        result += remaining
        return result
    }

    func clearAll() {
        dictationGeneration += 1
        stack.clear()
        frozenTranscription = ""
        displayTranscription = ""
        pendingRefs = []
        // Trim-offset changes shift token positions, invalidating run keys.
        liveCorrectionAnimator.reset()

        // If recording, add a fresh placeholder and skip already-transcribed text
        if voiceManager.isRecording {
            transcriptionTrimOffset = voiceManager.partialTranscription.count
            spokenCaptureCue.reset()
            let placeholder = ClipboardItem(contentType: .voiceNote, textContent: "")
            activeVoiceNoteID = placeholder.id
            stack.add(placeholder)
        } else {
            activeVoiceNoteID = nil
        }
    }

    func copyPromptToClipboard() {
        // If recording, snapshot the live transcription into the voice note
        // so the composer includes the in-progress text.
        if voiceManager.isRecording, let id = activeVoiceNoteID {
            let full = voiceManager.partialTranscription
            let trimmed = full.count > transcriptionTrimOffset
                ? String(full.dropFirst(transcriptionTrimOffset)).trimmingCharacters(in: .whitespaces)
                : ""
            let markedText = insertRefMarkers(into: trimmed, refs: pendingRefs)
            stack.update(id: id, textContent: markedText)
        }

        // If the only meaningful items are voice notes (no context chips), just copy the raw text
        let nonEmptyVoiceNotes = stack.items.filter {
            $0.contentType == .voiceNote && !($0.textContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasNonVoiceItems = stack.items.contains { $0.contentType != .voiceNote }
        let onlyVoiceNotes = !nonEmptyVoiceNotes.isEmpty && !hasNonVoiceItems
        let prompt = onlyVoiceNotes
            ? nonEmptyVoiceNotes.compactMap(\.textContent).joined(separator: " ")
            : PromptComposer.compose(items: stack.items, format: promptFormat, voiceNotePosition: voiceNotePosition)
        writeToClipboard(prompt)
        recordOutputInHistory(prompt)
        showCopied()
    }

    /// What the popover does once a prompt is copied: the Copied! flash, then
    /// closing and clearing as set. (Also driven by the DEBUG test hooks, which
    /// leave the clipboard and the output history alone.)
    func showCopied(closePopover closePopoverOnCopy: Bool? = nil, clearStack clearStackOnCopy: Bool? = nil) {
        let closePopoverOnCopy = closePopoverOnCopy ?? self.closePopoverOnCopy
        let clearStackOnCopy = clearStackOnCopy ?? self.clearStackOnCopy
        flashCopiedConfirmation()

        if closePopoverOnCopy {
            // Delay past the Copied flash (and the 400ms clear-on-copy collapse)
            // so the popover doesn't vanish mid-animation.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, self.closePopoverOnCopy else { return }
                self.popoverCloseRequests.send()
            }
        }

        if clearStackOnCopy {
            // Delay the clear so the Copied banner can fully appear before content collapses.
            // This prevents the banner, divider, and transcription from overlapping mid-animation.
            clearAfterCopyTask?.cancel()
            let idsAtCopy = Set(stack.items.map(\.id))
            clearAfterCopyTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                // A capture that landed during the delay was never part of
                // what was copied — clear only what existed at copy time.
                let newItems = self.stack.items.filter { !idsAtCopy.contains($0.id) && $0.contentType != .voiceNote }
                withAnimation(.easeInOut(duration: 0.25)) {
                    self.clearAll()
                    for item in newItems {
                        self.stack.add(item)
                    }
                }
            }
        }
    }
}

#if DEBUG
// MARK: - Test hooks

/// Drives the popover's height changes from outside the app, for the live checks in RelayTests
/// (relay-dev-panel-resize-check.swift): a simulated dictation streaming in, chips added and
/// removed, the Copied! step. Each goes through the same state the real path sets,
/// without the microphone, the clipboard or the capture and output histories. Debug builds only.
///
/// A distributed notification named `AppState.testHookNotification`, the command as its object
/// (a sandboxed app receives no user info):
///   `save` / `restore`  the stack and transcription, put back exactly, unanimated
///   `clear`             an empty stack, unanimated
///   `seed-voice-note:<text>`  a stack of one dictation, unanimated
///   `record-start` / `record-stop`  the recording state as the UI sees it (`isRecording`)
///   `record-word:<w>`   one more word of the live transcription, as a partial result shows it
///   `add-chip`          a text capture added to the stack, as `addItem` adds it
///   `remove-chip`       the last chip removed, as its remove button does
///   `copied` / `copied-clear`  what Copy Prompt shows once copied, staying open (and clearing)
///   `settings:<page>[/<Subpage>]`  the Settings window on that page, as a `SettingsLink` names it,
///                       opened behind everything with Relay left in the background (and from
///                       then on, until Relay quits)
///   `appearance:light|dark|system`  Relay's appearance, to look at its windows in each
///   `settings-overscroll`  a trackpad's two swipes over the open Settings page, pulling it down
///                       past its top and pushing it up, answered on `testHookReplyNotification`
///                       as `overscroll:<pull> <push>`, the furthest the page moved each way
///                       (relay-dev-settings-window-check.swift)
///   `settings-frame`    answered on `testHookReplyNotification` as `frame:<rect>`, the frame the
///                       Settings window last opened at, before anything else (a window manager)
///                       moved it
extension AppState {
    static let testHookNotification = Notification.Name("com.msllrs.relay.dev.test-hook")
    static let testHookReplyNotification = Notification.Name("com.msllrs.relay.dev.test-hook-reply")

    private struct TestHookSnapshot {
        var items: [ClipboardItem]
        var frozen: String
        var display: String
    }

    private static var testHookSnapshot: TestHookSnapshot?
    private static var testHookPartial = ""

    fileprivate func installTestHooks() {
        DistributedNotificationCenter.default().addObserver(
            forName: Self.testHookNotification, object: nil, queue: .main
        ) { [weak self] note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.runTestHook(command) }
        }
    }

    private func runTestHook(_ command: String) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        switch command {
        case "save":
            Self.testHookSnapshot = TestHookSnapshot(items: stack.items, frozen: frozenTranscription, display: displayTranscription)
        case "restore":
            guard let saved = Self.testHookSnapshot else { return }
            withTransaction(transaction) {
                isRecording = voiceManager.isRecording
                showCopiedConfirmation = false
                stack.items = saved.items
                frozenTranscription = saved.frozen
                displayTranscription = saved.display
            }
        case "clear":
            withTransaction(transaction) { clearAll() }
        case let note where note.hasPrefix("seed-voice-note:"):
            let text = String(note.dropFirst(16))
            withTransaction(transaction) {
                clearAll()
                stack.add(ClipboardItem(contentType: .voiceNote, textContent: text))
                frozenTranscription = text
                displayTranscription = text
            }
        case "record-start":
            Self.testHookPartial = ""
            isRecording = true
        case "record-stop":
            isRecording = voiceManager.isRecording
        case let word where word.hasPrefix("record-word:"):
            let partial = Self.testHookPartial.isEmpty ? String(word.dropFirst(12)) : Self.testHookPartial + " " + word.dropFirst(12)
            Self.testHookPartial = partial
            showLiveTranscription(frozenTranscription.isEmpty ? partial : frozenTranscription + " " + partial)
        case "add-chip":
            insertIntoStack(ClipboardItem(contentType: .text, textContent: "Relay test hook capture \(stack.count + 1)"))
        case "remove-chip":
            let chips = stack.items.filter { $0.contentType != .voiceNote }.count
            if chips > 0 { removeRef(chips) }
        case "copied":
            showCopied(closePopover: false, clearStack: false)
        case "copied-clear":
            showCopied(closePopover: false, clearStack: true)
        case let link where link.hasPrefix("settings:"):
            guard let url = URL(string: "\(SettingsLink.scheme)://" + link.dropFirst(9)),
                  let target = SettingsLink.target(url) else { return }
            SettingsWindowController.opensQuietly = true
            openSettings(target.page, target.subpage.map { [$0] } ?? [])
        case "settings-overscroll":
            Task { @MainActor in
                let reply = await Self.overscrollSettingsPage()
                DistributedNotificationCenter.default().postNotificationName(
                    Self.testHookReplyNotification, object: reply, userInfo: nil, deliverImmediately: true)
            }
        case "settings-frame":
            let window = NSApp.windows.lazy.compactMap { $0 as? SettingsWindow }.first
            DistributedNotificationCenter.default().postNotificationName(
                Self.testHookReplyNotification, object: "frame:" + NSStringFromRect(window?.openedFrame ?? .zero),
                userInfo: nil, deliverImmediately: true)
        case let appearance where appearance.hasPrefix("appearance:"):
            switch appearance.dropFirst(11) {
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            default: NSApp.appearance = nil
            }
        default:
            NSLog("Unknown test hook: %@", command)
        }
    }

    /// Two trackpad swipes over the open Settings page's scroll view, sent to it as the window
    /// would, each with the phases a trackpad gives: one pulling the page down past its top, one
    /// pushing it up. Answers the furthest its clip view's origin went each way (negative is past
    /// the top), then puts the page back at its top.
    private static func overscrollSettingsPage() async -> String {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = NSApp.windows.first(where: { $0 is SettingsWindow && $0.isVisible }),
              let content = window.contentView,
              let page = views(in: content).compactMap({ $0 as? NSScrollView })
                .max(by: { $0.frame.height < $1.frame.height })
        else { return "overscroll:none" }
        func swipe(_ step: Int32) async -> [CGFloat] {
            func send(_ delta: Int32, _ phase: CGScrollPhase) {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                if let event = NSEvent(cgEvent: event) { page.scrollWheel(with: event) }
            }
            var seen: [CGFloat] = []
            send(0, .began)
            for _ in 0..<10 {
                send(step, .changed)
                try? await Task.sleep(for: .milliseconds(16))
                seen.append(page.contentView.bounds.minY)
            }
            send(0, .ended)
            try? await Task.sleep(for: .seconds(1))
            return seen
        }
        let pull = await swipe(30).min() ?? 0
        let push = await swipe(-30).max() ?? 0
        page.contentView.scroll(to: .zero)
        page.reflectScrolledClipView(page.contentView)
        return "overscroll:\(pull) \(push)"
    }
}
#endif
