import CryptoKit
import Foundation
import Testing
@testable import ZGate

@Suite @MainActor struct SplashModelDownloaderTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zgate-dl-test-\(UUID().uuidString)", isDirectory: true).removedAtTestExit
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The downloader keeps the binding of the download last asked for: the
    /// tab's Resume and Retry follow that download, not the active profile —
    /// a preset added while the engine runs downloads without becoming
    /// active. A download that fails at once keeps it too.
    @Test func keepsTheBindingOfTheDownloadLastAskedFor() async {
        let downloader = SplashModelDownloader()
        #expect(downloader.binding == nil)
        let binding = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        await downloader.download(binding: binding, modelsDirectory: nil)   // no folder: it fails at once
        if case .failed = downloader.state {} else {
            Issue.record("expected a failed download, got \(downloader.state)")
        }
        #expect(downloader.binding?.presetID == binding.presetID)
        #expect(downloader.binding?.quant == binding.quant)
    }

    @Test func downloadsVerifiesSHA256AndPromotesIntoCustomModelsDir() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ggufBytes = Data("fake-gguf-payload-for-test".utf8)
        let mmprojBytes = Data("fake-mmproj-payload".utf8)
        let cfgBytes = Data("{\"architectures\":[\"DFlash2\"]}".utf8)
        let draftBytes = Data("fake-dflash2-safetensors".utf8)

        let treeQ38 = """
        [
          {"type":"file","path":"Qwen3.8-27B-UD-Q4_K_XL.gguf","size":\(ggufBytes.count),"lfs":{"oid":"\(sha256Hex(ggufBytes))","size":\(ggufBytes.count)}},
          {"type":"file","path":"mmproj-BF16.gguf","size":\(mmprojBytes.count),"lfs":{"oid":"\(sha256Hex(mmprojBytes))","size":\(mmprojBytes.count)}}
        ]
        """
        let treeDraft = """
        [
          {"type":"file","path":"config.json","size":\(cfgBytes.count)},
          {"type":"file","path":"model.safetensors","size":\(draftBytes.count),"lfs":{"oid":"\(sha256Hex(draftBytes))","size":\(draftBytes.count)}}
        ]
        """

        let payloadsByPath: [String: Data] = [
            "Qwen3.8-27B-UD-Q4_K_XL.gguf": ggufBytes,
            "mmproj-BF16.gguf": mmprojBytes,
            "config.json": cfgBytes,
            "model.safetensors": draftBytes,
        ]

        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { url in
                if url.absoluteString.contains("Qwen3.8-27B-GGUF") {
                    return Data(treeQ38.utf8)
                }
                return Data(treeDraft.utf8)
            },
            openStream: { req in
                let name = req.url!.lastPathComponent
                let data = payloadsByPath[name] ?? Data()
                let stream = AsyncThrowingStream<Data, Error> { cont in
                    cont.yield(data)
                    cont.finish()
                }
                return SplashHTTPChunkStream(statusCode: 200, chunks: stream)
            },
            availableVolumeBytes: { _ in 500 * 1_073_741_824 },
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )

        let downloader = SplashModelDownloader(deps: deps)
        let binding = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q4_K_XL")
        await downloader.download(binding: binding, modelsDirectory: tmp.path)

        #expect(downloader.state == .completed(presetName: "Qwen 3.8 27B", filesDownloaded: 4))

        let presetRoot = tmp.appendingPathComponent("Qwen3.8-27B", isDirectory: true)
        #expect(try Data(contentsOf: presetRoot.appendingPathComponent("Qwen3.8-27B-UD-Q4_K_XL.gguf")) == ggufBytes)
        #expect(try Data(contentsOf: presetRoot.appendingPathComponent("mmproj-BF16.gguf")) == mmprojBytes)
        #expect(try Data(contentsOf: presetRoot.appendingPathComponent("DFlash2/config.json")) == cfgBytes)
        #expect(try Data(contentsOf: presetRoot.appendingPathComponent("DFlash2/model.safetensors")) == draftBytes)

        // No lingering .zgate-part files.
        let partPath = presetRoot.appendingPathComponent("Qwen3.8-27B-UD-Q4_K_XL.gguf.zgate-part").path
        #expect(!FileManager.default.fileExists(atPath: partPath))
    }

    @Test func resumesPartialDownloadWithHTTPRange206() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fullPayload = Data("0123456789ABCDEFGHIJ".utf8) // 20 bytes
        let fullSHA = sha256Hex(fullPayload)
        let firstHalf = fullPayload.prefix(10)
        let secondHalf = fullPayload.suffix(10)

        // Pre-seed `.zgate-part` + `.zgate-part.meta.json` simulating an interrupted download at byte 10.
        let presetRoot = tmp.appendingPathComponent("Qwen3.8-27B", isDirectory: true)
        try FileManager.default.createDirectory(at: presetRoot, withIntermediateDirectories: true)
        let dest = presetRoot.appendingPathComponent("Qwen3.8-27B-UD-Q4_K_XL.gguf")
        let (partURL, metaURL) = SplashModelDownloader.partURLs(for: dest)
        try firstHalf.write(to: partURL)
        let metaJSON = #"{"expectedBytes":20,"sha256":"\#(fullSHA)"}"#
        try Data(metaJSON.utf8).write(to: metaURL)

        let treeQ38 = """
        [{"type":"file","path":"Qwen3.8-27B-UD-Q4_K_XL.gguf","size":20,"lfs":{"oid":"\(fullSHA)","size":20}}]
        """

        final class RangeRecorder: @unchecked Sendable {
            var rangeHeaders: [String?] = []
        }
        let recorder = RangeRecorder()

        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { _ in Data(treeQ38.utf8) },
            openStream: { req in
                recorder.rangeHeaders.append(req.value(forHTTPHeaderField: "Range"))
                let stream = AsyncThrowingStream<Data, Error> { cont in
                    cont.yield(Data(secondHalf))
                    cont.finish()
                }
                return SplashHTTPChunkStream(statusCode: 206, chunks: stream)
            },
            availableVolumeBytes: { _ in 500 * 1_073_741_824 },
            now: { Date() }
        )

        let downloader = SplashModelDownloader(deps: deps)
        let binding = SplashPresetBinding(
            presetID: "qwen3.8-27b", quant: "UD-Q4_K_XL",
            visionEnabled: false, dflash2Enabled: false)
        await downloader.download(binding: binding, modelsDirectory: tmp.path)

        #expect(recorder.rangeHeaders == ["bytes=10-"])
        #expect(downloader.state == .completed(presetName: "Qwen 3.8 27B", filesDownloaded: 1))
        #expect(try Data(contentsOf: dest) == fullPayload)
        #expect(!FileManager.default.fileExists(atPath: partURL.path))
        #expect(!FileManager.default.fileExists(atPath: metaURL.path))
    }

    @Test func checksumMismatchDeletesCorruptPartAndFails() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let goodBytes = Data("expected-content".utf8)
        let corruptBytes = Data("corrupt!-content".utf8) // same byte length, wrong SHA-256
        let expectedSHA = sha256Hex(goodBytes)

        let treeQ38 = """
        [{"type":"file","path":"Qwen3.8-27B-UD-Q4_K_XL.gguf","size":\(goodBytes.count),"lfs":{"oid":"\(expectedSHA)","size":\(goodBytes.count)}}]
        """

        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { _ in Data(treeQ38.utf8) },
            openStream: { _ in
                let stream = AsyncThrowingStream<Data, Error> { cont in
                    cont.yield(corruptBytes)
                    cont.finish()
                }
                return SplashHTTPChunkStream(statusCode: 200, chunks: stream)
            },
            availableVolumeBytes: { _ in 500 * 1_073_741_824 },
            now: { Date() }
        )

        let downloader = SplashModelDownloader(deps: deps)
        let binding = SplashPresetBinding(
            presetID: "qwen3.8-27b", quant: "UD-Q4_K_XL",
            visionEnabled: false, dflash2Enabled: false)
        await downloader.download(binding: binding, modelsDirectory: tmp.path)

        if case .failed(let msg) = downloader.state {
            #expect(msg.contains("SHA-256"))
        } else {
            Issue.record("Expected .failed state on SHA-256 mismatch, got \(downloader.state)")
        }

        let dest = tmp.appendingPathComponent("Qwen3.8-27B/Qwen3.8-27B-UD-Q4_K_XL.gguf")
        let (part, _) = SplashModelDownloader.partURLs(for: dest)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test func preflightSpaceGuardAbortsBeforeStreaming() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        final class Flag: @unchecked Sendable { var opened = false }
        let flag = Flag()

        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { _ in throw URLError(.notConnectedToInternet) }, // falls back to catalog size
            openStream: { _ in
                flag.opened = true
                throw URLError(.cancelled)
            },
            availableVolumeBytes: { _ in 1_000_000_000 }, // 1 GB free < ~17.6 GB needed
            now: { Date() }
        )

        let downloader = SplashModelDownloader(deps: deps)
        let binding = SplashPresetBinding(
            presetID: "qwen3.8-27b", quant: "UD-Q4_K_XL",
            visionEnabled: false, dflash2Enabled: false)
        await downloader.download(binding: binding, modelsDirectory: tmp.path)

        #expect(!flag.opened)
        if case .failed(let msg) = downloader.state {
            #expect(msg.contains("Not enough free space"))
        } else {
            Issue.record("Expected insufficient disk space failure, got \(downloader.state)")
        }
    }

    /// A pinned file is immutable: `main`'s live tree says nothing about it, so
    /// the refresh leaves its catalog size, SHA-256 and revision alone. A loose
    /// file still takes the live values, and only its repo's tree is asked for,
    /// once.
    @Test func refreshLeavesAPinnedFileOnItsPin() async {
        let liveSHA = String(repeating: "c", count: 64)
        let tree = """
        [{"type":"file","path":"a/b.gguf","size":20,"lfs":{"oid":"\(liveSHA)","size":20}}]
        """
        final class Asked: @unchecked Sendable { var urls: [String] = [] }
        let asked = Asked()
        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { url in
                asked.urls.append(url.absoluteString)
                return Data(tree.utf8)
            },
            openStream: { _ in throw URLError(.cancelled) },
            availableVolumeBytes: { _ in 1_000_000_000 },
            now: { Date() })
        let pinned = SplashPresetFile(
            repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
            sizeBytes: 10, sha256: String(repeating: "a", count: 64), revision: "abc123")
        let loose = SplashPresetFile(
            repo: "other/repo", remotePath: "a/b.gguf", localRelativePath: "loose/a/b.gguf",
            sizeBytes: 10, sha256: String(repeating: "b", count: 64))

        let refreshed = await SplashModelDownloader.refreshMetadataIfAvailable(files: [pinned, loose], deps: deps)

        #expect(refreshed[0] == pinned)
        #expect(refreshed[1].sizeBytes == 20 && refreshed[1].sha256 == liveSHA && refreshed[1].revision == nil)
        #expect(refreshed[1].downloadURL.absoluteString
            == "https://huggingface.co/other/repo/resolve/main/a/b.gguf?download=true")
        // The pinned file's repo is not asked for: `main`'s tree says nothing about it.
        #expect(asked.urls == ["https://huggingface.co/api/models/other/repo/tree/main?recursive=true"])
    }

    /// A list whose files are all pinned asks for no tree at all: a variant's
    /// download opens no request but its own files'.
    @Test func refreshAsksForNoTreeWhenEveryFileIsPinned() async {
        final class Asked: @unchecked Sendable { var urls: [String] = [] }
        let asked = Asked()
        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { url in
                asked.urls.append(url.absoluteString)
                return Data("[]".utf8)
            },
            openStream: { _ in throw URLError(.cancelled) },
            availableVolumeBytes: { _ in 1_000_000_000 },
            now: { Date() })
        let tier = SplashPresetFile(
            repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
            sizeBytes: 10, sha256: String(repeating: "a", count: 64), revision: "abc123")
        let vision = SplashPresetFile(
            repo: "other/repo", remotePath: "mmproj.gguf", localRelativePath: "mmproj.gguf",
            sizeBytes: 10, sha256: String(repeating: "b", count: 64), revision: "def456")

        let refreshed = await SplashModelDownloader.refreshMetadataIfAvailable(files: [tier, vision], deps: deps)

        #expect(asked.urls.isEmpty)
        #expect(refreshed == [tier, vision])
    }

    /// A variant is asked for at its pinned commit, end to end. With Vision and
    /// DFlash 2 on, the first request the downloader opens is the tier's own
    /// file under `resolve/<commit>/`, and `main`'s live tree — which lists the
    /// same path with other bytes — moves neither the pin nor the request.
    @Test func aVariantIsRequestedAtItsPinnedRevision() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let preset = try #require(SplashPreset.find(id: "qwen3.8-27b-uncensored"))
        let tier = try #require(preset.quantOption(id: "Q4_K_M"))
        let file = try #require(tier.files.first)

        final class Recorder: @unchecked Sendable { var urls: [String] = [] }
        let recorder = Recorder()
        let liveSHA = String(repeating: "d", count: 64)
        let tree = """
        [{"type":"file","path":"\(file.remotePath)","size":20,"lfs":{"oid":"\(liveSHA)","size":20}}]
        """
        let deps = SplashModelDownloader.Deps(
            fetchTreeJSON: { _ in Data(tree.utf8) },
            openStream: { req in
                recorder.urls.append(req.url?.absoluteString ?? "")
                throw URLError(.cancelled)
            },
            availableVolumeBytes: { _ in 500 * 1_073_741_824 },
            now: { Date() })

        let downloader = SplashModelDownloader(deps: deps)
        await downloader.download(
            binding: SplashPresetBinding(presetID: preset.id, quant: tier.id),
            modelsDirectory: tmp.path)

        let expected = "https://huggingface.co/0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF/resolve/ab8d7bd81d03117501e4da60cccdff4c80f0eea0/\(file.remotePath)?download=true"
        #expect(recorder.urls.count == 1)
        #expect(recorder.urls.first == expected)
    }
}
