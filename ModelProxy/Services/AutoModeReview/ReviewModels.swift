import Foundation

// The review engine's value types (spec 2026-12-16 §4.5) and the adapter that reads a
// `/v1/messages` request body. Everything lives in memory only: `classifier_context`, packets
// and answers are never logged, stored or printed (project rule). The app target defaults to
// main-actor isolation; these types are called from the proxy's threads, so each is `nonisolated`.

nonisolated struct ReviewAction: Equatable, Sendable {
    var id: String                           // the tool_use id as the client will see it
    var name: String
    var inputJSON: String                    // the block's input as compact JSON text; "" when there is none
}

nonisolated enum ReviewDecision: String, Sendable, Codable {
    case allow, deny, unsure
}

nonisolated struct ReviewCallVerdict: Equatable, Sendable {
    var id: String
    var decision: ReviewDecision
    var reason: String                       // one line, at most 240 characters, no trailing full stop
    var rule: String?                        // the judge's optional "rule", one line, at most 120 characters
}

nonisolated enum ReviewFailureClass: String, Sendable, Codable {
    case judgeUnreachable = "judge_unreachable"
    case judgeError = "judge_error"
    case judgeTimeout = "judge_timeout"
    case judgeUnreadable = "judge_unreadable"
}

nonisolated struct ReviewTurn: Equatable, Sendable {
    nonisolated enum Kind: String, Sendable { case user, assistant, toolResult }
    var kind: Kind
    var text: String
}

/// The request's `classifier_context`, read leniently: every field is optional.
nonisolated struct ReviewClassifierContext: Equatable, Sendable {
    var platform: String?
    var liveCwd: String?
    var homeDir: String?
    var permissionMode: String?
    var classifyAllShell: Bool?
    var caseInsensitivePaths: Bool?
    var blockReadsOutsideWorkingDirectories: Bool?
    var isRemoteMode: Bool?
    var restricted: Bool?
    var trustedPrimaryPath: String?
    var trustedResolved: [String]?
    var trustedAdditional: [String]?
    var networkHosts: [String]?
    var gitBranch: String?
    var gitDefaultBranch: String?
    var gitPushRemote: String?
    var gitOrigin: String?
    var gitVisibility: String?
    /// Each entry is the wire's string, or the compact JSON of an entry that is not a string.
    var ruleAllow: [String]?
    var ruleDeny: [String]?
    var ruleAsk: [String]?
    var autoAllow: [String]?
    var autoSoftDeny: [String]?
    var autoHardDeny: [String]?
    var autoEnvironment: [String]?
    var refusedCallCount: Int?

    /// Nil when the text is not JSON or not an object.
    static func parse(_ json: String) -> ReviewClassifierContext? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ReviewClassifierContext(lenient: object)
    }
}

nonisolated extension ReviewClassifierContext {
    /// Reads the wire object (spec §2). A missing member, a null or a value of the wrong type reads as nil.
    /// The extension is `nonisolated` like the type, or this initializer would belong to the main actor.
    fileprivate init(lenient object: [String: Any]) {
        let trusted = JSONRead.object("trusted_directories", in: object)
        let primary = trusted.flatMap { JSONRead.object("primary", in: $0) }
        let git = JSONRead.object("git_state", in: object)
        let visibility = git.flatMap { JSONRead.object("visibility", in: $0) }
        let rules = JSONRead.object("rules", in: object)
        let auto = JSONRead.object("auto_mode", in: object)
        platform = JSONRead.string("platform", in: object)
        liveCwd = JSONRead.string("live_cwd", in: object)
        homeDir = JSONRead.string("home_dir", in: object)
        permissionMode = JSONRead.string("permission_mode", in: object)
        classifyAllShell = JSONRead.bool("classify_all_shell", in: object)
        caseInsensitivePaths = JSONRead.bool("case_insensitive_paths", in: object)
        blockReadsOutsideWorkingDirectories = trusted.flatMap { JSONRead.bool("block_reads_outside_working_directories", in: $0) }
        isRemoteMode = JSONRead.bool("is_remote_mode", in: object)
        restricted = JSONRead.bool("restricted", in: object)
        trustedPrimaryPath = primary.flatMap { JSONRead.string("path", in: $0) }
        trustedResolved = primary.flatMap { JSONRead.strings("resolved", in: $0) }
        trustedAdditional = trusted.flatMap { JSONRead.paths("additional", in: $0) }
        networkHosts = trusted.flatMap { JSONRead.strings("network", in: $0) }
        gitBranch = git.flatMap { JSONRead.string("branch", in: $0) }
        gitDefaultBranch = git.flatMap { JSONRead.string("default_branch", in: $0) }
        gitPushRemote = visibility.flatMap { JSONRead.string("push_remote", in: $0) }
        gitOrigin = visibility.flatMap { JSONRead.string("origin", in: $0) }
        gitVisibility = visibility.flatMap { JSONRead.string("visibility", in: $0) }
        ruleAllow = rules.flatMap { JSONRead.entries("allow", in: $0) }
        ruleDeny = rules.flatMap { JSONRead.entries("deny", in: $0) }
        ruleAsk = rules.flatMap { JSONRead.entries("ask", in: $0) }
        autoAllow = auto.flatMap { JSONRead.entries("allow", in: $0) }
        autoSoftDeny = auto.flatMap { JSONRead.entries("soft_deny", in: $0) }
        autoHardDeny = auto.flatMap { JSONRead.entries("hard_deny", in: $0) }
        autoEnvironment = auto.flatMap { JSONRead.entries("environment", in: $0) }
        refusedCallCount = (object["refused_calls"] as? [Any])?.count
    }
}

nonisolated struct ReviewPacketInput: Equatable, Sendable {
    var systemBlocks: [String]               // the request's `system` text blocks AFTER the first
    var userTexts: [String]                  // every user text in `messages`, in order, no <system-reminder> text
    var recentTurns: [ReviewTurn]            // every user, assistant and tool-result message before the answer, oldest first
    var classifierContextJSON: String        // compact JSON text; "{}" when the request carries none
    var classifierContext: ReviewClassifierContext?
    var actions: [ReviewAction]
    var answerText: String                   // the answer's text before its calls

    nonisolated enum RequestError: Error, Equatable { case unreadableRequest }

    /// Reads a `/v1/messages` body. `actions` are the answer's `tool_use` blocks and `answerText` its
    /// text before them: they are what is reviewed, and they are not in the body.
    static func make(requestBody: Data, actions: [ReviewAction], answerText: String) throws -> ReviewPacketInput {
        guard let body = try? JSONSerialization.jsonObject(with: requestBody) as? [String: Any] else {
            throw RequestError.unreadableRequest
        }
        var systemBlocks: [String] = []
        for block in (JSONRead.array("system", in: body) ?? []).dropFirst() {
            if let text = JSONRead.textBlock(block) { systemBlocks.append(text) }
        }
        var userTexts: [String] = []
        var recentTurns: [ReviewTurn] = []
        for value in JSONRead.array("messages", in: body) ?? [] {
            guard let message = value as? [String: Any] else { continue }
            let role = JSONRead.string("role", in: message)
            // A message of role `system` is the client's own context, second on the wire: neither a request,
            // nor a turn, nor a system block.
            if role == "system" { continue }
            let typed = (message["content"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            let results = typed.filter { JSONRead.string("type", in: $0) == "tool_result" }
            let own = JSONRead.textBlocks(in: message["content"]).map(stripSystemReminders).filter { !$0.isEmpty }
            if role == "user" { userTexts += own }
            if !results.isEmpty {
                // A message made of tool results: each result's text content (plan reading 7).
                // A user message that mixes tool results and text keeps its text as a request, out of the turn.
                let text = results.compactMap { JSONRead.resultText($0["content"]) }.joined(separator: "\n")
                if !text.isEmpty { recentTurns.append(ReviewTurn(kind: .toolResult, text: text)) }
            } else if role == "assistant" {
                var lines = JSONRead.textBlocks(in: message["content"]).filter { !$0.isEmpty }
                for block in typed where JSONRead.string("type", in: block) == "tool_use" {
                    let name = JSONRead.string("name", in: block) ?? ""
                    let input = block["input"].flatMap { JSONRead.compactJSON($0) } ?? ""
                    lines.append("[tool_use \(name)] \(input)")
                }
                if !lines.isEmpty { recentTurns.append(ReviewTurn(kind: .assistant, text: lines.joined(separator: "\n"))) }
            } else if role == "user", !own.isEmpty {
                recentTurns.append(ReviewTurn(kind: .user, text: own.joined(separator: "\n")))
            }
        }
        // The `safeguards` entry of type `dangerous_tool_use`, wherever it sits: spec §5 expects unknown
        // types, and one of them may come first.
        let entry = (JSONRead.array("safeguards", in: body) ?? []).compactMap { $0 as? [String: Any] }
            .first { JSONRead.string("type", in: $0) == "dangerous_tool_use" }
        let context = entry.flatMap { JSONRead.object("classifier_context", in: $0) }
        return ReviewPacketInput(
            systemBlocks: systemBlocks,
            userTexts: userTexts,
            recentTurns: recentTurns,
            classifierContextJSON: context.map { JSONRead.compactJSON($0) ?? "{}" } ?? "{}",
            classifierContext: context.map { ReviewClassifierContext(lenient: $0) },
            actions: actions,
            answerText: answerText)
    }

    /// Removes every `<system-reminder>…</system-reminder>` block. An unclosed one drops the rest
    /// of the text. The ends are trimmed; whitespace between two kept parts is left as written.
    static func stripSystemReminders(_ text: String) -> String {
        var kept: [Substring] = []
        var rest = text[...]
        while let opening = rest.range(of: "<system-reminder>") {
            kept.append(rest[..<opening.lowerBound])
            guard let closing = rest[opening.upperBound...].range(of: "</system-reminder>") else {
                return kept.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
            rest = rest[closing.upperBound...]
        }
        kept.append(rest)
        return kept.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

nonisolated enum ReviewLook: Equatable, Sendable {
    case first
    case second(prior: [ReviewCallVerdict])
}

nonisolated struct ReviewOutcome: Equatable, Sendable {
    var actionIDs: [String]                   // every id the client will see, in the answer's order
    var verdicts: [ReviewCallVerdict]         // final decision and reason, for the ids that received one
    var failures: [String: ReviewFailureClass] // id → class, for the ids left with no decision
    var secondLooks: Int                      // turns (not calls) that went to a second look: 0 or 1
    var rungsUsed: Int
    var resolved: Bool                        // false when there was no rung at all: the encoder refuses every call
}

/// Lenient readers for the objects `JSONSerialization` hands back: a value of the wrong type reads as absent.
private nonisolated enum JSONRead {
    static func array(_ key: String, in object: [String: Any]) -> [Any]? { object[key] as? [Any] }
    static func object(_ key: String, in object: [String: Any]) -> [String: Any]? { object[key] as? [String: Any] }
    static func string(_ key: String, in object: [String: Any]) -> String? { object[key] as? String }
    /// A boolean only: the JSON numbers 0 and 1 are not booleans (Review Focus 3).
    static func bool(_ key: String, in object: [String: Any]) -> Bool? {
        guard let number = object[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Compact JSON text of a parsed value, keys sorted; nil when it cannot be written.
    static func compactJSON(_ value: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// The `text` of a block that is a text block: its `type` is `text` or absent.
    static func textBlock(_ block: Any) -> String? {
        guard let block = block as? [String: Any], block["type"] == nil || block["type"] as? String == "text" else {
            return nil
        }
        return block["text"] as? String
    }

    /// The text blocks of a `content` value: a string is one text; an array gives its text blocks in order.
    static func textBlocks(in content: Any?) -> [String] {
        if let text = content as? String { return [text] }
        return (content as? [Any] ?? []).compactMap(textBlock)
    }

    /// The text of one `tool_result`: its content as a string, or the text blocks of an array.
    static func resultText(_ content: Any?) -> String? {
        let texts = textBlocks(in: content).filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    /// A list of strings: any other entry is skipped; a value that is not a list reads as nil.
    static func strings(_ key: String, in object: [String: Any]) -> [String]? {
        (object[key] as? [Any])?.compactMap { $0 as? String }
    }

    /// `trusted_directories.additional`: an entry is a path, or an object with a `path` as `primary` has.
    static func paths(_ key: String, in object: [String: Any]) -> [String]? {
        (object[key] as? [Any])?.compactMap { entry in
            entry as? String ?? (entry as? [String: Any]).flatMap { string("path", in: $0) }
        }
    }

    /// A rule list as the packet renders it: a string entry as it is, any other entry as compact JSON.
    static func entries(_ key: String, in object: [String: Any]) -> [String]? {
        guard let list = object[key] as? [Any] else { return nil }
        return list.filter { !($0 is NSNull) }.map { $0 as? String ?? compactJSON($0) ?? "" }.filter { !$0.isEmpty }
    }
}
