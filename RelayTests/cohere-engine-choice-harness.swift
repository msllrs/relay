// Standalone test harness for choosing between the two Cohere engines (XCTest needs Xcode, which
// this machine doesn't have). Run with:
//   cat Relay/Models/SpeechEngineType.swift RelayTests/cohere-engine-choice-harness.swift \
//       > /tmp/cec-test.swift && swift /tmp/cec-test.swift
// Exits non-zero on failure.
//
// Cohere Transcribe 2 Nano runs on two engines: hand-written Metal kernels on the GPU ("Cohere",
// macOS 26+) and Core ML ("Cohere (Core ML)"). What has to hold: the stored ids stay as they were,
// so a choice saved before the Metal engine came still means Core ML; Metal is offered only where
// it runs; and a saved Metal choice falls back to Core ML where it doesn't (an older macOS, or the
// engine threw when it was made), without forgetting the choice.

import Foundation

// The engines' support checks, set per case here.
enum SpeechAnalyzerEngine { nonisolated(unsafe) static var isSupported = true }
enum CohereMetalSupport { nonisolated(unsafe) static var isSupported = true }
enum CohereModelStore { static let downloadSizeLabel = "448 MB" }
enum CohereMetalModelStore { nonisolated(unsafe) static var downloadSizeLabel: String? = nil }

var failures = 0
func expect<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
    if got == expected {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name): expected \(expected), got \(got)")
        failures += 1
    }
}

// MARK: Ids and names

expect("the Core ML engine keeps the id it was stored under", SpeechEngineType(rawValue: "cohere"), .cohere)
expect("the Metal engine has its own id", SpeechEngineType.cohereMetal.rawValue, "cohereMetal")
expect("the Metal engine is called Cohere", SpeechEngineType.cohereMetal.label, "Cohere")
expect("the Core ML engine says so", SpeechEngineType.cohere.label, "Cohere (Core ML)")
expect("labels are unique", Set(SpeechEngineType.allCases.map(\.label)).count, SpeechEngineType.allCases.count)
expect("Core ML's download size", SpeechEngineType.cohere.downloadSizeLabel, "448 MB")
expect("Metal has no download size while the weights aren't hosted", SpeechEngineType.cohereMetal.downloadSizeLabel, nil)
CohereMetalModelStore.downloadSizeLabel = "886 MB"
expect("Metal shows its download size once there is one", SpeechEngineType.cohereMetal.downloadSizeLabel, "886 MB")

// MARK: What's offered

let everywhere = SpeechEngineType.available(analyzerSupported: true, metalSupported: true)
expect("macOS 26 offers both Cohere engines, Metal first",
       everywhere.filter { $0 == .cohere || $0 == .cohereMetal }, [.cohereMetal, .cohere])
let older = SpeechEngineType.available(analyzerSupported: false, metalSupported: false)
expect("an older macOS offers Core ML only", older.contains(.cohereMetal), false)
expect("…and still offers Core ML", older.contains(.cohere), true)
expect("…and the rest", older, [.native, .whisperKit, .parakeet, .cohere])
CohereMetalSupport.isSupported = false
expect("availableCases asks whether Metal runs", SpeechEngineType.availableCases.contains(.cohereMetal), false)
CohereMetalSupport.isSupported = true
expect("availableCases lists Metal where it runs", SpeechEngineType.availableCases.contains(.cohereMetal), true)

// MARK: Falling back

expect("Metal stays Metal where it runs", SpeechEngineType.cohereMetal.resolved(metalSupported: true), .cohereMetal)
expect("Metal falls back to Core ML where it doesn't", SpeechEngineType.cohereMetal.resolved(metalSupported: false), .cohere)
for engine in SpeechEngineType.allCases where engine != .cohereMetal {
    expect("\(engine.rawValue) is never changed", engine.resolved(metalSupported: false), engine)
}

let suite = "relay-engine-choice-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
expect("nothing stored is Native", SpeechEngineType.stored(in: defaults), .native)
SpeechEngineType.cohereMetal.save(to: defaults)
expect("a saved Metal choice loads as Metal", SpeechEngineType.stored(in: defaults), .cohereMetal)
CohereMetalSupport.isSupported = false
expect("a saved Metal choice loads as Core ML where Metal doesn't run", SpeechEngineType.stored(in: defaults), .cohere)
expect("…without overwriting the saved choice", defaults.string(forKey: "selectedSpeechEngine"), "cohereMetal")
CohereMetalSupport.isSupported = true
expect("…so it is Metal again where Metal runs", SpeechEngineType.stored(in: defaults), .cohereMetal)
SpeechEngineType.cohere.save(to: defaults)
expect("a saved Core ML choice stays Core ML", SpeechEngineType.stored(in: defaults), .cohere)
defaults.set("cohereGPU", forKey: "selectedSpeechEngine")
expect("an unknown id is Native", SpeechEngineType.stored(in: defaults), .native)

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All passed")
