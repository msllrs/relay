# Agents Guide for Relay

## Project
macOS menu bar app (SwiftUI) that captures clipboard items and voice notes into structured LLM prompts.

## Build & Run
```bash
# Build only (bare binary, no mic permissions)
swift build

# Build .app bundle with proper entitlements (required for mic/speech)
./build-app.sh
open ".build/Relay Dev.app"
```

**Important:** Always use `build-app.sh` when testing voice features. The bare `swift build` binary lacks the Info.plist and codesigning needed for microphone access on macOS. Without the `.app` bundle, `AVAudioEngine` silently receives zeroed audio buffers.

**SDK stamp:** With Xcode 27, bare `swift build` stamps the deployment target (15.0) as the binary's SDK version, and AppKit then falls back to old compatibility behaviors (e.g. the settings popover not resizing). `build-app.sh` passes `-Xlinker -platform_version` with the real SDK from `xcrun` to fix this, and `Scripts/check-sdk-stamp.sh` fails the build if a bundled binary is still stamped wrong.

## Architecture

### Core
- **AppState** (`Services/AppState.swift`) — `@MainActor` ObservableObject, owns all state including `VoiceManager`, `ClipboardMonitor`, `HotkeyManager`
- **ContextStack** (`Models/ContextStack.swift`) — ordered list of `ClipboardItem`, max 20
- **ClipboardMonitor** (`Services/ClipboardMonitor.swift`) — polls `NSPasteboard` every 0.5s, deduplicates against last item
- **PromptComposer** (`Services/PromptComposer.swift`) — generates XML-tagged prompt from task + items
- **HotkeyManager** (`Services/HotkeyManager.swift`) — customizable global keyboard shortcut via `NSEvent` monitors
- **LoneModifierHotkeyMonitor** (`Services/LoneModifierHotkeyMonitor.swift`) — a single side-specific modifier (Right ⌥, fn, …) as the dictation shortcut: a pass-through `EventTap` feeds `LoneModifierHotkeyMachine` (hold past 250ms to talk; other input inside the 250ms spoils it, after that keys pass through and the recording runs to the release, Esc cancels; clean tap toggles with push-to-talk off); ported from Voiced (MIT)

### Voice
- **SpeechEngine** (`Voice/SpeechEngine.swift`) — protocol: `startStreaming`, `stopAndTranscribe`, `cancel`, `downloadModel`
- **NativeSpeechEngine** — `SFSpeechRecognizer` + `AVAudioEngine` (no download needed)
- **WhisperKitEngine** — WhisperKit batch transcription (guarded with `#if canImport`)
- **FluidAudioEngine** — FluidAudio/Parakeet streaming transcription (guarded with `#if canImport`)
- **CohereTranscribeEngine** — Cohere Transcribe 2 Nano, batch only, over a `CohereBackend` (how the model gets ready, the partial cadence, why it can't run) and any `CohereTranscribing` model: partials transcribe the audio since the last 35 s cut again every 0.7 s, so the stop waits for one window at most (`CohereLiveTranscript`, `CohereChunker` in `CohereTranscript.swift`). Two backends:
  - **"Cohere" (`.cohereMetal`, `CohereBackend.metal`)** — cohere-metal's hand-written Metal 4 kernels on the GPU (`CohereMetalTranscriber`), vendored from github.com/BradleyFarquharson/cohere-metal (MIT) at commit 4b6b50d in `Voice/CohereMetal/` (types prefixed `CohereMetal`, macOS 26 only; `Kernels.metal` is a resource compiled at run time; Probe.swift, the CLI, bench/ and tools/ left out). Offered only on macOS 26 with a Metal 4 GPU (`CohereMetalSupport`); a saved choice loads as Core ML elsewhere, or once making the engine has thrown. Its 886 MB export (weights.bin, index.json, vocab.json from cohere-metal's `tools/export.py`) is pinned by SHA-256 in `CohereMetalModelStore` and looked for in `~/Library/Application Support/Relay/Models/cohere-transcribe-2.0-nano-metal-4b6b50d`, then `~/.cache/cohere-metal/nano`. Nothing hosts it yet: setting `CohereMetalModelStore.remote` to a Hugging Face repo and revision makes it download, with the Core ML store's download
  - **"Cohere (Core ML)" (`.cohere`, `CohereBackend.coreML`)** — ysrdevs' conversion (`CohereTranscriber`). The 448 MB model is downloaded by `CohereModelStore` at a pinned revision into `~/Library/Application Support/Relay/Models` (shared by Relay and Relay Dev). macOS 27 can't build the decoder on the CPU alone, so it falls back to the Neural Engine
  - `RelayTests/cohere-wav-check.swift` and `cohere-engine-check.swift` run either real model (`coreml` or `metal`) on audio files headless
- **VoiceManager** (`Voice/VoiceManager.swift`) — manages active engine, recording state, mic volume save/restore

### Audio Gotchas
- `AVAudioEngine` must be created **fresh each recording session** — a persistent engine caches stale audio graphs and delivers zeros
- Always pass `nil` as tap format to `installTap(onBus:bufferSize:format:)` — let Core Audio negotiate; explicit formats break with AirPods and device switching
- `setVoiceProcessingEnabled(true)` activates Bluetooth HFP for AirPods but outputs multi-channel (3-7ch) which `SFSpeechRecognizer` can't handle — don't use it with Native engine
- `SystemAudioHelper` (`Services/SystemAudioHelper.swift`) wraps CoreAudio for input volume control

### Views
- **MenuBarPopover** — main UI: header, record pill, transcription, footer buttons; the gear (and ⌘,, and a right-click on the status item) opens Settings
- **Settings window** (`SettingsWindowController`, `Views/SettingsWindow.swift`, `SettingsForm.swift`, `SettingsStyle.swift`) — Lilt's Settings ported: a window of Relay's own with a sidebar of pages (`Models/SettingsPage.swift`), pages inside pages, a breadcrumb title bar, and rows as cards (`SettingsFormStyle`); tokens in `SettingsStyle`/`SettingsMetrics`
- **SettingsView.swift** — the pages' rows (`SettingsPageContent`), dictionary editor, capture history, shortcut recorder
- **PromptPillView** — idle "press <shortcut>" pill that becomes the stop button and waveform while recording
- **TranscriptionTextView** — transcript with inline `[ref:N]` chips (**RefChipView**: hover preview, ⌥-click to remove)
- **RecordingOverlayView** — floating recording indicator, next to the focused app's text cursor or below the menu bar icon (`recordingOverlayPosition`)

### Next to Text (recording overlay placement)
Ported from Voiced (MIT, Eric Zakariasson). `FocusedTextLookup` asks the app being typed into, off the main thread with a 0.1 s timeout per call, where its caret is (`FocusedTextLocator`); `RecordingOverlayPlacement` turns that into a place (caret → field → window → under the status item), tested in `recording-overlay-placement-harness.swift` and `focused-text-locator-harness.swift`. Rules a change must keep:
- **Read positions only**: the focused element, the selected range's location/length, the bounds for that range (or the text-marker equivalent), element and window position/size. Never a value, selected text, string for a range or title.
- **Write nothing to another app.** Never set `AXManualAccessibility` or `AXEnhancedUserInterface`: they tell the app a screen reader is present, and VS Code-based editors (Cursor) change behaviour. Chromium/Electron apps get one role read (`readApplicationRole`) that switches their tree on, only when they gave no focused element (`AccessibilityWake`); again whenever they go quiet, since Chromium switches the tree off again during a run.
- **Ask only with Next to Text on**, and use the answer to place the overlay only: never stored, sent or logged.

### Stereo HFP (AirPods)
Ported from Airband (MIT, Kaeden Murphy). Opening AirPods' mic drops the Mac's audio into 16 kHz mono call mode; AirPods Pro 2+ and AirPods 4 can instead do 48 kHz Stereo HFP, switched with undocumented BTAudioHALPlugin selectors on the headset's output device (`'shsp'`, `'shen'`, `'btfo'`, `'avcp'`, in `Voice/StereoHFPHardware.swift`). `StereoHFPController` decides (tested in `stereo-hfp-harness.swift` against a fake headset); `StereoHFPCoordinator` runs it on its own queue; VoiceManager's capture hooks (`.recording`) and `PreRollAudioService` (`.warmCapture`) are its holders. Rules a change must keep:
- **btfo=1 before the mic opens**, and the mic only once `'avcp'` reads `'tsco'`: once a capture has the link in call mode, btfo=1 is ignored.
- **btfo=0 only once the mic's IO has stopped** (it's ignored before), and never cancelled; a btfo=0 that didn't land is retried while another app holds the mic.
- btfo=1 while output plays lands in 24 kHz, not 48. Relay sends it anyway at a dictation (no waiting for a pause); warm capture cycles once at a pause. A recording is never cycled.
- A recording releases after a 10 s linger (dictations in a row reuse it); warm capture, sleep, the setting off, a device change and quit release at once. Quit closes every capture first (`AudioCaptureSourceFactory.stopAllForTermination`). The engaged headset's UID is kept (`stereoHFPEngagedOutputUID`) so a launch after a crash puts it back.
- No CoreAudio call on the main thread. `RelayTests/stereo-hfp-live-check.swift` switches real AirPods: only with their owner's say-so.

## Concurrency
- All UI/state types are `@MainActor`
- `SpeechEngine` protocol is `Sendable`, implementations are `@unchecked Sendable`
- `ClipboardMonitor` uses `MainActor.assumeIsolated` in Timer callback
- `HotkeyManager` uses `nonisolated(unsafe)` for NSEvent monitor references
- Swift 6 strict concurrency is enabled

## Settings (UserDefaults keys)
- `clearStackOnCopy` — clear context stack after copying prompt
- `alwaysOnMonitoring` — start monitoring on launch
- `maxMicOnRecord` — set input volume to 1.0 during recording (default: true)
- `hotkeyStartsDictation` — hotkey starts recording instead of just toggling monitoring
- `selectedSpeechEngine` — native/whisperKit/parakeet/speechAnalyzer/cohereMetal/cohere (`cohere` is Core ML, its id from before Metal)
- `customKeyboardShortcut` — JSON-encoded `KeyboardShortcutModel` (chord, `isDoubleTap`, or `isLoneModifier` with the modifier's own key code)
- `recordingOverlayPosition` — nextToText (default) / underMenuBarIcon
- `keepAirPodsInStereo` — hold eligible AirPods in Stereo HFP while recording (default: true; the row shows only for such an input)

## Tests
- `Scripts/run-harnesses.sh` runs every standalone harness in `RelayTests/*-harness.swift` (each names the sources it needs in its header); pass harness paths to run a subset
- New tests are harnesses: concatenate the sources under test with the harness and run with `swift`, exit non-zero on failure
- The XCTest files in `RelayTests/` have no test target in Package.swift
