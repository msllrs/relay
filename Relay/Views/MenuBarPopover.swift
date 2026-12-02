import Carbon.HIToolbox
import SwiftUI

struct MenuBarPopover: View {
    @EnvironmentObject var appState: AppState
    private var showSettings: Bool { appState.showSettings }

    private var mainPage: some View {
        MainPage(showSettings: $appState.showSettings)
            .frame(width: 360, alignment: .topLeading)
    }

    private var settingsPage: some View {
        PopoverSettingsPage(showSettings: $appState.showSettings, voiceManager: appState.voiceManager, updaterManager: appState.updaterManager)
            .frame(width: 360, alignment: .topLeading)
    }

    var body: some View {
        // Both pages always exist. The active page drives height via fixedSize;
        // the inactive page is collapsed to height 0 so it doesn't influence layout.
        // Content cross-fades in place while the popover height animates smoothly.
        ZStack(alignment: .topLeading) {
            mainPage
                .frame(height: showSettings ? 0 : nil, alignment: .top)
                .clipped()
                .opacity(showSettings ? 0 : 1)
                .allowsHitTesting(!showSettings)

            settingsPage
                .frame(height: showSettings ? nil : 0, alignment: .top)
                .clipped()
                .opacity(showSettings ? 1 : 0)
                .allowsHitTesting(showSettings)
        }
        .frame(width: 360)
        .clipped()
        .animation(appState.pageTransitionAnimation, value: showSettings)
        .modifier(OptionKeyTracker())
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            var handled = false
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    DispatchQueue.main.async {
                        appState.addItem(ClipboardItem.fromFileURL(url))
                    }
                }
                handled = true
            }
            return handled
        }
    }
}

// MARK: - Main Page

private struct MainPage: View {
    @EnvironmentObject var appState: AppState
    @Binding var showSettings: Bool
    @State private var pinnedToBottom = true
    /// The engine error the banner already showed and timed out; a repeat of
    /// the same message stays hidden until a different error arrives.
    @State private var dismissedEngineError: String?

    private var hasContent: Bool {
        !appState.displayTranscription.isEmpty || appState.stack.hasNonVoiceItems
    }

    private var showProcessingIndicator: Bool {
        appState.isRecording
            && appState.voiceManager.selectedEngineType != .native
            && appState.voiceManager.partialTranscription.isEmpty
    }

    /// Cap the scroll area (between the bars) so long transcriptions don't push the popover off
    /// screen. Reserve ~200pt for the header, pill, and footer chrome.
    private var maxScrollHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return screenHeight * 0.85 - 200
    }

    /// The header, the prompt pill and what reports under it (an engine error, the processing
    /// indicator): the bar at the top of the page.
    private var topBar: some View {
        let hasContent = hasContent

        return VStack(spacing: 0) {
            // Header — hides when recording to give more room to transcription
            HStack {
                HStack(spacing: 6) {
                    Text("Relay")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    #if DEBUG
                    Text("DEV")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.blue.opacity(0.15), in: Capsule())
                    #endif
                }
                    .scaleEffect(showSettings || appState.isRecording ? 0.85 : 1, anchor: .leading)
                    .blur(radius: showSettings || appState.isRecording ? 3 : 0)
                    .opacity(showSettings || appState.isRecording ? 0 : 1)
                    .offset(y: 1)
                    .animation(appState.pageTransitionAnimation, value: showSettings)
                    .onTapGesture {
                        #if DEBUG
                        guard !appState.isDemo else {
                            appState.clearAll()
                            appState.populateDemoStack()
                            return
                        }
                        appState.debugCaptureScreenAnnotation()
                        #else
                        guard appState.isDemo else { return }
                        appState.clearAll()
                        appState.populateDemoStack()
                        #endif
                    }

                Spacer()

                PinButton(isPinned: $appState.pinPopover)
                    .opacity(appState.pinPopover && !showSettings && !appState.isRecording ? 1 : 0)
                    .scaleEffect(appState.pinPopover && !showSettings && !appState.isRecording ? 1 : 0.5)
                    .blur(radius: appState.pinPopover && !showSettings && !appState.isRecording ? 0 : 3)
                    .animation(.easeInOut(duration: 0.2), value: appState.pinPopover)
                    .allowsHitTesting(appState.pinPopover && !showSettings && !appState.isRecording)

                SettingsGearButton(showSettings: $showSettings, isRecording: appState.isRecording)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, appState.isRecording ? 0 : 10)
            .frame(height: appState.isRecording ? 0 : nil)
            .clipped()

            // Prompt pill (idle or recording)
            PromptPillView(
                isRecording: appState.isRecording,
                audioLevel: appState.voiceManager.audioLevel,
                shortcut: appState.dictationShortcut,
                holdToTalk: appState.pushToTalk && appState.hotkeyStartsDictation,
                onStart: { appState.hotkeyTriggered() },
                onStop: { appState.finishDictationAndStop() }
            )
            .padding(.top, appState.isRecording ? 16 : 2)
            .padding(.bottom, hasContent || appState.showCopiedConfirmation || showProcessingIndicator ? 0 : 16)
            .onChange(of: appState.isRecording) { _, recording in
                // A new session gets a fresh banner even if it fails the same way.
                if recording { dismissedEngineError = nil }
            }

            // A failed session (denied microphone, missing model) sets an
            // error the user otherwise never sees. Show it briefly — it
            // shouldn't sit in the popover until the next session start.
            if let engineError = appState.voiceManager.error,
               engineError != dismissedEngineError,
               !appState.isRecording {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    Text(engineError)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .transition(.opacity)
                .task(id: engineError) {
                    try? await Task.sleep(for: .seconds(8))
                    withAnimation(.easeInOut(duration: 0.25)) {
                        dismissedEngineError = engineError
                    }
                }
            }

            // Show a processing indicator for engines that buffer audio before transcribing
            if showProcessingIndicator {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Processing audio…")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 16)
                .transition(.opacity)
            }
        }
    }

    var body: some View {
        let hasContent = hasContent

        // The transcription fills the page and scrolls under the header, pill and footer, which
        // float over it as see-through bars with the blur behind them (see `panelScrollBars`).
        // Sized to content up to the cap, so the panel's height morph keeps working; with
        // nothing to show, the scroller is empty and the page is just its bars.
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // Transcription text with inline chips (scrollable when popover hits max height)
                if hasContent {
                    TranscriptionTextView(
                        text: appState.displayTranscription,
                        items: appState.stack.items,
                        isRecording: appState.isRecording,
                        onRemoveRef: { appState.removeRef($0) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .id("transcription-bottom")
                    .transition(.opacity.combined(with: .blurReplace(.downUp)))
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geo in
                // Points left below the visible area; the offset counts the top bar's inset.
                let remaining = geo.contentSize.height - geo.containerSize.height - (geo.contentOffset.y + geo.contentInsets.top)
                return remaining < 30
            } action: { _, pinned in
                pinnedToBottom = pinned
            }
            .onChange(of: appState.displayTranscription) { _, _ in
                if appState.isRecording && pinnedToBottom {
                    proxy.scrollTo("transcription-bottom", anchor: .bottom)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .panelScrollBars(maxContentHeight: maxScrollHeight) {
                topBar
            } bottom: {
                // Footer: divider + action buttons
                FooterView(
                    hasContent: hasContent,
                    showCopiedConfirmation: appState.showCopiedConfirmation,
                    onCopy: { appState.copyPromptToClipboard() },
                    onClear: {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            appState.clearAll()
                        }
                    }
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: hasContent)
        .background(PopoverKeyHandler(actions: {
            // A shortcut recorder capturing the next keystroke gets every key,
            // including ⌘Q and Esc — otherwise the popover's own shortcuts
            // fire (or quit the app) mid-capture.
            guard !appState.shortcutRecorderArmed else { return [:] }
            var actions: [Int: () -> Void] = [
                kVK_ANSI_Comma: { appState.openSettings() },
                kVK_ANSI_Q: { NSApplication.shared.terminate(nil) },
            ]
            if hasContent {
                actions[kVK_ANSI_C] = { appState.copyPromptToClipboard() }
                actions[kVK_Delete] = {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        appState.clearAll()
                    }
                }
            }
            return actions
        }(), bareActions: {
            var bare: [Int: () -> Void] = [:]
            if appState.pinPopover && !appState.shortcutRecorderArmed {
                bare[kVK_Escape] = {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            return bare
        }()))
    }
}

// MARK: - Pin Button

/// Small pin icon shown next to the settings cog when popover is pinned.
/// Tapping it unpins the popover.
private struct PinButton: View {
    @Binding var isPinned: Bool

    var body: some View {
        Button {
            isPinned.toggle()
        } label: {
            Image(systemName: "pin.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .offset(y: 1)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Unpin popover")
        .accessibilityLabel("Unpin popover")
    }
}

// MARK: - Settings Gear / Close Button

/// Gear icon that morphs into an X when settings are shown.
/// Click gear → open settings. Click X → close settings. Option-click → quit.
struct SettingsGearButton: View {
    @EnvironmentObject var appState: AppState
    @Binding var showSettings: Bool
    var isRecording: Bool = false
    @State private var isHovered = false
    @Environment(\.optionKeyHeld) private var optionHeld

    /// Whether the gear/icon should be visible (hidden while recording).
    private var visible: Bool { !isRecording }

    private var title: String {
        optionHeld ? "Quit Relay" : showSettings ? "Close Settings" : "Settings"
    }

    var body: some View {
        Button {
            if optionHeld {
                NSApplication.shared.terminate(nil)
            } else {
                appState.openSettings()
            }
        } label: {
            ZStack {
                // Power icon (option held)
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isHovered ? .red : .secondary)
                    .scaleEffect(optionHeld && visible ? 1 : 0.5)
                    .blur(radius: optionHeld && visible ? 0 : 3)
                    .opacity(optionHeld && visible ? 1 : 0)

                // Gear icon (main page, no option)
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .scaleEffect(!optionHeld && !showSettings && visible ? 1 : 0.5)
                    .blur(radius: !optionHeld && !showSettings && visible ? 0 : 3)
                    .opacity(!optionHeld && !showSettings && visible ? 1 : 0)

                // X icon (settings page, no option)
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .scaleEffect(!optionHeld && showSettings && visible ? 1 : 0.5)
                    .blur(radius: !optionHeld && showSettings && visible ? 0 : 3)
                    .opacity(!optionHeld && showSettings && visible ? 1 : 0)
            }
            .animation(.easeInOut(duration: 0.25), value: optionHeld)
            .animation(appState.pageTransitionAnimation, value: showSettings)
            .animation(.easeInOut(duration: 0.25), value: isRecording)
            .offset(y: 1)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .opacity(isHovered ? 1 : 0.7)
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Popover Keyboard Shortcuts

/// Intercepts keyboard shortcuts while the popover is open.
/// ⌘C (copy prompt), ⌘⌫ (clear stack), ⌘, (settings), ⌘Q (quit).
/// Also handles bare key actions (no modifiers) like Esc to close a pinned popover.
private struct PopoverKeyHandler: NSViewRepresentable {
    var actions: [Int: () -> Void]
    var bareActions: [Int: () -> Void] = [:]

    func makeNSView(context: Context) -> KeyHandlerNSView {
        let view = KeyHandlerNSView()
        view.actions = actions
        view.bareActions = bareActions
        return view
    }

    func updateNSView(_ nsView: KeyHandlerNSView, context: Context) {
        nsView.actions = actions
        nsView.bareActions = bareActions
    }
}

private final class KeyHandlerNSView: NSView {
    var actions: [Int: () -> Void] = [:]
    var bareActions: [Int: () -> Void] = [:]
    private nonisolated(unsafe) var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Only the panel's own keys: a local monitor sees every window of Relay's, and
                // with the panel pinned open over Settings, ⌘C in a dictionary rule's field
                // would otherwise copy the prompt.
                guard let self, event.window === self.window else { return event }
                if event.modifierFlags.contains(.command) {
                    let textClaims = MainActor.assumeIsolated {
                        PopoverKeyGuard.textClaims(keyCode: Int(event.keyCode), firstResponder: event.window?.firstResponder)
                    }
                    if !textClaims, let action = self.actions[Int(event.keyCode)] {
                        MainActor.assumeIsolated { action() }
                        return nil
                    }
                } else if let action = self.bareActions[Int(event.keyCode)] {
                    MainActor.assumeIsolated { action() }
                    return nil
                }
                return event
            }
        } else if window == nil, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    override func removeFromSuperview() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        super.removeFromSuperview()
    }
}
