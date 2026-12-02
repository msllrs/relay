import AppKit
import Carbon.HIToolbox
import Foundation

/// Represents a customizable keyboard shortcut: a chord (key code plus
/// modifier flags), a single modifier tapped twice (`isDoubleTap`, with
/// `modifiers` holding that one flag and `keyCode` unused), or one
/// side-specific modifier key on its own (`isLoneModifier`, with `keyCode`
/// the modifier's own key code, e.g. Right ⌥, and `modifiers` its flag).
struct KeyboardShortcutModel: Codable, Equatable, Sendable {
    let keyCode: UInt16
    let modifiers: UInt
    var isDoubleTap: Bool = false
    var isLoneModifier: Bool = false

    /// A "double-tap ⌘" style shortcut for one of `ModifierDoubleTapDetector.tappable`.
    static func doubleTap(_ modifier: NSEvent.ModifierFlags) -> KeyboardShortcutModel {
        KeyboardShortcutModel(keyCode: 0, modifiers: modifier.rawValue, isDoubleTap: true)
    }

    /// The tapped modifier when this is a double-tap shortcut.
    var doubleTapModifier: NSEvent.ModifierFlags? {
        isDoubleTap ? modifierFlags : nil
    }

    /// A "Right ⌥" style shortcut: the key held (push-to-talk) or tapped on
    /// its own. `modifiers` carries its flag so the shortcut still reads
    /// sensibly to code that only looks at flags.
    static func loneModifier(_ key: ModifierKey) -> KeyboardShortcutModel {
        KeyboardShortcutModel(
            keyCode: key.rawValue,
            modifiers: UInt(key.genericMask),
            isLoneModifier: true
        )
    }

    /// The key when this is a lone-modifier shortcut.
    var loneModifierKey: ModifierKey? {
        isLoneModifier ? ModifierKey(rawValue: keyCode) : nil
    }

    /// Default shortcut: Cmd+Shift+R
    static let `default` = KeyboardShortcutModel(
        keyCode: 15, // 'R'
        modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue
    )

    /// Default annotation shortcut: Cmd+Shift+A
    static let annotateDefault = KeyboardShortcutModel(
        keyCode: 0, // 'A'
        modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue
    )

    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers).intersection(.deviceIndependentFlagsMask)
    }

    /// Human-readable display string using Unicode modifier symbols. A
    /// double-tap shows its modifier twice ("⌘⌘"); a lone modifier is named
    /// with its side ("Right ⌥").
    var displayString: String {
        if let key = loneModifierKey {
            return key.displayName
        }
        if isDoubleTap {
            let symbol = Self.symbol(for: modifierFlags)
            return symbol.count == 1 ? symbol + symbol : "\(symbol) \(symbol)"
        }
        return Self.symbols(for: modifierFlags) + keyName
    }

    /// The popover's idle prompt: "Press ⌘⇧R" for a chord, "Double-tap ⌘" for a tap.
    var startPrompt: String {
        startPrompt(holdToTalk: false)
    }

    /// The idle prompt for the current mode. Only a lone modifier reads
    /// differently: it starts on a tap, or with push-to-talk on a hold, and
    /// "Press Right ⌥" would suggest either.
    func startPrompt(holdToTalk: Bool) -> String {
        if let key = loneModifierKey {
            return "\(holdToTalk ? "Hold" : "Tap") \(key.displayName)"
        }
        return isDoubleTap ? "Double-tap \(Self.symbol(for: modifierFlags))" : "Press \(displayString)"
    }

    /// Unicode symbols for every modifier in `flags`, in the standard macOS order.
    static func symbols(for flags: NSEvent.ModifierFlags) -> String {
        var parts: [String] = []
        if flags.contains(.control) { parts.append("\u{2303}") }
        if flags.contains(.option) { parts.append("\u{2325}") }
        if flags.contains(.shift) { parts.append("\u{21E7}") }
        if flags.contains(.command) { parts.append("\u{2318}") }
        if flags.contains(.function) { parts.append("fn") }
        return parts.joined()
    }

    /// Symbol for a single modifier.
    static func symbol(for flag: NSEvent.ModifierFlags) -> String {
        symbols(for: flag)
    }

    private var keyName: String {
        // Map common key codes to readable names
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_M: return "M"
        case kVK_Return: return "\u{21A9}"
        case kVK_Space: return "Space"
        case kVK_Delete: return "\u{232B}"
        case kVK_Escape: return "\u{238B}"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default:
            // Fallback: try to get character from key code
            if let chars = keyCodeToCharacter(keyCode) {
                return chars.uppercased()
            }
            return "?"
        }
    }

    private func keyCodeToCharacter(_ keyCode: UInt16) -> String? {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = unsafeBitCast(layoutData, to: CFData.self) as Data
        return data.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) -> String? in
            let layoutPtr = ptr.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            var deadKeyState: UInt32 = 0
            var length: Int = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layoutPtr,
                keyCode,
                UInt16(kUCKeyActionDown),
                0, // no modifiers
                UInt32(LMGetKbdType()),
                UInt32(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                4,
                &length,
                &chars
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }

    // MARK: - Persistence

    private static let defaultsKey = "customKeyboardShortcut"
    static let annotateDefaultsKey = "annotateKeyboardShortcut"

    static func load() -> KeyboardShortcutModel {
        load(key: defaultsKey, fallback: .default)
    }

    func save() {
        save(key: Self.defaultsKey)
    }

    /// Load a shortcut from an arbitrary UserDefaults key, falling back when absent.
    static func load(key: String, fallback: KeyboardShortcutModel) -> KeyboardShortcutModel {
        guard let data = UserDefaults.standard.data(forKey: key),
              let model = try? JSONDecoder().decode(KeyboardShortcutModel.self, from: data) else {
            return fallback
        }
        return model
    }

    /// Save this shortcut to an arbitrary UserDefaults key.
    func save(key: String) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Codable

/// Custom decoding keeps shortcuts saved before double-tap and lone-modifier
/// support loading: they have neither key and must read as chords (or
/// double-taps). Lives in an extension so the memberwise initializer survives.
extension KeyboardShortcutModel {
    private enum CodingKeys: String, CodingKey { case keyCode, modifiers, isDoubleTap, isLoneModifier }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(UInt16.self, forKey: .keyCode)
        modifiers = try c.decode(UInt.self, forKey: .modifiers)
        isDoubleTap = try c.decodeIfPresent(Bool.self, forKey: .isDoubleTap) ?? false
        isLoneModifier = try c.decodeIfPresent(Bool.self, forKey: .isLoneModifier) ?? false
        // Read as a chord, a lone modifier on any other key would register
        // a hotkey nobody recorded; failing lets load() fall back instead.
        if isLoneModifier, ModifierKey(rawValue: keyCode) == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .keyCode, in: c,
                debugDescription: "Lone-modifier shortcut on non-modifier key code \(keyCode)"
            )
        }
    }
}
