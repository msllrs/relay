// Adapted from Airband (https://tangled.org/kaeden.codes/airband), Sources/Airband/Audio/
// BluetoothAudioHardware.swift (CoreAudioBluetoothHardware). Airband is MIT licensed;
// Copyright (c) 2026 Kaeden Murphy. The full notice is in StereoHFPHardware.swift, and it applies
// to this file too.

import AudioToolbox
import CoreAudio
import Foundation

/// `StereoHFPHardware` on the real HAL. Every call is a CoreAudio round trip (XPC to coreaudiod),
/// so keep them off the main thread: `StereoHFPCoordinator` runs them on its queue.
final class CoreAudioStereoHFPHardware: StereoHFPHardware, @unchecked Sendable {
    static let shared = CoreAudioStereoHFPHardware()

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    func allDevices() -> [AudioDeviceID] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(Self.system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(Self.system, &address, 0, nil, &size, &devices)
        return status == noErr ? devices : []
    }

    func defaultInputDeviceID() -> AudioDeviceID {
        uint32(Self.system, kAudioHardwarePropertyDefaultInputDevice) ?? 0
    }

    func isAlive(_ deviceID: AudioDeviceID) -> Bool {
        deviceID != 0 && (uint32(deviceID, kAudioDevicePropertyDeviceIsAlive) ?? 0) != 0
    }

    func isRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool {
        deviceID != 0 && (uint32(deviceID, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0
    }

    func transportType(_ deviceID: AudioDeviceID) -> UInt32? {
        deviceID == 0 ? nil : uint32(deviceID, kAudioDevicePropertyTransportType)
    }

    func deviceName(_ deviceID: AudioDeviceID) -> String? {
        deviceID == 0 ? nil : string(deviceID, kAudioObjectPropertyName)
    }

    func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        deviceID == 0 ? nil : string(deviceID, kAudioDevicePropertyDeviceUID)
    }

    func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double {
        guard deviceID != 0 else { return 0 }
        var address = Self.address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr ? rate : 0
    }

    func streamCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        guard deviceID != 0 else { return 0 }
        var address = Self.address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    func relatedDevices(_ deviceID: AudioDeviceID) -> [AudioDeviceID] {
        guard deviceID != 0 else { return [] }
        var address = Self.address(kAudioDevicePropertyRelatedDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &devices)
        return status == noErr ? devices : []
    }

    func stereoHFPSupported(_ deviceID: AudioDeviceID) -> Bool {
        deviceID != 0 && uint32(deviceID, StereoHFPProperty.stereoHFPSupported) == 1
    }

    func stereoHFPEnabled(_ deviceID: AudioDeviceID) -> Bool {
        deviceID != 0 && uint32(deviceID, StereoHFPProperty.stereoHFPEnabled) == 1
    }

    func isFormatSettable(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var address = Self.address(StereoHFPProperty.format)
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
    }

    func currentAudioProfile(_ deviceID: AudioDeviceID) -> UInt32? {
        deviceID == 0 ? nil : uint32(deviceID, StereoHFPProperty.currentAudioProfile)
    }

    /// Writes `'btfo'` as the plugin wants it: a CFDictionary reference, not a bare UInt32.
    @discardableResult
    func setBluetoothFormat(_ deviceID: AudioDeviceID, format: UInt32) -> OSStatus {
        guard deviceID != 0 else { return kAudioHardwareBadDeviceError }
        var address = Self.address(StereoHFPProperty.format)
        let dictionary = [StereoHFPProperty.formatKey: NSNumber(value: format)] as NSDictionary as CFDictionary
        var reference = Unmanaged.passUnretained(dictionary)
        let status = withExtendedLifetime(dictionary) {
            AudioObjectSetPropertyData(
                deviceID, &address, 0, nil,
                UInt32(MemoryLayout<Unmanaged<CFDictionary>>.size), &reference
            )
        }
        if status != noErr {
            NSLog("StereoHFP: btfo=%u on device %u failed (%d)", format, deviceID, status)
        }
        return status
    }

    func outputVolume(_ deviceID: AudioDeviceID) -> Float? {
        guard deviceID != 0 else { return nil }
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        guard AudioHardwareServiceHasProperty(deviceID, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioHardwareServiceGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr ? volume : nil
    }

    @discardableResult
    func setOutputVolume(_ deviceID: AudioDeviceID, volume: Float) -> OSStatus {
        guard deviceID != 0 else { return kAudioHardwareBadDeviceError }
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var value: Float32 = min(max(volume, 0), 1)
        return AudioHardwareServiceSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    // MARK: - Helpers

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func uint32(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = Self.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private func string(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr,
              let string = value?.takeRetainedValue()
        else { return nil }
        return string as String
    }
}
