import Foundation

/// The model-free rules of Cohere Transcribe 2 Nano (Cohere, Apache 2.0), as the Core ML
/// conversion's `spec.json` states them (ysrdevs/cohere-transcribe-2.0-nano-coreml, Apache 2.0):
/// the prompt the decoder starts from, the audio window, and how long audio is cut. Kept apart from
/// Core ML so the harness can check them without the model.
enum CohereTranscript {
    static let sampleRate = 16_000
    /// 35 s: the most audio the encoder takes at once.
    static let windowSamples = 560_000
    /// Under 0.3 s there is no word to hear, and the model would make one up.
    static let shortestSamples = 4_800
    /// A cut is looked for in the last 5 s of a window…
    static let cutSearchSamples = 80_000
    /// …100 ms at a time.
    static let cutStepSamples = 1_600
    /// The most tokens a text may have, the prompt included.
    static let maxTokens = 512
    static let endOfTextToken = 3
    /// The decoder start token (a bare word-start), `<|startofcontext|>`, `<|startoftranscript|>`
    /// and `<|pnc|>` (punctuated and capitalised).
    static let promptPrefix = [13764, 7, 4, 5]
    /// Dither added under the audio, as the model was trained with: without it digital
    /// silence can come out as words.
    static let dither: Float = 1e-5

    /// Verbatim keeps what was said, fillers and all; clean tidies it.
    enum Style {
        case verbatim
        case clean

        var token: Int { self == .verbatim ? 221 : 222 }
    }

    /// The model's 14 languages, or let it detect which (it doesn't say what it found).
    enum Language: String, CaseIterable {
        case automatic
        case arabic = "ar", chinese = "zh", dutch = "nl", english = "en", french = "fr", german = "de"
        case greek = "el", italian = "it", japanese = "ja", korean = "ko", polish = "pl"
        case portuguese = "pt", spanish = "es", vietnamese = "vi"

        var token: Int {
            switch self {
            case .automatic: 21
            case .arabic: 28
            case .chinese: 50
            case .dutch: 60
            case .english: 62
            case .french: 69
            case .german: 76
            case .greek: 77
            case .italian: 97
            case .japanese: 98
            case .korean: 110
            case .polish: 148
            case .portuguese: 149
            case .spanish: 169
            case .vietnamese: 194
            }
        }
    }

    /// The six tokens every text begins with: the prefix, then how to write and in which language.
    static func prompt(language: Language, style: Style) -> [Int] {
        promptPrefix + [style.token, language.token]
    }
}

/// A model that turns one piece of audio (at most a window) into text: Core ML
/// (`CohereTranscriber`) or Metal (`CohereMetalTranscriber`). Both run the same prompt, chunking
/// and live partials, so only the model differs. A conformer runs one piece at a time, so a
/// partial pass never runs alongside the final one.
protocol CohereTranscribing: AnyObject, Sendable {
    /// One piece of at most a window (anything past it is dropped). Too short to hold a word
    /// is no text.
    func transcribePiece(_ piece: ArraySlice<Float>, language: CohereTranscript.Language, style: CohereTranscript.Style) throws -> String
}

extension CohereTranscribing {
    /// A whole recording: cut into windows, each transcribed, the texts joined.
    func transcribe(_ samples: [Float], language: CohereTranscript.Language, style: CohereTranscript.Style) throws -> String {
        let texts = try CohereChunker.ranges(of: samples).map {
            try transcribePiece(samples[$0], language: language, style: style)
        }
        return CohereChunker.join(texts, language: language)
    }
}

/// Token ids back to text. Ids 0–254 are marks (no speech, end of text, the prompt's), 255–510
/// stand for single bytes, and the rest are UTF-8 pieces with `▁` for a word's leading space.
struct CohereDetokenizer: Sendable {
    private static let firstByteToken = 255
    private static let firstPieceToken = 511

    private let pieces: [[UInt8]]

    init(vocabulary: [String]) {
        pieces = vocabulary.enumerated().map { id, piece in
            if id < Self.firstByteToken { return [] }
            if id < Self.firstPieceToken { return [UInt8(id - Self.firstByteToken)] }
            return Array(piece.replacingOccurrences(of: "▁", with: " ").utf8)
        }
    }

    /// The text for the tokens after the prompt. Bytes are joined before decoding, so a
    /// character split over byte tokens comes out whole.
    func text(for tokens: [Int]) -> String {
        var bytes: [UInt8] = []
        for token in tokens where pieces.indices.contains(token) {
            bytes += pieces[token]
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Cutting audio longer than one window, as Cohere's feature extractor does: from the start,
/// if the rest doesn't fit, cut at the quietest 100 ms in the last 5 s of the next window. Pieces
/// don't overlap and each is transcribed on its own.
enum CohereChunker {
    /// Where the piece starting at `start` ends, or nil when the rest fits in one window.
    /// Depends only on the window's own samples, so a live recording can cut as it grows.
    static func cut(in samples: ArraySlice<Float>, from start: Int) -> Int? {
        let window = CohereTranscript.windowSamples
        guard samples.endIndex - start > window else { return nil }
        let step = CohereTranscript.cutStepSamples
        let searchStart = start + window - CohereTranscript.cutSearchSamples
        var quietest = searchStart
        var lowest = Float.infinity
        var offset = 0
        while offset < CohereTranscript.cutSearchSamples - step {
            let from = searchStart + offset
            var energy: Float = 0
            for i in from..<(from + step) { energy += samples[i] * samples[i] }
            // Mean square orders as RMS does; the first lowest wins.
            if energy < lowest {
                lowest = energy
                quietest = from
            }
            offset += step
        }
        return quietest
    }

    /// Every piece of a recording, start to end.
    static func ranges(of samples: [Float]) -> [Range<Int>] {
        var tracker = CohereSegmentTracker()
        let committed = tracker.commitReadyPieces(in: samples[...])
        return committed + [tracker.tailStart..<samples.count]
    }

    /// The pieces' texts as one: trimmed, empties dropped, a space between. Chinese and
    /// Japanese go together with nothing, as does detected text that is mostly CJK.
    static func join(_ texts: [String], language: CohereTranscript.Language) -> String {
        let parts = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let unspaced = switch language {
        case .japanese, .chinese: true
        case .automatic: isMostlyCJK(parts.joined())
        default: false
        }
        return parts.joined(separator: unspaced ? "" : " ")
    }

    /// More than half the letters are kana or CJK ideographs.
    static func isMostlyCJK(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
        let cjk = letters.filter { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
        return cjk.count * 2 > letters.count
    }
}

/// A live recording's pieces: as the audio grows past a window, the piece before the cut is
/// final and can be transcribed once, so only the tail (at most 35 s) is ever transcribed
/// again for partials or on stop. Cuts are the batch chunker's, since each depends only on
/// the window it falls in.
struct CohereSegmentTracker: Sendable {
    /// Where the piece not yet committed begins.
    private(set) var tailStart = 0

    /// The pieces that became final with `samples` (the whole recording so far).
    mutating func commitReadyPieces(in samples: ArraySlice<Float>) -> [Range<Int>] {
        var committed: [Range<Int>] = []
        while let cut = CohereChunker.cut(in: samples, from: tailStart) {
            committed.append(tailStart..<cut)
            tailStart = cut
        }
        return committed
    }
}

/// A live recording's text so far: the texts of the pieces already cut off (each transcribed
/// once), and the buffer of audio after them, which partials and the stop transcribe again.
/// Only the tail stays in memory, so neither the buffer nor a pass grows with the recording.
struct CohereLiveTranscript: Sendable {
    var language: CohereTranscript.Language = .english
    private(set) var committed: [String] = []

    /// Cuts the pieces that became final off the front of `buffer` (the audio after the last
    /// cut), leaving the tail, at most a window long.
    func takeCommittedPieces(from buffer: inout [Float]) -> [[Float]] {
        var tracker = CohereSegmentTracker()
        let ranges = tracker.commitReadyPieces(in: buffer[...])
        guard !ranges.isEmpty else { return [] }
        let pieces = ranges.map { Array(buffer[$0]) }
        buffer.removeFirst(tracker.tailStart)
        return pieces
    }

    /// A cut-off piece's text, in order.
    mutating func commit(_ text: String) { committed.append(text) }

    /// Everything heard: the committed texts, then the tail's.
    func text(tail: String) -> String { CohereChunker.join(committed + [tail], language: language) }
}
