import Foundation
import Testing
@testable import ZGate

@MainActor
@Suite struct TokenStatsStoreTests {

    /// A private directory per test: two stores on one directory stand in for a relaunch.
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zgate-stats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The store writes from a detached task: wait for the day file before reloading it.
    private func waitForDayFile(in dir: URL) async throws -> URL {
        for _ in 0..<200 {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if let name = names.first(where: { $0.hasPrefix("token-stats-") }) {
                return dir.appendingPathComponent(name)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.fileNoSuchFile)
    }

    /// Spec §8: the day's file carries the cache reads, and a relaunch used to drop them.
    @Test func aReloadKeepsTheCacheReads() async throws {
        let dir = try makeDirectory()
        let vendor = UUID()
        TokenStatsStore(storageDirectory: dir)
            .add(vendorID: vendor, model: "GLM-5.4", input: 1_000, output: 50, cacheRead: 900)
        _ = try await waitForDayFile(in: dir)

        let reloaded = TokenStatsStore(storageDirectory: dir)
        let record = try #require(reloaded.stats.records[vendor]?["GLM-5.4"])
        #expect(record.cacheReadTokens == 900)
        #expect(record.freshInputTokens == 100)
    }
}
