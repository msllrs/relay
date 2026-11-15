import AppKit
import Carbon.HIToolbox

/// Decides whether focused text should get a ⌘-key the popover also uses.
/// The popover's shortcut monitor is app-wide, so without this ⌘⌫ (delete to
/// start of line) in a Settings dictionary field cleared the whole context
/// stack, and ⌘C copied the prompt instead of the selected text.
///
/// AppKit-only so the standalone harness
/// (RelayTests/popover-key-guard-harness.swift) can run it without Xcode.
enum PopoverKeyGuard {
    @MainActor
    static func textClaims(keyCode: Int, firstResponder: NSResponder?) -> Bool {
        guard let text = firstResponder as? NSTextView else { return false }
        switch keyCode {
        case kVK_Delete:
            return text.isEditable
        case kVK_ANSI_C:
            return text.isEditable || text.selectedRange().length > 0
        default:
            return false
        }
    }
}
