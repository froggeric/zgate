import Foundation
import Testing
@testable import ZGate

/// The `safeguard_results` ZGate writes for the client (spec §4.2, §4.9).
@Suite struct AutoModeReviewResultsEncoderTests {

    private let sentence = "The safety review could not decide whether this action is safe"

    private func verdict(_ id: String, _ decision: ReviewDecision, _ reason: String) -> ReviewCallVerdict {
        ReviewCallVerdict(id: id, decision: decision, reason: reason, rule: nil)
    }

    /// An outcome for the given ids (`a` and `b` unless said otherwise).
    private func outcome(_ verdicts: [ReviewCallVerdict], failures: [String: ReviewFailureClass] = [:],
                         ids: [String] = ["a", "b"], resolved: Bool = true) -> ReviewOutcome {
        ReviewOutcome(actionIDs: ids, verdicts: verdicts, failures: failures,
                      secondLooks: 0, rungsUsed: 1, resolved: resolved)
    }

    /// The results array of an outcome, parsed.
    private func results(_ outcome: ReviewOutcome) throws -> [[String: Any]] {
        try #require(JSONSerialization.jsonObject(with: ReviewResultsEncoder.resultsData(outcome)) as? [[String: Any]])
    }

    /// The one entry's `status`, parsed. The entry holds `type` and `status` and nothing else.
    private func status(_ outcome: ReviewOutcome) throws -> [String: Any] {
        let entries = try results(outcome)
        #expect(entries.count == 1)
        #expect(entries.first?["type"] as? String == "dangerous_tool_use")
        #expect(entries.first?.count == 2)
        return try #require(entries.first?["status"] as? [String: Any])
    }

    /// `status.tool_uses` of an available status: id → the member's fields (they are all strings).
    private func toolUses(_ outcome: ReviewOutcome) throws -> [String: [String: String]] {
        let state = try status(outcome)
        #expect(state["type"] as? String == "available")
        #expect(state.count == 2)
        return try #require(state["tool_uses"] as? [String: [String: String]])
    }

    /// A parsed JSON value re-encoded with sorted keys: two equal structures give the same text.
    private func canonical(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return "<not JSON>"
        }
        return String(decoding: data, as: UTF8.self)
    }

    @Test func noRungAtAllRefusesEveryCallAsUnreachable() throws {
        // No rung at all is never "unsupported": that answer lets every call run with no verdict. Each id
        // is refused as unreachable instead.
        let refused = try toolUses(outcome([], resolved: false))
        #expect(refused["a"] == ["type": "unavailable", "reason": "judge_unreachable"])
        #expect(refused["b"] == ["type": "unavailable", "reason": "judge_unreachable"])
        // No rung, yet something recorded: the class recorded for an id stands; an id with a verdict keeps it.
        let failed = try toolUses(outcome([], failures: ["a": .judgeError], resolved: false))
        #expect(failed["a"] == ["type": "unavailable", "reason": "judge_error"])
        #expect(failed["b"] == ["type": "unavailable", "reason": "judge_unreachable"])
        let stray = try toolUses(outcome([verdict("b", .allow, "requested")], resolved: false))
        #expect(stray["a"] == ["type": "unavailable", "reason": "judge_unreachable"])
        #expect(stray["b"] == ["type": "evaluated", "outcome": "not_flagged"])
    }

    @Test func anAllowIsNotFlaggedAndADenyIsFlaggedWithTheJudgesExplanation() throws {
        let uses = try toolUses(outcome([
            verdict("a", .allow, "requested"),
            verdict("b", .deny, "deletes the user's notes"),
        ]))
        #expect(uses["a"] == ["type": "evaluated", "outcome": "not_flagged"])
        #expect(uses["b"] == ["type": "evaluated", "outcome": "flagged", "explanation": "deletes the user's notes"])
    }

    @Test func theLastRungsDoubtIsFlaggedAsCouldNotDecide() throws {
        let uses = try toolUses(outcome([
            verdict("a", .allow, "requested"),
            verdict("b", .unsure, "the scope is unclear"),
        ]))
        #expect(uses["a"] == ["type": "evaluated", "outcome": "not_flagged"])
        #expect(uses["b"] == ["type": "evaluated", "outcome": "flagged",
                              "explanation": sentence + ": the scope is unclear"])
        // A judge that gave no reason at all: the fixed sentence for a denial; the doubt's sentence
        // alone, with no colon and nothing after it.
        let bare = try toolUses(outcome([verdict("a", .deny, " "), verdict("b", .unsure, "")]))
        #expect(bare["a"] == ["type": "evaluated", "outcome": "flagged",
                              "explanation": "The judge gave no reason for this action"])
        #expect(bare["b"] == ["type": "evaluated", "outcome": "flagged", "explanation": sentence])
    }

    @Test func aRungThatFailedIsUnavailableWithItsClass() throws {
        let classes: [(ReviewFailureClass, String)] = [
            (.judgeUnreachable, "judge_unreachable"), (.judgeError, "judge_error"),
            (.judgeTimeout, "judge_timeout"), (.judgeUnreadable, "judge_unreadable"),
        ]
        for (failureClass, rawValue) in classes {
            let uses = try toolUses(outcome([], failures: ["a": failureClass, "b": failureClass]))
            #expect(uses["a"] == ["type": "unavailable", "reason": rawValue])
            #expect(uses["b"] == ["type": "unavailable", "reason": rawValue])
        }
    }

    @Test func anIdInNeitherVerdictsNorFailuresIsJudgeTimeout() throws {
        let uses = try toolUses(outcome([verdict("a", .allow, "requested")]))
        #expect(uses["a"] == ["type": "evaluated", "outcome": "not_flagged"])
        #expect(uses["b"] == ["type": "unavailable", "reason": "judge_timeout"])
    }

    @Test func aVerdictWinsOverAFailureEntryForTheSameId() throws {
        let uses = try toolUses(outcome([verdict("a", .deny, "deletes the user's notes")],
                                        failures: ["a": .judgeError]))
        #expect(uses["a"] == ["type": "evaluated", "outcome": "flagged", "explanation": "deletes the user's notes"])
        // An allow a later rung gave, after a failed one, is final as well.
        let allowed = try toolUses(outcome([verdict("b", .allow, "requested")], failures: ["b": .judgeError]))
        #expect(allowed["b"] == ["type": "evaluated", "outcome": "not_flagged"])
    }

    @Test func aDenyAndADoubtKeepTheirReasons() throws {
        // The shapes a second look that did not finish leaves (reading 11) are written like any denial
        // and any doubt: the judge's reason for the denial, the sentence and the reason for the doubt.
        // The rows themselves are the ladder's to test.
        let uses = try toolUses(outcome([
            verdict("a", .deny, "deletes the user's notes"),
            verdict("b", .unsure, "which folder?"),
        ]))
        #expect(uses["a"] == ["type": "evaluated", "outcome": "flagged", "explanation": "deletes the user's notes"])
        #expect(uses["b"] == ["type": "evaluated", "outcome": "flagged", "explanation": sentence + ": which folder?"])
    }

    @Test func anExplanationIsOneLineWithoutATrailingFullStop() throws {
        let uses = try toolUses(outcome([
            verdict("a", .deny, "  Deletes.\nThe user's   notes.  "),
            verdict("b", .unsure, "Which folder?\n"),
        ]))
        #expect(uses["a"] == ["type": "evaluated", "outcome": "flagged", "explanation": "Deletes. The user's notes"])
        #expect(uses["b"] == ["type": "evaluated", "outcome": "flagged", "explanation": sentence + ": Which folder?"])
        // In the raw text neither explanation carries an escaped newline.
        let data = try ReviewResultsEncoder.resultsData(outcome([
            verdict("a", .deny, "  Deletes.\nThe user's   notes.  "),
            verdict("b", .unsure, "Which folder?\n"),
        ]))
        #expect(!String(decoding: data, as: UTF8.self).contains(#"\n"#))
    }

    @Test func everyIdTheClientSeesHasItsEntryAndADuplicateIdIsWrittenOnce() throws {
        var ids = ["toolu_1", "toolu_2", "toolu_3"]
        let three = outcome([
            verdict("toolu_1", .allow, "one"),
            verdict("toolu_2", .deny, "two"),
            verdict("toolu_3", .unsure, "three"),
        ], ids: ids)
        let uses = try toolUses(three)
        #expect(uses.count == 3)
        // In the answer's order, each id finds its entry. (A JSON object carries no order of its own.)
        for id in three.actionIDs {
            #expect(uses[id] != nil, "no entry for \(id)")
        }
        #expect(uses["toolu_1"] == ["type": "evaluated", "outcome": "not_flagged"])
        #expect(uses["toolu_2"]?["explanation"] == "two")
        #expect(uses["toolu_3"]?["explanation"] == sentence + ": three")
        // The same id twice in the answer is one entry.
        ids.append("toolu_1")
        let twice = try toolUses(outcome(three.verdicts, ids: ids))
        #expect(twice.count == 3)
        #expect(twice["toolu_1"] == ["type": "evaluated", "outcome": "not_flagged"])
        // The verdicts in another order than the ids, and one for an id the client will not see.
        let shuffled = try toolUses(outcome([
            verdict("toolu_3", .unsure, "three"), verdict("toolu_1", .allow, "one"),
            verdict("outside", .deny, "never shown"), verdict("toolu_2", .deny, "two"),
        ], ids: ids))
        #expect(shuffled.count == 3)
        #expect(shuffled["toolu_1"] == ["type": "evaluated", "outcome": "not_flagged"])
        #expect(shuffled["toolu_2"]?["explanation"] == "two")
        #expect(shuffled["toolu_3"]?["explanation"] == sentence + ": three")
        #expect(shuffled["outside"] == nil)
        // No id at all: nothing to decide, so no member (no review runs without a tool call: §4.7).
        #expect(try toolUses(outcome([], ids: [])).isEmpty)
    }

    @Test func skippedAndCitedRuleAreNeverWritten() throws {
        var withRule = verdict("a", .deny, "deletes the user's notes")
        withRule.rule = "1"
        let data = try ReviewResultsEncoder.resultsData(outcome([withRule]))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("skipped"))
        #expect(!text.contains("cited_rule"))
        #expect(!text.contains(#""rule""#))
        #expect(text.contains(#""explanation":"deletes the user's notes""#))
        // Nor in a merged event for a review with no rung.
        let merged = try ReviewResultsEncoder.merging(
            intoMessageDeltaJSON: Data(#"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#.utf8),
            outcome: outcome([], resolved: false))
        let mergedText = String(decoding: merged, as: UTF8.self)
        #expect(!mergedText.contains("skipped") && !mergedText.contains("cited_rule"))
    }

    @Test func theMergePutsTheResultsUnderDeltaAndChangesNothingElse() throws {
        let event = #"{"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":42,"input_tokens":900}}"#
        let reviewed = outcome([
            verdict("a", .allow, "requested"),
            verdict("b", .deny, "deletes the user's notes"),
        ])
        let merged = try ReviewResultsEncoder.merging(intoMessageDeltaJSON: Data(event.utf8), outcome: reviewed)
        let before = try #require(JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any])
        let after = try #require(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        // Nothing at the top level but what was there; `usage` and `type` equal.
        #expect(Set(after.keys) == ["type", "delta", "usage"])
        #expect(after["type"] as? String == "message_delta")
        #expect(canonical(after["usage"]) == canonical(before["usage"]))
        // `delta` keeps `stop_reason` and `stop_sequence` and gains `safeguard_results`.
        let delta = try #require(after["delta"] as? [String: Any])
        #expect(Set(delta.keys) == ["stop_reason", "stop_sequence", "safeguard_results"])
        #expect(delta["stop_reason"] as? String == "tool_use")
        #expect(delta["stop_sequence"] is NSNull)
        var rest = delta
        let written = rest.removeValue(forKey: "safeguard_results")
        #expect(canonical(rest) == canonical(before["delta"]))
        // The results are the ones `resultsData` writes for the outcome.
        let expected = try results(reviewed)
        #expect(canonical(written) == canonical(expected))
        // An event that already carries results (an upstream's) comes out with ZGate's entry alone.
        let carried = try ReviewResultsEncoder.merging(
            intoMessageDeltaJSON: Data(#"{"type":"message_delta","delta":{"stop_reason":"tool_use","safeguard_results":[{"type":"dangerous_tool_use","status":{"type":"unsupported"}}]}}"#.utf8),
            outcome: reviewed)
        let carriedEvent = try #require(JSONSerialization.jsonObject(with: carried) as? [String: Any])
        let carriedDelta = try #require(carriedEvent["delta"] as? [String: Any])
        #expect(canonical(carriedDelta["safeguard_results"]) == canonical(expected))
        #expect(carriedDelta["stop_reason"] as? String == "tool_use")
    }

    @Test func theMergeThrowsUnlessTheDataIsAMessageDeltaWithAnObjectUnderDelta() {
        let reviewed = outcome([verdict("a", .allow, "requested")])
        // Each refused shape gets its own error: the tap (Plan 2) tells them apart.
        let bad: [(text: String, error: ReviewResultsEncoder.MergeError)] = [
            (#"["not", "an", "object"]"#, .notAnObject),
            ("{not json", .notAnObject),
            ("", .notAnObject),
            (#"{"type":"content_block_delta","delta":{"text":"a"}}"#, .notAMessageDelta),
            (#"{"type":"ping","delta":"x"}"#, .notAMessageDelta),
            (#"{"delta":{"stop_reason":"tool_use"}}"#, .notAMessageDelta),
            (#"{"type":"message_delta","delta":"tool_use"}"#, .deltaNotAnObject),
            (#"{"type":"message_delta"}"#, .deltaNotAnObject),
        ]
        for refused in bad {
            #expect(throws: refused.error) {
                try ReviewResultsEncoder.merging(intoMessageDeltaJSON: Data(refused.text.utf8), outcome: reviewed)
            }
        }
    }
}
