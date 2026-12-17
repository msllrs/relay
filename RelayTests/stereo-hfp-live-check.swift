// Live check, not a harness: switches real AirPods into Stereo HFP and back, through the same
// CoreAudio code Relay uses. Run it only with the AirPods' owner's say-so: it changes their
// Bluetooth profile (a short audio dropout each way, and a stem squeeze mutes the mic meanwhile).
//   cat Relay/Voice/StereoHFPHardware.swift Relay/Voice/CoreAudioStereoHFPHardware.swift \
//       RelayTests/stereo-hfp-live-check.swift > /tmp/shfp-live.swift \
//     && swiftc -O -swift-version 6 /tmp/shfp-live.swift -o /tmp/shfp-live && /tmp/shfp-live [--probe | --yes]
// --probe only reads (shsp/shen/avcp/rate for every Bluetooth headset) and changes nothing.
// --yes runs the switch. Exits non-zero on failure. Opens no mic, plays nothing, opens no window.
//
// What has to hold, with the AirPods as the default input:
// (eligible) the default input pairs to an output reading shsp = 1, shen = 1, btfo settable;
// (engage)   btfo=1 lands 'avcp' on 'tsco' within 1.5 s, at ≥ 44.1 kHz with nothing playing
//            (with something playing, 24 kHz is the expected fallback: reported, not failed);
// (release)  btfo=0 lands back on 'tacl' within 1 s;
// (volume)   reported before, in 'tsco', and after, to see bluetoothd's cached HFP level.
// It always sends btfo=0 before exiting once it has sent btfo=1, Ctrl-C included.

import CoreAudio
import Foundation

let hw = CoreAudioStereoHFPHardware.shared
let args = Set(CommandLine.arguments.dropFirst())

func fourCC(_ value: UInt32?) -> String {
    guard let value else { return "nil" }
    let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
    return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08x", value)
}

func describe(_ out: AudioDeviceID) -> String {
    let volume = hw.outputVolume(out).map { String(format: "%.2f", $0) } ?? "–"
    return "avcp=\(fourCC(hw.currentAudioProfile(out))) rate=\(Int(hw.nominalSampleRate(out))) outputRunning=\(hw.isRunningSomewhere(out)) volume=\(volume)"
}

func poll(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.025)
    }
    return condition()
}

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : "  \(detail)")")
    if !ok { failures += 1 }
}

// --probe: read only
let bluetooth = hw.allDevices().filter {
    let transport = hw.transportType($0)
    return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
}
for input in bluetooth where hw.streamCount(input, scope: kAudioDevicePropertyScopeInput) > 0 {
    if let headset = hw.headset(forInput: input) {
        print("\(headset.name): input \(input) → output \(headset.outputID), eligible \(headset.isEligible), \(describe(headset.outputID))")
    }
}
if args.contains("--probe") || !args.contains("--yes") {
    if !args.contains("--probe") { print("Read only. Pass --yes to switch the default input's AirPods into Stereo HFP and back.") }
    exit(0)
}

guard let headset = hw.headset(forInput: hw.defaultInputDeviceID()) else {
    print("FAIL the default input isn't a Bluetooth headset")
    exit(1)
}
check(headset.isEligible, "(eligible) \(headset.name) can do Stereo HFP")
guard headset.isEligible else { exit(1) }
let out = headset.outputID

guard hw.currentAudioProfile(out) == StereoHFPProfile.a2dp.rawValue else {
    print("FAIL \(headset.name) isn't on A2DP to start with (\(describe(out))); is another app using its mic?")
    exit(1)
}
print("before:   \(describe(out))")
let playing = hw.isRunningSomewhere(out)

// From here on, always put it back.
nonisolated(unsafe) var engaged = false
func putBack() {
    guard engaged else { return }
    engaged = false
    hw.setBluetoothFormat(out, format: StereoHFPProperty.formatA2DP)
}
atexit { putBack() }
signal(SIGINT) { _ in putBack(); exit(130) }

let started = Date()
let status = hw.setBluetoothFormat(out, format: StereoHFPProperty.formatStereoHFP)
engaged = true
check(status == noErr, "(engage) btfo=1 accepted", "status \(status)")
let sco = poll(1.5) { hw.currentAudioProfile(out) == StereoHFPProfile.sco.rawValue }
check(sco, "(engage) 'tsco' within 1.5 s", String(format: "%.0f ms", Date().timeIntervalSince(started) * 1000))
Thread.sleep(forTimeInterval: 1.0) // let the rate settle, as Airband re-reads it after 0.35 and 1.05 s
let mode = StereoHFPMode.classify(profile: hw.currentAudioProfile(out), sampleRate: hw.nominalSampleRate(out))
print("in tsco:  \(describe(out))  mode \(mode.map { "\($0)" } ?? "none")")
if playing {
    print("NOTE output was playing at btfo=1: \(mode == .lowStereo ? "24 kHz Low Stereo, as expected" : "mode \(String(describing: mode))")")
    check(mode == .lowStereo || mode == .highStereo, "(engage) stereo, not mono call mode")
} else {
    check(mode == .highStereo, "(engage) 48 kHz High Stereo with nothing playing")
}

let releasing = Date()
hw.setBluetoothFormat(out, format: StereoHFPProperty.formatA2DP)
engaged = false
let back = poll(1.0) { hw.currentAudioProfile(out) == StereoHFPProfile.a2dp.rawValue }
check(back, "(release) back on 'tacl' within 1 s", String(format: "%.0f ms", Date().timeIntervalSince(releasing) * 1000))
Thread.sleep(forTimeInterval: 0.5)
print("after:    \(describe(out))")

exit(failures == 0 ? 0 : 1)
