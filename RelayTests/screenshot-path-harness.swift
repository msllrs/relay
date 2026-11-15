// Standalone test harness for ScreenshotWatcher.readableCopy(of:) (XCTest
// needs Xcode, which this machine doesn't have). Run with:
//   cat Relay/Services/ScreenshotWatcher.swift RelayTests/screenshot-path-harness.swift \
//       > /tmp/ssp-test.swift && swift /tmp/ssp-test.swift
// Exits non-zero on failure.
//
// Reproduces screenshots Claude Code can't open: macOS names them
// "Screenshot 2026-11-15 at 10.04.12<U+202F>PM.png", with a narrow no-break
// space before AM/PM (U+00A0 in some locales). Relay put that path into the
// prompt as is, and an agent retyping it writes a plain space, so Read fails
// with "File does not exist". The prompt must get a path that survives being
// retyped, pointing at the same image.

import Foundation

var failures = 0
func expect(_ name: String, _ got: Bool) {
    if got {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name)")
        failures += 1
    }
}

let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("screenshot-path-harness-\(UUID().uuidString)", isDirectory: true)
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }

func screenshot(_ name: String) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data("png bytes".utf8).write(to: url)
    return url
}

let narrow = screenshot("Screenshot 2026-11-15 at 10.04.12\u{202F}PM.png")
let narrowCopy = ScreenshotWatcher.readableCopy(of: narrow)
expect("narrow no-break space is gone from the path",
       !narrowCopy.path.unicodeScalars.contains { $0.value == 0x202F })
expect("the copy holds the same image",
       FileManager.default.contents(atPath: narrowCopy.path) == Data("png bytes".utf8))
expect("the copy keeps its extension", narrowCopy.pathExtension == "png")

let nbsp = screenshot("Snímek obrazovky 2026-11-15 v\u{00A0}10.04.12.png")
expect("no-break space is gone from the path",
       !ScreenshotWatcher.readableCopy(of: nbsp).path.unicodeScalars.contains { $0.value == 0xA0 })

let plain = screenshot("Screenshot 2026-11-15 at 22.04.12.png")
expect("a plain name keeps pointing at the user's file",
       ScreenshotWatcher.readableCopy(of: plain) == plain)

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
