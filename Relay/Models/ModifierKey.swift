import Foundation

// Ported from Voiced (https://github.com/ericzakariasson/voiced), MIT License,
// Copyright (c) 2026 Eric Zakariasson: `ModifierKey` and its flag masks
// (VoicedKit/Hotkey/Hotkey.swift).

/// Raw `CGEventFlags` bits, kept here so the lone-modifier hotkey logic stays
/// free of AppKit and can be driven by plain numbers in a harness.
enum EventFlagMask {
    static let shift: UInt64 = 0x0002_0000
    static let control: UInt64 = 0x0004_0000
    static let option: UInt64 = 0x0008_0000
    static let command: UInt64 = 0x0010_0000
    static let function: UInt64 = 0x0080_0000
    static let allGeneric: UInt64 = shift | control | option | command | function

    /// Device-dependent bits (`NX_DEVICE*KEYMASK`) that tell the left key from
    /// the right one. The generic bits above are set for either side.
    static let leftControl: UInt64 = 0x0001
    static let leftShift: UInt64 = 0x0002
    static let rightShift: UInt64 = 0x0004
    static let leftCommand: UInt64 = 0x0008
    static let rightCommand: UInt64 = 0x0010
    static let leftOption: UInt64 = 0x0020
    static let rightOption: UInt64 = 0x0040
    static let rightControl: UInt64 = 0x2000
    static let allDevice: UInt64 = 0x207F
}

/// A physical modifier key that can be held or tapped on its own as the
/// dictation shortcut. Raw values are the key codes (`kVK_RightOption` …)
/// that its `flagsChanged` events carry, which is how the side is told apart.
enum ModifierKey: UInt16, CaseIterable, Sendable {
    case rightCommand = 54
    case leftCommand = 55
    case leftShift = 56
    case leftOption = 58
    case leftControl = 59
    case rightShift = 60
    case rightOption = 61
    case rightControl = 62
    case function = 63

    /// "Right ⌥". Fn is lower-case to match how chords show it ("fn").
    var displayName: String {
        switch self {
        case .rightCommand: "Right \u{2318}"
        case .leftCommand: "Left \u{2318}"
        case .leftShift: "Left \u{21E7}"
        case .rightShift: "Right \u{21E7}"
        case .leftOption: "Left \u{2325}"
        case .rightOption: "Right \u{2325}"
        case .leftControl: "Left \u{2303}"
        case .rightControl: "Right \u{2303}"
        case .function: "fn"
        }
    }

    /// The side-independent flag this key sets.
    var genericMask: UInt64 {
        switch self {
        case .rightCommand, .leftCommand: EventFlagMask.command
        case .leftShift, .rightShift: EventFlagMask.shift
        case .leftOption, .rightOption: EventFlagMask.option
        case .leftControl, .rightControl: EventFlagMask.control
        case .function: EventFlagMask.function
        }
    }

    /// The side-specific flag, nil for Fn (there is only one).
    var deviceMask: UInt64? {
        switch self {
        case .rightCommand: EventFlagMask.rightCommand
        case .leftCommand: EventFlagMask.leftCommand
        case .leftShift: EventFlagMask.leftShift
        case .rightShift: EventFlagMask.rightShift
        case .leftOption: EventFlagMask.leftOption
        case .rightOption: EventFlagMask.rightOption
        case .leftControl: EventFlagMask.leftControl
        case .rightControl: EventFlagMask.rightControl
        case .function: nil
        }
    }

    /// Whether this key is down after a `flagsChanged` event for its own key
    /// code. The generic bit alone can't say: with Left ⌥ held, releasing
    /// Right ⌥ still leaves ⌥ set, so the device bit decides.
    func isPressed(flags: UInt64, wasPressed: Bool) -> Bool {
        guard flags & genericMask != 0 else { return false }
        guard let deviceMask else { return true }
        if flags & EventFlagMask.allDevice != 0 {
            return flags & deviceMask != 0
        }
        // Synthetic events carry no device bits; each flagsChanged for this
        // key then toggles it.
        return !wasPressed
    }

    /// Whether a modifier other than this key (including its other side) is
    /// down in `flags`.
    func otherModifiersHeld(flags: UInt64) -> Bool {
        if flags & EventFlagMask.allGeneric & ~genericMask != 0 {
            return true
        }
        guard let deviceMask else { return false }
        return flags & EventFlagMask.allDevice & ~deviceMask != 0
    }
}
