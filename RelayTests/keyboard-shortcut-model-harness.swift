// Standalone test harness for KeyboardShortcutModel (XCTest needs Xcode, which
// this machine doesn't have). Run with:
//   cat Relay/Models/ModifierKey.swift Relay/Models/KeyboardShortcutModel.swift \
//       Relay/Services/ModifierDoubleTapDetector.swift \
//       RelayTests/keyboard-shortcut-model-harness.swift > /tmp/ksm-test.swift && swift /tmp/ksm-test.swift
// Exits non-zero on failure.

import AppKit

var failures = 0
func expect(_ name: String, _ condition: Bool) {
    if condition {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name)")
        failures += 1
    }
}

// Shortcuts saved before double-tap support have no isDoubleTap key and must
// still decode as chords. 1179648 = ⌘ (1<<20) + ⇧ (1<<17).
do {
    let legacy = Data(#"{"keyCode":15,"modifiers":1179648}"#.utf8)
    let decoded = try? JSONDecoder().decode(KeyboardShortcutModel.self, from: legacy)
    expect("legacy JSON decodes", decoded != nil)
    expect("legacy JSON is a chord", decoded?.isDoubleTap == false)
    expect("legacy JSON equals the default ⌘⇧R", decoded == .default)
}

// Round trip a double-tap.
do {
    let tap = KeyboardShortcutModel.doubleTap(.command)
    let data = try! JSONEncoder().encode(tap)
    let back = try! JSONDecoder().decode(KeyboardShortcutModel.self, from: data)
    expect("double-tap round-trips", back == tap)
    expect("double-tap exposes its modifier", back.doubleTapModifier == .command)
    expect("chord has no double-tap modifier", KeyboardShortcutModel.default.doubleTapModifier == nil)
}

// Display strings.
do {
    expect("chord displays ⇧⌘R", KeyboardShortcutModel.default.displayString == "\u{21E7}\u{2318}R")
    expect("⌘ double-tap displays ⌘⌘", KeyboardShortcutModel.doubleTap(.command).displayString == "\u{2318}\u{2318}")
    expect("fn double-tap displays fn fn", KeyboardShortcutModel.doubleTap(.function).displayString == "fn fn")
    expect("chord prompt", KeyboardShortcutModel.default.startPrompt == "Press \u{21E7}\u{2318}R")
    expect("double-tap prompt", KeyboardShortcutModel.doubleTap(.option).startPrompt == "Double-tap \u{2325}")
}

// A double-tap and a chord on the same modifier are distinct shortcuts.
do {
    let chord = KeyboardShortcutModel(keyCode: 0, modifiers: NSEvent.ModifierFlags.command.rawValue)
    expect("⌘A chord ≠ ⌘⌘", chord != KeyboardShortcutModel.doubleTap(.command))
}

// A lone modifier: side-specific, shown by name, prompted by how it's used.
do {
    let right = KeyboardShortcutModel.loneModifier(.rightOption)
    let data = try! JSONEncoder().encode(right)
    let back = try? JSONDecoder().decode(KeyboardShortcutModel.self, from: data)
    expect("lone modifier round-trips", back == right)
    expect("lone modifier exposes its key", back?.loneModifierKey == .rightOption)
    expect("lone modifier isn't a double-tap", back?.doubleTapModifier == nil)
    expect("chord has no lone modifier", KeyboardShortcutModel.default.loneModifierKey == nil)
    expect("double-tap has no lone modifier", KeyboardShortcutModel.doubleTap(.option).loneModifierKey == nil)
    expect("Right ⌥ displays by name", right.displayString == "Right \u{2325}")
    expect("Left ⌘ displays by name", KeyboardShortcutModel.loneModifier(.leftCommand).displayString == "Left \u{2318}")
    expect("fn displays fn", KeyboardShortcutModel.loneModifier(.function).displayString == "fn")
    expect("lone modifier prompt is a tap", right.startPrompt == "Tap Right \u{2325}")
    expect("lone modifier push-to-talk prompt is a hold", right.startPrompt(holdToTalk: true) == "Hold Right \u{2325}")
    expect("chord push-to-talk prompt is unchanged", KeyboardShortcutModel.default.startPrompt(holdToTalk: true) == "Press \u{21E7}\u{2318}R")
    expect("double-tap push-to-talk prompt is unchanged",
           KeyboardShortcutModel.doubleTap(.option).startPrompt(holdToTalk: true) == "Double-tap \u{2325}")
    expect("Right ⌥ ≠ Left ⌥", right != .loneModifier(.leftOption))
    expect("Right ⌥ ≠ ⌥⌥", right != .doubleTap(.option))
}

// Every saved shape still loads: double-taps saved before lone modifiers
// existed, and a lone modifier whose key code isn't a modifier is rejected
// (load() then falls back to the default) rather than misread as a chord.
do {
    let savedTap = Data(#"{"keyCode":0,"modifiers":1048576,"isDoubleTap":true}"#.utf8)
    let tap = try? JSONDecoder().decode(KeyboardShortcutModel.self, from: savedTap)
    expect("saved double-tap still decodes", tap == .doubleTap(.command))
    expect("saved double-tap isn't a lone modifier", tap?.loneModifierKey == nil)

    let savedLone = Data(#"{"keyCode":61,"modifiers":524288,"isLoneModifier":true}"#.utf8)
    expect("saved lone Right ⌥ decodes",
           (try? JSONDecoder().decode(KeyboardShortcutModel.self, from: savedLone)) == .loneModifier(.rightOption))

    let bogus = Data(#"{"keyCode":15,"modifiers":0,"isLoneModifier":true}"#.utf8)
    expect("lone modifier on a non-modifier key is rejected",
           (try? JSONDecoder().decode(KeyboardShortcutModel.self, from: bogus)) == nil)
}

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll passed")
