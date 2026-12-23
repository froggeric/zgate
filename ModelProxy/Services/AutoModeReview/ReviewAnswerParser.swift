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

    /// The bounds of the search in other text: opening braces tried as a start, and for each of them
    /// closing braces tried as the close. An answer of 2,048 tokens holds fewer than either; a text of
    /// nothing but braces reaches them, and is then `unreadable`, never a merge of what was read first.
    private static let searchStarts = 16
    private static let searchCloses = 256

    /// `unreadable` when the text holds no JSON object with a `verdicts` array (reading 1: its calls get
    /// no decision from that rung); otherwise exactly one verdict per expected id, in the expected ids'
    /// order. A missing or malformed entry is `unsure`.
    ///
    /// Text outside the outer braces is ignored (reading 8). Every object with a `verdicts` array counts,
    /// wherever it sits: in prose, in a code fence, before or after another object (an echo of the answer's
    /// format, a second object that revises the first). Their entries count together.
    /// What is merged is exact: a text that begins with `[` is not an answer, and a text the search cannot
    /// examine within its bounds is `unreadable`.
    static func parse(_ text: String, expectedIDs: [String]) -> ReviewParsedAnswer {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 1. The whole text is the object.
        if let list = jsonObject(trimmed)?["verdicts"] as? [Any] {
            return verdicts(in: list, expectedIDs: expectedIDs)
        }
        // 2. The object sits in other text. A text that begins with `[` is never an answer (the plan's
        //    stricter reading of the spec: a JSON array is not the format); in other text, brackets around
        //    an object are ignored like any text outside the braces. Each `{` is tried as a start, at most
        //    `searchStarts` times. For each, the `}`s after it are tried as the close, from the nearest, at
        //    most `searchCloses` times: a slice that parses to an object with a `verdicts` array gives its
        //    entries, and the search for the next object starts after its close. A brace a bound leaves
        //    untried makes the text `unreadable`: an object it belongs to would be missing from the merge.
        guard trimmed.first != "[" else { return .unreadable }
        var entries: [[String: Any]] = []
        var found = false
        var complete = true
        var examined = 0
        var from = trimmed.startIndex
        for _ in 0..<searchStarts {
            guard let open = trimmed[from...].firstIndex(of: "{") else { break }
            examined += 1
            var after = trimmed.index(after: open)
            var next = after
            var tries = 0
            var hit = false
            for _ in 0..<searchCloses {
                guard let close = trimmed[after...].firstIndex(of: "}") else { break }
                tries += 1
                if let list = jsonObject(String(trimmed[open...close]))?["verdicts"] as? [Any] {
                    entries += list.compactMap { $0 as? [String: Any] }
                    found = true
                    hit = true
                    next = trimmed.index(after: close)
                    break
                }
                after = trimmed.index(after: close)
            }
            if !hit, tries == searchCloses, trimmed[after...].contains("}") { complete = false }
            from = next
        }
        if examined == searchStarts, trimmed[from...].contains("{") { complete = false }
        guard found, complete else { return .unreadable }
        return .verdicts(expectedIDs.map { verdict(for: $0, in: entries) })
    }

    /// Collapses a judge's reason to one line: every run of white space (newlines included) becomes one
    /// space, control and format characters are removed, trailing full stops go, and the line is cut at
    /// `limit` characters, never inside one.
    static func sanitiseReason(_ text: String, limit: Int = 240) -> String {
        var line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // A control or format character that is not white space (an escape sequence, a bell, a bidi
        // override, a zero-width space) has no place in a line the user reads.
        line.unicodeScalars.removeAll { scalar in
            scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
        }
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

    private static func verdicts(in list: [Any], expectedIDs: [String]) -> ReviewParsedAnswer {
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
