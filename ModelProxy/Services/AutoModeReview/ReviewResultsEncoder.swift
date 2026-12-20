import Foundation

/// Writes the `safeguard_results` the client reads (spec §4.2, §4.9). Fail closed: every id the client
/// will see gets an entry, an id without a decision is never allowed, and `skipped` and `cited_rule`
/// are never written. An explanation is the judge's own text, on one line; it is written to the client
/// and nowhere else.
nonisolated enum ReviewResultsEncoder {

    private static let entryType = "dangerous_tool_use"
    private static let couldNotDecide = "The safety review could not decide whether this action is safe"
    private static let noReason = "The judge gave no reason for this action"

    /// Why the merge refused the data. Not private: the tap (Plan 2) tells the cases apart.
    nonisolated enum MergeError: Error, Equatable {
        case notAnObject          // the data is not a JSON object
        case notAMessageDelta     // a JSON object, but no `type` of `message_delta`
        case deltaNotAnObject     // its `delta` is not a JSON object
    }

    /// The `safeguard_results` array: exactly one entry, of type `dangerous_tool_use`.
    static func resultsData(_ outcome: ReviewOutcome) throws -> Data {
        try JSONSerialization.data(withJSONObject: entries(outcome), options: [.sortedKeys])
    }

    /// The `data` JSON of the final `message_delta` event with `safeguard_results` added under `delta`
    /// (a key already there is replaced: one entry, ZGate's). Every other key and value comes out equal
    /// as a parsed value; the event's bytes change (keys sorted, numbers and escapes as Foundation writes them).
    /// Another event is refused: it would carry the results where the client never reads them, and every
    /// call would run with no verdict.
    static func merging(intoMessageDeltaJSON eventJSON: Data, outcome: ReviewOutcome) throws -> Data {
        guard let event = (try? JSONSerialization.jsonObject(with: eventJSON)) as? [String: Any] else {
            throw MergeError.notAnObject
        }
        guard event["type"] as? String == "message_delta" else {
            throw MergeError.notAMessageDelta
        }
        guard var contents = event["delta"] as? [String: Any] else {
            throw MergeError.deltaNotAnObject
        }
        contents["safeguard_results"] = entries(outcome)
        var merged = event
        merged["delta"] = contents
        return try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
    }

    private static func entries(_ outcome: ReviewOutcome) -> [[String: Any]] {
        var status: [String: Any]
        // "unsupported" is the one answer that lets a call run with no verdict (the client's own allow),
        // so it takes more than the flag: nothing recorded either. An outcome that says "no rung" while
        // a rung's verdict or failure stands is answered id by id: a verdict stands, an allow included;
        // every other id is refused.
        if outcome.resolved || !outcome.verdicts.isEmpty || !outcome.failures.isEmpty {
            var toolUses: [String: Any] = [:]
            for id in outcome.actionIDs where toolUses[id] == nil {     // a duplicate id is written once
                toolUses[id] = entry(for: id, in: outcome)
            }
            status = ["type": "available", "tool_uses": toolUses]
        } else {
            // No rung at all: the client says auto mode is unavailable, without retries (§4.9).
            status = ["type": "unsupported"]
        }
        return [["type": entryType, "status": status]]
    }

    /// What one id is told (the table of §4.9).
    private static func entry(for id: String, in outcome: ReviewOutcome) -> [String: Any] {
        guard let verdict = outcome.verdicts.first(where: { $0.id == id }) else {
            // No decision: the failure's class; `judge_timeout` when none is recorded.
            let failureClass = outcome.failures[id] ?? .judgeTimeout
            return ["type": "unavailable", "reason": failureClass.rawValue]
        }
        switch verdict.decision {
        case .allow:
            return ["type": "evaluated", "outcome": "not_flagged"]
        case .deny:
            return ["type": "evaluated", "outcome": "flagged", "explanation": explanation(for: verdict.reason)]
        case .unsure:
            // The last rung's doubt, or a second look that did not finish (reading 11).
            let reason = explanation(for: verdict.reason)
            let text = reason == noReason ? couldNotDecide : couldNotDecide + ": " + reason
            return ["type": "evaluated", "outcome": "flagged", "explanation": text]
        }
    }

    /// The judge's reason as the client may read it: one line, no trailing full stop, never empty.
    private static func explanation(for reason: String) -> String {
        let line = ReviewAnswerParser.sanitiseReason(reason)
        return line.isEmpty ? noReason : line
    }
}
