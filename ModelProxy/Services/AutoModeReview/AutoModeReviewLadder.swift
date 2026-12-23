import Foundation

/// The judge ladder (spec §4.3, §4.9; readings 1, 9, 10 and 11): the rungs of one review, cheapest
/// first, each asked inside the time budget. It builds requests and reads answers; what it is given
/// stays in memory, and nothing here logs or stores it.

/// Where a rung's route comes from.
nonisolated enum ReviewRungSource: Equatable, Sendable {
    case conversationLocal
    case fastTier
    case strongTier
    case fixed
}

/// What one rung answered.
nonisolated struct ReviewJudgeReply: Equatable, Sendable {
    var text: String
    var inputTokens: Int?
    var outputTokens: Int?
    var answeredModel: String?
}

/// A rung that could not answer, with the class the client will read.
nonisolated enum ReviewRungFailure: Error, Equatable, Sendable {
    case failed(ReviewFailureClass)
}

/// One judge route. `judge` sends the request; `deadline` is relative, counted from the call. A rung
/// that cannot answer throws `ReviewRungFailure` with the failure's class: `.judgeTimeout` once its
/// deadline has passed. Any other error is recorded as `judgeError`.
nonisolated protocol ReviewJudgeRung: Sendable {
    var source: ReviewRungSource { get }
    var model: String { get }                // the alias the rung sends
    var disableThinking: Bool { get }
    func judge(_ request: ReviewJudgeRequest, deadline: Duration) async throws -> ReviewJudgeReply
}

/// The time the ladder runs against: the proxy passes a real clock, the tests a scripted one. Every
/// implementation's `sleep` returns at once when its task is cancelled: the ladder relies on it.
nonisolated protocol ReviewClock: Sendable {
    func now() -> ContinuousClock.Instant
    func sleep(for duration: Duration) async
}

nonisolated struct AutoModeReviewLadder: Sendable {
    var policy: ReviewSecondLookPolicy
    var budget: Duration
    var clock: any ReviewClock

    /// Runs the rungs over the turn's actions and reports what every id ended with.
    func review(_ input: ReviewPacketInput, rungs: [any ReviewJudgeRung]) async -> ReviewOutcome {
        let ids = input.actions.map(\.id)
        var pending = ids                                   // the ids still waiting
        var held: [String: ReviewCallVerdict] = [:]         // the last decision an id received
        var failures: [String: ReviewFailureClass] = [:]    // id → class, while the id holds no decision
        var secondLooks = 0
        var rungsUsed = 0
        let builder = ReviewPacketBuilder()
        let deadline = clock.now().advanced(by: budget)

        ladder: for rung in rungs where !pending.isEmpty {
            let remaining = deadline - clock.now()
            if remaining <= .zero || Task.isCancelled {
                // The budget ended before this rung, or the review was cancelled (reading 9).
                Self.markUndecided(pending, held: held, failures: &failures, as: .judgeTimeout)
                break ladder
            }
            // Calls that hold an earlier decision get a second look; the others a first.
            let prior = pending.compactMap { held[$0] }
            let look: ReviewLook = prior.isEmpty ? .first : .second(prior: prior)
            if case .second = look {
                secondLooks = 1
            }
            // A second look carries only the calls it judges (spec §4.3): the allowed ones stay out, so
            // the larger window is theirs alone.
            var judged = input
            if case .second = look {
                judged.actions = input.actions.filter { pending.contains($0.id) }
            }
            let packet = builder.build(judged, look: look)
            let request = ReviewPrompt.request(
                model: rung.model, packet: packet, disableThinking: rung.disableThinking)
            rungsUsed += 1

            switch await Self.withinBudget(rung, request: request, remaining: remaining, clock: clock) {
            case .unanswered:
                // The budget ended while this rung ran. A denial stands and a doubt is flagged "could not
                // decide" (the encoder writes that sentence); a call with no decision is `judge_timeout`.
                Self.markUndecided(pending, held: held, failures: &failures, as: .judgeTimeout)
                break ladder
            case .failed(let failure):
                // These calls go to the next rung, whatever the policy; alone, the class stays on them.
                if case .failed(let failureClass) = failure {
                    Self.markUndecided(pending, held: held, failures: &failures, as: failureClass)
                }
            case .replied(let reply):
                switch ReviewAnswerParser.parse(reply.text, expectedIDs: pending) {
                case .unreadable:
                    // Reading 1: no call is allowed on that answer, and none of them is a doubt.
                    Self.markUndecided(pending, held: held, failures: &failures, as: .judgeUnreadable)
                case .verdicts(let verdicts):
                    for verdict in verdicts {
                        held[verdict.id] = verdict
                        failures.removeValue(forKey: verdict.id)
                    }
                    // An allow is final; what the policy escalates goes on to the next rung.
                    pending = verdicts.filter { escalates($0) }.map(\.id)
                }
            }
        }

        var verdicts: [ReviewCallVerdict] = []
        for id in ids {
            if let verdict = held[id], !verdicts.contains(where: { $0.id == id }) {
                verdicts.append(verdict)
            }
        }
        return ReviewOutcome(
            actionIDs: ids,
            verdicts: verdicts,
            failures: failures,
            secondLooks: secondLooks,
            rungsUsed: rungsUsed,
            resolved: !rungs.isEmpty)      // no rung at all: the encoder refuses every call
    }
}

nonisolated extension AutoModeReviewLadder {

    /// Whether the policy sends a decision on to the next rung. An allow is never escalated.
    private func escalates(_ verdict: ReviewCallVerdict) -> Bool {
        switch (policy, verdict.decision) {
        case (_, .allow): return false
        case (.never, _): return false
        case (.doubt, .deny): return false
        case (.doubtAndBlock, .deny), (.doubtAndBlock, .unsure), (.doubt, .unsure): return true
        }
    }

    /// Gives every listed id that holds no decision the failure class; an id that holds a decision
    /// keeps it.
    private static func markUndecided(_ ids: [String],
                                      held: [String: ReviewCallVerdict],
                                      failures: inout [String: ReviewFailureClass],
                                      as failureClass: ReviewFailureClass) {
        for id in ids where held[id] == nil {
            failures[id] = failureClass
        }
    }

    /// Asks one rung and waits no longer than the clock allows: the rung's answer and the clock's sleep
    /// are raced, and the first to end wins. The rung runs in a task of its own, outside the group that
    /// races, so a rung that ignores both its deadline and its cancellation cannot keep the ladder
    /// waiting: on a timeout its task is cancelled and left to end by itself.
    private static func withinBudget(_ rung: any ReviewJudgeRung,
                                     request: ReviewJudgeRequest,
                                     remaining: Duration,
                                     clock: any ReviewClock) async -> RungResult {
        let (answers, answer) = AsyncStream<RungResult>.makeStream(
            of: RungResult.self, bufferingPolicy: .unbounded)
        let worker = Task {
            do {
                answer.yield(.replied(try await rung.judge(request, deadline: remaining)))
            } catch let failure as ReviewRungFailure {
                answer.yield(.failed(failure))
            } catch {
                answer.yield(.failed(.failed(.judgeError)))
            }
            answer.finish()
        }
        return await withTaskGroup(of: RungResult.self) { group in
            group.addTask {
                for await result in answers {
                    return result
                }
                return .unanswered            // cancelled: the clock won, or the review was cancelled
            }
            group.addTask {
                await clock.sleep(for: remaining)
                return .unanswered
            }
            let first = await group.next() ?? .unanswered
            group.cancelAll()
            if case .unanswered = first {
                worker.cancel()
            }
            return first
        }
    }
}

/// What one rung came back with inside the budget.
private nonisolated enum RungResult: Sendable {
    case replied(ReviewJudgeReply)
    case failed(ReviewRungFailure)
    case unanswered              // the clock ran out, or the review was cancelled
}

/// Which rungs a review has (spec §4.3).
nonisolated enum ReviewLadderResolution {

    /// An alias as the router resolved it: the route it takes and the model it asks.
    nonisolated struct AliasRoute: Equatable, Sendable {
        var alias: String
        var baseURL: String
        var targetModel: String
    }

    /// The rung sources, cheapest first. In `automatic` mode: the conversation's own route when it is
    /// local, then the fast tier, then the strong tier; a nil route drops its rung; two rungs with the
    /// same base URL and target model are one, and the first stays; a route with no base URL or no model
    /// is no usable route. In `fixed` mode: the one rung when an alias names it (`fixedAlias` when the
    /// caller passes one that is not blank, else the mode's own alias), else none.
    static func rungs(mode: ReviewJudgeMode,
                      conversation: AliasRoute?,     // nil unless the conversation's own route is local
                      fast: AliasRoute?,             // nil when the fast-tier alias resolves to no usable route
                      strong: AliasRoute?,
                      fixedAlias: String?) -> [ReviewRungSource] {
        switch mode {
        case .fixed(let modelAlias):
            // The caller's alias when it names one, else the mode's own: a blank override is nothing.
            let alias = [fixedAlias, modelAlias].compactMap { $0 }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            return alias == nil ? [] : [.fixed]
        case .automatic:
            var sources: [ReviewRungSource] = []
            var routes: [AliasRoute] = []
            let candidates: [(AliasRoute?, ReviewRungSource)] = [
                (conversation, .conversationLocal), (fast, .fastTier), (strong, .strongTier),
            ]
            for (route, source) in candidates {
                // No route, or one with no base URL or no model, is no usable route.
                guard let route, !route.baseURL.isEmpty, !route.targetModel.isEmpty else { continue }
                let merged = routes.contains { $0.baseURL == route.baseURL && $0.targetModel == route.targetModel }
                if merged { continue }
                routes.append(route)
                sources.append(source)
            }
            return sources
        }
    }
}
