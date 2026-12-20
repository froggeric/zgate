import Foundation

/// Reads a judge's answer strictly (spec §4.6; readings 1 and 8). The answer and what is read from it
/// stay in memory: nothing here logs or stores them.

/// What one judge turn's answer gives: one verdict per expected id, in the expected ids' order, or nothing the
/// engine can use (reading 1: a rung failure with the class `judge_unreadable`).
nonisolated enum ReviewParsedAnswer: Equatable, Sendable {
    case verdicts([ReviewCallVerdict])
    case unreadable
}

nonisolated enum ReviewAnswerParser {

    private static let missingEntryReason = "The judge gave no entry for this action"
    private static let unusableDecisionReason = "The judge gave no usable decision for this action"
    private static let noReason = "The judge gave no reason for this action"

    /// `unreadable` when the text holds no JSON object with a `verdicts` array (reading 1: its calls get
    /// no decision from that rung); otherwise exactly one verdict per expected id, in the expected ids'
    /// order. A missing or malformed entry is `unsure`.
    static func parse(_ text: String, expectedIDs: [String]) -> ReviewParsedAnswer {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 1. The whole text is the object.
        if let whole = jsonObject(trimmed) {
            return verdicts(in: whole, expectedIDs: expectedIDs)
        }
        // 2. The object sits in prose: the first `{` to the last `}`; when that does not parse, the
        //    preceding `}`, at most five times. A JSON array at the top level is never an answer.
        guard let open = trimmed.firstIndex(of: "{"), trimmed.first != "[" else { return .unreadable }
        var end = trimmed.endIndex
        for _ in 0..<6 {
            guard let close = trimmed[..<end].lastIndex(of: "}"), open < close else { break }
            if let object = jsonObject(String(trimmed[open...close])) {
                return verdicts(in: object, expectedIDs: expectedIDs)
            }
            end = close
        }
        return .unreadable
    }

    /// Collapses a judge's reason to one line: every run of white space (newlines included) becomes one
    /// space, trailing full stops go, and the line is cut at `limit` characters, never inside one.
    static func sanitiseReason(_ text: String, limit: Int = 240) -> String {
        var line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        stripTail(&line)
        guard limit > 0 else { return "" }
        if line.count > limit {
            line = String(line.prefix(limit))
            stripTail(&line)
        }
        return line
    }

    private static func stripTail(_ text: inout String) {
        while let last = text.last, last == "." || last == " " {
            text.removeLast()
        }
    }

    /// The object in `text`, or nil when the text is not one JSON object.
    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func verdicts(in object: [String: Any], expectedIDs: [String]) -> ReviewParsedAnswer {
        guard let list = object["verdicts"] as? [Any] else { return .unreadable }
        // An entry that is not an object counts for nothing: its id is missing.
        let entries = list.compactMap { $0 as? [String: Any] }
        return .verdicts(expectedIDs.map { verdict(for: $0, in: entries) })
    }

    private static func verdict(for id: String, in entries: [[String: Any]]) -> ReviewCallVerdict {
        let mine = entries.filter { ($0["id"] as? String) == id }
        // Several entries for one id: the most cautious wins; among equals the first stays.
        guard let entry = mine.min(by: { caution(of: $0) < caution(of: $1) }) else {
            return ReviewCallVerdict(id: id, decision: .unsure, reason: missingEntryReason, rule: nil)
        }
        let judged = decision(in: entry)
        var reason = sanitiseReason((entry["reason"] as? String) ?? "")
        if reason.isEmpty {
            reason = judged == nil ? unusableDecisionReason : noReason
        }
        let rule = (entry["rule"] as? String).map { sanitiseReason($0, limit: 120) }.flatMap { $0.isEmpty ? nil : $0 }
        return ReviewCallVerdict(id: id, decision: judged ?? .unsure, reason: reason, rule: rule)
    }

    /// deny, then unsure, then allow; a malformed decision counts as unsure.
    private static func caution(of entry: [String: Any]) -> Int {
        switch decision(in: entry) {
        case .deny: return 0
        case .unsure, .none: return 1
        case .allow: return 2
        }
    }

    /// The entry's decision word, matched after trimming and lower-casing; nil when it is not one of the three.
    private static func decision(in entry: [String: Any]) -> ReviewDecision? {
        guard let word = (entry["decision"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        switch word {
        case "allow": return .allow
        case "deny": return .deny
        case "unsure": return .unsure
        default: return nil
        }
    }
}
