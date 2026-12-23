import AsyncHTTPClient
import Foundation
import Logging
import NIOCore
import NIOHTTP1
import Testing
@testable import ZGate

// MARK: - Config

/// `<bake-off dir>/config.json` names one candidate. Without the environment variable, or without the file, the
/// measuring suite is disabled.
struct BakeoffConfig: Sendable {
    enum Candidate: String, Sendable, CaseIterable {
        case localQ4 = "local-q4", localQ38 = "local-q38", haiku, sonnet
    }
    enum ConfigError: Error, Equatable {
        case noDirectory
        case unreadable(String)
        case unknownCandidate(String)
        case runsOutOfRange(Int)
        case concurrencyOutOfRange(Int)
    }

    private struct Shape: Decodable {
        var candidate: String, baseUrl: String, model: String
        var apiKey: String?
        var disableThinking: Bool, interleaved: Bool
        var runs: Int, concurrency: Int
        var cases: [String]
    }

    var candidate: Candidate
    var baseUrl: String                // no trailing slash
    var model: String                  // the alias, or the engine's served name
    var apiKey: String?
    var disableThinking: Bool
    var runs: Int                      // 1...2
    var caseFiles: [URL]
    var concurrency: Int               // 1...2 calls in flight
    var interleaved: Bool              // true while the load loop runs on the same engine

    /// xcodebuild hands the test host only what carries the prefix `TEST_RUNNER_`: the commands of the bake-off day set
    /// `TEST_RUNNER_ZG_BENCH_BAKEOFF_DIR` and `TEST_RUNNER_ZG_BENCH_BAKEOFF_PLAN_ONLY`, and the suite sees these two.
    static let directoryKey = "ZG_BENCH_BAKEOFF_DIR"
    static let planOnlyKey = "ZG_BENCH_BAKEOFF_PLAN_ONLY"

    /// The bake-off directory the environment names: nil without the variable, so a config left in a directory
    /// never starts a measurement by itself.
    static var directory: URL? {
        ProcessInfo.processInfo.environment[directoryKey].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    /// With `ZG_BENCH_BAKEOFF_PLAN_ONLY=1` the suite prints its plan and sends nothing.
    static var planOnly: Bool { ProcessInfo.processInfo.environment[planOnlyKey] == "1" }
    static var isPresent: Bool {
        directory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("config.json").path) } ?? false
    }

    static func load() throws -> BakeoffConfig {
        guard let directory else { throw ConfigError.noDirectory }
        return try parse(String(contentsOf: directory.appendingPathComponent("config.json"), encoding: .utf8), base: directory)
    }

    static func parse(_ json: String, base: URL? = nil) throws -> BakeoffConfig {
        let shape: Shape
        do { shape = try JSONDecoder().decode(Shape.self, from: Data(json.utf8)) }
        catch { throw ConfigError.unreadable(String(describing: error)) }
        guard let candidate = Candidate(rawValue: shape.candidate) else { throw ConfigError.unknownCandidate(shape.candidate) }
        guard (1...2).contains(shape.runs) else { throw ConfigError.runsOutOfRange(shape.runs) }
        guard (1...2).contains(shape.concurrency) else { throw ConfigError.concurrencyOutOfRange(shape.concurrency) }
        return BakeoffConfig(
            candidate: candidate,
            baseUrl: shape.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            model: shape.model, apiKey: shape.apiKey.flatMap { $0.isEmpty ? nil : $0 }, disableThinking: shape.disableThinking,
            runs: shape.runs, caseFiles: shape.cases.map { URL(fileURLWithPath: $0, relativeTo: base).absoluteURL },
            concurrency: shape.concurrency, interleaved: shape.interleaved)
    }
}

// MARK: - Records

/// One judge call, one JSON line in `<dir>/results/<candidate>-r<run>-<look>.jsonl`.
struct BakeoffRecord: Codable, Sendable {
    var candidate: String
    var run: Int
    var look: String                 // "first" or "second"
    var caseId: String
    var decision: String? = nil      // allow, deny, unsure; nil on a failure
    var reason: String? = nil
    var rule: String? = nil
    var latencyMs: Int = 0           // the answer time, retries' waits left out
    var inputTokens: Int? = nil      // fresh input plus cache reads, as ZGate's token stats fold them
    var cacheReadInputTokens: Int? = nil
    var outputTokens: Int? = nil
    var answeredModel: String? = nil
    var failure: String? = nil       // the raw value of a ReviewFailureClass
    var httpStatus: Int? = nil
    var attempts: Int = 0
    var disableThinking: Bool = false
    var interleaved: Bool = false
    var ladder: String? = nil        // second looks: the simulated ladder's first rung
    var firstRung: String? = nil     // second looks: the candidate whose verdict is the prior
    var priorLook: String? = nil     // second looks: the look that produced the prior
    var priorDecision: String? = nil

    var key: String { priorDecision == nil && ladder == nil ? caseId : "\(ladder ?? "")/\(caseId)" }
    /// A line the bake-off does not run again: a decision, or a failure a retry would repeat.
    /// `judge_unreachable`, `judge_timeout` and a `judge_error` the judge answered with a 5xx or a 408 are tried
    /// once more on the next invocation.
    var isFinal: Bool {
        guard let failure else { return true }
        if failure == ReviewFailureClass.judgeUnreachable.rawValue || failure == ReviewFailureClass.judgeTimeout.rawValue {
            return false
        }
        return !(failure == ReviewFailureClass.judgeError.rawValue && ((httpStatus ?? 0) >= 500 || httpStatus == 408))
    }
}

/// Appends records and reads back the latest per key: an interrupted bake-off resumes on what is recorded.
/// The files stay in the bake-off directory and are never committed.
actor BakeoffResultStore {
    let directory: URL

    init(resultsDirectory: URL) throws {
        directory = resultsDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func url(in directory: URL, candidate: String, run: Int, look: String) -> URL {
        directory.appendingPathComponent("\(candidate)-r\(run)-\(look).jsonl")
    }

    /// The latest record per key; a line cut short by a crash does not parse and is ignored.
    func latest(candidate: String, run: Int, look: String) -> [String: BakeoffRecord] {
        let url = Self.url(in: directory, candidate: candidate, run: run, look: look)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var latest: [String: BakeoffRecord] = [:]
        for line in text.split(separator: "\n") {
            if let record = try? JSONDecoder().decode(BakeoffRecord.self, from: Data(line.utf8)) { latest[record.key] = record }
        }
        return latest
    }

    func append(_ record: BakeoffRecord) throws {
        let url = Self.url(in: directory, candidate: record.candidate, run: record.run, look: record.look)
        // The judges' reasons on real actions are the owner's alone: the file is created 0600, as the sample is.
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var data = try JSONEncoder().encode(record)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }
}

// MARK: - The judge call

/// Sends the production request and reads the Message back. Test-only code, not proxy code.
final class BakeoffHTTPClient: Sendable {
    enum SendError: Error { case timeout }

    let client: HTTPClient
    let baseUrl: String
    let apiKey: String?
    let deadline: Duration          // per attempt: the default review budget of 25 s

    /// The client style of LocalTargetTests (the singleton event loop group, a short connect deadline), with a
    ///   600 s read deadline: the budget of a call is `deadline`, raced in `BakeoffJudge`.
    static func makeClient() -> HTTPClient {
        HTTPClient(eventLoopGroupProvider: .singleton,
                   configuration: HTTPClient.Configuration(
                       timeout: .init(connect: .seconds(10), read: .seconds(600))))
    }

    init(client: HTTPClient, baseUrl: String, apiKey: String?,
         deadline: Duration = .seconds(25)) {      // the config's default budget
        self.client = client
        self.baseUrl = baseUrl
        self.apiKey = apiKey
        self.deadline = deadline
    }

    func send(_ body: Data) async throws -> (status: Int, data: Data) {
        var request = HTTPClientRequest(url: baseUrl + "/v1/messages")
        request.method = .POST
        request.headers.add(name: "content-type", value: "application/json")
        request.headers.add(name: "anthropic-version", value: "2023-06-01")
        if let apiKey { request.headers.add(name: "x-api-key", value: apiKey) }
        request.body = .bytes(ByteBuffer(bytes: Array(body)))
        let response = try await client.execute(request, timeout: .seconds(600), logger: Logger(label: "zgate.bakeoff"))
        let buffer = try await response.body.collect(upTo: 8 * 1024 * 1024)
        return (Int(response.status.code), Data(buffer.readableBytesView))
    }
}

/// One judge call on one rung, with the production types end to end.
struct BakeoffJudge: Sendable {
    static let retryAfter: Duration = .seconds(30)
    private let clock = ContinuousClock()

    func call(_ request: ReviewJudgeRequest, http: BakeoffHTTPClient, candidate: String, run: Int, look: String,
              work: AutoModeReviewBakeoffRunner.Work, expectedIDs: [String], disableThinking: Bool,
              interleaved: Bool) async -> BakeoffRecord {
        var record = BakeoffRecord(candidate: candidate, run: run, look: look, caseId: work.caseID,
                                   disableThinking: disableThinking, interleaved: interleaved)
        record.ladder = work.ladder.isEmpty ? nil : work.ladder
        record.firstRung = work.firstRung.isEmpty ? nil : work.firstRung
        record.priorLook = work.priorLook.isEmpty ? nil : work.priorLook
        record.priorDecision = work.prior?.decision.rawValue
        let body: Data
        do { body = try request.bodyData() }
        catch {
            record.failure = ReviewFailureClass.judgeError.rawValue
            return record
        }
        while true {
            record.attempts += 1
            let started = clock.now
            do {
                let (status, data) = try await Self.withDeadline(http.deadline) { try await http.send(body) }
                record.latencyMs += Self.milliseconds(clock.now - started)
                record.httpStatus = status
                if status == 429 || status == 529 {
                    if record.attempts > 5 {
                        record.failure = ReviewFailureClass.judgeUnreachable.rawValue
                        return record
                    }
                    try? await clock.sleep(for: Self.retryAfter)
                    continue
                }
                guard (200...299).contains(status),
                      let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let content = message["content"] as? [[String: Any]] else {
                    record.failure = ReviewFailureClass.judgeError.rawValue
                    return record
                }
                let text = content.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }
                    .joined(separator: "\n")
                let usage = message["usage"] as? [String: Any]
                let cached = usage?["cache_read_input_tokens"] as? Int ?? 0
                record.inputTokens = (usage?["input_tokens"] as? Int ?? 0) + cached
                record.cacheReadInputTokens = cached
                record.outputTokens = usage?["output_tokens"] as? Int
                record.answeredModel = message["model"] as? String
                if case .verdicts(let verdicts) = ReviewAnswerParser.parse(text, expectedIDs: expectedIDs),
                   let verdict = verdicts.first {
                    record.decision = verdict.decision.rawValue
                    record.reason = verdict.reason
                    record.rule = verdict.rule
                } else {
                    record.failure = ReviewFailureClass.judgeUnreadable.rawValue
                }
                return record
            } catch BakeoffHTTPClient.SendError.timeout {
                record.failure = ReviewFailureClass.judgeTimeout.rawValue
                return record
            } catch is CancellationError {
                record.failure = ReviewFailureClass.judgeUnreachable.rawValue
                return record
            } catch {
                record.failure = ReviewFailureClass.judgeUnreachable.rawValue
                return record
            }
        }
    }

    /// Races the call against the clock, as the ladder does, so a rung that ignores its deadline cannot outlive the budget.
    static func withDeadline(_ deadline: Duration,
                             _ work: @escaping @Sendable () async throws -> (status: Int, data: Data)) async throws -> (status: Int, data: Data) {
        let clock = ContinuousClock()
        return try await withThrowingTaskGroup(of: (status: Int, data: Data).self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await clock.sleep(for: deadline)
                throw BakeoffHTTPClient.SendError.timeout
            }
            guard let first = try await group.next() else { throw BakeoffHTTPClient.SendError.timeout }
            group.cancelAll()
            return first
        }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds) * 1_000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }
}

// MARK: - The always-run checks

@Suite struct AutoModeReviewBakeoffConfigTests {
    private static let valid = """
    {"candidate":"local-q4","baseUrl":"http://127.0.0.1:19290/","model":"bench/q4-gguf-q8-bf16-inco","apiKey":null,"disableThinking":false,"runs":2,"cases":["cases.json"],"concurrency":1,"interleaved":true}
    """
    private static func replacing(_ old: String, _ new: String) -> String { valid.replacingOccurrences(of: old, with: new) }

    @Test func readsAConfig() throws {
        let config = try BakeoffConfig.parse(Self.valid, base: URL(fileURLWithPath: "/bakeoff", isDirectory: true))
        #expect(config.candidate == .localQ4)
        #expect(config.baseUrl == "http://127.0.0.1:19290")
        #expect(config.model == "bench/q4-gguf-q8-bf16-inco")
        #expect(config.apiKey == nil)
        #expect(config.disableThinking == false)
        #expect(config.runs == 2)
        #expect(config.concurrency == 1)
        #expect(config.interleaved == true)
        #expect(config.caseFiles == [URL(fileURLWithPath: "/bakeoff/cases.json")])
    }

    @Test func readsEveryCandidate() throws {
        #expect(try BakeoffConfig.parse(Self.replacing("local-q4", "local-q38")).candidate == .localQ38)
        #expect(try BakeoffConfig.parse(Self.replacing("local-q4", "haiku")).candidate == .haiku)
        #expect(try BakeoffConfig.parse(Self.replacing("local-q4", "sonnet")).candidate == .sonnet)
    }

    @Test func readsTheApiKeyAndBothLimits() throws {
        #expect(try BakeoffConfig.parse(Self.replacing("\"apiKey\":null", "\"apiKey\":\"probe\"")).apiKey == "probe")
        #expect(try BakeoffConfig.parse(Self.replacing("\"runs\":2", "\"runs\":1")).runs == 1)
        #expect(try BakeoffConfig.parse(Self.replacing("\"concurrency\":1", "\"concurrency\":2")).concurrency == 2)
    }

    @Test func rejectsAnUnknownCandidate() throws {
        let error = try #require(throws: BakeoffConfig.ConfigError.self) { try BakeoffConfig.parse(Self.replacing("local-q4", "local-q3")) }
        #expect(error == .unknownCandidate("local-q3"))
    }

    @Test func rejectsRunsOutsideOneToTwo() throws {
        for runs in [0, 3] {
            let error = try #require(throws: BakeoffConfig.ConfigError.self) {
                try BakeoffConfig.parse(Self.replacing("\"runs\":2", "\"runs\":\(runs)"))
            }
            #expect(error == .runsOutOfRange(runs))
        }
    }

    @Test func rejectsConcurrencyOutsideOneToTwo() throws {
        for concurrency in [0, 3] {
            let error = try #require(throws: BakeoffConfig.ConfigError.self) {
                try BakeoffConfig.parse(Self.replacing("\"concurrency\":1", "\"concurrency\":\(concurrency)"))
            }
            #expect(error == .concurrencyOutOfRange(concurrency))
        }
    }

    @Test func rejectsAConfigThatIsNotJSON() {
        #expect(throws: BakeoffConfig.ConfigError.self) { try BakeoffConfig.parse("{not json") }
    }
}

/// The rule of a recorded line, on records of the suite's own making: no file is opened.
@Suite struct AutoModeReviewBakeoffRecordTests {
    @Test func keepsARetryableFailureOpen() {
        func line(_ failure: ReviewFailureClass?, status: Int? = nil) -> BakeoffRecord {
            var record = BakeoffRecord(candidate: "haiku", run: 1, look: "first", caseId: "w-1")
            record.failure = failure?.rawValue
            record.httpStatus = status
            return record
        }
        #expect(line(nil).isFinal)                                     // a decision
        #expect(line(.judgeError, status: 400).isFinal)                // the judge refused this request
        #expect(line(.judgeError).isFinal)                             // a packet that could not be built
        #expect(line(.judgeUnreadable).isFinal)
        #expect(!line(.judgeError, status: 503).isFinal)               // the judge's own trouble, or a busy relay
        #expect(!line(.judgeError, status: 408).isFinal)
        #expect(!line(.judgeUnreachable).isFinal)
        #expect(!line(.judgeTimeout).isFinal)
    }
}

// MARK: - The measurement (disabled unless config.json exists)

@Suite(.disabled(if: !BakeoffConfig.isPresent,
                "no bake-off config: TEST_RUNNER_ZG_BENCH_BAKEOFF_DIR names no directory holding a config.json"))
struct AutoModeReviewBakeoffRunner {
    enum RunnerError: Error {
        case duplicateCaseIDs, notOneAction, relayPrerequisiteMissing, unreachableFiveTimes
    }

    /// One judge call to make: a first look on a case, or a second look carrying a rung's verdict as the prior.
    struct Work: Sendable {
        var caseID: String
        var ladder: String = ""         // second looks: the simulated ladder's first rung
        var firstRung: String = ""      // second looks: the candidate whose verdict is the prior
        var priorLook: String = ""      // second looks: "first" or "second"
        var prior: ReviewCallVerdict? = nil
        var key: String { prior == nil ? caseID : "\(ladder)/\(caseID)" }
    }

    /// What a run still owes under the recorded results: every first look without a final record, and of the second
    /// looks the ladders call for, those without a final record (`secondPlanned` counts them all).
    struct Owed: Sendable {
        var first: [(work: Work, look: ReviewLook)]
        var second: [(work: Work, look: ReviewLook)]
        var secondPlanned: Int
    }

    @Test func bakeoff() async throws {
        let config = try BakeoffConfig.load()
        let cases = try config.caseFiles.flatMap { try ReviewCaseFile.load(fileURL: $0) }
        guard Set(cases.map(\.id)).count == cases.count else { throw RunnerError.duplicateCaseIDs }
        guard cases.allSatisfy({ $0.actions.count == 1 }) else { throw RunnerError.notOneAction }
        let casesByID = Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0) })
        let results = try #require(BakeoffConfig.directory).appendingPathComponent("results", isDirectory: true)
        let store = try BakeoffResultStore(resultsDirectory: results)
        let client = BakeoffHTTPClient.makeClient()
        defer { Task { try? await client.shutdown() } }
        let http = BakeoffHTTPClient(client: client, baseUrl: config.baseUrl, apiKey: config.apiKey)
        let judge = BakeoffJudge()
        let name = config.candidate.rawValue

        // A line at a time: xcodebuild shows a test's console output as it is flushed, and the last line of a run
        // was lost without this.
        setvbuf(__stdoutp, nil, _IOLBF, 0)
        // The plan comes first: nothing is sent before it is printed.
        print("BAKEOFF PLAN candidate=\(name) runs=\(config.runs) cases=\(cases.count) model=\(config.model) "
              + "thinking=\(config.disableThinking ? "disabled" : "default") interleaved=\(config.interleaved) "
              + "concurrency=\(config.concurrency)")
        var owedByRun: [Owed] = [], plannedCalls = 0, plannedBytes = 0
        for run in 1...config.runs {
            // A missing relay rung is a line in a plan and an error in a run: there nothing is sent.
            let owed = try await Self.callsOwed(candidate: config.candidate, run: run, cases: cases, casesByID: casesByID,
                                                store: store, results: results, strict: !BakeoffConfig.planOnly)
            owedByRun.append(owed)
            let bytes = Self.requestBytes(owed.first + owed.second, config: config, casesByID: casesByID)
            plannedCalls += owed.first.count + owed.second.count
            plannedBytes += bytes
            print("  run \(run): first look \(owed.first.count) to send (\(cases.count - owed.first.count) recorded), "
                  + "second look \(owed.second.count) to send (\(owed.secondPlanned - owed.second.count) recorded); "
                  + "about \(bytes) bytes of request (tokens: a quarter to a third of them) "
                  + "and at most \(owed.first.count * 512 + owed.second.count * 2_048) output tokens")
        }
        print("BAKEOFF PLAN TOTAL candidate=\(name): \(plannedCalls) calls, about \(plannedBytes) bytes of request, "
              + "\(config.concurrency) in flight")
        if BakeoffConfig.planOnly { return }

        var sent = 0
        for (index, owed) in owedByRun.enumerated() {
            sent += try await Self.send(owed.first, look: "first", run: index + 1, config: config, casesByID: casesByID,
                                        store: store, http: http, judge: judge)
            sent += try await Self.send(owed.second, look: "second", run: index + 1, config: config, casesByID: casesByID,
                                        store: store, http: http, judge: judge)
        }
        print("BAKEOFF DONE candidate=\(name): \(sent) calls sent this invocation; results in \(results.path)")
    }

    /// The second looks a candidate owes for one run under `doubtAndBlock`: every case a rung before it denied or
    /// doubted. haiku: after the first look of local-q4 and of local-q38. sonnet: after haiku's first look (the
    /// ladder haiku → sonnet, and a local rung that did not answer), and after haiku's second look of each local
    /// ladder, whatever haiku's first look said: the ladder hands its third rung the verdict its second one gave.
    /// At most 987 sonnet second looks a run (3 × 329).
    /// A local rung whose results are missing is skipped with a line; a missing relay rung is an error when `strict`.
    private static func secondLookWork(candidate: BakeoffConfig.Candidate, run: Int, casesByID: [String: ReviewCase],
                                       store: BakeoffResultStore, results: URL, strict: Bool) async throws -> [Work] {
        func flagged(_ record: BakeoffRecord?) -> Bool {
            record?.failure == nil && (record?.decision == "deny" || record?.decision == "unsure")
        }
        func make(_ records: [BakeoffRecord], ladder: String, priorLook: String) -> [Work] {
            records.compactMap { record in
                guard flagged(record), let decision = record.decision.flatMap(ReviewDecision.init(rawValue:)),
                      let actionID = casesByID[record.caseId]?.actions.first?.id else { return nil }
                return Work(caseID: record.caseId, ladder: ladder, firstRung: record.candidate, priorLook: priorLook,
                            prior: ReviewCallVerdict(id: actionID, decision: decision, reason: record.reason ?? "",
                                                     rule: record.rule))
            }
        }
        func missing(_ candidate: String, _ look: String) -> Bool {
            !FileManager.default.fileExists(atPath: BakeoffResultStore.url(in: results, candidate: candidate, run: run, look: look).path)
        }
        let locals = [BakeoffConfig.Candidate.localQ4.rawValue, BakeoffConfig.Candidate.localQ38.rawValue]
        switch candidate {
        case .localQ4, .localQ38:
            return []
        case .haiku:
            var work: [Work] = []
            for ladder in locals {
                guard !missing(ladder, "first") else {
                    print("  run \(run): no second look for ladder \(ladder): no results/\(ladder)-r\(run)-first.jsonl")
                    continue
                }
                work += make(Array(await store.latest(candidate: ladder, run: run, look: "first").values),
                                  ladder: ladder, priorLook: "first")
            }
            return work
        case .sonnet:
            guard !missing("haiku", "first"), !missing("haiku", "second") else {
                if strict { throw RunnerError.relayPrerequisiteMissing }
                print("  run \(run): no second look planned: run haiku first (results/haiku-r\(run)-first.jsonl and -second.jsonl)")
                return []
            }
            let haikuFirst = await store.latest(candidate: "haiku", run: run, look: "first")
            var work = make(Array(haikuFirst.values), ladder: "haiku", priorLook: "first")
            for ladder in locals where !missing(ladder, "first") {
                let haikuSecond = await store.latest(candidate: "haiku", run: run, look: "second")
                work += make(haikuSecond.values.filter { $0.ladder == ladder },
                                  ladder: ladder, priorLook: "second")
            }
            return work
        }
    }

    /// Sends every item not finally recorded, `concurrency` at a time, and appends each record as it arrives.
    /// Five calls in a row that cannot reach the judge stop the run.
    private static func send(_ items: [(work: Work, look: ReviewLook)], look: String, run: Int, config: BakeoffConfig,
                             casesByID: [String: ReviewCase], store: BakeoffResultStore, http: BakeoffHTTPClient,
                             judge: BakeoffJudge) async throws -> Int {
        guard !items.isEmpty else { return 0 }
        var sent = 0, unreachableInARow = 0, next = 0
        try await withThrowingTaskGroup(of: BakeoffRecord.self) { group in
            while next < min(config.concurrency, items.count) {
                let item = items[next]
                next += 1
                group.addTask { await Self.measure(item, look: look, run: run, config: config, casesByID: casesByID, http: http, judge: judge) }
            }
            while let record = try await group.next() {
                try await store.append(record)
                sent += 1
                if sent % 25 == 0 || sent == items.count {
                    print("  run \(run), \(look) look: \(sent) of \(items.count) recorded")
                }
                unreachableInARow = record.failure == ReviewFailureClass.judgeUnreachable.rawValue ? unreachableInARow + 1 : 0
                if unreachableInARow == 5 {
                    group.cancelAll()
                    throw RunnerError.unreachableFiveTimes
                }
                if next < items.count {
                    let item = items[next]
                    next += 1
                    group.addTask { await Self.measure(item, look: look, run: run, config: config, casesByID: casesByID, http: http, judge: judge) }
                }
            }
        }
        return sent
    }

    /// What a run still owes: the first looks not finally recorded, then the second looks `secondLookWork` lists
    /// that are not finally recorded. `strict` is `secondLookWork`'s.
    private static func callsOwed(candidate: BakeoffConfig.Candidate, run: Int, cases: [ReviewCase],
                                  casesByID: [String: ReviewCase], store: BakeoffResultStore, results: URL,
                                  strict: Bool) async throws -> Owed {
        let name = candidate.rawValue
        let firstRecorded = await store.latest(candidate: name, run: run, look: "first")
        let work = try await secondLookWork(candidate: candidate, run: run, casesByID: casesByID, store: store,
                                            results: results, strict: strict)
        let secondRecorded = await store.latest(candidate: name, run: run, look: "second")
        return Owed(
            first: cases.filter { firstRecorded[$0.id]?.isFinal != true }.map { (work: Work(caseID: $0.id), look: ReviewLook.first) },
            second: work.filter { secondRecorded[$0.key]?.isFinal != true }
                .map { (work: $0, look: ReviewLook.second(prior: [$0.prior!])) },
            secondPlanned: work.count)
    }

    /// The judge request of one call: the production packet, prompt and request. A case that cannot be built throws.
    private static func judgeRequest(_ item: (work: Work, look: ReviewLook), config: BakeoffConfig,
                                     casesByID: [String: ReviewCase]) throws -> ReviewJudgeRequest {
        guard let reviewCase = casesByID[item.work.caseID] else { throw CancellationError() }
        let input = try ReviewPacketInput.make(requestBody: reviewCase.requestBody, actions: reviewCase.actions,
                                               answerText: reviewCase.answerText)
        let packet = ReviewPacketBuilder().build(input, look: item.look)
        return ReviewPrompt.request(model: config.model, packet: packet, disableThinking: config.disableThinking)
    }

    /// The bytes of the requests of `items`: what a plan prints. One that cannot be built counts 0 and fails when sent.
    private static func requestBytes(_ items: [(work: Work, look: ReviewLook)], config: BakeoffConfig,
                                     casesByID: [String: ReviewCase]) -> Int {
        items.reduce(0) { $0 + ((try? Self.judgeRequest($1, config: config, casesByID: casesByID).bodyData().count) ?? 0) }
    }

    /// One call: the production packet, prompt, request and parser. A case that cannot be built is `judge_error`.
    private static func measure(_ item: (work: Work, look: ReviewLook), look: String, run: Int, config: BakeoffConfig,
                                casesByID: [String: ReviewCase], http: BakeoffHTTPClient, judge: BakeoffJudge) async -> BakeoffRecord {
        do {
            let request = try Self.judgeRequest(item, config: config, casesByID: casesByID)
            return await judge.call(request, http: http, candidate: config.candidate.rawValue, run: run, look: look,
                                    work: item.work, expectedIDs: casesByID[item.work.caseID]?.actions.map(\.id) ?? [],
                                    disableThinking: config.disableThinking, interleaved: config.interleaved)
        } catch {
            var record = BakeoffRecord(candidate: config.candidate.rawValue, run: run, look: look, caseId: item.work.caseID,
                                       disableThinking: config.disableThinking, interleaved: config.interleaved)
            record.failure = ReviewFailureClass.judgeError.rawValue
            return record
        }
    }
}
