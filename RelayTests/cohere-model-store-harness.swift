// Standalone test harness for CohereModelStore (XCTest needs Xcode, which
// this machine doesn't have). Run with:
//   cat Relay/Voice/CohereModelStore.swift RelayTests/cohere-model-store-harness.swift \
//       > /tmp/cms-test.swift && swift /tmp/cms-test.swift
// Exits non-zero on failure.
//
// What decides whether the Cohere model is downloaded and how far a download
// has got: the pinned file list and its sizes, which files a folder is missing
// (an interrupted download leaves short files), and the byte-weighted progress
// the Settings readout shows. No network: the download itself isn't run here.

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

let manifest = CohereModelStore.manifest
expect("pinned to a revision, not main", CohereModelStore.revision.count, 40)
expect("download is the conversion's 448 MB", manifest.reduce(0) { $0 + $1.bytes }, 448_400_457)
expect("size readout", CohereModelStore.downloadSizeLabel, "448 MB")
for name in ["Frontend.mlmodelc/weights/weight.bin", "Encoder8.mlmodelc/model.mil", "Decoder8.mlmodelc/coremldata.bin", "vocab.json"] {
    expect("manifest lists \(name)", manifest.contains { $0.path == name }, true)
}
expect("no .mlpackage sources (only the compiled models run)", manifest.contains { $0.path.contains("mlpackage") }, false)
expect("file URL at the pinned revision",
       CohereModelStore.remoteURL(for: manifest[0]).absoluteString,
       "https://huggingface.co/ysrdevs/cohere-transcribe-2.0-nano-coreml/resolve/\(CohereModelStore.revision)/\(manifest[0].path)")

// MARK: Missing files

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-store-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: folder) }
expect("an absent folder misses everything", CohereModelStore.missingFiles(in: folder).count, manifest.count)

/// Writes a sparse file of the given size (the sizes are what's checked).
func place(_ file: CohereModelStore.File, bytes: Int) {
    let url = folder.appendingPathComponent(file.path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try! FileHandle(forWritingTo: url)
    try! handle.truncate(atOffset: UInt64(bytes))
    try! handle.close()
}
for file in manifest { place(file, bytes: file.bytes) }
expect("a full folder misses nothing", CohereModelStore.missingFiles(in: folder), [])
let encoderWeights = manifest.first { $0.path == "Encoder8.mlmodelc/weights/weight.bin" }!
place(encoderWeights, bytes: 1_000)
expect("a short file (interrupted download) is missing", CohereModelStore.missingFiles(in: folder), [encoderWeights])

// MARK: Progress

var progress = CohereModelStore.Progress(total: 1_000)
expect("starts at zero", progress.fraction, 0)
progress.receiving(250)
expect("counts the file in flight", progress.fraction, 0.25)
progress.finishFile(bytes: 400)
progress.receiving(100)
expect("adds finished files to the one in flight", progress.fraction, 0.5)
progress.receiving(5_000)
expect("never past the end", progress.fraction, 1)
expect("already-present files start the count", CohereModelStore.Progress(total: 1_000, alreadyHave: 600).fraction, 0.6)

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All passed")
