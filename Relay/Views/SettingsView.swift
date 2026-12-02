import SwiftUI

// MARK: - Settings Page

struct PopoverSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @Binding var showSettings: Bool
    @ObservedObject var voiceManager: VoiceManager
    @ObservedObject var updaterManager: UpdaterManager

    private static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    private static let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String

    /// The scrollable sections.
    private var sectionsContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            voiceSection
            shortcutSection
            behaviorSection
            applicationSection
            afterDictationSection
            promptSection
            dictionarySection
            integrationSection
            annotationSection
            historySection
        }
        .padding(.horizontal, 16)
    }

    private var dictionarySection: some View {
        PopoverSettingsSection("Dictionary") {
            DictionaryEditor()
            PopoverSettingsToggle(
                "Learn from corrections",
                help: "After auto-paste, Relay checks the field once and adds words you've fixed twice to the Boost vocabulary. Entirely on-device.",
                isOn: $appState.learnFromCorrections
            )
        }
    }


    /// Cap the sections' scroll area (between the header and footer) so a growing settings
    /// list doesn't push the popover off screen.
    private var maxScrollHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return min(560, screenHeight * 0.85 - 160)
    }

    var body: some View {
        // The sections fill the page and scroll under the header and footer, which float over
        // them as see-through bars with the blur behind them (see `panelScrollBars`). Sized to
        // content up to the cap, so the panel's height morph keeps working.
        ScrollView(.vertical, showsIndicators: false) {
            sectionsContent
        }
        .scrollBounceBehavior(.basedOnSize)
        .panelScrollBars(maxContentHeight: maxScrollHeight) {
            header
        } bottom: {
            footerSection
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .onChange(of: showSettings) {
            if showSettings {
                appState.refreshAccessibilityStatus()
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Settings")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .scaleEffect(showSettings ? 1 : 0.85, anchor: .leading)
                .blur(radius: showSettings ? 0 : 3)
                .opacity(showSettings ? 1 : 0)
                .offset(y: 1)
                .animation(appState.pageTransitionAnimation, value: showSettings)

            Spacer()

            SettingsGearButton(showSettings: $showSettings)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Sections

    private var voiceSection: some View {
        PopoverSettingsSection("Voice") {
            PopoverSettingsRow("Engine") {
                HStack(spacing: 6) {
                    // Menu picker, not segmented — four engines crush the row
                    // label into wrapping at this popover width.
                    Picker("Engine", selection: $voiceManager.selectedEngineType) {
                        ForEach(SpeechEngineType.availableCases) { engine in
                            Text(engine.label).tag(engine)
                        }
                    }
                    .labelsHidden()
                    .disabled(voiceManager.isRecording)

                    if voiceManager.currentEngineNeedsDownload || voiceManager.isDownloading || voiceManager.downloadComplete {
                        EngineDownloadButton(voiceManager: voiceManager)
                    } else if appState.isDemo {
                        EngineDownloadButton(voiceManager: voiceManager, demo: true)
                    }
                }
            }

            PopoverSettingsRow("Input") {
                Picker("Input", selection: $appState.selectedInputDeviceID) {
                    Text("System Default").tag(UInt32(0))
                    ForEach(appState.availableInputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .labelsHidden()
            }

            PopoverSettingsToggle(
                "Max mic volume on record",
                help: "Raises input volume to maximum while recording, then restores your previous level.",
                isOn: $appState.maxMicOnRecord
            )
            PopoverSettingsToggle(
                "Instant start (keeps mic warm)",
                help: "Keeps the mic armed while idle so recordings include the half-second before you hit the shortcut — first words never get clipped. macOS shows the mic indicator the whole time.",
                isOn: $appState.warmCapturePreRoll
            )
            PopoverSettingsToggle("Start/stop sounds", isOn: $appState.recordingSounds)

            if appState.recordingSounds {
                PopoverSettingsRow("Sound") {
                    Picker("Sound", selection: $appState.recordingSoundTheme) {
                        ForEach(RecordingSoundTheme.allCases) { theme in
                            Text(theme.label).tag(theme)
                        }
                    }
                    .labelsHidden()
                    // Menu pickers size to content; without trailing alignment
                    // the flexible frame centers them off the right edge.
                    .frame(maxWidth: 140, alignment: .trailing)
                }
            }
            PopoverSettingsToggle(
                "Duck system audio while recording",
                help: "Lowers output volume during recording so playback doesn't bleed into the mic, then restores it.",
                isOn: $appState.duckAudioOnRecord
            )
        }
    }

    private var behaviorSection: some View {
        PopoverSettingsSection("Behavior") {
            PopoverSettingsToggle("Push-to-talk", isOn: $appState.pushToTalk)
            PopoverSettingsToggle("Auto-stop after silence", isOn: $appState.autoStopOnSilence)

            if appState.autoStopOnSilence {
                PopoverSettingsRow("After") {
                    Picker("After", selection: $appState.autoStopSilenceDuration) {
                        Text("1.5s").tag(1.5)
                        Text("3s").tag(3.0)
                        Text("5s").tag(5.0)
                        Text("10s").tag(10.0)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
            }
            PopoverSettingsToggle(
                "Capture clipboard on start",
                help: "Whatever is on the clipboard when recording starts is added as a context item.",
                isOn: $appState.captureClipboardOnStart
            )
            PopoverSettingsToggle("Add screenshots taken while recording", isOn: $appState.captureScreenshotsWhileRecording)
            if appState.needsFilesPermission {
                FilesNotGrantedBanner()
            }
            PopoverSettingsToggle("Keep popover pinned", isOn: $appState.pinPopover)
            PopoverSettingsToggle("Show recording overlay", isOn: $appState.showRecordingOverlay)
            if appState.showRecordingOverlay {
                PopoverSettingsRow(
                    "Position",
                    help: "Next to Text puts the overlay by the text cursor in the app you're typing in, or by its window when the app doesn't say where its cursor is. Relay reads only where the cursor is on screen, never your text."
                ) {
                    Picker("Position", selection: $appState.recordingOverlayPosition) {
                        ForEach(RecordingOverlayPosition.allCases) { position in
                            Text(position.label).tag(position)
                        }
                    }
                    .labelsHidden()
                    // Menu pickers size to content; without trailing alignment
                    // the flexible frame centers them off the right edge.
                    .frame(maxWidth: 180, alignment: .trailing)
                }
            }
            PopoverSettingsToggle("Clear after copying", isOn: $appState.clearStackOnCopy)
            PopoverSettingsToggle("Close popover after copying", isOn: $appState.closePopoverOnCopy)
        }
    }

    private var applicationSection: some View {
        PopoverSettingsSection("Application") {
            PopoverSettingsToggle("Launch at login", isOn: $appState.launchAtLogin)
            if let message = appState.launchAtLoginErrorMessage {
                Text("Couldn't update the login item: \(message)")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PopoverSettingsToggle("Show in Dock", isOn: $appState.showInDock)
            PopoverSettingsToggle("Start recording on menu bar click", isOn: $appState.startRecordingOnMenubarClick)
        }
    }

    private var afterDictationSection: some View {
        PopoverSettingsSection("After dictation") {
            PopoverSettingsToggle("Auto-copy", isOn: $appState.autoCopy)

            if appState.autoCopy {
                PopoverSettingsToggle("Auto-paste to focused input", isOn: $appState.autoPasteAfterCopy)

                if appState.autoPasteAfterCopy {
                    PopoverSettingsToggle(
                        "Hold ⇧ to send after paste",
                        help: "Holding Shift when the paste lands also presses Return — dictate straight into a chat and send it.",
                        isOn: $appState.sendAfterPasteWithShift
                    )
                    PopoverSettingsToggle(
                        "Restore clipboard after paste",
                        help: "Puts whatever was on the clipboard before dictation back after the paste lands. Anything you copy in the meantime wins.",
                        isOn: $appState.restoreClipboardAfterPaste
                    )
                }
            }
        }
    }

    private var promptSection: some View {
        PopoverSettingsSection("Prompt") {
            PopoverSettingsRow("Format") {
                Picker("Format", selection: $appState.promptFormat) {
                    ForEach(PromptFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            PopoverSettingsRow("Voice note") {
                Picker("Voice note", selection: $appState.voiceNotePosition) {
                    ForEach(VoiceNotePosition.allCases) { position in
                        Text(position.label).tag(position)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            PopoverSettingsRow(
                "Transcript",
                help: "Raw is verbatim. Clean strips filler words. Formatted also fixes capitalization and punctuation. AI Polish uses Apple's on-device model to resolve self-corrections too — nothing leaves your Mac. It needs Apple Intelligence turned on in System Settings."
            ) {
                Picker("Transcript", selection: $appState.transcriptEnhancement) {
                    ForEach(TranscriptEnhancement.allCases) { level in
                        if level == .aiPolish && !FoundationModelsEnhancer.isAvailable {
                            // Visible but disabled beats hidden: the feature is
                            // discoverable and the label says what's missing.
                            Text("AI Polish (needs Apple Intelligence)")
                                .tag(level)
                                .selectionDisabled()
                        } else {
                            Text(level.label).tag(level)
                        }
                    }
                }
                .labelsHidden()
            }

            PopoverSettingsToggle(
                "Fix self-corrections",
                help: "Resolves spoken corrections: \"padding 20 pixels, scratch that, 8 pixels\" becomes \"padding 8 pixels\". Understands cues like \"scratch that\", \"no wait\", \"I mean\", and \"start over\". Runs on-device — with Apple Intelligence it uses Apple's local model for trickier phrasing; without it, a built-in heuristic. Nothing leaves your Mac.",
                isOn: $appState.resolveSelfCorrections
            )
        }
    }

    private var integrationSection: some View {
        PopoverSettingsSection("Integration") {
            PopoverSettingsToggle("MCP bridge for Claude Code", isOn: $appState.mcpBridgeEnabled)

            if appState.mcpBridgeEnabled {
                MCPSetupHint()
            }

            PopoverSettingsToggle("Siri voice activation", isOn: $appState.siriActivationEnabled)

            if appState.siriActivationEnabled {
                SiriSetupHint()
            }
        }
    }

    private var annotationSection: some View {
        PopoverSettingsSection("Annotation") {
            PopoverSettingsToggle("Draw-on-screen annotation", isOn: $appState.annotationEnabled)

            if appState.annotationEnabled {
                PopoverSettingsToggle("Annotate while recording", isOn: $appState.annotateWhileRecording)

                PopoverSettingsRow("Capture") {
                    Picker("Capture", selection: $appState.annotationCaptureScope) {
                        ForEach(CaptureScope.allCases) { scope in
                            Text(scope.label).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                PopoverSettingsToggle("Allow multiple annotations", isOn: $appState.annotationAllowMultiple)

                PopoverSettingsToggle(
                    "Capture when you say \u{201C}look at this\u{201D}",
                    help: "While recording, saying \u{201C}look at this\u{201D}, \u{201C}look at that\u{201D}, \u{201C}look here\u{201D}, or \u{201C}check this out\u{201D} captures the window under the cursor, inline with your words.",
                    isOn: $appState.captureOnSpokenCue
                )

                PopoverSettingsToggle(
                    "Capture on click while recording",
                    help: "Each click while recording captures the window you clicked in, with the click marked, inline with your words. Clicks within a second of each other share one capture.",
                    isOn: $appState.captureOnClick
                )

                PopoverSettingsRow("Annotation shortcut") {
                    ShortcutRecorderButton(
                        initial: KeyboardShortcutModel.load(
                            key: KeyboardShortcutModel.annotateDefaultsKey,
                            fallback: .annotateDefault
                        ),
                        defaultShortcut: .annotateDefault,
                        onUpdate: { state, shortcut in
                            state.hotkeyManager?.updateAnnotateShortcut(shortcut)
                        },
                        conflictingShortcut: { KeyboardShortcutModel.load() },
                        allowsLoneModifier: false
                    )
                }

                if appState.needsScreenRecordingPermission {
                    ScreenRecordingNotGrantedBanner()
                }
            }
        }
    }

    private var historySection: some View {
        PopoverSettingsSection("History") {
            CaptureHistoryList()
        }
    }

    private var shortcutSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            PopoverSettingsDivider()
            PopoverSettingsRow("Keyboard shortcut") {
                ShortcutRecorderButton()
            }
            if appState.accessibilityBroken {
                AccessibilityBrokenBanner()
            } else if appState.accessibilityNotGranted {
                AccessibilityNotGrantedBanner()
            }
        }
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PopoverSettingsDivider()

            HStack(spacing: 4) {
                if let version = Self.appVersion {
                    // Links to the tagged release so the notes are one click away
                    HoverLink("v\(version)", url: "https://github.com/msllrs/relay/releases/tag/v\(version)")
                        .help("Release notes")
                    #if DEBUG
                    // Dev builds show the build number so it's obvious which
                    // iteration is running.
                    if let build = Self.buildNumber {
                        Text("(\(build))")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    #endif
                }
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.quaternary)
                HoverLink("@msllrs", url: "https://x.com/msllrs")
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.quaternary)
                HoverLink("GitHub", url: "https://github.com/msllrs/relay")
                Spacer()
                Button("Check for Updates") {
                    updaterManager.checkForUpdates()
                }
                .font(.caption)
                .controlSize(.small)
                .disabled(!updaterManager.canCheckForUpdates)
            }

            Button("Quit Relay") {
                NSApplication.shared.terminate(nil)
            }
            .font(.caption)
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

// MARK: - Settings Divider

/// Explicit hairline matching the main page footer's rule. `Divider()` inside
/// the popover sometimes resolves its separator color against the wrong
/// appearance (showing dark-mode color in light mode and vice versa); a fixed
/// mid-gray at low opacity reads correctly in both.
private struct PopoverSettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(white: 0.624).opacity(0.14))
            .frame(height: 1)
    }
}

// MARK: - Settings Section

private struct PopoverSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PopoverSettingsDivider()

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            content
        }
    }
}

// MARK: - Settings Row

private struct PopoverSettingsRow<Content: View>: View {
    let label: String
    /// Short explanation shown as a tooltip behind an info icon — for
    /// settings whose label alone doesn't explain what they do.
    var help: String?
    @ViewBuilder let content: Content

    init(_ label: String, help: String? = nil, @ViewBuilder content: () -> Content) {
        self.label = label
        self.help = help
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 4) {
            // Fixed size so a wide control can't squeeze the label into a
            // wrapping column; the control (menus, the spacer) yields instead.
            Text(label)
                .font(.system(size: 12))
                .fixedSize()
            if let help {
                Image(systemName: "info.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .help(help)
            }
            Spacer()
            content
        }
        .frame(minHeight: 24)
    }
}

// MARK: - Settings Toggle

private struct PopoverSettingsToggle: View {
    let label: String
    var help: String?
    @Binding var isOn: Bool

    init(_ label: String, help: String? = nil, isOn: Binding<Bool>) {
        self.label = label
        self.help = help
        self._isOn = isOn
    }

    var body: some View {
        PopoverSettingsRow(label, help: help) {
            // Titled even though the row shows its own label: labelsHidden
            // keeps the title as the switch's accessibility name.
            Toggle(label, isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }
}

// MARK: - Dictionary Editor

/// Word removal and replacement rules with a live preview. The preview runs
/// the exact same applier as the transcript pipeline, so what you see is what
/// dictation does.
private struct DictionaryEditor: View {
    @EnvironmentObject var appState: AppState
    @State private var mode: Mode = .replace
    @State private var previewInput = ""

    private enum Mode: String, CaseIterable {
        case remove = "Remove"
        case replace = "Replace"
        case boost = "Boost"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch mode {
            case .remove:
                ForEach($appState.wordRemovals) { $rule in
                    HStack(spacing: 6) {
                        Toggle("Rule enabled", isOn: $rule.isEnabled)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        TextField("word or regex", text: $rule.pattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        deleteButton { appState.wordRemovals.removeAll { $0.id == rule.id } }
                    }
                }
                addButton("Add removal") {
                    appState.wordRemovals.append(WordRemovalRule())
                }
            case .replace:
                ForEach($appState.wordRemappings) { $rule in
                    HStack(spacing: 6) {
                        Toggle("Rule enabled", isOn: $rule.isEnabled)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        TextField("match", text: $rule.match)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                        TextField("replacement", text: $rule.replacement)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        deleteButton { appState.wordRemappings.removeAll { $0.id == rule.id } }
                    }
                }
                addButton("Add replacement") {
                    appState.wordRemappings.append(WordRemappingRule())
                }
            case .boost:
                Text("Names and jargon the speech engines should recognize.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                ForEach(appState.vocabularyTerms.indices, id: \.self) { index in
                    HStack(spacing: 6) {
                        TextField("term", text: Binding(
                            get: { appState.vocabularyTerms.indices.contains(index) ? appState.vocabularyTerms[index] : "" },
                            set: { newValue in
                                if appState.vocabularyTerms.indices.contains(index) {
                                    appState.vocabularyTerms[index] = newValue
                                }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        deleteButton {
                            if appState.vocabularyTerms.indices.contains(index) {
                                appState.vocabularyTerms.remove(at: index)
                            }
                        }
                    }
                }
                addButton("Add term") {
                    appState.vocabularyTerms.append("")
                }
            }

            TextField("Try it: type here to preview your rules", text: $previewInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
            if !previewInput.isEmpty {
                Text(WordRules.apply(previewInput, removals: appState.wordRemovals, remappings: appState.wordRemappings))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func deleteButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete")
    }

    private func addButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: "plus")
                .font(.system(size: 11))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Capture History

/// Disclosure list of recent captures or composed LLM outputs; clicking a
/// row copies it back to the clipboard.
private struct CaptureHistoryList: View {
    @EnvironmentObject var appState: AppState
    @State private var expanded = false
    @State private var showingOutputs = false
    @State private var copiedID: UUID?
    @State private var failedID: UUID?

    private var entries: [CaptureHistoryEntry] {
        showingOutputs ? appState.outputHistory : appState.captureHistory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack {
                    Text(showingOutputs ? "Copied prompts" : "Recent captures")
                        .font(.system(size: 12))
                    Spacer()
                    Text("\(entries.count)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(minHeight: 24)

            if expanded {
                HStack {
                    Picker("History", selection: $showingOutputs) {
                        Text("Captures").tag(false)
                        Text("LLM output").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 180)

                    Spacer()

                    if !entries.isEmpty {
                        Button("Clear") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                appState.clearHistory(outputs: showingOutputs)
                            }
                        }
                        .font(.system(size: 11))
                        .controlSize(.small)
                        .help(showingOutputs ? "Erase the copied-prompt history" : "Erase the capture history")
                    }
                }
                .padding(.bottom, 2)

                if entries.isEmpty {
                    Text(showingOutputs ? "No prompts copied yet" : "Nothing captured yet")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 4)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(entries) { entry in
                            CaptureHistoryRow(entry: entry, copied: copiedID == entry.id, failed: failedID == entry.id) {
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
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }
}

private struct CaptureHistoryRow: View {
    let entry: CaptureHistoryEntry
    let copied: Bool
    let failed: Bool
    let onCopy: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onCopy) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.contentType.chipColor)
                    .frame(width: 5, height: 5)
                Text(entry.preview)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                if let app = entry.sourceAppName {
                    Text("→ \(app)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: failed ? "xmark" : "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(failed ? AnyShapeStyle(.red) : AnyShapeStyle(successGreen))
                    .opacity(copied || failed ? 1 : 0)
                    .help(failed ? "Nothing left to copy — the image file is gone" : "")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(hovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Click to copy")
        .animation(.easeInOut(duration: 0.15), value: copied)
    }
}

// MARK: - Shortcut Recorder

private struct ShortcutRecorderButton: View {
    @EnvironmentObject var appState: AppState
    @State private var isRecording = false
    @State private var showConflict = false
    @State private var currentShortcut: KeyboardShortcutModel

    private let defaultShortcut: KeyboardShortcutModel
    private let onUpdate: (AppState, KeyboardShortcutModel) -> Void
    /// The app's other recorded shortcut — a captured keystroke equal to it is
    /// rejected so dictation and annotation can't end up on the same keys.
    private let conflictingShortcut: () -> KeyboardShortcutModel
    /// Only the dictation shortcut can be a single modifier key on its own:
    /// push-to-draw's release handling expects a chord or a double-tap.
    private let allowsLoneModifier: Bool

    /// Defaults to the dictation shortcut for backwards compatibility.
    init(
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
        HStack(spacing: 4) {
            if !isDefault {
                Button {
                    apply(defaultShortcut)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Reset to default (\(defaultShortcut.displayString))")
                .accessibilityLabel("Reset to default")
                .transition(.scale.combined(with: .opacity))
            }

            Button(buttonLabel) {
                appState.hotkeyManager?.suspendMonitors()
                showConflict = false
                isRecording = true
                appState.shortcutRecorderArmed = true
            }
            .font(.caption.monospaced())
            .controlSize(.small)
            .help(allowsLoneModifier
                ? "Press a key combination, press and release one modifier key such as Right \u{2325}, or double-tap a modifier such as \u{2318}"
                : "Press a key combination, or double-tap a modifier key such as \u{2318}")
        }
        .animation(.easeInOut(duration: 0.2), value: isDefault)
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
            // The popover can close (or settings can flip away) with the
            // recorder still armed — without this the suspended global
            // shortcuts would stay dead until the next capture or relaunch.
            if isRecording {
                isRecording = false
                appState.shortcutRecorderArmed = false
                appState.hotkeyManager?.resumeMonitors()
            }
        }
    }

    private var buttonLabel: String {
        if isRecording { return "Press shortcut..." }
        if showConflict { return "Already in use" }
        return currentShortcut.displayString
    }
}

// MARK: - Siri Setup Hint

/// One-time setup instructions shown when Siri voice activation is enabled.
/// Dev builds register the relay-dev:// scheme, so derive it from the bundle ID
/// to keep the instructions accurate for whichever build is running.
private struct SiriSetupHint: View {
    private static var urlScheme: String {
        Bundle.main.bundleIdentifier == "com.msllrs.relay.dev" ? "relay-dev" : "relay"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("In Shortcuts, create a shortcut named \u{201C}Start Relay\u{201D} with the \u{201C}Open URLs\u{201D} action pointing at \(Self.urlScheme)://start-recording — then say \u{201C}Hey Siri, Start Relay\u{201D}. Use \(Self.urlScheme)://stop-recording to finish hands-free.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Open Shortcuts") {
                if let url = URL(string: "shortcuts://") {
                    NSWorkspace.shared.open(url)
                }
            }
            .font(.system(size: 11))
            .controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - MCP Setup Hint

/// The bridge only writes files; Claude Code still has to be told about the
/// server bundled inside the app. Give the exact command for whichever build
/// is running — dev builds live elsewhere and answer to relay-dev:// URLs.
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
        VStack(alignment: .leading, spacing: 4) {
            Text("Run this once in Terminal so Claude Code can reach Relay from any project:")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(Self.command)
                .font(.system(size: 11, design: .monospaced))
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
            .font(.system(size: 11))
            .controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Accessibility Broken Banner

private struct AccessibilityBrokenBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("Hotkey needs attention")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Text("After updating Relay, macOS requires you to re-grant accessibility. Open Settings, remove Relay, re-add it, and toggle it back on.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Accessibility Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 11))
                .controlSize(.small)
                .padding(.top, 1)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.orange.opacity(0.25), lineWidth: 1)
        )
    }
}

// MARK: - Accessibility Not Granted Banner

private struct AccessibilityNotGrantedBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("Accessibility not enabled")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Text("Enable Relay in Accessibility settings to use keyboard shortcuts like push-to-talk and escape to cancel.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Accessibility Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 11))
                .controlSize(.small)
                .padding(.top, 1)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.orange.opacity(0.25), lineWidth: 1)
        )
    }
}

// MARK: - Screen Recording Not Granted Banner

private struct ScreenRecordingNotGrantedBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("Screen Recording not enabled")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Text("Enable Relay in Screen Recording settings so annotations can capture the region you draw on. You may need to relaunch Relay after granting.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Screen Recording Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 11))
                .controlSize(.small)
                .padding(.top, 1)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.orange.opacity(0.25), lineWidth: 1)
        )
    }
}

// MARK: - Files Not Granted Banner

private struct FilesNotGrantedBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("Screenshot folder not readable")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Text("Relay can't read the folder screenshots are saved to, so shots taken while recording won't be added. Allow Relay under Files and Folders (Desktop), or grant Full Disk Access.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Files and Folders Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 11))
                .controlSize(.small)
                .padding(.top, 1)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.orange.opacity(0.25), lineWidth: 1)
        )
    }
}

// MARK: - Hover Link

/// A text link that takes the system accent color on hover and uses a pointer cursor.
private struct HoverLink: View {
    let label: String
    let url: String
    @State private var isHovered = false

    init(_ label: String, url: String) {
        self.label = label
        self.url = url
    }

    var body: some View {
        Link(label, destination: URL(string: url)!)
            .font(.caption)
            .foregroundStyle(isHovered ? Color.accentColor : Color.secondary.opacity(0.6))
            .onHover { hovering in
                isHovered = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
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

private struct EngineDownloadButton: View {
    @ObservedObject var voiceManager: VoiceManager
    var demo = false

    private var phase: DownloadPhase {
        if voiceManager.downloadComplete { return .done }
        if voiceManager.isDownloading { return .downloading }
        if voiceManager.error != nil { return .error }
        return .idle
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
            .frame(width: 24, height: 24)
            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(phase == .error ? "Download failed. Click to retry." : "Download model")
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

// MARK: - Settings window pages

/// The rows of one of Settings' pages, or of a page inside one, as a grouped form on the window's
/// glass (Lilt's `SettingsPageContent`).
struct SettingsPageContent: View {
    let page: SettingsPage
    var subpage: SettingsSubpage? = nil

    var body: some View {
        Form {
            Section {
                LabeledContent("Page", value: subpage?.title ?? page.title)
            }
        }
        .formStyle(SettingsFormStyle())
        .buttonStyle(SettingsButtonStyle())
    }
}
