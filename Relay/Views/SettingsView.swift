import SwiftUI

// MARK: - Pages

/// The rows of one of Settings' pages, or of a page inside one, as a grouped form on the window's
/// glass (Lilt's `SettingsPageContent`, Lilt/Views/SettingsView.swift). Every row reads and writes
/// the same AppState property, and so the same UserDefaults key, as the popover's settings did.
struct SettingsPageContent: View {
    let page: SettingsPage
    var subpage: SettingsSubpage? = nil
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            if let subpage {
                switch subpage {
                case .audio: AudioSettings(voiceManager: appState.voiceManager)
                case .annotation: AnnotationSettings()
                }
            } else {
                switch page {
                case .general: GeneralSettings()
                case .recording: RecordingSettings(voiceManager: appState.voiceManager)
                case .afterDictation: AfterDictationSettings()
                case .prompt: PromptSettings()
                case .capture: CaptureSettings()
                case .dictionary: DictionarySettings()
                case .history: HistorySettings()
                case .shortcuts: ShortcutSettings()
                case .integrations: IntegrationSettings()
                case .about: AboutSettings(updaterManager: appState.updaterManager)
                }
            }
        }
        .formStyle(SettingsFormStyle())
        .buttonStyle(SettingsButtonStyle())
    }
}

/// Relay itself: whether it opens at login, where it shows, and what its menu bar item does.
private struct GeneralSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Section {
            Toggle("Launch at login", isOn: $appState.launchAtLogin)
            Toggle("Show in Dock", isOn: $appState.showInDock)
        } footer: {
            // Only when macOS turned the change down: the switch has gone back to what it was.
            if let message = appState.launchAtLoginErrorMessage {
                Text("Couldn't update the login item: \(message)")
            }
        }
        SettingsSection("Menu Bar") {
            Toggle(isOn: $appState.startRecordingOnMenubarClick) {
                SettingsLabel("Start recording on menu bar click", info: "A click on Relay's menu bar icon starts or stops a recording. Right-click it to open the panel.")
            }
            Toggle(isOn: $appState.pinPopover) {
                SettingsLabel("Keep popover pinned", info: "The panel stays open when you click somewhere else. Press Esc or click the pin to close it.")
            }
        }
    }
}

/// How a recording starts and stops, and what shows while it runs; the microphone and engine
/// further in, on Audio.
private struct RecordingSettings: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var voiceManager: VoiceManager

    var body: some View {
        Section {
            Toggle(isOn: $appState.pushToTalk) {
                SettingsLabel("Push-to-talk", info: "Hold the dictation shortcut while you speak; letting go stops the recording.")
            }
            Toggle(isOn: $appState.autoStopOnSilence.disclosing) {
                SettingsLabel("Auto-stop after silence", info: "Ends the recording once you've stopped talking for a moment. Push-to-talk recordings end when you let go instead.")
            }
            if appState.autoStopOnSilence {
                SettingsSelect("Stop after", selection: $appState.autoStopSilenceDuration, choices: [1.5, 3.0, 5.0, 10.0]) { seconds in
                    seconds.formatted(.number.precision(.fractionLength(0...1))) + "s"
                }
            }
        }
        Section {
            Toggle("Show recording overlay", isOn: $appState.showRecordingOverlay.disclosing)
            if appState.showRecordingOverlay {
                SettingsSelect(
                    "Position",
                    info: "Next to Text puts the overlay by the text cursor in the app you're typing in, or by its window when the app doesn't say. Relay reads only where the cursor is on screen, never your text.",
                    selection: $appState.recordingOverlayPosition,
                    choices: RecordingOverlayPosition.allCases,
                    title: \.label
                )
            }
        }
        Section {
            Toggle("Play start and stop sounds", isOn: $appState.recordingSounds.disclosing)
            if appState.recordingSounds {
                SettingsSelect("Sound", selection: $appState.recordingSoundTheme, choices: RecordingSoundTheme.allCases, title: \.label)
            }
        }
        Section {
            SettingsSubpageLink(subpage: .audio, value: voiceManager.selectedEngineType.label)
        }
    }
}

/// Recording ▸ Audio: the speech engine and its model, the microphone, and what Relay does to the
/// Mac's audio while it records.
private struct AudioSettings: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var voiceManager: VoiceManager

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: SettingsStyle.Space.sm) {
                    if let reason = voiceManager.currentEngineUnavailableReason {
                        EngineUnavailableReadout(reason: reason, help: unavailableHelp)
                    } else if voiceManager.currentEngineNeedsDownload || voiceManager.isDownloading || voiceManager.downloadComplete {
                        EngineDownloadReadout(voiceManager: voiceManager)
                        EngineDownloadButton(voiceManager: voiceManager)
                    } else if appState.isDemo {
                        EngineDownloadButton(voiceManager: voiceManager, demo: true)
                    }
                    SettingsSelectMenu(name: "Engine", selection: $voiceManager.selectedEngineType, title: \.label) {
                        ForEach(SpeechEngineType.availableCases) { engine in
                            Text(engine.label).tag(engine)
                        }
                    }
                    // Not while a recording is using it.
                    .disabled(voiceManager.isRecording)
                }
            } label: {
                SettingsLabel("Engine", speaksTitle: false)
                    .settingsDimmed(voiceManager.isRecording)
            }
            SettingsSelect("Input", selection: $appState.selectedInputDeviceID, title: inputName) {
                Text("System Default").tag(UInt32(0))
                ForEach(appState.availableInputDevices) { device in
                    Text(device.name).tag(device.id)
                }
            }
            // Only for an input that can do it (AirPods Pro 2 and later, AirPods 4): elsewhere
            // there's nothing to switch.
            if appState.stereoHFPHeadsetName != nil {
                Toggle(isOn: $appState.keepAirPodsInStereo) {
                    SettingsLabel("Keep AirPods in stereo", info: "While Relay records from your AirPods, your audio stays in full stereo instead of dropping to muffled call mode, and goes back to normal shortly after. If something's already playing when you start, it's a lighter 24 kHz stereo. A squeeze on the stem mutes the mic while it's on.")
                }
            }
        }
        Section {
            Toggle(isOn: $appState.warmCapturePreRoll) {
                SettingsLabel("Instant start", info: "Keeps the mic armed while idle, so recordings include the half-second before you press the shortcut and first words never get clipped. macOS shows the mic indicator the whole time.")
            }
            Toggle(isOn: $appState.maxMicOnRecord) {
                SettingsLabel("Raise mic volume while recording", info: "Turns the input volume up to full while recording, then puts your level back.")
            }
            Toggle(isOn: $appState.duckAudioOnRecord) {
                SettingsLabel("Duck system audio while recording", info: "Lowers the output volume while recording so playback doesn't bleed into the mic, then restores it.")
            }
        }
    }

    private func inputName(_ id: UInt32) -> String {
        appState.availableInputDevices.first { $0.id == id }?.name ?? "System Default"
    }

    /// What to do about it, on hover: only Cohere on Metal can be unavailable, until its export
    /// is hosted.
    private var unavailableHelp: String? {
        voiceManager.selectedEngineType == .cohereMetal ? CohereMetalModelStoreError.notInstalled.localizedDescription : nil
    }
}

/// What happens to the prompt once a dictation ends: copied, pasted where you were typing, and
/// what's cleared after.
private struct AfterDictationSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        // Copying, and pasting the copy, on one card: the paste rows go with the copy.
        Section {
            Toggle("Auto-copy the prompt", isOn: $appState.autoCopy.disclosing)
            if appState.autoCopy {
                Toggle("Auto-paste into the focused field", isOn: $appState.autoPasteAfterCopy.disclosing)
                if appState.autoPasteAfterCopy {
                    Toggle(isOn: $appState.sendAfterPasteWithShift) {
                        SettingsLabel("Hold ⇧ to send after pasting", info: "Holding Shift as the paste lands also presses Return, so you can dictate straight into a chat and send it.")
                    }
                    Toggle(isOn: $appState.restoreClipboardAfterPaste) {
                        SettingsLabel("Restore the clipboard after pasting", info: "Puts back what was on the clipboard before the dictation once the paste lands. Anything you copy in the meantime wins.")
                    }
                }
            }
        } footer: {
            // Pasting needs Accessibility, as the shortcuts do.
            if appState.autoCopy, appState.autoPasteAfterCopy {
                AccessibilityBanner()
            }
        }
        Section {
            Toggle("Clear after copying", isOn: $appState.clearStackOnCopy)
            Toggle("Close popover after copying", isOn: $appState.closePopoverOnCopy)
        }
    }
}

/// How the prompt is put together from the dictation and what was captured with it.
private struct PromptSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Section {
            SettingsSelect("Format", selection: $appState.promptFormat, choices: PromptFormat.allCases, title: \.label)
            SettingsSelect("Voice note", selection: $appState.voiceNotePosition, choices: VoiceNotePosition.allCases, title: \.label)
        }
        Section {
            SettingsSelect(
                "Transcript",
                info: "Raw is word for word, Clean strips filler words, and Formatted also fixes capitalization and punctuation. AI Polish resolves self-corrections too, with Apple's on-device model; it needs Apple Intelligence.",
                selection: $appState.transcriptEnhancement,
                title: \.label
            ) {
                ForEach(TranscriptEnhancement.allCases) { level in
                    if level == .aiPolish && !FoundationModelsEnhancer.isAvailable {
                        // Visible but disabled beats hidden: the feature is discoverable and the
                        // label says what's missing.
                        Text("AI Polish (needs Apple Intelligence)")
                            .tag(level)
                            .selectionDisabled()
                    } else {
                        Text(level.label).tag(level)
                    }
                }
            }
            Toggle(isOn: $appState.resolveSelfCorrections) {
                SettingsLabel("Fix self-corrections", info: "Resolves spoken corrections, so \u{201C}padding 20 pixels, scratch that, 8 pixels\u{201D} becomes \u{201C}padding 8 pixels\u{201D}. It runs on your Mac, with Apple's on-device model where Apple Intelligence is on.")
            }
        }
    }
}

/// What's captured alongside a dictation; annotation further in.
private struct CaptureSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Section {
            Toggle(isOn: $appState.captureClipboardOnStart) {
                SettingsLabel("Capture clipboard on start", info: "Whatever is on the clipboard when a recording starts is added as a context item.")
            }
            Toggle("Add screenshots taken while recording", isOn: $appState.captureScreenshotsWhileRecording)
        } footer: {
            if appState.needsFilesPermission {
                SettingsPermissionBanner.files
            }
        }
        Section {
            SettingsSubpageLink(subpage: .annotation, value: appState.annotationEnabled ? "On" : "Off")
        }
    }
}

/// Capture ▸ Annotation: drawing on screen, and the captures it and a recording make.
private struct AnnotationSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Section {
            Toggle("Draw on screen to annotate", isOn: $appState.annotationEnabled.disclosing)
        } footer: {
            if appState.annotationEnabled {
                VStack(alignment: .leading, spacing: SettingsStyle.Space.sm) {
                    SettingsLink.text("Press the annotation shortcut, set in [Shortcuts](\(SettingsLink.url(.shortcuts))), and draw.")
                    if appState.needsScreenRecordingPermission {
                        SettingsPermissionBanner.screenRecording
                    }
                }
            }
        }
        if appState.annotationEnabled {
            Section {
                Toggle("Annotate while recording", isOn: $appState.annotateWhileRecording)
                SettingsSelect("Capture", selection: $appState.annotationCaptureScope, choices: CaptureScope.allCases, title: \.label)
                Toggle("Allow multiple annotations", isOn: $appState.annotationAllowMultiple)
            }
            SettingsSection("While Recording") {
                Toggle(isOn: $appState.captureOnSpokenCue) {
                    SettingsLabel("Capture when you say \u{201C}look at this\u{201D}", info: "Saying \u{201C}look at this\u{201D}, \u{201C}look at that\u{201D}, \u{201C}look here\u{201D} or \u{201C}check this out\u{201D} captures the window under the pointer, inline with your words.")
                }
                Toggle(isOn: $appState.captureOnClick) {
                    SettingsLabel("Capture on click", info: "Each click captures the window you clicked in, the click marked, inline with your words. Clicks within a second of each other share one capture.")
                }
            }
        }
    }
}

/// Words removed, replaced and boosted in every transcript.
private struct DictionarySettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        DictionaryEditor()
        Section {
            Toggle(isOn: $appState.learnFromCorrections) {
                SettingsLabel("Learn from corrections", info: "After an auto-paste, Relay checks the field once and adds words you've fixed twice to Boost. It all stays on your Mac.")
            }
        }
    }
}

/// What's been captured and copied lately, a click away from the clipboard again.
private struct HistorySettings: View {
    var body: some View {
        CaptureHistoryList()
    }
}

/// The global shortcuts: dictation's and annotation's.
private struct ShortcutSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Section {
            LabeledContent {
                ShortcutRecorderButton(name: "Dictate")
            } label: {
                SettingsLabel("Dictate", info: "Press a key combination, press and release one modifier key such as Right \u{2325}, or double-tap a modifier such as \u{2318}.", speaksTitle: false)
            }
            LabeledContent {
                ShortcutRecorderButton(
                    name: "Annotate",
                    initial: KeyboardShortcutModel.load(key: KeyboardShortcutModel.annotateDefaultsKey, fallback: .annotateDefault),
                    defaultShortcut: .annotateDefault,
                    onUpdate: { state, shortcut in state.hotkeyManager?.updateAnnotateShortcut(shortcut) },
                    conflictingShortcut: { KeyboardShortcutModel.load() },
                    allowsLoneModifier: false
                )
            } label: {
                SettingsLabel("Annotate", info: "Press a key combination, or double-tap a modifier key such as \u{2318}.", speaksTitle: false)
            }
            // The annotation shortcut does nothing while annotation is off.
            .disabled(!appState.annotationEnabled)
        } footer: {
            VStack(alignment: .leading, spacing: SettingsStyle.Space.sm) {
                if !appState.annotationEnabled {
                    SettingsLink.text("Annotate works once [Annotation](\(SettingsLink.url(.capture, .annotation))) is on.")
                }
                AccessibilityBanner()
            }
        }
    }
}

/// Other apps reaching Relay: Claude Code through the MCP bridge, Siri and Shortcuts through
/// relay:// links.
private struct IntegrationSettings: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        SettingsSection("Claude Code") {
            Toggle(isOn: $appState.mcpBridgeEnabled.disclosing) {
                SettingsLabel("MCP bridge", info: "Lets Claude Code fetch what you've captured through the MCP server bundled with Relay.")
            }
            if appState.mcpBridgeEnabled {
                MCPSetupHint()
            }
        }
        SettingsSection("Siri") {
            Toggle(isOn: $appState.siriActivationEnabled.disclosing) {
                SettingsLabel("Siri voice activation", info: "Lets relay:// links start and stop recordings, as a Siri shortcut opening them does. Off, Relay ignores them.")
            }
            if appState.siriActivationEnabled {
                SiriSetupHint()
            }
        }
    }
}

/// Relay's version, updates, and where it comes from.
private struct AboutSettings: View {
    @ObservedObject var updaterManager: UpdaterManager

    private static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    private static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    private static let name = Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "Relay"
    /// The icon from the bundle, the dev build's inverted one in a dev build.
    private static let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    var body: some View {
        Section {
            VStack(spacing: SettingsStyle.Space.sm) {
                Image(nsImage: Self.icon)
                    .resizable()
                    .frame(width: SettingsMetrics.aboutIcon, height: SettingsMetrics.aboutIcon)
                    .accessibilityHidden(true)
                Text(Self.name)
                    .font(.title2.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, SettingsStyle.Space.sm)
            .accessibilityElement(children: .combine)
            // On the window's glass itself, as Lilt's About header is, not on a card.
            .containerValue(\.settingsBare, true)
        }
        Section {
            // The version and build as a row over Software Update, as the system's apps list
            // theirs. Selectable, to copy into a report.
            LabeledContent("Version") {
                Text("\(Self.version) (\(Self.build))")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
            LabeledContent("Software Update") {
                Button("Check Now") { updaterManager.checkForUpdates() }
                    .disabled(!updaterManager.canCheckForUpdates)
            }
        }
        Section {
            // The tagged release, so its notes are one click away.
            if let notes = URL(string: "https://github.com/msllrs/relay/releases/tag/v\(Self.version)") {
                SettingsExternalLink("Release Notes", value: "v\(Self.version)", url: notes)
            }
            if let x = URL(string: "https://x.com/msllrs") {
                SettingsExternalLink("@msllrs", url: x)
            }
            if let github = URL(string: "https://github.com/msllrs/relay") {
                SettingsExternalLink("GitHub", url: github)
            }
        }
        Section {
            LabeledContent("Quit Relay") {
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
    }
}

// MARK: - Links in words

extension SettingsLink {
    /// `markdown` as a footer's words, its links made from `url(_:_:)` read as links in the label
    /// colour and underlined, as Lilt's footers are: on the glass the accent, or the link blue,
    /// can come out as light as the grey round it.
    static func text(_ markdown: String) -> Text {
        guard var words = try? AttributedString(markdown: markdown) else { return Text(markdown) }
        for run in words.runs where run.link != nil {
            words[run.range].foregroundColor = .primary
            words[run.range].underlineStyle = .single
        }
        return Text(words)
    }
}

// MARK: - Dictionary Editor

/// Word removal and replacement rules with a live preview: the mode's rules as rows of one card,
/// and a card to try them on. The preview runs the exact same applier as the transcript pipeline,
/// so what you see is what dictation does.
private struct DictionaryEditor: View {
    @EnvironmentObject var appState: AppState
    @State private var mode: Mode = .replace
    @State private var previewInput = ""

    private enum Mode: String, CaseIterable {
        case remove = "Remove"
        case replace = "Replace"
        case boost = "Boost"

        var footer: String {
            switch self {
            case .remove: "Words or patterns taken out of every transcript."
            case .replace: "Words swapped for others in every transcript."
            case .boost: "Names and jargon the speech engines should recognize."
            }
        }
    }

    var body: some View {
        Section {
            Picker("Rules", selection: $mode.disclosing) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)

            switch mode {
            case .remove:
                ForEach($appState.wordRemovals) { $rule in
                    HStack(spacing: SettingsStyle.Space.sm) {
                        Toggle("Rule enabled", isOn: $rule.isEnabled)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        TextField("Word or regex", text: $rule.pattern)
                            .textFieldStyle(.roundedBorder)
                        deleteButton { appState.wordRemovals.removeAll { $0.id == rule.id } }
                    }
                }
                addButton("Add Removal") { appState.wordRemovals.append(WordRemovalRule()) }
            case .replace:
                ForEach($appState.wordRemappings) { $rule in
                    HStack(spacing: SettingsStyle.Space.sm) {
                        Toggle("Rule enabled", isOn: $rule.isEnabled)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        TextField("Match", text: $rule.match)
                            .textFieldStyle(.roundedBorder)
                        Image(systemName: "arrow.right")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        TextField("Replacement", text: $rule.replacement)
                            .textFieldStyle(.roundedBorder)
                        deleteButton { appState.wordRemappings.removeAll { $0.id == rule.id } }
                    }
                }
                addButton("Add Replacement") { appState.wordRemappings.append(WordRemappingRule()) }
            case .boost:
                ForEach(appState.vocabularyTerms.indices, id: \.self) { index in
                    HStack(spacing: SettingsStyle.Space.sm) {
                        TextField("Term", text: Binding(
                            get: { appState.vocabularyTerms.indices.contains(index) ? appState.vocabularyTerms[index] : "" },
                            set: { newValue in
                                if appState.vocabularyTerms.indices.contains(index) {
                                    appState.vocabularyTerms[index] = newValue
                                }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        deleteButton {
                            if appState.vocabularyTerms.indices.contains(index) {
                                appState.vocabularyTerms.remove(at: index)
                            }
                        }
                    }
                }
                addButton("Add Term") { appState.vocabularyTerms.append("") }
            }
        } footer: {
            Text(mode.footer)
        }

        SettingsSection("Try It") {
            TextField("Type here to preview your rules", text: $previewInput)
                .textFieldStyle(.roundedBorder)
            if !previewInput.isEmpty {
                Text(WordRules.apply(previewInput, removals: appState.wordRemovals, remappings: appState.wordRemappings))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func deleteButton(action: @escaping () -> Void) -> some View {
        SettingsGlyphButton(symbol: "trash", action: action)
            .help("Delete")
            .accessibilityLabel("Delete")
    }

    /// The last row of the card: a row-wide button that adds a rule.
    private func addButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: SettingsStyle.Space.sm) {
                Image(systemName: "plus")
                    .foregroundStyle(.secondary)
                Text(label)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}

// MARK: - Capture History

/// Recent captures or composed LLM outputs, a card of rows; clicking a row copies it back to the
/// clipboard.
private struct CaptureHistoryList: View {
    @EnvironmentObject var appState: AppState
    @State private var showingOutputs = false
    @State private var copiedID: UUID?
    @State private var failedID: UUID?

    private var entries: [CaptureHistoryEntry] {
        showingOutputs ? appState.outputHistory : appState.captureHistory
    }

    var body: some View {
        Section {
            HStack(spacing: SettingsMetrics.rowInset) {
                Picker("History", selection: $showingOutputs.disclosing) {
                    Text("Captures").tag(false)
                    Text("Copied Prompts").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                Button("Clear") {
                    withAnimation(SettingsStyle.Motion.disclose) {
                        appState.clearHistory(outputs: showingOutputs)
                    }
                }
                .disabled(entries.isEmpty)
                .help(showingOutputs ? "Erase the copied-prompt history" : "Erase the capture history")
            }
            if entries.isEmpty {
                Text(showingOutputs ? "No prompts copied yet" : "Nothing captured yet")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    CaptureHistoryRow(entry: entry, copied: copiedID == entry.id, failed: failedID == entry.id) {
                        copy(entry)
                    }
                }
            }
        } footer: {
            Text("Click one to copy it again. Relay keeps the last 20 of each.")
        }
    }

    private func copy(_ entry: CaptureHistoryEntry) {
        if appState.copyHistoryEntry(entry) {
            copiedID = entry.id
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                if copiedID == entry.id { copiedID = nil }
            }
        } else {
            failedID = entry.id
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                if failedID == entry.id { failedID = nil }
            }
        }
    }
}

private struct CaptureHistoryRow: View {
    let entry: CaptureHistoryEntry
    let copied: Bool
    let failed: Bool
    let onCopy: () -> Void

    var body: some View {
        Button(action: onCopy) {
            HStack(spacing: SettingsStyle.Space.sm) {
                Circle()
                    .fill(entry.contentType.chipColor)
                    .frame(width: SettingsStyle.Space.sm, height: SettingsStyle.Space.sm)
                    .accessibilityHidden(true)
                Text(entry.preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let app = entry.sourceAppName {
                    Text("→ \(app)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: SettingsStyle.Space.xs)
                Image(systemName: failed ? "xmark" : "checkmark")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(failed ? AnyShapeStyle(.red) : AnyShapeStyle(successGreen))
                    .opacity(copied || failed ? 1 : 0)
                    .help(failed ? "Nothing left to copy: the image file is gone" : "")
            }
        }
        .buttonStyle(SettingsRowButtonStyle())
        .help("Click to copy")
        .animation(SettingsStyle.Motion.quick, value: copied)
    }
}

// MARK: - Shortcut Recorder

/// A global shortcut's keys, a click away from recording new ones: the next keystroke (a chord, a
/// lone modifier, a double-tap) becomes the shortcut. While it's listening the hotkey monitors are
/// suspended and `shortcutRecorderArmed` set, so the keystroke reaches the recorder rather than
/// starting a dictation or reaching the panel's own shortcuts; both go back however the recording
/// ends, the window closing included (`onDisappear`).
private struct ShortcutRecorderButton: View {
    @EnvironmentObject var appState: AppState
    @State private var isRecording = false
    @State private var showConflict = false
    @State private var currentShortcut: KeyboardShortcutModel

    /// The row's name, for VoiceOver.
    private let name: String
    private let defaultShortcut: KeyboardShortcutModel
    private let onUpdate: (AppState, KeyboardShortcutModel) -> Void
    /// The app's other recorded shortcut — a captured keystroke equal to it is
    /// rejected so dictation and annotation can't end up on the same keys.
    private let conflictingShortcut: () -> KeyboardShortcutModel
    /// Only the dictation shortcut can be a single modifier key on its own:
    /// push-to-draw's release handling expects a chord or a double-tap.
    private let allowsLoneModifier: Bool

    /// Defaults to the dictation shortcut.
    init(
        name: String,
        initial: KeyboardShortcutModel = KeyboardShortcutModel.load(),
        defaultShortcut: KeyboardShortcutModel = .default,
        onUpdate: @escaping (AppState, KeyboardShortcutModel) -> Void = { state, shortcut in
            state.hotkeyManager?.updateShortcut(shortcut)
        },
        conflictingShortcut: @escaping () -> KeyboardShortcutModel = {
            KeyboardShortcutModel.load(
                key: KeyboardShortcutModel.annotateDefaultsKey,
                fallback: .annotateDefault
            )
        },
        allowsLoneModifier: Bool = true
    ) {
        self.name = name
        self._currentShortcut = State(initialValue: initial)
        self.defaultShortcut = defaultShortcut
        self.onUpdate = onUpdate
        self.conflictingShortcut = conflictingShortcut
        self.allowsLoneModifier = allowsLoneModifier
    }

    private var isDefault: Bool { currentShortcut == defaultShortcut }

    private func apply(_ shortcut: KeyboardShortcutModel) {
        appState.hotkeyManager?.suspendMonitors()
        onUpdate(appState, shortcut)
        appState.hotkeyManager?.resumeMonitors()
        currentShortcut = shortcut
    }

    var body: some View {
        // The arrow 8 before the keys, its target reaching over the gap.
        HStack(spacing: SettingsStyle.Space.sm - SettingsGlyphButton.overhang) {
            if !isDefault {
                SettingsGlyphButton(symbol: "arrow.uturn.backward", weight: .semibold) { apply(defaultShortcut) }
                    .help("Reset to \(defaultShortcut.displayString)")
                    .accessibilityLabel("Reset \(name)")
                    .transition(.opacity)
            }

            Button(buttonLabel) {
                appState.hotkeyManager?.suspendMonitors()
                showConflict = false
                isRecording = true
                appState.shortcutRecorderArmed = true
            }
            .font(.body.monospaced())
            .foregroundStyle(showConflict ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .accessibilityLabel(name)
            .accessibilityValue(buttonLabel)
        }
        .animation(SettingsStyle.Motion.state, value: isDefault)
        .background {
            if isRecording {
                ShortcutCaptureView(allowsLoneModifier: allowsLoneModifier) { shortcut in
                    isRecording = false
                    appState.shortcutRecorderArmed = false
                    appState.hotkeyManager?.resumeMonitors()
                    if shortcut == conflictingShortcut() {
                        showConflict = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            showConflict = false
                        }
                    } else {
                        onUpdate(appState, shortcut)
                        currentShortcut = shortcut
                    }
                } onCancel: {
                    isRecording = false
                    appState.shortcutRecorderArmed = false
                    appState.hotkeyManager?.resumeMonitors()
                }
            }
        }
        .onDisappear {
            // The window can close (or the page change) with the recorder still armed — without
            // this the suspended global shortcuts would stay dead until the next capture or
            // relaunch.
            if isRecording {
                isRecording = false
                appState.shortcutRecorderArmed = false
                appState.hotkeyManager?.resumeMonitors()
            }
        }
    }

    private var buttonLabel: String {
        if isRecording { return "Press Shortcut" }
        if showConflict { return "Already in Use" }
        return currentShortcut.displayString
    }
}

// MARK: - Siri Setup Hint

/// One-time setup instructions shown when Siri voice activation is enabled, a row of its card.
/// Dev builds register the relay-dev:// scheme, so derive it from the bundle ID to keep the
/// instructions accurate for whichever build is running.
private struct SiriSetupHint: View {
    private static var urlScheme: String {
        Bundle.main.bundleIdentifier == "com.msllrs.relay.dev" ? "relay-dev" : "relay"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsStyle.Space.sm) {
            Text("In Shortcuts, create a shortcut named \u{201C}Start Relay\u{201D} with the \u{201C}Open URLs\u{201D} action pointing at \(Self.urlScheme)://start-recording, then say \u{201C}Hey Siri, Start Relay\u{201D}. Use \(Self.urlScheme)://stop-recording to finish hands-free.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Shortcuts") {
                if let url = URL(string: "shortcuts://") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - MCP Setup Hint

/// The bridge only writes files; Claude Code still has to be told about the server bundled inside
/// the app. Give the exact command for whichever build is running — dev builds live elsewhere and
/// answer to relay-dev:// URLs. A row of the bridge's card.
private struct MCPSetupHint: View {
    @EnvironmentObject var appState: AppState
    @State private var copied = false

    private static var command: String {
        let server = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/relay-mcp-server").path
        if Bundle.main.bundleIdentifier == "com.msllrs.relay.dev" {
            return "claude mcp add -s user relay-dev -e RELAY_URL_SCHEME=relay-dev -- \"\(server)\""
        }
        return "claude mcp add -s user relay -- \"\(server)\""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsStyle.Space.sm) {
            Text("Run this once in Terminal so Claude Code can reach Relay from any project:")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button(copied ? "Copied" : "Copy Command") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(Self.command, forType: .string)
                // Skip the monitor's next poll so the command isn't captured.
                appState.lastWrittenChangeCount = pasteboard.changeCount
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    copied = false
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Permission Banners

/// A permission Relay is missing, under the setting that needs it: what's wrong, why, and a button
/// to the pane of System Settings where it's given. One banner for the four permissions the
/// popover's settings had a near-duplicate of each for; the next step turns these into Lilt's
/// permission marks beside the control.
struct SettingsPermissionBanner: View {
    let title: String
    let message: String
    let button: String
    /// The Privacy & Security pane, as its `x-apple.systempreferences` anchor.
    let pane: String

    var body: some View {
        HStack(alignment: .top, spacing: SettingsStyle.Space.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SettingsStyle.Space.xs) {
                Text(title)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(button) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .padding(.top, SettingsStyle.Space.xs)
            }
        }
        .padding(SettingsStyle.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                .strokeBorder(.orange.opacity(0.25), lineWidth: SettingsMetrics.surfaceLine)
        }
        .padding(.horizontal, -SettingsMetrics.rowInset)
        .accessibilityElement(children: .combine)
    }

    static let accessibilityBroken = SettingsPermissionBanner(
        title: "Hotkey needs attention",
        message: "After updating Relay, macOS requires you to re-grant accessibility. Open Settings, remove Relay, re-add it, and toggle it back on.",
        button: "Open Accessibility Settings",
        pane: "Privacy_Accessibility"
    )

    static let accessibilityNotGranted = SettingsPermissionBanner(
        title: "Accessibility not enabled",
        message: "Enable Relay in Accessibility settings to use keyboard shortcuts like push-to-talk and escape to cancel, and to paste.",
        button: "Open Accessibility Settings",
        pane: "Privacy_Accessibility"
    )

    static let screenRecording = SettingsPermissionBanner(
        title: "Screen Recording not enabled",
        message: "Enable Relay in Screen Recording settings so annotations can capture the region you draw on. You may need to relaunch Relay after granting.",
        button: "Open Screen Recording Settings",
        pane: "Privacy_ScreenCapture"
    )

    static let files = SettingsPermissionBanner(
        title: "Screenshot folder not readable",
        message: "Relay can't read the folder screenshots are saved to, so shots taken while recording won't be added. Allow Relay under Files and Folders (Desktop), or grant Full Disk Access.",
        button: "Open Files and Folders Settings",
        pane: "Privacy_FilesAndFolders"
    )
}

/// Accessibility's banner, whichever way it's missing: broken after an update, or never given.
private struct AccessibilityBanner: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if appState.accessibilityBroken {
            SettingsPermissionBanner.accessibilityBroken
        } else if appState.accessibilityNotGranted {
            SettingsPermissionBanner.accessibilityNotGranted
        }
    }
}

// MARK: - Engine Download Button

private enum DownloadPhase: Equatable {
    case idle
    case downloading
    case done
    case error
}

private extension View {
    func phaseVisibility(_ visible: Bool) -> some View {
        self
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible ? 1 : 0.5)
            .blur(radius: visible ? 0 : 4)
    }
}

/// Beside the download button, what the download is: its size before it starts, how far it has
/// got while it runs. Nothing for engines whose size isn't known up front, or once it's done.
private struct EngineDownloadReadout: View {
    @ObservedObject var voiceManager: VoiceManager

    private var text: String? {
        if voiceManager.downloadComplete { return nil }
        if voiceManager.isDownloading {
            return voiceManager.downloadProgress.formatted(.percent.precision(.fractionLength(0)))
        }
        return voiceManager.selectedEngineType.downloadSizeLabel
    }

    var body: some View {
        if let text {
            Text(text)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(SettingsStyle.Motion.quick, value: text)
        }
    }
}

/// In place of the download button, why the selected engine can't run (its model isn't on this
/// Mac and can't be downloaded), with what to do about it on hover.
private struct EngineUnavailableReadout: View {
    let reason: String
    let help: String?

    var body: some View {
        Text(reason)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help(help ?? reason)
    }
}

/// The selected engine's model: download it, downloading, downloaded, or failed (click to retry).
private struct EngineDownloadButton: View {
    @ObservedObject var voiceManager: VoiceManager
    var demo = false

    private var phase: DownloadPhase {
        if voiceManager.downloadComplete { return .done }
        if voiceManager.isDownloading { return .downloading }
        if voiceManager.error != nil { return .error }
        return .idle
    }

    private var downloadHelp: String {
        voiceManager.selectedEngineType.downloadSizeLabel.map { "Download model (\($0))" } ?? "Download model"
    }

    var body: some View {
        let iconSize: CGFloat = 12

        Button {
            guard phase == .idle || phase == .error else { return }
            voiceManager.error = nil
            Task {
                if demo {
                    await voiceManager.simulateDownload()
                } else {
                    await voiceManager.downloadModelIfNeeded()
                }
            }
        } label: {
            ZStack {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: iconSize))
                    .phaseVisibility(phase == .idle)

                SpinnerIcon(size: iconSize)
                    .phaseVisibility(phase == .downloading)

                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: iconSize))
                    .foregroundStyle(successGreen)
                    .phaseVisibility(phase == .done)

                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: iconSize))
                    .foregroundStyle(.red)
                    .phaseVisibility(phase == .error)
            }
            .animation(.easeInOut(duration: 0.3), value: phase)
            .frame(width: SettingsMetrics.glyphTarget, height: SettingsMetrics.glyphTarget)
            .settingsInlineSurface(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(phase == .error ? "Download failed. Click to retry." : downloadHelp)
        .accessibilityLabel(phase == .error ? "Retry Download" : "Download Model")
    }
}

private struct SpinnerIcon: View {
    let size: CGFloat
    @State private var spinning = false

    var body: some View {
        Image(size: CGSize(width: size, height: size)) { ctx in
            let center = CGPoint(x: size / 2, y: size / 2)
            let rayCount = 8
            let innerR = size * 0.2
            let outerR = size * 0.46
            let rayWidth = size * 0.14

            for i in 0..<rayCount {
                let angle = Angle.degrees(Double(i) / Double(rayCount) * 360 - 90)
                let cos = cos(angle.radians)
                let sin = sin(angle.radians)
                let start = CGPoint(x: center.x + innerR * cos, y: center.y + innerR * sin)
                let end = CGPoint(x: center.x + outerR * cos, y: center.y + outerR * sin)

                var path = Path()
                path.move(to: start)
                path.addLine(to: end)

                let opacity = 0.25 + 0.75 * (Double(i) / Double(rayCount - 1))
                ctx.opacity = opacity
                ctx.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: rayWidth, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(spinning ? 360 : 0))
        .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: spinning)
        .onAppear { spinning = true }
    }
}
