// Standalone test harness for CohereTranscript (XCTest needs Xcode, which
// this machine doesn't have). Run with:
//   cat Relay/Voice/CohereTranscript.swift RelayTests/cohere-transcript-harness.swift \
//       > /tmp/ct-test.swift && swift /tmp/ct-test.swift
// Exits non-zero on failure.
//
// The model-free half of the Cohere Transcribe 2 Nano engine: the six-token
// prompt, turning token ids back into text, cutting audio longer than the
// model's 35 s window at its quietest point (as Cohere's feature extractor
// does), the live tracker that commits those same cuts while you are still
// speaking, and joining the pieces' texts.

import Foundation

extension Array where Element == Int {
    /// The bites, round and round, enough of them to feed `count` samples.
    func cycled(until count: Int) -> [Int] {
        var bites: [Int] = []
        var total = 0
        while total < count {
            let bite = self[bites.count % self.count]
            bites.append(bite)
            total += bite
        }
        return bites
    }
}

var failures = 0
func expect<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
    if got == expected {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name): expected \(expected), got \(got)")
        failures += 1
    }
}

// MARK: Prompt

expect("English verbatim prompt", CohereTranscript.prompt(language: .english, style: .verbatim), [13764, 7, 4, 5, 221, 62])
expect("auto-detect prompt", CohereTranscript.prompt(language: .automatic, style: .verbatim), [13764, 7, 4, 5, 221, 21])
expect("clean style prompt", CohereTranscript.prompt(language: .english, style: .clean), [13764, 7, 4, 5, 222, 62])
expect("Japanese prompt", CohereTranscript.prompt(language: .japanese, style: .verbatim).last, 98)

// MARK: Detokenizer

// A vocabulary shaped as the real one: 255 marks, 256 single bytes, then pieces.
var vocab = (0..<255).map { "<|mark\($0)|>" } + (0..<256).map { String(format: "<0x%02X>", $0) }
let hello = vocab.count; vocab.append("▁Hello")
let comma = vocab.count; vocab.append(",")
let world = vocab.count; vocab.append("▁world")
let detokenizer = CohereDetokenizer(vocabulary: vocab)

expect("pieces with ▁ become spaced words", detokenizer.text(for: [hello, comma, world]), "Hello, world")
expect("marks are dropped (no-speech, end of text)", detokenizer.text(for: [1, hello, 3]), "Hello")
// é is 0xC3 0xA9: two byte tokens that only mean something together.
expect("byte tokens join into UTF-8", detokenizer.text(for: [world, 255 + 0xC3, 255 + 0xA9]), "worldé")
expect("ids past the vocabulary are ignored", detokenizer.text(for: [hello, 99_999, -1]), "Hello")
expect("nothing heard is empty", detokenizer.text(for: []), "")

// MARK: Chunker

let window = CohereTranscript.windowSamples
let search = CohereTranscript.cutSearchSamples
let step = CohereTranscript.cutStepSamples

/// Loud audio (a square wave) with silent stretches where asked.
func audio(count: Int, silentAt: [Int] = []) -> [Float] {
    var samples = (0..<count).map { $0 % 2 == 0 ? Float(0.5) : -0.5 }
    for start in silentAt {
        for i in start..<min(start + step, count) { samples[i] = 0 }
    }
    return samples
}

expect("short audio is one piece", CohereChunker.ranges(of: audio(count: 16_000)), [0..<16_000])
expect("exactly one window is one piece", CohereChunker.ranges(of: audio(count: window)), [0..<window])

// The quietest 100 ms of the last 5 s of the window decides the cut.
let quietAt = window - search + 30 * step
expect("cut lands at the quietest window", CohereChunker.ranges(of: audio(count: window + 40_000, silentAt: [quietAt])),
       [0..<quietAt, quietAt..<(window + 40_000)])
// Evenly loud: the first lowest wins, the start of the search.
expect("ties cut at the first window", CohereChunker.ranges(of: audio(count: window + 1)),
       [0..<(window - search), (window - search)..<(window + 1)])

let long = audio(count: 3 * window + 12_345, silentAt: [window - 20_000, 2 * window - 70_000])
let longRanges = CohereChunker.ranges(of: long)
expect("pieces cover all the audio without gaps", longRanges.first?.lowerBound == 0 && longRanges.last?.upperBound == long.count
       && zip(longRanges, longRanges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }, true)
expect("no piece is longer than the window", longRanges.allSatisfy { $0.count <= window }, true)

// MARK: Live tracker

/// Feeding the audio in uneven bites, the tracker commits exactly the batch cuts.
func trackerRanges(_ samples: [Float], bites: [Int]) -> [Range<Int>] {
    var tracker = CohereSegmentTracker()
    var committed: [Range<Int>] = []
    var fed = 0
    var bite = 0
    while fed < samples.count {
        fed = min(samples.count, fed + bites[bite % bites.count])
        bite += 1
        committed += tracker.commitReadyPieces(in: samples[0..<fed])
    }
    return committed + [tracker.tailStart..<samples.count]
}
expect("tracker commits the batch cuts", trackerRanges(long, bites: [16_000, 1_600, 48_000, 160]), longRanges)
expect("tracker holds short audio as tail", trackerRanges(audio(count: 30_000), bites: [4_000]), [0..<30_000])
var idle = CohereSegmentTracker()
expect("a tail that fits commits nothing", idle.commitReadyPieces(in: audio(count: window)[...]), [])

// MARK: Live transcript

// The engine keeps only the uncommitted tail in memory: splitting it as it grows
// gives the batch pieces, and the buffer never holds more than a window and a bite.
var live = CohereLiveTranscript()
var buffer: [Float] = []
var split: [[Float]] = []
var fed = 0
var largest = 0
for bite in [48_000, 160, 16_000, 1_600].cycled(until: long.count) {
    let next = min(long.count, fed + bite)
    buffer += long[fed..<next]
    fed = next
    split += live.takeCommittedPieces(from: &buffer)
    largest = max(largest, buffer.count)
}
expect("split pieces are the batch pieces", split + [buffer], longRanges.map { Array(long[$0]) })
expect("the buffer holds at most a window", largest <= window, true)

var heard = CohereLiveTranscript()
expect("nothing committed: the tail alone", heard.text(tail: " So far "), "So far")
heard.commit("First piece.")
heard.commit("  ")
heard.commit("Second piece.")
expect("committed texts, then the tail", heard.text(tail: "and the rest"), "First piece. Second piece. and the rest")
expect("an empty tail adds nothing", heard.text(tail: ""), "First piece. Second piece.")

// MARK: Join

expect("pieces join with one space", CohereChunker.join([" Hello there. ", "", "How are you? "], language: .english),
       "Hello there. How are you?")
expect("Japanese joins with nothing", CohereChunker.join(["こんにちは。", "元気です。"], language: .japanese), "こんにちは。元気です。")
expect("auto joins CJK with nothing", CohereChunker.join(["你好。", "谢谢。"], language: .automatic), "你好。谢谢。")
expect("auto joins Latin with a space", CohereChunker.join(["Hola.", "Gracias."], language: .automatic), "Hola. Gracias.")

if failures > 0 {
    print("\(failures) failure(s)")
    exit(1)
}
print("All passed")
