import Foundation
import Synchronization
import Testing
@testable import ZGate

/// The store's writer did not write what a test waited for, in time.
private struct WriterNeverCaughtUp: Error {}

@MainActor
@Suite struct TokenStatsStoreTests {

    /// A private directory per test: two stores on one directory stand in for a relaunch.
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zgate-stats-\(UUID().uuidString)", isDirectory: true).removedAtTestExit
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

    /// The installed app's writer behind a delay, as a loaded machine holds it back.
    private func slowWriter(_ delay: TimeInterval) -> TokenStatsStore.Persist {
        { snapshot, directory in
            try? await Task.sleep(for: .seconds(delay))
            await TokenStatsStore.writeToDisk(snapshot, directory: directory)
        }
    }

    /// Waits for what the writer has written, never for a fixed time: under load the
    /// writer comes later than any sleep.
    private func waitUntil(
        timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw WriterNeverCaughtUp() }
            try await Task.sleep(for: .milliseconds(10))
        }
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

    // MARK: - Day files

    private static let dayFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        return fmt
    }()

    /// Day arithmetic in the formatter's zone, so a clock change never skips a day.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = dayFormatter.timeZone
        return calendar
    }()

    /// A day file `daysAgo` before today, holding one model's usage of `input` tokens.
    @discardableResult
    private func writeDayFile(_ daysAgo: Int, input: Int, in dir: URL) throws -> URL {
        let today = Self.calendar.startOfDay(for: Date())
        let date = try #require(Self.calendar.date(byAdding: .day, value: -daysAgo, to: today))
        let day = Self.dayFormatter.string(from: date)
        let snapshot = DailyTokenSnapshot(
            date: day,
            usageByVendorAndModel: [UUID().uuidString: ["GLM-5.4": ModelTokenRecord(inputTokens: input, outputTokens: 1)]])
        let url = dir.appendingPathComponent("token-stats-\(day).json")
        try JSONEncoder().encode(snapshot).write(to: url)
        return url
    }

    /// Spec §4: 90 days. At launch a day file older than that goes by the date in its
    /// name; the 89 days before today, and today's, stay.
    @Test func launchDeletesDayFilesOlderThanNinetyDays() throws {
        let dir = try makeDirectory()
        let ninetyDaysAgo = try writeDayFile(90, input: 10, in: dir)
        let eightyNineDaysAgo = try writeDayFile(89, input: 20, in: dir)
        let today = try writeDayFile(0, input: 30, in: dir)

        _ = TokenStatsStore(storageDirectory: dir)

        #expect(!FileManager.default.fileExists(atPath: ninetyDaysAgo.path))
        #expect(FileManager.default.fileExists(atPath: eightyNineDaysAgo.path))
        #expect(FileManager.default.fileExists(atPath: today.path))
    }

    /// Spec §4: the retention runs again at each day rollover. A day inside the window
    /// at launch has left it by the next day.
    @Test func aNewDayDeletesTheDayThatLeftTheWindow() throws {
        let dir = try makeDirectory()
        let today = Self.calendar.startOfDay(for: Date())
        let clock = Mutex(today.addingTimeInterval(-43_200))  // yesterday noon
        let leaving = try writeDayFile(90, input: 10, in: dir)
        let staying = try writeDayFile(89, input: 20, in: dir)
        let store = TokenStatsStore(storageDirectory: dir, now: { clock.withLock { $0 } })
        #expect(FileManager.default.fileExists(atPath: leaving.path))

        clock.withLock { $0 = today.addingTimeInterval(43_200) }  // today noon
        store.add(vendorID: UUID(), model: "GLM-5.4", input: 1, output: 0)

        #expect(!FileManager.default.fileExists(atPath: leaving.path))
        #expect(FileManager.default.fileExists(atPath: staying.path))
        #expect(store.statsDate == Self.dayFormatter.string(from: today))
    }

    // MARK: - Periods

    /// Spec §2 and §4: a period is the sum of its days — today's live, the others read
    /// once at launch. Each file holds one line; its input tells the days apart.
    @Test func aPeriodIsTheSumOfItsDays() throws {
        let dir = try makeDirectory()
        try writeDayFile(0, input: 30, in: dir)
        try writeDayFile(3, input: 40, in: dir)
        try writeDayFile(8, input: 80, in: dir)
        try writeDayFile(89, input: 160, in: dir)
        let store = TokenStatsStore(storageDirectory: dir)

        func input(_ period: StatisticsPeriod) -> Int {
            store.tableRows(for: period).map(\.record.inputTokens).reduce(0, +)
        }
        #expect(input(.today) == 30)
        #expect(input(.sevenDays) == 70)
        #expect(input(.ninetyDays) == 310)
        #expect(store.totalTokens(for: .today) == 30 + 1)  // the line carries one output token
        #expect(store.todayTotalTokens == 31)
    }

    /// A request after the rollover counts for the new day only.
    @Test func theRolledOverDayJoinsTheLongerWindows() throws {
        let dir = try makeDirectory()
        let today = Self.calendar.startOfDay(for: Date())
        let clock = Mutex(today.addingTimeInterval(-43_200))  // yesterday noon
        let store = TokenStatsStore(storageDirectory: dir, now: { clock.withLock { $0 } })
        let vendor = UUID()
        store.add(vendorID: vendor, model: "GLM-5.4", input: 100, output: 0)

        clock.withLock { $0 = today.addingTimeInterval(43_200) }
        store.add(vendorID: vendor, model: "GLM-5.4", input: 5, output: 0)

        func input(_ period: StatisticsPeriod) -> Int? {
            store.stats(for: period).records[vendor]?["GLM-5.4"]?.inputTokens
        }
        #expect(input(.today) == 5)
        #expect(input(.sevenDays) == 105)
        #expect(input(.ninetyDays) == 105)
    }

    // MARK: - Rows

    /// Spec §5: one row per model name, whatever vendor entries served it. GLM-5.4
    /// through the relay entry and through the fallback entry is one row.
    @Test func oneRowPerModelWhateverServedIt() throws {
        let relay = UUID()
        let fallback = UUID()
        let local = UUID()
        let store = TokenStatsStore(storageDirectory: try makeDirectory())
        store.add(vendorID: relay, model: "GLM-5.4", input: 100, output: 10)
        store.add(vendorID: fallback, model: "GLM-5.4", input: 300, output: 5, cacheRead: 200)
        store.add(vendorID: local, model: "local/qwen4-35b-a3b", input: 50, output: 20)

        let rows = store.tableRows(for: .today)
        #expect(rows.map(\.model) == ["GLM-5.4", "local/qwen4-35b-a3b"])
        #expect(rows[0].vendorIDs == [relay, fallback].sorted { $0.uuidString < $1.uuidString })
        #expect(rows[0].record == ModelTokenRecord(inputTokens: 400, outputTokens: 15, cacheReadTokens: 200))
        #expect(rows[1].vendorIDs == [local])
        #expect(rows[1].record.inputTokens == 50)

        // The day's lines stay per vendor entry: nothing is lost by the one row.
        #expect(store.linesByVendor.map(\.vendorID).count == 3)
    }

    /// The speeds ride along: a row's figures are those of every entry that served it.
    @Test func aRowsTimingsSumOverItsEntries() throws {
        let store = TokenStatsStore(storageDirectory: try makeDirectory())
        for vendor in [UUID(), UUID()] {
            var timing = GenerationTimingTotals()
            timing.add(duration: 4, firstContentAfter: 1, outputTokens: 30, engine: nil)
            store.addTiming(timing, vendorID: vendor, model: "GLM-5.4")
        }

        let row = try #require(store.tableRows(for: .today).first)
        #expect(row.record.timing.timedRequests == 2)
        #expect(row.record.timing.decodeTokensPerSecond == 10)  // 60 tokens over 6 s
        #expect(row.vendorIDs.count == 2)
    }

    // MARK: - Timed requests

    /// Spec §3.3: a timed request adds its figures to the line of the vendor and the
    /// model that served it, and nowhere else.
    @Test func aTimedRequestLandsOnTheServingModelsLine() throws {
        let dir = try makeDirectory()
        let vendor = UUID()
        let store = TokenStatsStore(storageDirectory: dir)
        var timing = GenerationTimingTotals()
        timing.add(duration: 3, firstContentAfter: 1, outputTokens: 47, engine: nil)
        store.addTiming(timing, vendorID: vendor, model: "GLM-5.4")

        let row = try #require(store.linesByVendor.first { $0.vendorID == vendor && $0.model == "GLM-5.4" })
        #expect(row.record.timing == timing)
        #expect(row.record.inputTokens == 0)  // tokens are counted where the usage lands
        #expect(store.stats.sourceModelRecords.isEmpty)
    }

    /// The figures survive a relaunch, as the cache reads do — also when the second
    /// write lands after the day file exists, behind a slow writer.
    @Test func aReloadKeepsTheTimings() async throws {
        let dir = try makeDirectory()
        let vendor = UUID()
        let store = TokenStatsStore(storageDirectory: dir, persist: slowWriter(0.2))
        store.add(vendorID: vendor, model: "GLM-5.4", input: 1_000, output: 47, cacheRead: 900)
        var timing = GenerationTimingTotals()
        timing.add(duration: 3, firstContentAfter: 1, outputTokens: 47, engine: nil)
        let file = try await waitForDayFile(in: dir)  // the first write has landed
        store.addTiming(timing, vendorID: vendor, model: "GLM-5.4")
        // The second write lands after the file exists: the file is read until it holds the figures.
        try await waitUntil {
            let day = (try? Data(contentsOf: file))
                .flatMap { try? JSONDecoder().decode(DailyTokenSnapshot.self, from: $0) }
            return day?.usageByVendorAndModel[vendor.uuidString]?["GLM-5.4"]?.timing == timing
        }

        let record = try #require(TokenStatsStore(storageDirectory: dir).stats.records[vendor]?["GLM-5.4"])
        #expect(record.timing == timing)
        #expect(record.cacheReadTokens == 900)
    }

    /// Spec §4: one writer keeps the order, so a day's file never ends on an older
    /// state than one already written. The injected writer is slow, and slower for
    /// the earlier snapshots; with a writer per request the late old snapshot is the
    /// one that lands last. The first write is in flight before the burst comes —
    /// otherwise only the burst's last snapshot is ever written, and nothing is compared.
    @Test func writesKeepTheirOrder() async throws {
        let dir = try makeDirectory()
        let vendor = UUID()
        let written = Mutex<[Int]>([])
        let begun = Mutex(0)
        let store = TokenStatsStore(storageDirectory: dir, persist: { snapshot, _ in
            let total = snapshot.usageByVendorAndModel[vendor.uuidString]?["GLM-5.4"]?.inputTokens ?? 0
            begun.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(300 - 2 * total))  // 280 ms for the first, none for the last
            written.withLock { $0.append(total) }
        })
        store.add(vendorID: vendor, model: "GLM-5.4", input: 10, output: 0)
        try await waitUntil { begun.withLock { $0 == 1 } }  // the writer has taken the first snapshot
        for input in stride(from: 20, through: 50, by: 10) {  // a burst while that write is in flight
            store.add(vendorID: vendor, model: "GLM-5.4", input: input, output: 0)
        }
        try await waitUntil { written.withLock { $0.contains(150) } }  // the burst's newest has landed

        // Each snapshot holds the day's running total: 10, 30, 60, 100, then 150.
        let totals = written.withLock { $0 }
        #expect(totals.first == 10)  // the write in flight is not overtaken
        #expect(totals.last == 150)  // which other snapshots a burst costs is the writer's choice; their order is not
        #expect(totals == totals.sorted(), "\(totals)")
    }
}
