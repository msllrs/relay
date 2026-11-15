// Standalone test harness for PopoverKeyGuard (XCTest needs Xcode, which this
// machine doesn't have). Run with:
//   cat Relay/Services/PopoverKeyGuard.swift RelayTests/popover-key-guard-harness.swift \
//       > /tmp/pkg-test.swift && swift /tmp/pkg-test.swift
// Exits non-zero on failure.
//
// Reproduces the popover shortcuts stealing text-editing keys: the popover
// claims ⌘C (copy prompt) and ⌘⌫ (clear stack) app-wide, so in a Settings
// dictionary field ⌘⌫ — delete to start of line — wiped the whole context
// stack, and ⌘C copied the prompt instead of the selected text (same in a
// chip preview's selectable text). Text that has focus must get those keys.

import AppKit
import Carbon.HIToolbox

var failures = 0
func expect(_ name: String, _ got: Bool, _ expected: Bool) {
    if got == expected {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name): expected \(expected), got \(got)")
        failures += 1
    }
}

@MainActor
func textView(editable: Bool, selecting range: NSRange = NSRange(location: 0, length: 0)) -> NSTextView {
    let view = NSTextView()
    view.string = "um, uh"
    view.isEditable = editable
    view.isSelectable = true
    view.setSelectedRange(range)
    return view
}

MainActor.assumeIsolated {
    let field = textView(editable: true)
    expect("⌘⌫ in an editable field deletes text, not the stack",
           PopoverKeyGuard.textClaims(keyCode: kVK_Delete, firstResponder: field), true)
    expect("⌘C in an editable field copies its text",
           PopoverKeyGuard.textClaims(keyCode: kVK_ANSI_C, firstResponder: field), true)

    let selected = textView(editable: false, selecting: NSRange(location: 0, length: 2))
    expect("⌘C with selected read-only text copies the selection",
           PopoverKeyGuard.textClaims(keyCode: kVK_ANSI_C, firstResponder: selected), true)
    expect("⌘⌫ in read-only text still clears the stack",
           PopoverKeyGuard.textClaims(keyCode: kVK_Delete, firstResponder: selected), false)

    let unselected = textView(editable: false)
    expect("⌘C in read-only text with no selection copies the prompt",
           PopoverKeyGuard.textClaims(keyCode: kVK_ANSI_C, firstResponder: unselected), false)

    expect("no text focus leaves ⌘C to the popover",
           PopoverKeyGuard.textClaims(keyCode: kVK_ANSI_C, firstResponder: NSView()), false)
    expect("nil responder leaves ⌘⌫ to the popover",
           PopoverKeyGuard.textClaims(keyCode: kVK_Delete, firstResponder: nil), false)
    expect("⌘, always opens settings, even from a field",
           PopoverKeyGuard.textClaims(keyCode: kVK_ANSI_Comma, firstResponder: field), false)
}

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
