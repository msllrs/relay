// Standalone test harness for AppSupport.directory(bundleIdentifier:)
// (XCTest needs Xcode, which this machine doesn't have). Run with:
//   cat Relay/Services/AppSupport.swift RelayTests/app-support-harness.swift \
//       > /tmp/as-test.swift && swift /tmp/as-test.swift
// Exits non-zero on failure.
//
// Reproduces dev builds writing into production's data: Relay Dev and Relay
// both kept capture history, history images and the MCP bridge under
// ~/Library/Application Support/Relay, so testing a dev build rewrote the
// history the shipped app shows and the bridge Claude Code reads.

import Foundation

var failures = 0
func expect(_ name: String, _ got: Bool, _ detail: @autoclosure () -> String = "") {
    if got {
        print("PASS  \(name)")
    } else {
        let extra = detail()
        print("FAIL  \(name)\(extra.isEmpty ? "" : "\n      \(extra)")")
        failures += 1
    }
}

let library = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

let prod = AppSupport.directory(bundleIdentifier: "com.msllrs.relay")
let dev = AppSupport.directory(bundleIdentifier: "com.msllrs.relay.dev")

expect("production keeps its existing folder",
       prod == library.appendingPathComponent("Relay", isDirectory: true), prod.path)
expect("dev build gets a folder of its own", dev != prod, dev.path)
expect("dev folder sits beside production's",
       dev.deletingLastPathComponent().standardizedFileURL == library.standardizedFileURL, dev.path)
expect("an unbundled binary falls back to production's folder",
       AppSupport.directory(bundleIdentifier: nil) == prod)

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
