import CryptoKit
import Foundation
import Synchronization

/// Where the Metal engine's weights live on this Mac: Cohere Transcribe 2 Nano (Cohere, Apache
/// 2.0) as cohere-metal's `tools/export.py` writes it (weights.bin, index.json, vocab.json),
/// pinned by size and SHA-256 to the export of the commit Relay vendors. Never bundled.
///
/// Nobody hosts the export yet and Relay can't run Python, so for now it is looked for, not
/// fetched: first in Relay's Models folder, then where cohere-metal's export leaves it. Once it
/// is hosted, `remote` names the repo and revision and the Core ML store's resumable, size-checked
/// download fetches it into `folder`.
enum CohereMetalModelStore {
    /// The cohere-metal commit the engine is vendored from, whose export these files are.
    static let version = "4b6b50d237301bcd5d165d38efe1979c4361ec5a"

    struct File: Equatable, Sendable {
        let path: String
        let bytes: Int
        let sha256: String
    }

    /// The export at `version`.
    static let manifest = [
        File(path: "weights.bin", bytes: 885_800_960, sha256: "352d349dd143375b0421cc295e367f85bb844df7c8906c31d1b30f65ef0d6918"),
        File(path: "index.json", bytes: 65_332, sha256: "f31f986e3dfa5f606da520a523ab15c04209cdc3f9078acf620a6119d289565b"),
        File(path: "vocab.json", bytes: 170_589, sha256: "71fdbd5e26b07d5310d59ab46e3dda6e2bc9f143e9ed21a4c47b14ab1604517e"),
    ]

    static var totalBytes: Int { manifest.reduce(0) { $0 + $1.bytes } }

    /// A Hugging Face repo holding the export's three files at its root, pinned to a revision.
    struct Remote: Sendable {
        let repository: String
        let revision: String

        func url(for file: File) -> URL {
            URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
        }
    }

    /// Where the export can be downloaded from; nil until it is hosted.
    static let remote: Remote? = nil

    /// The download's size for Settings, in decimal megabytes as Finder counts them; nil while
    /// there's nothing to download.
    static var downloadSizeLabel: String? {
        remote.map { _ in "\(Int((Double(totalBytes) / 1_000_000).rounded())) MB" }
    }

    /// Relay's copy, beside the Core ML model and shared by Relay and Relay Dev, named for the
    /// export's version so a new export never mixes with an old one.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/Models/cohere-transcribe-2.0-nano-metal-\(version.prefix(7))", isDirectory: true)
    }

    /// Where cohere-metal's `tools/export.py` writes it.
    static var exportFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/cohere-metal/nano", isDirectory: true)
    }

    /// Where the export is looked for, in order.
    static var candidates: [URL] { [folder, exportFolder] }

    /// The Core ML store's file list for the same files, so its download can fetch them.
    static func downloadFiles(_ files: [File]) -> [CohereModelStore.File] {
        files.map { CohereModelStore.File(path: $0.path, bytes: $0.bytes) }
    }

    /// The first of `candidates` holding every file at its size. Cheap (sizes only), for Settings.
    static func locate(_ files: [File] = manifest, in candidates: [URL] = candidates) -> URL? {
        candidates.first { CohereModelStore.missingFiles(downloadFiles(files), in: $0).isEmpty }
    }

    /// Why the Metal engine can't run, for Settings: nil when the export is here or can be fetched.
    static func unavailableReason(found: Bool, remote: Remote?) -> String? {
        found || remote != nil ? nil : "Model not installed"
    }

    static var unavailableReason: String? { unavailableReason(found: locate() != nil, remote: remote) }

    /// Checks every file's SHA-256, throwing for the first that differs.
    static func verify(_ folder: URL, manifest files: [File] = manifest) throws {
        for file in files {
            let url = folder.appendingPathComponent(file.path)
            let data = try Data(contentsOf: url, options: .alwaysMapped)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == file.sha256 else { throw CohereMetalModelStoreError.damaged(file.path, folder) }
        }
    }

    /// Folders already verified this run, with their files' modification dates: hashing 886 MB
    /// takes a moment, so it's done once unless a file changes.
    private static let verified = Mutex<Set<String>>([])

    private static func verifiedKey(_ folder: URL, _ files: [File]) -> String {
        files.map { file in
            let path = folder.appendingPathComponent(file.path).path
            let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(path)|\(file.sha256)|\(modified)"
        }.joined(separator: "\n")
    }

    /// The first of `candidates` whose files are whole and verify; throws the last refusal, or
    /// `notInstalled` when none was whole.
    static func verifiedFolder(_ files: [File] = manifest, in candidates: [URL] = candidates) throws -> URL {
        var refusal: (any Error)?
        for folder in candidates where CohereModelStore.missingFiles(downloadFiles(files), in: folder).isEmpty {
            let key = verifiedKey(folder, files)
            if verified.withLock({ $0.contains(key) }) { return folder }
            do {
                try verify(folder, manifest: files)
                verified.withLock { _ = $0.insert(key) }
                return folder
            } catch {
                refusal = error
            }
        }
        throw refusal ?? CohereMetalModelStoreError.notInstalled
    }

    /// A folder holding the verified export: one already on this Mac, or, once `remote` is set,
    /// Relay's copy downloaded (resuming what's there) and verified.
    static func prepare(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if locate() == nil, let remote {
            try await CohereModelStore.download(downloadFiles(manifest), into: folder, from: { file in
                remote.url(for: manifest.first { $0.path == file.path }!)
            }, progress: { progress($0 * 0.85) })
        }
        progress(0.88)
        return try verifiedFolder()
    }
}

enum CohereMetalModelStoreError: LocalizedError {
    case notInstalled
    case damaged(String, URL)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "The Cohere Metal model isn't installed. Export it with cohere-metal's tools/export.py, or copy the export to \(CohereMetalModelStore.folder.path)."
        case .damaged(let path, let folder):
            "The Cohere Metal model's \(path) in \(folder.path) isn't the pinned export (its SHA-256 differs)."
        }
    }
}
