import CryptoKit
import Foundation
import Observation

// MARK: - Download stream seam

nonisolated struct SplashHTTPChunkStream: Sendable {
    let statusCode: Int
    let chunks: AsyncThrowingStream<Data, Error>
}

/// URLSession delegate delivering native CFNetwork `Data` buffers into an
/// `AsyncThrowingStream` at full multi-Gbps wire speed (avoiding byte-by-byte
/// `URLSession.AsyncBytes` overhead on 30–60 GB GGUF shards).
nonisolated private final class ChunkStreamSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var headerContinuation: CheckedContinuation<Int, Error>?
    private var chunkContinuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var streamRef: AsyncThrowingStream<Data, Error>?

    override init() {
        super.init()
        var captured: AsyncThrowingStream<Data, Error>.Continuation?
        self.streamRef = AsyncThrowingStream<Data, Error> { cont in
            captured = cont
        }
        self.chunkContinuation = captured
    }

    var stream: AsyncThrowingStream<Data, Error> { streamRef! }

    func waitForStatus(task: URLSessionDataTask) async throws -> Int {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int, Error>) in
                lock.lock()
                headerContinuation = cont
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.lock()
        let cont = headerContinuation
        headerContinuation = nil
        lock.unlock()
        cont?.resume(returning: code)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        let cont = chunkContinuation
        lock.unlock()
        cont?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let hCont = headerContinuation
        headerContinuation = nil
        let cCont = chunkContinuation
        chunkContinuation = nil
        lock.unlock()
        if let error {
            hCont?.resume(throwing: error)
            cCont?.finish(throwing: error)
        } else {
            hCont?.resume(returning: (task.response as? HTTPURLResponse)?.statusCode ?? 0)
            cCont?.finish()
        }
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Downloader

/// Downloads missing `SplashPreset` artifacts directly into a custom
/// `modelsDirectory` (`<modelsDirectory>/<preset.folderName>/…`) with:
/// - Live Hugging Face tree metadata refresh (`size` + LFS `sha256`) with catalog fallback
/// - Target volume free-space preflight
/// - HTTP `Range` resume via `<file>.zgate-part` + `.zgate-part.meta.json`
/// - Constant-memory 4 MiB chunked SHA-256 verification before atomic move
@MainActor
@Observable
final class SplashModelDownloader {
    enum State: Equatable, Sendable {
        case idle
        case preparing(presetName: String)
        case downloading(Progress)
        case verifying(fileName: String, fileIndex: Int, totalFiles: Int)
        case completed(presetName: String, filesDownloaded: Int)
        case paused(presetName: String, bytesCompleted: Int64, totalBytes: Int64)
        case failed(String)
    }

    struct Progress: Equatable, Sendable {
        let presetName: String
        let currentFileName: String
        let fileIndex: Int
        let totalFiles: Int
        let bytesCompleted: Int64
        let totalBytes: Int64
        let speedBytesPerSec: Double

        var fraction: Double {
            guard totalBytes > 0 else { return 0 }
            return min(1.0, max(0.0, Double(bytesCompleted) / Double(totalBytes)))
        }
    }

    nonisolated enum DownloadError: LocalizedError, Equatable, Sendable {
        case missingModelsDirectory
        case invalidPresetOrQuant
        case insufficientDiskSpace(required: Int64, available: Int64)
        case httpStatus(Int, file: String)
        case sizeMismatch(expected: Int64, actual: Int64, file: String)
        case checksumMismatch(file: String)

        var errorDescription: String? {
            switch self {
            case .missingModelsDirectory:
                return "Choose a models directory first (e.g. on your external SSD)."
            case .invalidPresetOrQuant:
                return "Unknown preset or quantization tier."
            case .insufficientDiskSpace(let req, let avail):
                let r = ByteCountFormatter.string(fromByteCount: req, countStyle: .file)
                let a = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
                return "Not enough free space on the target drive: needs \(r), only \(a) available."
            case .httpStatus(let code, let file):
                return "Download failed for \(file) (HTTP \(code))."
            case .sizeMismatch(let exp, let act, let file):
                return "Incomplete download for \(file) (\(act) of \(exp) bytes)."
            case .checksumMismatch(let file):
                return "SHA-256 verification failed for \(file) — corrupt partial removed; retry to re-download."
            }
        }
    }

    nonisolated struct Deps: Sendable {
        var fetchTreeJSON: @Sendable (URL) async throws -> Data = { url in
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return data
        }

        var openStream: @Sendable (URLRequest) async throws -> SplashHTTPChunkStream = { request in
            let delegate = ChunkStreamSessionDelegate()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 86_400
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = session.dataTask(with: request)
            let status = try await delegate.waitForStatus(task: task)
            let guardedStream = AsyncThrowingStream<Data, Error> { continuation in
                let pump = Task {
                    do {
                        for try await chunk in delegate.stream {
                            continuation.yield(chunk)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { @Sendable _ in
                    pump.cancel()
                    task.cancel()
                }
            }
            return SplashHTTPChunkStream(statusCode: status, chunks: guardedStream)
        }

        var availableVolumeBytes: @Sendable (URL) -> Int64? = { url in
            SplashModelDownloader.defaultVolumeFreeBytes(for: url)
        }

        var now: @Sendable () -> Date = { Date() }
    }

    nonisolated private struct PartMeta: Codable, Equatable, Sendable {
        let expectedBytes: Int64
        let sha256: String?
    }

    nonisolated private struct HFTreeEntry: Decodable, Sendable {
        struct LFS: Decodable, Sendable {
            let oid: String?
            let size: Int64?
        }
        let type: String?
        let path: String?
        let size: Int64?
        let lfs: LFS?
    }

    static let freeSpaceSafetyMarginBytes: Int64 = 512 * 1_048_576 // 512 MiB
    static let hashChunkBytes = 4 * 1_048_576 // 4 MiB

    private(set) var state: State = .idle
    /// The binding of the download last asked for: the one its rows act on —
    /// Resume and Retry continue it, whichever profile is active.
    private(set) var binding: SplashPresetBinding?
    private var activeTask: Task<Void, Never>?
    private let deps: Deps

    init(deps: Deps = Deps()) {
        self.deps = deps
    }

    var isBusy: Bool {
        switch state {
        case .preparing, .downloading, .verifying: return true
        default: return false
        }
    }

    /// Starts (or resumes) downloading all missing files for `binding` into `modelsDirectory`.
    /// Suspends until the download finishes, pauses, or fails.
    func download(binding: SplashPresetBinding, modelsDirectory: String?) async {
        guard !isBusy else { return }
        // Kept for the rows that act on this download (Resume, Retry).
        self.binding = binding
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDownload(binding: binding, modelsDirectory: modelsDirectory)
        }
        activeTask = task
        await task.value
        activeTask = nil
    }

    /// Pauses/cancels an in-flight download while keeping `.zgate-part` files on disk for resume.
    func pause() {
        activeTask?.cancel()
        activeTask = nil
    }

    func resetStateIfIdle() {
        if !isBusy { state = .idle }
    }

    // MARK: - Core download pipeline

    private func runDownload(binding: SplashPresetBinding, modelsDirectory: String?) async {
        guard let rawDir = modelsDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDir.isEmpty else {
            state = .failed(DownloadError.missingModelsDirectory.localizedDescription)
            return
        }
        guard let preset = SplashPreset.find(id: binding.presetID),
              preset.quantOption(id: binding.quant) != nil else {
            state = .failed(DownloadError.invalidPresetOrQuant.localizedDescription)
            return
        }

        state = .preparing(presetName: preset.name)

        // Refresh file metadata from live HF tree API when reachable; fall back cleanly to catalog.
        let baseMissing = preset.missingFiles(for: binding, modelsDirectory: rawDir)
        if baseMissing.isEmpty {
            state = .completed(presetName: preset.name, filesDownloaded: 0)
            return
        }

        let refreshedFiles = await Self.refreshMetadataIfAvailable(files: baseMissing, deps: deps)
        if Task.isCancelled {
            state = .paused(presetName: preset.name, bytesCompleted: 0, totalBytes: 0)
            return
        }

        let presetRoot = preset.presetRoot(modelsDirectory: rawDir)
        let totalBytes = refreshedFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let alreadyStaged = Self.stagedResumableBytes(files: refreshedFiles, presetRoot: presetRoot)
        let remainingNeeded = max(0, totalBytes - alreadyStaged)

        if let free = deps.availableVolumeBytes(presetRoot),
           free < remainingNeeded + Self.freeSpaceSafetyMarginBytes {
            state = .failed(DownloadError.insufficientDiskSpace(
                required: remainingNeeded + Self.freeSpaceSafetyMarginBytes,
                available: free).localizedDescription)
            return
        }

        var cumulativeDone: Int64 = alreadyStaged
        do {
            for (idx, file) in refreshedFiles.enumerated() {
                try Task.checkCancellation()
                let fileName = (file.localRelativePath as NSString).lastPathComponent
                let dest = file.destinationURL(presetRoot: presetRoot)
                let (partURL, metaURL) = Self.partURLs(for: dest)
                let initialPartBytes = Self.validResumablePartSize(
                    partURL: partURL, metaURL: metaURL, expected: file)

                // Publish initial progress for this file before awaiting first network chunk.
                let baseBeforeFile = cumulativeDone - initialPartBytes
                state = .downloading(Progress(
                    presetName: preset.name,
                    currentFileName: fileName,
                    fileIndex: idx + 1,
                    totalFiles: refreshedFiles.count,
                    bytesCompleted: cumulativeDone,
                    totalBytes: totalBytes,
                    speedBytesPerSec: 0))

                let depsCopy = deps
                try await Self.streamFileToPart(
                    file: file,
                    destURL: dest,
                    partURL: partURL,
                    metaURL: metaURL,
                    resumeFrom: initialPartBytes,
                    deps: depsCopy
                ) { @MainActor [weak self] fileBytesNow, speed in
                    guard let self else { return }
                    let overall = baseBeforeFile + fileBytesNow
                    cumulativeDone = overall
                    self.state = .downloading(Progress(
                        presetName: preset.name,
                        currentFileName: fileName,
                        fileIndex: idx + 1,
                        totalFiles: refreshedFiles.count,
                        bytesCompleted: overall,
                        totalBytes: totalBytes,
                        speedBytesPerSec: speed))
                }

                try Task.checkCancellation()
                state = .verifying(
                    fileName: fileName,
                    fileIndex: idx + 1,
                    totalFiles: refreshedFiles.count)

                try await Self.verifyAndPromote(
                    file: file,
                    destURL: dest,
                    partURL: partURL,
                    metaURL: metaURL)
                cumulativeDone = baseBeforeFile + file.sizeBytes
            }

            state = .completed(presetName: preset.name, filesDownloaded: refreshedFiles.count)
        } catch is CancellationError {
            state = .paused(
                presetName: preset.name,
                bytesCompleted: cumulativeDone,
                totalBytes: totalBytes)
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            state = .paused(
                presetName: preset.name,
                bytesCompleted: cumulativeDone,
                totalBytes: totalBytes)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - Pure / detached file & network helpers

    nonisolated static func treeAPIURL(repo: String) -> URL {
        URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true")!
    }

    nonisolated static func refreshMetadataIfAvailable(
        files: [SplashPresetFile],
        deps: Deps
    ) async -> [SplashPresetFile] {
        // `main`'s tree says nothing about a pinned file, so only a repo with
        // a loose file among them is asked.
        let repos = Array(Set(files.filter { $0.revision == nil }.map(\.repo)))
        var treeByRepo: [String: [String: HFTreeEntry]] = [:]
        for repo in repos {
            guard let data = try? await deps.fetchTreeJSON(treeAPIURL(repo: repo)),
                  let entries = try? JSONDecoder().decode([HFTreeEntry].self, from: data) else {
                continue
            }
            var map: [String: HFTreeEntry] = [:]
            for e in entries where e.type == "file" {
                if let p = e.path { map[p] = e }
            }
            treeByRepo[repo] = map
        }

        return files.map { f in
            // A pinned revision is immutable: its catalog size and SHA stand, and
            // `main`'s tree says nothing about it.
            guard f.revision == nil, let entry = treeByRepo[f.repo]?[f.remotePath] else { return f }
            let liveSize = entry.lfs?.size ?? entry.size ?? f.sizeBytes
            let liveOID = entry.lfs?.oid.flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? f.sha256
            return SplashPresetFile(
                repo: f.repo,
                remotePath: f.remotePath,
                localRelativePath: f.localRelativePath,
                sizeBytes: liveSize > 0 ? liveSize : f.sizeBytes,
                sha256: liveOID,
                revision: f.revision)
        }
    }

    nonisolated static func partURLs(for destination: URL) -> (part: URL, meta: URL) {
        let part = URL(fileURLWithPath: destination.path + ".zgate-part")
        let meta = URL(fileURLWithPath: destination.path + ".zgate-part.meta.json")
        return (part, meta)
    }

    nonisolated private static func validResumablePartSize(
        partURL: URL,
        metaURL: URL,
        expected: SplashPresetFile
    ) -> Int64 {
        guard let metaData = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(PartMeta.self, from: metaData),
              meta.expectedBytes == expected.sizeBytes,
              meta.sha256 == expected.sha256,
              let actual = SplashPreset.defaultFileSizeAt(partURL.path),
              actual > 0,
              actual <= expected.sizeBytes else {
            return 0
        }
        return actual
    }

    nonisolated private static func stagedResumableBytes(
        files: [SplashPresetFile],
        presetRoot: URL
    ) -> Int64 {
        files.reduce(Int64(0)) { sum, file in
            let dest = file.destinationURL(presetRoot: presetRoot)
            let (part, meta) = partURLs(for: dest)
            return sum + validResumablePartSize(partURL: part, metaURL: meta, expected: file)
        }
    }

    nonisolated private static func streamFileToPart(
        file: SplashPresetFile,
        destURL: URL,
        partURL: URL,
        metaURL: URL,
        resumeFrom: Int64,
        deps: Deps,
        onProgress: @escaping @MainActor @Sendable (Int64, Double) -> Void
    ) async throws {
        let fileName = destURL.lastPathComponent
        let fm = FileManager.default
        try fm.createDirectory(
            at: destURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        // Already fully staged on disk from an earlier interrupted verify? Skip straight to verify.
        if resumeFrom == file.sizeBytes && file.sizeBytes > 0 {
            await onProgress(file.sizeBytes, 0)
            return
        }

        var req = URLRequest(url: file.downloadURL)
        if resumeFrom > 0 {
            req.setValue("bytes=\(resumeFrom)-", forHTTPHeaderField: "Range")
        }

        let response = try await deps.openStream(req)
        let appending: Bool
        if resumeFrom > 0 && response.statusCode == 206 {
            appending = true
        } else if (200..<300).contains(response.statusCode) {
            appending = false
        } else {
            throw DownloadError.httpStatus(response.statusCode, file: fileName)
        }

        let metaData = try JSONEncoder().encode(
            PartMeta(expectedBytes: file.sizeBytes, sha256: file.sha256))
        try metaData.write(to: metaURL, options: .atomic)

        if !appending {
            try? fm.removeItem(at: partURL)
            _ = fm.createFile(atPath: partURL.path, contents: nil)
        }

        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }
        if appending {
            try handle.seekToEnd()
        }

        var written: Int64 = appending ? resumeFrom : 0
        var windowStart = deps.now()
        var windowBytes: Int64 = 0
        var currentSpeed: Double = 0

        for try await chunk in response.chunks {
            try Task.checkCancellation()
            try handle.write(contentsOf: chunk)
            let count = Int64(chunk.count)
            written += count
            windowBytes += count

            let now = deps.now()
            let elapsed = now.timeIntervalSince(windowStart)
            if elapsed >= 0.12 {
                currentSpeed = Double(windowBytes) / elapsed
                windowStart = now
                windowBytes = 0
                await onProgress(written, currentSpeed)
            }
        }
        await onProgress(written, currentSpeed)
    }

    nonisolated private static func verifyAndPromote(
        file: SplashPresetFile,
        destURL: URL,
        partURL: URL,
        metaURL: URL
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let fileName = destURL.lastPathComponent
            guard let actualSize = SplashPreset.defaultFileSizeAt(partURL.path) else {
                throw DownloadError.sizeMismatch(expected: file.sizeBytes, actual: 0, file: fileName)
            }
            if file.sha256 != nil && actualSize != file.sizeBytes {
                try? fm.removeItem(at: partURL)
                try? fm.removeItem(at: metaURL)
                throw DownloadError.sizeMismatch(
                    expected: file.sizeBytes, actual: actualSize, file: fileName)
            }
            if let expectedSHA = file.sha256?.lowercased() {
                let actualSHA = try computeSHA256(of: partURL)
                if actualSHA != expectedSHA {
                    try? fm.removeItem(at: partURL)
                    try? fm.removeItem(at: metaURL)
                    throw DownloadError.checksumMismatch(file: fileName)
                }
            }
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: partURL)
            } else {
                try fm.moveItem(at: partURL, to: destURL)
            }
            try? fm.removeItem(at: metaURL)
        }.value
    }

    /// Incremental 4 MiB chunked SHA-256 so verifying a 40 GB shard uses <8 MiB RAM.
    nonisolated static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: hashChunkBytes)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func defaultVolumeFreeBytes(for url: URL) -> Int64? {
        let fm = FileManager.default
        var probe = url
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { return nil }
            probe = parent
        }
        guard let vals = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = vals.volumeAvailableCapacityForImportantUsage else { return nil }
        return free
    }
}
