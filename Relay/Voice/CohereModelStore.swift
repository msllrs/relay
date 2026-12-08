import Foundation

/// Where the Cohere Transcribe 2 Nano model lives on this Mac and how it gets there: ysrdevs'
/// Core ML conversion (Apache 2.0, from Cohere's Apache 2.0 weights), fetched from Hugging Face
/// at a pinned revision, file by file, into Application Support. Never bundled with the app.
///
/// Only what runs is fetched: the three compiled `.mlmodelc` folders and the vocabulary, not the
/// `.mlpackage` sources the repo also carries. A file counts as present when its size matches;
/// an interrupted download leaves a short file, which is fetched again.
enum CohereModelStore {
    static let repository = "ysrdevs/cohere-transcribe-2.0-nano-coreml"
    /// The conversion as checked against the original model (80 of 80 runs identical).
    /// Pinned so a new upload can't change what Relay runs under it.
    static let revision = "6be470c32b051476ff5eb90ee9d3148afdc36a04"

    struct File: Equatable, Sendable {
        let path: String
        let bytes: Int
    }

    /// Every file the model needs, with its size at `revision`.
    static let manifest: [File] = ["Frontend": (565, 10_988, 3_438_580), "Encoder8": (596, 1_062_315, 367_706_496), "Decoder8": (873, 167_546, 75_842_368)]
        .sorted { $0.key > $1.key }
        .flatMap { name, sizes in
            [
                File(path: "\(name).mlmodelc/analytics/coremldata.bin", bytes: 243),
                File(path: "\(name).mlmodelc/coremldata.bin", bytes: sizes.0),
                File(path: "\(name).mlmodelc/model.mil", bytes: sizes.1),
                File(path: "\(name).mlmodelc/weights/weight.bin", bytes: sizes.2),
            ]
        } + [File(path: "vocab.json", bytes: 169_401)]

    static var totalBytes: Int { manifest.reduce(0) { $0 + $1.bytes } }

    /// The download's size for Settings, in decimal megabytes as Finder counts them.
    static var downloadSizeLabel: String { "\(Int((Double(totalBytes) / 1_000_000).rounded())) MB" }

    /// Shared by Relay and Relay Dev: the weights are read-only and pinned, so there is nothing a
    /// dev build could disturb, and one copy saves 448 MB.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/Models/cohere-transcribe-2.0-nano-coreml-\(revision.prefix(7))", isDirectory: true)
    }

    static func remoteURL(for file: File) -> URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
    }

    /// The files `folder` lacks or holds at the wrong size.
    static func missingFiles(in folder: URL) -> [File] { missingFiles(manifest, in: folder) }

    static func missingFiles(_ files: [File], in folder: URL) -> [File] {
        files.filter { file in
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.path).path)
            return (attributes?[.size] as? NSNumber)?.intValue != file.bytes
        }
    }

    static var isDownloaded: Bool { missingFiles(in: folder).isEmpty }

    /// A download's share done, by bytes, so the 352 MB encoder counts for what it is.
    struct Progress {
        let total: Int
        private var finished: Int
        private var inFlight = 0

        init(total: Int, alreadyHave: Int = 0) {
            self.total = total
            finished = alreadyHave
        }

        var fraction: Double {
            guard total > 0 else { return 1 }
            return min(1, Double(finished + inFlight) / Double(total))
        }

        /// The file being fetched has `bytes` so far.
        mutating func receiving(_ bytes: Int) { inFlight = bytes }

        mutating func finishFile(bytes: Int) {
            finished += bytes
            inFlight = 0
        }
    }

    /// Fetches whatever `folder` is missing, reporting the share done (0…1) as it goes.
    static func download(into folder: URL = folder, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await download(manifest, into: folder, from: { remoteURL(for: $0) }, progress: progress)
    }

    /// Fetches whichever of `files` `folder` lacks or holds at the wrong size, one at a time,
    /// each checked for size before it replaces what was there. Shared with the Metal engine's
    /// store, whose files come from elsewhere.
    static func download(
        _ files: [File],
        into folder: URL,
        from remoteURL: (File) -> URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let missing = missingFiles(files, in: folder)
        let totalBytes = files.reduce(0) { $0 + $1.bytes }
        var tally = Progress(total: totalBytes, alreadyHave: totalBytes - missing.reduce(0) { $0 + $1.bytes })
        progress(tally.fraction)
        for file in missing {
            let destination = folder.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = tally
            let downloaded = try await fetch(remoteURL(file)) { received in
                var current = base
                current.receiving(received)
                progress(current.fraction)
            }
            guard (try? FileManager.default.attributesOfItem(atPath: downloaded.path)[.size] as? NSNumber)?.intValue == file.bytes else {
                try? FileManager.default.removeItem(at: downloaded)
                throw CohereModelStoreError.wrongSize(file.path)
            }
            _ = try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: downloaded, to: destination)
            tally.finishFile(bytes: file.bytes)
            progress(tally.fraction)
        }
    }

    /// One file to a temporary location, polling its byte count for progress.
    private static func fetch(_ url: URL, received: @escaping @Sendable (Int) -> Void) async throws -> URL {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("relay-cohere-\(UUID().uuidString)")
        let session = URLSession(configuration: .default)
        defer { session.finishTasksAndInvalidate() }
        let task = Box<URLSessionDownloadTask>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
                let download = session.downloadTask(with: url) { location, response, error in
                    if let error { return continuation.resume(throwing: error) }
                    guard let location, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        return continuation.resume(throwing: CohereModelStoreError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0))
                    }
                    // The system deletes `location` when this handler returns: move it first.
                    do {
                        try FileManager.default.moveItem(at: location, to: staging)
                        continuation.resume(returning: staging)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                task.value = download
                download.resume()
                Task.detached {
                    while download.state == .running {
                        received(Int(download.countOfBytesReceived))
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            }
        } onCancel: {
            task.value?.cancel()
        }
    }

    private final class Box<Value>: @unchecked Sendable {
        var value: Value?
    }
}

enum CohereModelStoreError: LocalizedError {
    case httpStatus(Int)
    case wrongSize(String)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): "The Cohere model couldn't be downloaded (HTTP \(code))."
        case .wrongSize(let path): "The Cohere model's \(path) arrived incomplete. Try again."
        }
    }
}
