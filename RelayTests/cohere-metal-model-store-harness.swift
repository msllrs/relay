// Standalone test harness for CohereMetalModelStore (XCTest needs Xcode, which this machine
// doesn't have). Run with:
//   cat Relay/Voice/CohereModelStore.swift Relay/Voice/CohereMetalModelStore.swift \
//       RelayTests/cohere-metal-model-store-harness.swift > /tmp/cmms-test.swift \
//       && swift /tmp/cmms-test.swift
// Exits non-zero on failure.
//
// Where the Metal engine's weights are found and whether they can be trusted: cohere-metal's
// export (weights.bin, index.json, vocab.json) pinned by size and SHA-256, looked for first in
// Relay's Models folder under the export's pinned version, then where cohere-metal's own export
// script leaves it. A folder with a file missing or the wrong size is passed over; one whose
// file is the right size but the wrong content is refused. Nothing hosts the export yet, so
// there's no download until a remote is set, and then the URL is the pinned revision's.
// No network.

import CryptoKit
import Foundation

var failures = 0
func expect<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
    if got == expected {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name): expected \(expected), got \(got)")
        failures += 1
    }
}

// MARK: The pinned export

let manifest = CohereMetalModelStore.manifest
expect("pinned to cohere-metal's commit, not main", CohereMetalModelStore.version.count, 40)
expect("the export's three files", manifest.map(\.path), ["weights.bin", "index.json", "vocab.json"])
expect("every file pinned by SHA-256", manifest.allSatisfy { $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) }, true)
expect("weights.bin's hash", manifest[0].sha256.prefix(8) + "…" + manifest[0].sha256.suffix(4), "352d349d…6918")
expect("index.json's hash", manifest[1].sha256.prefix(8) + "…" + manifest[1].sha256.suffix(4), "f31f986e…565b")
expect("vocab.json's hash", manifest[2].sha256.prefix(8) + "…" + manifest[2].sha256.suffix(4), "71fdbd5e…517e")
expect("the export is 886 MB", CohereMetalModelStore.totalBytes, 886_036_881)

let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
expect("Relay's copy lives with the Core ML model, named for the export's version",
       CohereMetalModelStore.folder.path,
       appSupport.appendingPathComponent("Relay/Models/cohere-transcribe-2.0-nano-metal-\(CohereMetalModelStore.version.prefix(7))").path)
expect("then cohere-metal's own export",
       CohereMetalModelStore.exportFolder.path,
       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/cohere-metal/nano").path)
expect("Relay's copy is looked for first", CohereMetalModelStore.candidates, [CohereMetalModelStore.folder, CohereMetalModelStore.exportFolder])

// MARK: Hosting

expect("nothing hosts the export yet", CohereMetalModelStore.remote == nil, true)
expect("so there's no download size", CohereMetalModelStore.downloadSizeLabel, nil)
let hosted = CohereMetalModelStore.Remote(repository: "someone/cohere-transcribe-2.0-nano-metal", revision: String(repeating: "a", count: 40))
expect("a hosted file's URL is the pinned revision's",
       hosted.url(for: manifest[0]).absoluteString,
       "https://huggingface.co/someone/cohere-transcribe-2.0-nano-metal/resolve/\(String(repeating: "a", count: 40))/weights.bin")
expect("the download reuses the Core ML store's (path and size)",
       CohereMetalModelStore.downloadFiles(manifest).map(\.path), manifest.map(\.path))
expect("…sizes included", CohereMetalModelStore.downloadFiles(manifest).map(\.bytes), manifest.map(\.bytes))

// MARK: Finding and checking a folder (small stand-in files)

let root = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-metal-store-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: root) }
let contents: [String: Data] = ["weights.bin": Data(repeating: 7, count: 4096), "index.json": Data("{}".utf8), "vocab.json": Data("[]".utf8)]
func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
let small = ["weights.bin", "index.json", "vocab.json"].map {
    CohereMetalModelStore.File(path: $0, bytes: contents[$0]!.count, sha256: sha(contents[$0]!))
}
func fill(_ folder: URL, except: String? = nil, override: [String: Data] = [:]) -> URL {
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (path, data) in contents where path != except {
        try! (override[path] ?? data).write(to: folder.appendingPathComponent(path))
    }
    return folder
}
let relayCopy = root.appendingPathComponent("relay")
let export = root.appendingPathComponent("export")

expect("neither folder: not found", CohereMetalModelStore.locate(small, in: [relayCopy, export]), nil)
_ = fill(export)
expect("only the export: the export", CohereMetalModelStore.locate(small, in: [relayCopy, export]), export)
_ = fill(relayCopy, except: "vocab.json")
expect("Relay's copy with a file missing is passed over", CohereMetalModelStore.locate(small, in: [relayCopy, export]), export)
_ = fill(relayCopy, override: ["weights.bin": Data(repeating: 7, count: 100)])
expect("Relay's copy with a short file is passed over", CohereMetalModelStore.locate(small, in: [relayCopy, export]), export)
_ = fill(relayCopy)
expect("both whole: Relay's copy", CohereMetalModelStore.locate(small, in: [relayCopy, export]), relayCopy)

func verifies(_ folder: URL) -> String {
    do {
        try CohereMetalModelStore.verify(folder, manifest: small)
        return "ok"
    } catch {
        return error.localizedDescription
    }
}
expect("whole files verify", verifies(relayCopy), "ok")
_ = fill(relayCopy, override: ["weights.bin": Data(repeating: 8, count: 4096)])
expect("a right-size file with other content is refused, by name",
       verifies(relayCopy).contains("weights.bin"), true)
expect("…though its size passes", CohereMetalModelStore.locate(small, in: [relayCopy]), relayCopy)
expect("the first folder that verifies is used", try? CohereMetalModelStore.verifiedFolder(small, in: [relayCopy, export]), export)
_ = fill(export, override: ["index.json": Data("[]".utf8)])
expect("none verifies: refused", try? CohereMetalModelStore.verifiedFolder(small, in: [relayCopy, export]), nil)

// MARK: What Settings says

expect("weights found: nothing to say", CohereMetalModelStore.unavailableReason(found: true, remote: nil), nil)
expect("weights missing and nowhere to get them", CohereMetalModelStore.unavailableReason(found: false, remote: nil), "Model not installed")
expect("weights missing but hosted: downloadable, so not unavailable", CohereMetalModelStore.unavailableReason(found: false, remote: hosted), nil)

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All passed")
