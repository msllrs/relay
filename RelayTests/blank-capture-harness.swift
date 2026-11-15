// Standalone test harness for ScreenCaptureService.isLikelyBlank (XCTest
// needs Xcode, which this machine doesn't have). Run with:
//   cat Relay/Services/ScreenCaptureService.swift RelayTests/blank-capture-harness.swift \
//       > /tmp/bc-test.swift && swift /tmp/bc-test.swift
// Exits non-zero on failure.
//
// Reproduces annotations on dark screens being dropped: the stale-permission
// check sampled only 16 pixels, so a full-screen terminal with a black
// background read as an all-black (stale grant) frame — the annotation was
// thrown away and the Screen Recording banner raised. A real stale-grant
// frame is black everywhere; anything visible on screen must count.

import AppKit

var failures = 0
func expect(_ name: String, _ got: Bool, _ expected: Bool) {
    if got == expected {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name): expected \(expected), got \(got)")
        failures += 1
    }
}

/// A black 1600×1000 frame with white pixels in `drawn`.
func frame(_ drawn: (Int, Int) -> Bool) -> CGImage {
    let width = 1600, height = 1000
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width where drawn(x, y) {
            let i = (y * width + x) * 4
            pixels[i] = 255; pixels[i + 1] = 255; pixels[i + 2] = 255; pixels[i + 3] = 255
        }
    }
    let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

expect("an all-black frame is blank", ScreenCaptureService.isLikelyBlank(frame { _, _ in false }), true)
expect("a black terminal with a column of text is not blank",
       ScreenCaptureService.isLikelyBlank(frame { x, _ in (300..<320).contains(x) }), false)
expect("a black screen with one line of text is not blank",
       ScreenCaptureService.isLikelyBlank(frame { _, y in (500..<512).contains(y) }), false)
expect("an ordinary bright screen is not blank", ScreenCaptureService.isLikelyBlank(frame { _, _ in true }), false)

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
