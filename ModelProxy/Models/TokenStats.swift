import Foundation

/// What one model's timed generation requests added up to over a day. Totals, so that
/// a period is the sum of its days and every speed is tokens over the seconds of the
/// same requests — never an average of per-request speeds, which the many small side
/// calls would rule.
struct GenerationTimingTotals: Codable, Equatable, Sendable {
    /// The requests whose stream showed generated content, and the time to it.
    var timedRequests: Int
    var ttftSeconds: Double
    /// The same requests: the time from their first generated content to their end,
    /// and their output.
    var decodeSeconds: Double
    var timedOutputTokens: Int
    /// The requests with output: their whole duration, waiting included, and their output.
    var genSeconds: Double
    var genOutputTokens: Int
    /// The local engine's own figures, from the `timings` it sends: `prompt_n` and
    /// `prompt_ms` over all of its requests.
    var enginePrefillTokens: Int
    var enginePrefillMs: Double
    /// `predicted_per_second` × `predicted_ms`, and `predicted_ms`: the engine's
    /// output over its own decode time.
    var engineDecodeTokenMs: Double
    var engineDecodeMs: Double

    static let none = GenerationTimingTotals()

    init(
        timedRequests: Int = 0,
        ttftSeconds: Double = 0,
        decodeSeconds: Double = 0,
        timedOutputTokens: Int = 0,
        genSeconds: Double = 0,
        genOutputTokens: Int = 0,
        enginePrefillTokens: Int = 0,
        enginePrefillMs: Double = 0,
        engineDecodeTokenMs: Double = 0,
        engineDecodeMs: Double = 0
    ) {
        self.timedRequests = timedRequests
        self.ttftSeconds = ttftSeconds
        self.decodeSeconds = decodeSeconds
        self.timedOutputTokens = timedOutputTokens
        self.genSeconds = genSeconds
        self.genOutputTokens = genOutputTokens
        self.enginePrefillTokens = enginePrefillTokens
        self.enginePrefillMs = enginePrefillMs
        self.engineDecodeTokenMs = engineDecodeTokenMs
        self.engineDecodeMs = engineDecodeMs
    }

    private enum CodingKeys: String, CodingKey {
        case timedRequests, ttftSeconds, decodeSeconds, timedOutputTokens
        case genSeconds, genOutputTokens
        case enginePrefillTokens, enginePrefillMs, engineDecodeTokenMs, engineDecodeMs
    }

    /// A counter absent from the file reads as 0: day files written before the
    /// counters existed load as they lie.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys) -> Double { (try? c.decode(Double.self, forKey: key)) ?? 0 }
        timedRequests = Int(read(.timedRequests))
        ttftSeconds = read(.ttftSeconds)
        decodeSeconds = read(.decodeSeconds)
        timedOutputTokens = Int(read(.timedOutputTokens))
        genSeconds = read(.genSeconds)
        genOutputTokens = Int(read(.genOutputTokens))
        enginePrefillTokens = Int(read(.enginePrefillTokens))
        enginePrefillMs = read(.enginePrefillMs)
        engineDecodeTokenMs = read(.engineDecodeTokenMs)
        engineDecodeMs = read(.engineDecodeMs)
    }

    // MARK: - What one request adds

    /// - Parameters:
    ///   - duration: the request's whole duration in seconds.
    ///   - firstContentAfter: the seconds from the request to its first generated
    ///     content; nil for a response that showed none.
    ///   - engine: the local engine's `timings` when the response carried them.
    mutating func add(
        duration: Double, firstContentAfter: Double?, outputTokens: Int, engine: EngineTimings?
    ) {
        if let firstContentAfter, outputTokens > 0 {
            timedRequests += 1
            ttftSeconds += firstContentAfter
            decodeSeconds += max(duration - firstContentAfter, 0)
            timedOutputTokens += outputTokens
        }
        if outputTokens > 0 {
            genSeconds += duration
            genOutputTokens += outputTokens
        }
        if let engine {
            // Each pair counts when it is whole: a figure the engine did not send
            // costs its pair, and nothing else.
            if let promptTokens = engine.promptTokens, let promptMs = engine.promptMs {
                enginePrefillTokens += promptTokens
                enginePrefillMs += promptMs
            }
            // No rate when everything came in the engine's first emission. That
            // interval adds no time either, or the row's rate would be diluted by
            // seconds that measured nothing.
            if let predictedPerSecond = engine.predictedPerSecond, let predictedMs = engine.predictedMs,
               predictedPerSecond > 0, predictedMs > 0 {
                engineDecodeTokenMs += predictedPerSecond * predictedMs
                engineDecodeMs += predictedMs
            }
        }
    }

    /// Adds another day of the same model.
    mutating func add(totals other: GenerationTimingTotals) {
        timedRequests += other.timedRequests
        ttftSeconds += other.ttftSeconds
        decodeSeconds += other.decodeSeconds
        timedOutputTokens += other.timedOutputTokens
        genSeconds += other.genSeconds
        genOutputTokens += other.genOutputTokens
        enginePrefillTokens += other.enginePrefillTokens
        enginePrefillMs += other.enginePrefillMs
        engineDecodeTokenMs += other.engineDecodeTokenMs
        engineDecodeMs += other.engineDecodeMs
    }

    // MARK: - The speeds the tab shows

    /// Mean seconds from the request to the first generated content.
    var meanTTFT: Double? {
        timedRequests > 0 ? ttftSeconds / Double(timedRequests) : nil
    }

    /// Output per second from the first generated content to the end. The engine's
    /// own rate over its own time whenever a request carried `timings`; before that,
    /// the proxy's.
    var decodeTokensPerSecond: Double? {
        if engineDecodeMs > 0 { return engineDecodeTokenMs / engineDecodeMs }
        return decodeSeconds > 0 ? Double(timedOutputTokens) / decodeSeconds : nil
    }

    /// Output per second over the whole request, waiting included.
    var generatedTokensPerSecond: Double? {
        genSeconds > 0 ? Double(genOutputTokens) / genSeconds : nil
    }

    /// The tokens the engine had to process, over the time to its first token.
    var prefillTokensPerSecond: Double? {
        enginePrefillMs > 0 ? Double(enginePrefillTokens) * 1_000 / enginePrefillMs : nil
    }
}

/// Per-model token usage record.
/// `inputTokens` stays the FOLDED billing input (fresh + cache reads,
/// DP-003: cache reads bill at full input price); `cacheReadTokens` carries
/// the split so the Statistics tab can show what is fresh vs re-read context.
struct ModelTokenRecord: Codable, Equatable, Sendable {
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens: Int
    /// What the timed requests added up to; `.none` for a model with none yet.
    var timing: GenerationTimingTotals

    init(
        inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0,
        timing: GenerationTimingTotals = .none
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.timing = timing
    }

    private enum CodingKeys: String, CodingKey {
        case inputTokens, outputTokens, cacheReadTokens, timing
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = (try? c.decode(Int.self, forKey: .inputTokens)) ?? 0
        outputTokens = (try? c.decode(Int.self, forKey: .outputTokens)) ?? 0
        cacheReadTokens = (try? c.decode(Int.self, forKey: .cacheReadTokens)) ?? 0
        timing = (try? c.decode(GenerationTimingTotals.self, forKey: .timing)) ?? .none
    }

    /// A line without timings encodes exactly as before the counters existed.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(inputTokens, forKey: .inputTokens)
        try c.encode(outputTokens, forKey: .outputTokens)
        try c.encode(cacheReadTokens, forKey: .cacheReadTokens)
        if timing != .none {
            try c.encode(timing, forKey: .timing)
        }
    }

    /// Fresh (uncached) input: the folded total minus cache reads.
    var freshInputTokens: Int { inputTokens - cacheReadTokens }

    /// Adds another count of the same model: another day, or a reload.
    mutating func merge(_ other: ModelTokenRecord) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        cacheReadTokens += other.cacheReadTokens
        timing.add(totals: other.timing)
    }
}

/// One model's usage over a period, over every vendor entry that served it. The
/// Statistics tab shows one row per model name: the day files keep the entries
/// apart, and a row names them when more than one served its model.
struct ModelStatsRow: Identifiable, Equatable, Sendable {
    /// The model's name as the serving vendor reports it; local models read `local/…`.
    let model: String
    /// The vendor entries that served the model in the period, by ID.
    let vendorIDs: [UUID]
    /// The sum of their lines.
    let record: ModelTokenRecord

    var id: String { model }
}

/// Daily token usage snapshot persisted to disk.
/// Key: vendor ID string -> [model ID string -> record]
struct DailyTokenSnapshot: Codable, Sendable {
    /// Calendar date string in ISO 8601 format, e.g. "2026-03-06".
    var date: String
    /// Outer key: vendor UUID string. Inner key: model ID string.
    var usageByVendorAndModel: [String: [String: ModelTokenRecord]]
    /// Token usage keyed by source model name (the model the client requested before mapping).
    /// Only populated for mapped routes; passthrough routes do not contribute here.
    var sourceModelUsage: [String: ModelTokenRecord]

    init(
        date: String,
        usageByVendorAndModel: [String: [String: ModelTokenRecord]] = [:],
        sourceModelUsage: [String: ModelTokenRecord] = [:]
    ) {
        self.date = date
        self.usageByVendorAndModel = usageByVendorAndModel
        self.sourceModelUsage = sourceModelUsage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        usageByVendorAndModel = try container.decode([String: [String: ModelTokenRecord]].self, forKey: .usageByVendorAndModel)
        sourceModelUsage = (try? container.decode([String: ModelTokenRecord].self, forKey: .sourceModelUsage)) ?? [:]
    }
}

/// The days the Statistics tab sums.
enum StatisticsPeriod: String, CaseIterable, Identifiable, Sendable {
    case today
    case sevenDays
    case ninetyDays

    var id: String { rawValue }

    /// The switch's label.
    var title: String {
        switch self {
        case .today: return "Today"
        case .sevenDays: return "7 days"
        case .ninetyDays: return "90 days"
        }
    }

    /// The days the window holds, today included.
    var dayCount: Int {
        switch self {
        case .today: return 1
        case .sevenDays: return 7
        case .ninetyDays: return 90
        }
    }

    /// For a sentence: "today", "in the last 7 days".
    var description: String {
        switch self {
        case .today: return "today"
        case .sevenDays: return "in the last 7 days"
        case .ninetyDays: return "in the last 90 days"
        }
    }
}

/// In-memory accumulator for token stats. Managed by TokenStatsStore.
struct TokenStats: Sendable {
    /// Outer key: vendor UUID. Inner key: model ID (target model for mapped routes).
    private(set) var records: [UUID: [String: ModelTokenRecord]] = [:]
    /// Token usage keyed by source model name (pre-mapping). Only mapped routes contribute.
    private(set) var sourceModelRecords: [String: ModelTokenRecord] = [:]

    mutating func add(vendorID: UUID, modelID: String, input: Int, output: Int, cacheRead: Int = 0, sourceModel: String? = nil) {
        records[vendorID, default: [:]][modelID, default: ModelTokenRecord()].inputTokens += input
        records[vendorID, default: [:]][modelID, default: ModelTokenRecord()].outputTokens += output
        records[vendorID, default: [:]][modelID, default: ModelTokenRecord()].cacheReadTokens += cacheRead
        if let sourceModel {
            sourceModelRecords[sourceModel, default: ModelTokenRecord()].inputTokens += input
            sourceModelRecords[sourceModel, default: ModelTokenRecord()].outputTokens += output
            sourceModelRecords[sourceModel, default: ModelTokenRecord()].cacheReadTokens += cacheRead
        }
    }

    /// The figures of one timed generation request, on the line of the vendor and
    /// the model that served it.
    mutating func addTiming(_ timing: GenerationTimingTotals, vendorID: UUID, modelID: String) {
        records[vendorID, default: [:]][modelID, default: ModelTokenRecord()].timing.add(totals: timing)
    }

    /// Restore source model records from a persisted snapshot (no vendor dependency).
    mutating func restoreSourceModelRecords(_ records: [String: ModelTokenRecord]) {
        for (model, record) in records {
            sourceModelRecords[model, default: ModelTokenRecord()].merge(record)
        }
    }

    /// Adds other days, or the live day, to this one.
    mutating func merge(_ other: TokenStats) {
        for (vendorID, models) in other.records {
            for (model, record) in models {
                records[vendorID, default: [:]][model, default: ModelTokenRecord()].merge(record)
            }
        }
        restoreSourceModelRecords(other.sourceModelRecords)
    }

    /// One row per model name: the entries that served it, and the sum of their lines.
    func rowsByModel() -> [ModelStatsRow] {
        var vendors: [String: Set<UUID>] = [:]
        var merged: [String: ModelTokenRecord] = [:]
        for (vendorID, models) in records {
            for (model, record) in models {
                vendors[model, default: []].insert(vendorID)
                merged[model, default: ModelTokenRecord()].merge(record)
            }
        }
        return merged.keys.sorted().map { model in
            ModelStatsRow(
                model: model,
                vendorIDs: vendors[model, default: []].sorted { $0.uuidString < $1.uuidString },
                record: merged[model, default: ModelTokenRecord()])
        }
    }

    /// The lines by vendor entry and model, sorted by vendor then model.
    func linesByVendor() -> [(vendorID: UUID, model: String, record: ModelTokenRecord)] {
        records.sorted { $0.key.uuidString < $1.key.uuidString }.flatMap { (vendorID, modelMap) in
            modelMap.sorted { $0.key < $1.key }.map { (model, record) in
                (vendorID: vendorID, model: model, record: record)
            }
        }
    }

    func totalInputTokens() -> Int {
        records.values.flatMap(\.values).map(\.inputTokens).reduce(0, +)
    }

    func totalOutputTokens() -> Int {
        records.values.flatMap(\.values).map(\.outputTokens).reduce(0, +)
    }

    func totalCacheReadTokens() -> Int {
        records.values.flatMap(\.values).map(\.cacheReadTokens).reduce(0, +)
    }
}
