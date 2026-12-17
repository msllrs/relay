// Adapted from Airband (https://tangled.org/kaeden.codes/airband), Sources/Airband/Audio/
// BluetoothAudioHardware.swift. Airband is MIT licensed:
//
//   MIT License
//   Copyright (c) 2026 Kaeden Murphy
//
//   Permission is hereby granted, free of charge, to any person obtaining a copy of this software
//   and associated documentation files (the "Software"), to deal in the Software without
//   restriction, including without limitation the rights to use, copy, modify, merge, publish,
//   distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
//   Software is furnished to do so, subject to the following conditions:
//
//   The above copyright notice and this permission notice shall be included in all copies or
//   substantial portions of the Software.
//
//   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
//   BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
//   NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
//   DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

import CoreAudio
import Foundation

/// Undocumented CoreAudio selectors that Apple's BTAudioHALPlugin.driver implements on a Bluetooth
/// headset's *output* device. Nothing in the SDK names them; Airband found them, and they're how
/// a headset that supports it is held in Stereo HFP (48 kHz stereo out alongside the mic) instead
/// of the 16 kHz mono call mode macOS drops into when an app opens the headset's mic.
enum StereoHFPProperty {
    /// `'shsp'`: the headset can do Stereo HFP (UInt32 0/1). AirPods Pro 2 and later, AirPods 4.
    static let stereoHFPSupported: AudioObjectPropertySelector = 0x7368_7370
    /// `'shen'`: Stereo HFP is switched on for it (UInt32 0/1).
    static let stereoHFPEnabled: AudioObjectPropertySelector = 0x7368_656E
    /// `'btfo'`: the format, set as a CFDictionary `{ formatKey: UInt32 }`.
    static let format: AudioObjectPropertySelector = 0x6274_666F
    /// `'avcp'`: the profile the link is in now (a FourCC, `StereoHFPProfile`).
    static let currentAudioProfile: AudioObjectPropertySelector = 0x6176_6370

    static let formatKey = "kBluetoothAudioDevicePropertyFormat"
    /// `btfo` = 0 puts the headset back on A2DP (`'tacl'`).
    static let formatA2DP: UInt32 = 0
    /// `btfo` = 1 asks for Stereo HFP (`'tsco'`), 48 kHz when no output IO is running at the time.
    static let formatStereoHFP: UInt32 = 1
}

/// The Bluetooth link's profile, as `'avcp'` reports it.
enum StereoHFPProfile: UInt32, Sendable {
    /// `'tacl'`: A2DP, output only, full-quality stereo.
    case a2dp = 0x7461_636C
    /// `'tsco'`: SCO, the mic's profile: Stereo HFP or the plain mono call mode, told apart by rate.
    case sco = 0x7473_636F
    /// `'tlea'`: LE Audio.
    case leAudio = 0x746C_6561
    /// `'leca'`: LE Connected Audio.
    case leConnectedAudio = 0x6C65_6361
}

/// What a headset in `'tsco'` sounds like, told by the output's nominal rate.
enum StereoHFPMode: Equatable, Sendable {
    /// 48 kHz (≥ 44.1) stereo: what Relay asks for.
    case highStereo
    /// 24 kHz stereo: what `btfo` = 1 lands in when output IO was running as it was sent.
    case lowStereo
    /// 16 kHz or less, mono: the muffled call mode.
    case mono

    static let highStereoFloor: Double = 44_100
    static let monoCeiling: Double = 16_000

    /// The mode for a profile and rate, or nil when the link isn't in `'tsco'` (or the rate is unknown).
    static func classify(profile: UInt32?, sampleRate: Double) -> StereoHFPMode? {
        guard profile == StereoHFPProfile.sco.rawValue, sampleRate > 0 else { return nil }
        if sampleRate >= highStereoFloor { return .highStereo }
        if sampleRate <= monoCeiling { return .mono }
        return .lowStereo
    }
}

/// A Bluetooth headset as Relay pairs it: the input device it records from and the output device
/// the `btfo`/`avcp` selectors live on.
struct StereoHFPHeadset: Equatable, Sendable {
    let inputID: AudioDeviceID
    let outputID: AudioDeviceID
    let outputUID: String
    let name: String
    /// `'shsp'` and `'shen'` both read 1 and `'btfo'` is settable. Some headsets (e.g. Bose QC)
    /// report `'btfo'` settable without either flag, so all three are needed.
    let isEligible: Bool
}

/// The CoreAudio reads and writes the Stereo HFP logic needs, as a protocol so a harness can drive
/// the logic with a fake headset. The real one is `CoreAudioStereoHFPHardware`.
protocol StereoHFPHardware: AnyObject, Sendable {
    func allDevices() -> [AudioDeviceID]
    func defaultInputDeviceID() -> AudioDeviceID
    func isAlive(_ deviceID: AudioDeviceID) -> Bool
    func isRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool
    func transportType(_ deviceID: AudioDeviceID) -> UInt32?
    func deviceName(_ deviceID: AudioDeviceID) -> String?
    func deviceUID(_ deviceID: AudioDeviceID) -> String?
    func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double
    func streamCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int
    func relatedDevices(_ deviceID: AudioDeviceID) -> [AudioDeviceID]
    func stereoHFPSupported(_ deviceID: AudioDeviceID) -> Bool
    func stereoHFPEnabled(_ deviceID: AudioDeviceID) -> Bool
    func isFormatSettable(_ deviceID: AudioDeviceID) -> Bool
    func currentAudioProfile(_ deviceID: AudioDeviceID) -> UInt32?
    @discardableResult
    func setBluetoothFormat(_ deviceID: AudioDeviceID, format: UInt32) -> OSStatus
    /// The output's volume (0–1), nil when it has none to read.
    func outputVolume(_ deviceID: AudioDeviceID) -> Float?
    @discardableResult
    func setOutputVolume(_ deviceID: AudioDeviceID, volume: Float) -> OSStatus
}

extension StereoHFPHardware {
    private func isBluetooth(_ deviceID: AudioDeviceID) -> Bool {
        guard let transport = transportType(deviceID) else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// The headset an input device belongs to, or nil when it isn't a Bluetooth headset's mic.
    /// Pairs the way Airband does, from the other side: the input's related devices first, then
    /// its UID with `:input` swapped for `:output`, then the same device if it has output streams.
    func headset(forInput inputID: AudioDeviceID) -> StereoHFPHeadset? {
        guard inputID != 0, isAlive(inputID), isBluetooth(inputID),
              streamCount(inputID, scope: kAudioDevicePropertyScopeInput) > 0
        else { return nil }

        func hasOutput(_ id: AudioDeviceID) -> Bool {
            streamCount(id, scope: kAudioDevicePropertyScopeOutput) > 0
        }

        var outputID: AudioDeviceID?
        for related in relatedDevices(inputID) where related != inputID && related != 0 {
            if isBluetooth(related), hasOutput(related) {
                outputID = related
                break
            }
        }
        if outputID == nil, let uid = deviceUID(inputID), uid.hasSuffix(":input") {
            let outputUID = String(uid.dropLast(":input".count)) + ":output"
            outputID = allDevices().first { deviceUID($0) == outputUID && hasOutput($0) }
        }
        if outputID == nil, hasOutput(inputID) {
            outputID = inputID
        }
        guard let outputID, let outputUID = deviceUID(outputID) else { return nil }

        return StereoHFPHeadset(
            inputID: inputID,
            outputID: outputID,
            outputUID: outputUID,
            name: deviceName(outputID) ?? deviceName(inputID) ?? "Headset",
            isEligible: stereoHFPSupported(outputID) && stereoHFPEnabled(outputID) && isFormatSettable(outputID)
        )
    }

    /// The output device with this UID, if it's connected.
    func outputDevice(uid: String) -> AudioDeviceID? {
        allDevices().first { deviceUID($0) == uid && isAlive($0) }
    }
}

/// Something scheduled on a `StereoHFPClock` that can be called off.
protocol StereoHFPTimer: AnyObject {
    func cancel()
}

/// Time for the Stereo HFP logic: the real one sleeps and schedules on the controller's queue; a
/// harness's runs on virtual time, so the waits cost nothing and the fake headset's switches land
/// exactly when it says.
protocol StereoHFPClock: AnyObject {
    var now: TimeInterval { get }
    func sleep(_ seconds: TimeInterval)
    /// Run `work` after `delay`, on the same queue the controller is confined to.
    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> StereoHFPTimer
}
