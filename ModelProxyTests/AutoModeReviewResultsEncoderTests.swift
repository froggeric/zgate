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

    @Test func noRungAtAllIsUnsupported() throws {
        let unsupported = try status(outcome([], resolved: false))
        #expect(unsupported.count == 1)
        #expect(unsupported["type"] as? String == "unsupported")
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
    }

    @Test func aSecondLookThatDidNotFinishKeepsTheFirstRungsWords() throws {
        // What the ladder reports when the budget ended after the first rung denied `a` and doubted `b`:
        // the denial stands with its reason; the doubt is flagged "could not decide".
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
        // Nor in a merged event that carries the unsupported entry.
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
    }

    @Test func theMergeThrowsUnlessTheDataIsAnObjectWithAnObjectUnderDelta() {
        let reviewed = outcome([verdict("a", .allow, "requested")])
        let bad = [
            #"["not", "an", "object"]"#,
            #"{"type":"message_delta","delta":"tool_use"}"#,
            #"{"type":"message_delta"}"#,
            "{not json",
            "",
        ]
        for text in bad {
            let data = Data(text.utf8)
            #expect(throws: (any Error).self) {
                try ReviewResultsEncoder.merging(intoMessageDeltaJSON: data, outcome: reviewed)
            }
        }
    }
}
