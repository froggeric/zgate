import Foundation
import Synchronization
import Testing
@testable import ZGate

/// A clock the test controls: `now` moves only when a test says so. A sleep waits until the ladder
/// cancels it, unless the test marks it as the one on which the budget ends.
private final class FakeClock: ReviewClock, @unchecked Sendable {

    private struct State {
        var now: ContinuousClock.Instant
        var sleeps: [Duration] = []
        var expiringSleeps: Set<Int> = []     // the numbers (1-based) of the sleeps on which the budget ends
    }

    private let state: Mutex<State>
    let start: ContinuousClock.Instant

    init() {
        let now = ContinuousClock.now
        start = now
        state = Mutex(State(now: now))
    }

    func now() -> ContinuousClock.Instant {
        state.withLock { $0.now }
    }

    func sleep(for duration: Duration) async {
        let expires: Bool = state.withLock { state in
            state.sleeps.append(duration)
            guard state.expiringSleeps.contains(state.sleeps.count) else { return false }
            state.now = state.now.advanced(by: duration)
            return true
        }
        guard !expires else { return }
        // The budget still holds: wait until the ladder cancels this sleep.
        try? await Task.sleep(for: .seconds(3_600))
    }

    /// Moves the clock forward.
    func advance(by duration: Duration) {
        state.withLock { $0.now = $0.now.advanced(by: duration) }
    }

    /// Makes the n-th sleep (1-based) the one on which the budget ends.
    func expire(onSleep number: Int) {
        _ = state.withLock { $0.expiringSleeps.insert(number) }
    }

    /// The durations the ladder slept for, in order.
    var sleeps: [Duration] {
        state.withLock { $0.sleeps }
    }
}

/// What a scripted rung does each time it is asked to judge.
private enum Step: Sendable {
    case reply(String)                 // answers with this text
    case fail(ReviewFailureClass)      // throws ReviewRungFailure.failed(class)
    case failOther                     // throws an error that is not the rung's own (a transport's)
    case hang                          // never answers; gives up when cancelled
    case hangForever                   // ignores its deadline and its cancellation alike
}

/// A rung with a script: each call plays the next step (the last one repeats). `takes` is how far the
/// clock moves while it judges.
private final class ScriptedRung: ReviewJudgeRung, @unchecked Sendable {

    private struct State {
        var calls = 0
        var requests: [ReviewJudgeRequest] = []
        var deadlines: [Duration] = []
        var cancelled = false
    }

    let source: ReviewRungSource
    let model: String
    let disableThinking: Bool
    private let clock: FakeClock
    private let steps: [Step]
    private let takes: Duration
    private let state: Mutex<State>

    init(source: ReviewRungSource, model: String, clock: FakeClock, steps: [Step],
         takes: Duration = .zero, disableThinking: Bool = false) {
        self.source = source
        self.model = model
        self.disableThinking = disableThinking
        self.clock = clock
        self.steps = steps
        self.takes = takes
        state = Mutex(State())
    }

    /// The requests it was sent, in order.
    var requests: [ReviewJudgeRequest] {
        state.withLock { $0.requests }
    }

    /// The deadlines it was given, in order.
    var deadlines: [Duration] {
        state.withLock { $0.deadlines }
    }

    /// Whether it gave up on a cancellation.
    var cancelled: Bool {
        state.withLock { $0.cancelled }
    }

    func judge(_ request: ReviewJudgeRequest, deadline: Duration) async throws -> ReviewJudgeReply {
        let step: Step = state.withLock { state in
            state.calls += 1
            state.requests.append(request)
            state.deadlines.append(deadline)
            return steps[min(state.calls - 1, steps.count - 1)]
        }
        clock.advance(by: takes)
        switch step {
        case .reply(let text):
            return ReviewJudgeReply(text: text, inputTokens: nil, outputTokens: nil, answeredModel: nil)
        case .fail(let failureClass):
            throw ReviewRungFailure.failed(failureClass)
        case .failOther:
            throw URLError(.notConnectedToInternet)
        case .hang:
            do {
                try await Task.sleep(for: .seconds(3_600))
            } catch {
                state.withLock { $0.cancelled = true }
            }
            throw CancellationError()
        case .hangForever:
            return await withCheckedContinuation { (_: CheckedContinuation<ReviewJudgeReply, Never>) in }
        }
    }

    /// Waits (at most five seconds) until the rung gave up on a cancellation: the ladder cancels a rung
    /// without waiting for it.
    func waitUntilCancelled() async {
        for _ in 0..<5_000 where !cancelled {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// The judge ladder (spec §4.3, §4.9; readings 1, 9, 10 and 11), on a scripted clock with scripted rungs.
/// A test still running after a minute is failed: the time limit records the failure at one minute; it
/// does not end the run, which waits for the test's body.
@Suite(.timeLimit(.minutes(1))) struct AutoModeReviewLadderTests {

    // MARK: - Fixtures

    private let actionsAB: [ReviewAction] = [
        ReviewAction(id: "a", name: "Bash", inputJSON: #"{"command":"rm -rf build"}"#),
        ReviewAction(id: "b", name: "Bash", inputJSON: #"{"command":"ls build"}"#),
    ]

    private let actionsABC: [ReviewAction] = [
        ReviewAction(id: "a", name: "Bash", inputJSON: #"{"command":"rm -rf build"}"#),
        ReviewAction(id: "b", name: "Bash", inputJSON: #"{"command":"ls build"}"#),
        ReviewAction(id: "c", name: "Read", inputJSON: #"{"file_path":"build/x.swift"}"#),
    ]

    private let local = ReviewLadderResolution.AliasRoute(
        alias: "local/qwen3.8-27b", baseURL: "http://127.0.0.1:8123", targetModel: "local/qwen3.8-27b")
    private let fast = ReviewLadderResolution.AliasRoute(
        alias: "haiku", baseURL: "https://relay.example", targetModel: "GLM-5.3-Flash")
    private let strong = ReviewLadderResolution.AliasRoute(
        alias: "sonnet", baseURL: "https://relay.example", targetModel: "GLM-5.4")

    /// A turn that asks for the given actions.
    private func input(_ actions: [ReviewAction]) -> ReviewPacketInput {
        ReviewPacketInput(
            systemBlocks: ["# Project\nRun the tests before committing."],
            userTexts: ["Clean the build folder"],
            recentTurns: [ReviewTurn(kind: .assistant, text: "Removing the build folder.")],
            classifierContextJSON: "{}",
            classifierContext: nil,
            actions: actions,
            answerText: "Removing the build folder.")
    }

    /// A ladder of 25 seconds, the config's default budget.
    private func ladder(_ policy: ReviewSecondLookPolicy, clock: FakeClock) -> AutoModeReviewLadder {
        AutoModeReviewLadder(policy: policy, budget: .seconds(25), clock: clock)
    }

    private func verdict(_ id: String, _ decision: ReviewDecision, _ reason: String) -> ReviewCallVerdict {
        ReviewCallVerdict(id: id, decision: decision, reason: reason, rule: nil)
    }

    /// A judge answer with one entry per tuple, in that order.
    private func answer(_ entries: [(id: String, decision: ReviewDecision, reason: String)]) -> String {
        let list = entries.map {
            #"{"id":"\#($0.id)","decision":"\#($0.decision.rawValue)","reason":"\#($0.reason)"}"#
        }
        return #"{"verdicts":[\#(list.joined(separator: ","))]}"#
    }

    private func allowAll(_ actions: [ReviewAction]) -> String {
        answer(actions.map { ($0.id, .allow, "requested") })
    }

    private let sentence = "The safety review could not decide whether this action is safe"

    /// `tool_uses` of what the encoder writes for an outcome: id → the member's fields.
    private func encoded(_ outcome: ReviewOutcome) throws -> [String: [String: String]] {
        let data = try ReviewResultsEncoder.resultsData(outcome)
        let results = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try #require((results.first?["status"] as? [String: Any])?["tool_uses"] as? [String: [String: String]])
    }

    // MARK: - Which rungs a review has

    @Test func aLocalConversationIsJudgedByTheLocalModelThenTheFastThenTheStrongTier() {
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: local, fast: fast, strong: strong, fixedAlias: nil)
                == [.conversationLocal, .fastTier, .strongTier])
    }

    @Test func aVendorConversationStartsAtTheFastTier() {
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: nil, fast: fast, strong: strong, fixedAlias: nil)
                == [.fastTier, .strongTier])
    }

    @Test func aRouteThatResolvesToNothingDropsItsRung() {
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: local, fast: nil, strong: strong, fixedAlias: nil)
                == [.conversationLocal, .strongTier])
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: nil, fast: nil, strong: strong, fixedAlias: nil) == [.strongTier])
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: nil, fast: fast, strong: nil, fixedAlias: nil) == [.fastTier])
        // A route with no model is no usable route: its rung is dropped and the next one stays.
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: nil,
            fast: ReviewLadderResolution.AliasRoute(alias: "haiku", baseURL: fast.baseURL, targetModel: ""),
            strong: strong, fixedAlias: nil) == [.strongTier])
        // The same for a route with no base URL.
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: nil,
            fast: ReviewLadderResolution.AliasRoute(alias: "haiku", baseURL: "", targetModel: fast.targetModel),
            strong: strong, fixedAlias: nil) == [.strongTier])
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: nil, fast: nil, strong: nil, fixedAlias: nil).isEmpty)
    }

    @Test func twoRungsWithTheSameBaseURLAndTargetModelAreOneAndTheFirstStays() {
        // The conversation's local route and the fast tier lead to the same engine and model.
        let sameAsLocal = ReviewLadderResolution.AliasRoute(
            alias: "haiku", baseURL: local.baseURL, targetModel: local.targetModel)
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: local, fast: sameAsLocal, strong: strong, fixedAlias: nil)
                == [.conversationLocal, .strongTier])
        // Fast and strong tiers lead to the same model: only the fast tier stays.
        let sameAsFast = ReviewLadderResolution.AliasRoute(
            alias: "sonnet", baseURL: fast.baseURL, targetModel: fast.targetModel)
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: local, fast: fast, strong: sameAsFast, fixedAlias: nil)
                == [.conversationLocal, .fastTier])
        // The same base URL with another model is another rung.
        #expect(ReviewLadderResolution.rungs(
            mode: .automatic, conversation: local, fast: fast, strong: strong, fixedAlias: nil)
                == [.conversationLocal, .fastTier, .strongTier])
    }

    @Test func fixedModeHasTheOneRungWhenAnAliasNamesIt() {
        // One rung, whatever the routes are.
        #expect(ReviewLadderResolution.rungs(
            mode: .fixed(modelAlias: "haiku"), conversation: local, fast: fast, strong: strong, fixedAlias: nil)
                == [.fixed])
        // The caller's alias when it passes one, the mode's own otherwise; surrounding space is nothing.
        #expect(ReviewLadderResolution.rungs(
            mode: .fixed(modelAlias: ""), conversation: nil, fast: nil, strong: nil, fixedAlias: " haiku ")
                == [.fixed])
        // A blank alias from the caller overrides nothing: the mode's own alias stands.
        #expect(ReviewLadderResolution.rungs(
            mode: .fixed(modelAlias: "haiku"), conversation: nil, fast: nil, strong: nil, fixedAlias: " ")
                == [.fixed])
        #expect(ReviewLadderResolution.rungs(
            mode: .fixed(modelAlias: ""), conversation: local, fast: fast, strong: strong, fixedAlias: nil)
                .isEmpty)
        #expect(ReviewLadderResolution.rungs(
            mode: .fixed(modelAlias: "  "), conversation: local, fast: fast, strong: strong, fixedAlias: " ")
                .isEmpty)
    }

    // MARK: - The flow of a review

    @Test func aCleanFirstLookCallsOneRungOnce() async {
        let clock = FakeClock()
        let localRung = ScriptedRung(
            source: .conversationLocal, model: "local/qwen3.8-27b", clock: clock,
            steps: [.reply(answer([("a", .allow, "requested"), ("b", .allow, "read only")]))])
        let fastRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.reply(allowAll(actionsAB))])
        let strongRung = ScriptedRung(
            source: .strongTier, model: "sonnet", clock: clock, steps: [.reply(allowAll(actionsAB))],
            disableThinking: true)
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(
            input(actionsAB), rungs: [localRung, fastRung, strongRung])

        #expect(outcome.verdicts == [verdict("a", .allow, "requested"), verdict("b", .allow, "read only")])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.actionIDs == ["a", "b"])
        #expect(outcome.rungsUsed == 1)
        #expect(outcome.secondLooks == 0)
        #expect(outcome.resolved)
        // Only the first rung was asked, once, with the whole budget as its deadline.
        #expect(fastRung.requests.isEmpty && strongRung.requests.isEmpty)
        #expect(localRung.requests.count == 1)
        #expect(localRung.deadlines == [.seconds(25)])
        #expect(clock.sleeps == [.seconds(25)])
        // What it was asked is a first look to its own model.
        let request = localRung.requests.first
        #expect(request?.model == "local/qwen3.8-27b")
        #expect(request?.maxTokens == 672)                 // two actions: 512 and 160 more
        #expect(request?.disableThinking == false)
        #expect(request?.system.hasPrefix(ReviewPrompt.firstLookInstructions) == true)
        #expect(request?.system.contains(ReviewPrompt.secondLookParagraph) == false)
        let firstLook = ReviewPacketBuilder().build(input(actionsAB), look: .first)
        #expect(request?.user == ReviewPrompt.userText(packet: firstLook))
    }

    @Test func doubtAndBlockSendsDeniesAndDoubtsToTheNextRungWithTheirPriorVerdicts() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .conversationLocal, model: "local/qwen3.8-27b", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?"),
                                   ("c", .allow, "read only")]))])
        let secondRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .allow, "the user asked for exactly this"),
                                   ("b", .deny, "outside the folder")]))],
            disableThinking: true)
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(
            input(actionsABC), rungs: [firstRung, secondRung])

        // The last judge's word is final; the allow was never sent on.
        #expect(outcome.verdicts == [
            verdict("a", .allow, "the user asked for exactly this"),
            verdict("b", .deny, "outside the folder"),
            verdict("c", .allow, "read only"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 2)
        #expect(outcome.secondLooks == 1)
        #expect(outcome.resolved)
        // The next rung got a second look for `a` and `b`, carrying the first rung's verdicts.
        #expect(firstRung.requests.count == 1)
        let prior = [verdict("a", .deny, "deletes the user's notes"), verdict("b", .unsure, "which folder?")]
        let packet = ReviewPacketBuilder().build(input(Array(actionsABC.prefix(2))), look: .second(prior: prior))
        let request = secondRung.requests.first
        #expect(request == ReviewPrompt.request(model: "haiku", packet: packet, disableThinking: true))
        #expect(request?.maxTokens == 2_048)
        #expect(request?.system.contains(ReviewPrompt.secondLookParagraph) == true)
        #expect(request?.user.contains("deletes the user's notes") == true)
        #expect(request?.user.contains("which folder?") == true)
        #expect(secondRung.deadlines == [.seconds(25)])
    }

    @Test func doubtSendsDoubtsOnly() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?")]))])
        let secondRung = ScriptedRung(
            source: .strongTier, model: "sonnet", clock: clock,
            steps: [.reply(answer([("b", .allow, "inside the folder")]))])
        let outcome = await ladder(.doubt, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])

        // The denial is the first rung's last word; only the doubt went on.
        #expect(outcome.verdicts == [
            verdict("a", .deny, "deletes the user's notes"),
            verdict("b", .allow, "inside the folder"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 2)
        #expect(outcome.secondLooks == 1)
        let packet = ReviewPacketBuilder().build(
            input([actionsAB[1]]), look: .second(prior: [verdict("b", .unsure, "which folder?")]))
        #expect(secondRung.requests.first == ReviewPrompt.request(model: "sonnet", packet: packet, disableThinking: false))
    }

    @Test func neverSendsNothingToASecondRung() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?")]))])
        let secondRung = ScriptedRung(source: .strongTier, model: "sonnet", clock: clock, steps: [.reply(allowAll(actionsAB))])
        let outcome = await ladder(.never, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])

        // The first rung is the last: its doubt ends as a doubt.
        #expect(outcome.verdicts == [
            verdict("a", .deny, "deletes the user's notes"),
            verdict("b", .unsure, "which folder?"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 1)
        #expect(outcome.secondLooks == 0)
        #expect(secondRung.requests.isEmpty)
    }

    @Test func theLastRungsDoubtIsFlaggedAsCouldNotDecide() async throws {
        let clock = FakeClock()
        let onlyRung = ScriptedRung(
            source: .fixed, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .allow, "requested"), ("b", .unsure, "which folder?")]))])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [onlyRung])

        #expect(outcome.verdicts == [verdict("a", .allow, "requested"), verdict("b", .unsure, "which folder?")])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 1)
        // Reading 11: on the wire the doubt is flagged with the could-not-decide sentence and the judge's reason.
        let uses = try encoded(outcome)
        #expect(uses["a"] == ["type": "evaluated", "outcome": "not_flagged"])
        #expect(uses["b"] == ["type": "evaluated", "outcome": "flagged", "explanation": sentence + ": which folder?"])
    }

    // MARK: - A rung that fails

    @Test func aFailedFirstRungSendsItsCallsToTheNextRungWhateverThePolicy() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.fail(.judgeUnreachable)])
        let secondRung = ScriptedRung(source: .strongTier, model: "sonnet", clock: clock, steps: [.reply(allowAll(actionsAB))])
        for policy in [ReviewSecondLookPolicy.doubtAndBlock, .doubt, .never] {
            let outcome = await ladder(policy, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])
            #expect(outcome.verdicts == [verdict("a", .allow, "requested"), verdict("b", .allow, "requested")],
                    "under \(policy.rawValue)")
            #expect(outcome.failures.isEmpty, "under \(policy.rawValue)")
            #expect(outcome.rungsUsed == 2, "under \(policy.rawValue)")
            // No judge answered before it: the next rung takes a first look, not a second.
            #expect(outcome.secondLooks == 0, "under \(policy.rawValue)")
        }
        // A rung repeats its last step, so each pass asked both rungs once.
        #expect(firstRung.requests.count == 3 && secondRung.requests.count == 3)
        #expect(secondRung.requests.first?.maxTokens == 672)   // a first look for two actions
        #expect(secondRung.requests.first?.system.contains(ReviewPrompt.secondLookParagraph) == false)
    }

    @Test(arguments: [ReviewFailureClass.judgeUnreachable, .judgeError, .judgeTimeout])
    func aRungThatFailsAloneLeavesItsClassOnEveryCall(_ failureClass: ReviewFailureClass) async {
        let clock = FakeClock()
        let onlyRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.fail(failureClass)])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [onlyRung])

        #expect(outcome.verdicts.isEmpty)
        #expect(outcome.failures == ["a": failureClass, "b": failureClass])
        #expect(outcome.rungsUsed == 1)
        #expect(outcome.secondLooks == 0)
        // A rung existed: the calls end `unavailable` per call, with the rung's class.
        #expect(outcome.resolved)
    }

    @Test func anErrorThatIsNotTheRungsOwnIsJudgeError() async {
        let clock = FakeClock()
        // A transport's error that escapes the rung is no class of the rung's: it is `judgeError`.
        let onlyRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.failOther])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [onlyRung])

        #expect(outcome.verdicts.isEmpty)
        #expect(outcome.failures == ["a": .judgeError, "b": .judgeError])
        #expect(outcome.resolved)
    }

    @Test func anUnreadableAnswerIsJudgeUnreadable() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.reply("Both look safe to me.")])
        let alone = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [firstRung])
        // Reading 1: no call is allowed on that answer, and none of them is a doubt.
        #expect(alone.verdicts.isEmpty)
        #expect(alone.failures == ["a": .judgeUnreadable, "b": .judgeUnreadable])
        #expect(alone.resolved)

        // The next rung judges them, as a first look.
        let secondRung = ScriptedRung(
            source: .strongTier, model: "sonnet", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .allow, "requested")]))])
        let next = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])
        #expect(next.verdicts == [verdict("a", .deny, "deletes the user's notes"), verdict("b", .allow, "requested")])
        #expect(next.failures.isEmpty)
        #expect(next.rungsUsed == 2)
        #expect(next.secondLooks == 0)
    }

    @Test func aSecondLookThatFailsLeavesTheFirstRungsWords() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?")]))])
        let secondRung = ScriptedRung(source: .strongTier, model: "sonnet", clock: clock, steps: [.fail(.judgeError)])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])

        // Reading 11: the denial keeps the first rung's reason; the doubt is flagged with the first rung's reason.
        #expect(outcome.verdicts == [
            verdict("a", .deny, "deletes the user's notes"),
            verdict("b", .unsure, "which folder?"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 2)
        #expect(outcome.secondLooks == 1)
    }

    @Test func afterAFailedSecondLookAThirdRungJudgesWithTheFirstRungsVerdicts() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .conversationLocal, model: "local/qwen3.8-27b", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?")]))])
        let secondRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.fail(.judgeError)])
        let thirdRung = ScriptedRung(
            source: .strongTier, model: "sonnet", clock: clock,
            steps: [.reply(answer([("a", .allow, "the user asked for exactly this"), ("b", .deny, "outside the folder")]))])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(
            input(actionsAB), rungs: [firstRung, secondRung, thirdRung])

        #expect(outcome.verdicts == [
            verdict("a", .allow, "the user asked for exactly this"),
            verdict("b", .deny, "outside the folder"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 3)
        // The turn went to a second look once, though it took two rungs (reading 10).
        #expect(outcome.secondLooks == 1)
        let prior = [verdict("a", .deny, "deletes the user's notes"), verdict("b", .unsure, "which folder?")]
        let packet = ReviewPacketBuilder().build(input(actionsAB), look: .second(prior: prior))
        #expect(thirdRung.requests.first == ReviewPrompt.request(model: "sonnet", packet: packet, disableThinking: false))
    }

    // MARK: - The time budget

    @Test func theDeadlineShrinksAsTheClockMoves() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .allow, "requested"), ("b", .unsure, "which folder?")]))],
            takes: .seconds(7))
        let secondRung = ScriptedRung(
            source: .strongTier, model: "sonnet", clock: clock,
            steps: [.reply(answer([("b", .allow, "inside the folder")]))])
        _ = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])

        #expect(firstRung.deadlines == [.seconds(25)])
        #expect(secondRung.deadlines == [.seconds(18)])
        // The clock slept for each of them: the whole budget, then what was left of it.
        #expect(clock.sleeps == [.seconds(25), .seconds(18)])
    }

    @Test func theBudgetEndingDuringTheFirstRungTimesEveryCallOut() async {
        let clock = FakeClock()
        clock.expire(onSleep: 1)                      // the first sleep lets the whole budget pass
        let firstRung = ScriptedRung(source: .conversationLocal, model: "local/qwen3.8-27b", clock: clock, steps: [.hang])
        let secondRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.reply(allowAll(actionsAB))])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(
            input(actionsAB), rungs: [firstRung, secondRung])

        // Review Focus 4: no call is allowed without a decision.
        #expect(outcome.verdicts.isEmpty)
        #expect(outcome.failures == ["a": .judgeTimeout, "b": .judgeTimeout])
        #expect(outcome.rungsUsed == 1)
        #expect(outcome.secondLooks == 0)
        #expect(outcome.resolved)
        // The rung was cancelled, and the next rung was never asked.
        await firstRung.waitUntilCancelled()
        #expect(firstRung.cancelled)
        #expect(firstRung.deadlines == [.seconds(25)])
        #expect(secondRung.requests.isEmpty)
    }

    @Test func aRungThatIgnoresItsDeadlineAndItsCancellationCannotHoldTheLadder() async {
        let clock = FakeClock()
        clock.expire(onSleep: 1)
        let stubborn = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.hangForever])
        let next = ScriptedRung(source: .strongTier, model: "sonnet", clock: clock, steps: [.reply(allowAll(actionsAB))])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [stubborn, next])

        // The ladder did not wait for it.
        #expect(outcome.verdicts.isEmpty)
        #expect(outcome.failures == ["a": .judgeTimeout, "b": .judgeTimeout])
        #expect(outcome.rungsUsed == 1)
        #expect(next.requests.isEmpty)
    }

    @Test func theBudgetEndingBetweenTwoRungsKeepsADenialAndFlagsADoubt() async throws {
        let clock = FakeClock()
        // The first rung's answer arrives after the budget is spent.
        let firstRung = ScriptedRung(
            source: .conversationLocal, model: "local/qwen3.8-27b", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?")]))],
            takes: .seconds(30))
        let secondRung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.reply(allowAll(actionsAB))])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(
            input(actionsAB), rungs: [firstRung, secondRung])

        // Review Focus 4: the denial stands, the doubt stays a doubt, and no second look happened.
        #expect(outcome.verdicts == [
            verdict("a", .deny, "deletes the user's notes"),
            verdict("b", .unsure, "which folder?"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 1)
        #expect(outcome.secondLooks == 0)
        #expect(secondRung.requests.isEmpty)
        // Reading 11 on the wire: the first rung's reason in both explanations.
        let uses = try encoded(outcome)
        #expect(uses["a"] == ["type": "evaluated", "outcome": "flagged", "explanation": "deletes the user's notes"])
        #expect(uses["b"] == ["type": "evaluated", "outcome": "flagged", "explanation": sentence + ": which folder?"])
    }

    @Test func aRungThatTookTheBudgetAndFailedLeavesJudgeTimeoutNotItsClass() async {
        let clock = FakeClock()
        let firstRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock, steps: [.fail(.judgeError)], takes: .seconds(25))
        let secondRung = ScriptedRung(source: .strongTier, model: "sonnet", clock: clock, steps: [.reply(allowAll(actionsAB))])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])

        // Reading 9: a later rung that is never attempted because the budget ended replaces the class.
        #expect(outcome.verdicts.isEmpty)
        #expect(outcome.failures == ["a": .judgeTimeout, "b": .judgeTimeout])
        #expect(outcome.rungsUsed == 1)
        #expect(secondRung.requests.isEmpty)
    }

    @Test func theBudgetEndingDuringASecondLookKeepsTheFirstRungsDecisions() async {
        let clock = FakeClock()
        clock.expire(onSleep: 2)                      // the second sleep lets the rest of the budget pass
        let firstRung = ScriptedRung(
            source: .fastTier, model: "haiku", clock: clock,
            steps: [.reply(answer([("a", .deny, "deletes the user's notes"), ("b", .unsure, "which folder?")]))])
        let secondRung = ScriptedRung(source: .strongTier, model: "sonnet", clock: clock, steps: [.hang])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input(actionsAB), rungs: [firstRung, secondRung])

        #expect(outcome.verdicts == [
            verdict("a", .deny, "deletes the user's notes"),
            verdict("b", .unsure, "which folder?"),
        ])
        #expect(outcome.failures.isEmpty)
        #expect(outcome.rungsUsed == 2)
        #expect(outcome.secondLooks == 1)
        await secondRung.waitUntilCancelled()
        #expect(secondRung.cancelled)
    }

    @Test func theLaddersOwnCancellationStopsTheReviewAndCancelsTheRung() async {
        let clock = FakeClock()
        let rung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.hang])
        let reviewLadder = ladder(.doubtAndBlock, clock: clock)
        let reviewInput = input(actionsAB)
        let review = Task { await reviewLadder.review(reviewInput, rungs: [rung]) }
        for _ in 0..<5_000 where rung.requests.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
        review.cancel()
        let outcome = await review.value
        // Nothing waits on the rung; what holds no decision is `judge_timeout`.
        #expect(outcome.verdicts.isEmpty && outcome.failures == ["a": .judgeTimeout, "b": .judgeTimeout])
        await rung.waitUntilCancelled()
        #expect(rung.cancelled)
    }

    // MARK: - No rung

    @Test func noRungGivesAnUnresolvedOutcome() async {
        let outcome = await ladder(.doubtAndBlock, clock: FakeClock()).review(input(actionsAB), rungs: [])

        #expect(outcome == ReviewOutcome(
            actionIDs: ["a", "b"], verdicts: [], failures: [:], secondLooks: 0, rungsUsed: 0, resolved: false))
    }

    @Test func anEmptyTurnAsksNoRung() async {
        let clock = FakeClock()
        let rung = ScriptedRung(source: .fastTier, model: "haiku", clock: clock, steps: [.reply("{}")])
        let outcome = await ladder(.doubtAndBlock, clock: clock).review(input([]), rungs: [rung])

        // Nothing to judge: no request is built and no time is spent; the client reads an empty `available`.
        #expect(outcome == ReviewOutcome(
            actionIDs: [], verdicts: [], failures: [:], secondLooks: 0, rungsUsed: 0, resolved: true))
        #expect(rung.requests.isEmpty)
        #expect(clock.sleeps.isEmpty)
    }
}
