import Foundation
import Observation
import OSLog

/// Owns the token statistics: today's accumulator, kept live, and the other days of
/// the retention window, read once at launch. Persists each day to its own file.
/// @MainActor so SwiftUI can observe it without cross-actor hops (matches TrafficLog pattern).
@MainActor
@Observable
final class TokenStatsStore {

    /// How a day file reaches the disk: the snapshot, then the folder it goes to.
    typealias Persist = @Sendable (DailyTokenSnapshot, URL) async -> Void

    // MARK: - Observable State

    /// The live day's in-memory stats. They join `pastDays` when the calendar date
    /// rolls over.
    private(set) var stats: TokenStats = TokenStats()

    /// The calendar date `stats` belong to (ISO 8601, e.g. "2026-03-06").
    private(set) var statsDate: String = ""

    // MARK: - Files, clock and writer

    /// nil (production, every pre-seam caller) = `AppPaths.appSupport`. Tests inject a
    /// per-test directory: each store instance persists its own in-memory snapshot, so
    /// two concurrent instances sharing the real daily file would clobber each other's
    /// rows (last writer wins).
    private let directory: URL
    private let now: @Sendable () -> Date
    private let writes: AsyncStream<DailyTokenSnapshot>.Continuation

    /// The window's other days by date, read once at launch.
    @ObservationIgnored private var pastDays: [String: TokenStats] = [:]

    init(
        storageDirectory: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        persist: @escaping Persist = TokenStatsStore.writeToDisk
    ) {
        let directory = storageDirectory ?? AppPaths.appSupport
        self.directory = directory
        self.now = now
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let today = TokenStatsDayFiles.dayString(for: now())
        self.statsDate = today
        self.stats = Self.read(TokenStatsDayFiles.url(forDay: today, in: directory)) ?? TokenStats()
        var pastDays: [String: TokenStats] = [:]
        Self.readOtherDays(into: &pastDays, today: today, directory: directory)
        self.pastDays = pastDays

        var continuation: AsyncStream<DailyTokenSnapshot>.Continuation!
        let stream = AsyncStream<DailyTokenSnapshot>(bufferingPolicy: .bufferingNewest(1)) {
            continuation = $0
        }
        self.writes = continuation
        Task.detached(priority: .background) {
            for await snapshot in stream {
                await persist(snapshot, directory)
            }
        }
    }

    deinit {
        writes.finish()
    }

    // MARK: - Accumulate

    /// Called from ProxyForwarder after a successful response with usage data.
    func add(vendorID: UUID, model: String, input: Int, output: Int, cacheRead: Int = 0, sourceModel: String? = nil) {
        startDayIfNeeded()
        stats.add(vendorID: vendorID, modelID: model, input: input, output: output, cacheRead: cacheRead, sourceModel: sourceModel)
        persistAsync()
    }

    /// The figures of one timed generation request, for the line of the vendor and
    /// the model that served it.
    func addTiming(_ timing: GenerationTimingTotals, vendorID: UUID, model: String) {
        startDayIfNeeded()
        stats.addTiming(timing, vendorID: vendorID, modelID: model)
        persistAsync()
    }

    /// A new calendar day: the one that ended joins the others, and the day files
    /// that left the retention window go.
    private func startDayIfNeeded() {
        let today = TokenStatsDayFiles.dayString(for: now())
        guard today != statsDate else { return }
        pastDays[statsDate] = stats
        statsDate = today
        stats = TokenStats()
        let firstDay = TokenStatsDayFiles.firstDay(
            ofWindow: TokenStatsDayFiles.retentionDays, endingOn: today)
        pastDays = pastDays.filter { $0.key >= firstDay }
        TokenStatsDayFiles.deleteDays(before: firstDay, in: directory)
    }

    // MARK: - Computed helpers for UI

    /// The statistics summed over the period: the window's day files and the live day.
    func stats(for period: StatisticsPeriod) -> TokenStats {
        let firstDay = TokenStatsDayFiles.firstDay(
            ofWindow: period.dayCount, endingOn: TokenStatsDayFiles.dayString(for: now()))
        var total = TokenStats()
        for (day, dayStats) in pastDays where day >= firstDay {
            total.merge(dayStats)
        }
        // The live day sits outside a window only when a quiet night has left it
        // unrolled: then today's figures are empty, and the earlier days hold theirs.
        if statsDate >= firstDay {
            total.merge(stats)
        }
        return total
    }

    /// Total tokens (input + output) over the period.
    func totalTokens(for period: StatisticsPeriod) -> Int {
        let total = stats(for: period)
        return total.totalInputTokens() + total.totalOutputTokens()
    }

    /// Total tokens (input + output) for today across all vendors and models.
    var todayTotalTokens: Int { totalTokens(for: .today) }

    /// Rows for the Statistics table over the period: (vendorID, model, record),
    /// sorted by vendor then model.
    func tableRows(for period: StatisticsPeriod) -> [(vendorID: UUID, model: String, record: ModelTokenRecord)] {
        stats(for: period).records.sorted { $0.key.uuidString < $1.key.uuidString }.flatMap { (vid, modelMap) in
            modelMap.sorted { $0.key < $1.key }.map { (model, record) in
                (vendorID: vid, model: model, record: record)
            }
        }
    }

    /// Today's rows.
    var tableRows: [(vendorID: UUID, model: String, record: ModelTokenRecord)] {
        tableRows(for: .today)
    }

    // MARK: - Persistence

    /// Hands the day's snapshot to the writer. The stream keeps the newest pending
    /// snapshot, so a burst of requests costs one write, never a queue of them.
    private func persistAsync() {
        let snapshot = DailyTokenSnapshot(
            date: statsDate,
            usageByVendorAndModel: stats.records.reduce(into: [:]) { result, pair in
                result[pair.key.uuidString] = pair.value
            },
            sourceModelUsage: stats.sourceModelRecords
        )
        writes.yield(snapshot)
    }

    /// The writer of the installed app: encoded, written atomically. One writer for
    /// the store keeps the writes in order, so the file never ends on an older state.
    nonisolated private static func writeToDisk(_ snapshot: DailyTokenSnapshot, directory: URL) async {
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: TokenStatsDayFiles.url(forDay: snapshot.date, in: directory), options: .atomic)
        } catch {
            AppLog.stats.error("[TokenStatsStore] Failed to persist stats: \(error)")
        }
    }

    /// A day file as it lies. Nothing kept beyond what the file holds.
    nonisolated private static func read(_ url: URL) -> TokenStats? {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(DailyTokenSnapshot.self, from: data)
        else { return nil }
        var result = TokenStats()
        for (vendorIDString, modelMap) in snapshot.usageByVendorAndModel {
            guard let vendorID = UUID(uuidString: vendorIDString) else { continue }
            for (model, record) in modelMap {
                result.add(
                    vendorID: vendorID, modelID: model, input: record.inputTokens,
                    output: record.outputTokens, cacheRead: record.cacheReadTokens)
                result.addTiming(record.timing, vendorID: vendorID, modelID: model)
            }
        }
        result.restoreSourceModelRecords(snapshot.sourceModelUsage)
        return result
    }

    /// Reads the window's other day files once, and deletes the day files older than
    /// the window (spec §4). Today's file is the live day's, read by the initializer.
    nonisolated private static func readOtherDays(
        into pastDays: inout [String: TokenStats], today: String, directory: URL
    ) {
        let firstDay = TokenStatsDayFiles.firstDay(ofWindow: TokenStatsDayFiles.retentionDays, endingOn: today)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names {
            guard let day = TokenStatsDayFiles.day(fromFileName: name) else { continue }
            guard day >= firstDay else {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                continue
            }
            if day < today, let dayStats = read(directory.appendingPathComponent(name)) {
                pastDays[day] = dayStats
            }
        }
    }
}
