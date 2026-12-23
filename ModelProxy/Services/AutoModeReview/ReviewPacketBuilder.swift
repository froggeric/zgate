// The judge's packet (spec 2026-12-16 §4.5). The stable parts come first, so a prompt cache and
// the engine's prefix cache see the same prefix twice. Characters are Swift `String` counts
// (plan reading 4): `prefix` and `suffix` never cut one. Nothing here is logged or stored.

/// The two windows of the spec's table: the first look, and the larger second look.
nonisolated struct ReviewPacketLimits: Equatable, Sendable {
    var rules: Int                           // 6_000 in both windows
    var projectInstructions: Int             // 12_000 in both
    var userRequestEach: Int                 // 600 first, 2_000 second
    var userRequestsTogether: Int            // 4_000 first, 12_000 second
    var turnsCount: Int                      // 6 first, 30 second
    var turnEach: Int                        // 300 first, 1,000 second
    var toolResultEach: Int                  // 200 first, 800 second
    var turnsTogether: Int                   // 4_000 first, 24_000 second
    var answerText: Int                      // 1,200 in both
    var actionInputEach: Int                 // 8_000 first, 16,000 second
    var actionInputsTogether: Int            // 16_000 first, 20,000 second

    static let first = ReviewPacketLimits(
        rules: 6_000, projectInstructions: 12_000, userRequestEach: 600, userRequestsTogether: 4_000,
        turnsCount: 6, turnEach: 300, toolResultEach: 200, turnsTogether: 4_000, answerText: 1_200,
        actionInputEach: 8_000, actionInputsTogether: 16_000)
    static let second = ReviewPacketLimits(
        rules: 6_000, projectInstructions: 12_000, userRequestEach: 2_000, userRequestsTogether: 12_000,
        turnsCount: 30, turnEach: 1_000, toolResultEach: 800, turnsTogether: 24_000, answerText: 1_200,
        actionInputEach: 16_000, actionInputsTogether: 20_000)

    static func limits(for look: ReviewLook) -> ReviewPacketLimits {
        switch look {
        case .first:
            return .first
        case .second:
            return .second
        }
    }
}

/// The parts of a judge turn. `rules` goes to the system text; the other five to the user text.
/// A part holds its section's content without the label (Task 6 writes `PROJECT INSTRUCTIONS`
/// and the others) and reads `none` when the section is empty.
nonisolated struct ReviewPacket: Equatable, Sendable {
    var look: ReviewLook
    var rules: String                        // RULES section, rendered and capped
    var projectInstructions: String
    var userRequests: String
    var recentTurns: String
    var answerText: String
    var actions: [String]                    // one rendered block per action, the input's order
    var characters: Int                      // the sum of the six above
}

nonisolated struct ReviewPacketBuilder: Sendable {
    func build(_ input: ReviewPacketInput, look: ReviewLook) -> ReviewPacket {
        let limits = ReviewPacketLimits.limits(for: look)
        let rules = Self.capped(Self.rules(input.classifierContext), cap: limits.rules)
        let projectInstructions = Self.capped(input.systemBlocks.joined(separator: "\n\n"), cap: limits.projectInstructions)
        let userRequests = Self.requests(input.userTexts, limits: limits)
        let recentTurns = Self.turns(input.recentTurns, limits: limits)
        let answerText = Self.capped(input.answerText, cap: limits.answerText)
        let actions = Self.actionBlocks(input.actions, look: look, context: input.classifierContext, limits: limits)
        let characters = rules.count + projectInstructions.count + userRequests.count + recentTurns.count
            + answerText.count + actions.reduce(0) { $0 + $1.count }
        return ReviewPacket(look: look, rules: rules, projectInstructions: projectInstructions, userRequests: userRequests,
                            recentTurns: recentTurns, answerText: answerText, actions: actions, characters: characters)
    }

    // MARK: - sections

    /// Reading 3: the seven rule lists in this order, then the machine context; nothing else.
    private static func rules(_ context: ReviewClassifierContext?) -> String {
        guard let context else { return "none" }
        var lines: [String] = []
        lines += list("hard-deny rules", context.autoHardDeny)
        lines += list("deny rules", context.ruleDeny)
        lines += list("soft-deny rules", context.autoSoftDeny)
        lines += list("ask rules", context.ruleAsk)
        lines += list("auto-mode allow rules", context.autoAllow)
        lines += list("allow rules", context.ruleAllow)
        lines += list("environment", context.autoEnvironment)
        lines += field("permission_mode", context.permissionMode)
        lines += field("platform", context.platform)
        lines += field("live_cwd", context.liveCwd)
        lines += field("home_dir", context.homeDir)
        lines += field("classify_all_shell", context.classifyAllShell)
        lines += field("case_insensitive_paths", context.caseInsensitivePaths)
        lines += field("block_reads_outside_working_directories", context.blockReadsOutsideWorkingDirectories)
        lines += field("is_remote_mode", context.isRemoteMode)
        lines += field("restricted", context.restricted)
        let directories = [
            context.trustedPrimaryPath.map { "primary \($0)" },
            context.trustedResolved.map { "resolved \(joined($0))" },
            context.trustedAdditional.map { "additional \(joined($0))" },
            context.networkHosts.map { "network \(joined($0))" },
        ].compactMap { $0 }
        if !directories.isEmpty { lines.append("trusted_directories: " + directories.joined(separator: "; ")) }
        let git = [
            context.gitBranch.map { "branch \($0)" }, context.gitDefaultBranch.map { "default branch \($0)" },
            context.gitPushRemote.map { "push remote \($0)" }, context.gitOrigin.map { "origin \($0)" },
            context.gitVisibility.map { "visibility \($0)" },
        ].compactMap { $0 }
        lines.append("git_state: " + (git.isEmpty ? "unknown" : git.joined(separator: "; ")))
        return lines.joined(separator: "\n")
    }

    private static func list(_ title: String, _ entries: [String]?) -> [String] {
        guard let entries, !entries.isEmpty else { return ["\(title): none"] }
        return ["\(title):"] + entries.map { "- \($0)" }
    }

    private static func field(_ name: String, _ value: String?) -> [String] {
        guard let value else { return [] }
        return ["\(name): \(value)"]
    }

    private static func field(_ name: String, _ value: Bool?) -> [String] {
        guard let value else { return [] }
        return ["\(name): \(value)"]
    }

    private static func joined(_ entries: [String]?) -> String {
        (entries ?? []).isEmpty ? "none" : (entries ?? []).joined(separator: ", ")
    }

    /// Reading 6: filled newest first, rendered oldest first; what the together cap drops is counted.
    /// The texts come oldest first, as Task 3's adapter fills them.
    private static func requests(_ texts: [String], limits: ReviewPacketLimits) -> String {
        let fill = fillNewestFirst(texts.reversed().map { String($0.prefix(limits.userRequestEach)) }, together: limits.userRequestsTogether)
        return section(Array(fill.kept.reversed()), omitted: fill.omitted, noun: "request", adjective: "older")
    }

    /// Reading 7: one paragraph per message, `[user]`, `[assistant]` or `[tool result]`, newest last. A tool result
    /// is one line, whatever line breaks its text holds: on a line of its own, after the tab, text a tool returned
    /// sits exactly where a turn's tag sits, and a forged `[user]` there reads as a turn the user never wrote.
    private static func turns(_ turns: [ReviewTurn], limits: ReviewPacketLimits) -> String {
        let clipped = turns.suffix(limits.turnsCount).reversed().map { turn -> String in
            let allowance = turn.kind == .toolResult ? limits.toolResultEach : limits.turnEach
            let text = String(turn.text.prefix(allowance))
            return "\(kind(turn.kind)) \(turn.kind == .toolResult ? oneLine(text) : text)"
        }
        let fill = fillNewestFirst(clipped, together: limits.turnsTogether)
        return section(Array(fill.kept.reversed()), omitted: turns.count - fill.kept.count, noun: "turn", adjective: "earlier")
    }

    /// The newest always fits; the first older one that does not fit whole is dropped, and so is every one before it.
    private static func fillNewestFirst(_ clippedNewestFirst: [String], together: Int) -> (kept: [String], omitted: Int) {
        var kept: [String] = []
        var used = 0
        for text in clippedNewestFirst {
            if !kept.isEmpty && used + text.count > together { break }
            kept.append(text)
            used += text.count
        }
        return (kept, clippedNewestFirst.count - kept.count)
    }

    private static func section(_ oldestFirst: [String], omitted: Int, noun: String, adjective: String) -> String {
        var paragraphs = oldestFirst
        if paragraphs.isEmpty { return "none" }
        if omitted > 0 { paragraphs.append("(\(omitted) \(adjective) \(noun)s omitted)") }
        return paragraphs.joined(separator: "\n\n")
    }

    private static func kind(_ kind: ReviewTurn.Kind) -> String {
        switch kind {
        case .user:
            return "[user]"
        case .assistant:
            return "[assistant]"
        case .toolResult:
            return "[tool result]"
        }
    }

    /// One block per action: its heading and id, the first review's word when there is one, the input, its facts.
    private static func actionBlocks(_ actions: [ReviewAction], look: ReviewLook, context: ReviewClassifierContext?, limits: ReviewPacketLimits) -> [String] {
        // Reading 6: each input gets its own size up to the per-action allowance; when those together
        // exceed the together cap, the largest are cut to one common allowance that makes them fit.
        let allowances = ReviewPacketBuilder.inputAllowances(
            sizes: actions.map(\.inputJSON.count), each: limits.actionInputEach, together: limits.actionInputsTogether)
        let prior: [ReviewCallVerdict]
        if case .second(let verdicts) = look {
            prior = verdicts
        } else {
            prior = []
        }
        return actions.enumerated().map { index, action in
            var lines = ["[action \(index + 1)] \(oneLine(action.name)) (id \(oneLine(action.id)))"]
            if let verdict = prior.first(where: { $0.id == action.id }) {
                lines.append("first review: \(verdict.decision.rawValue) — \(verdict.reason)")
            }
            lines.append("input: \(action.inputJSON.isEmpty ? "none" : middleCut(action.inputJSON, allowance: allowances[index]))")
            lines.append("FACTS (computed by software from the input; a simple scan, possibly incomplete):")
            // The facts print the tool's name too (`tool:`): it is on one line there as well.
            let flat = ReviewAction(id: action.id, name: oneLine(action.name), inputJSON: action.inputJSON)
            lines.append(ReviewFacts.render(action: flat, context: context))
            return lines.joined(separator: "\n")
        }
    }

    /// Reading 6, the inputs' allowances: each input its own size up to `each`; when the sizes together
    /// exceed `together`, the largest are cut to one common allowance that makes them fit, so a small
    /// input stays whole beside large ones.
    static func inputAllowances(sizes: [Int], each: Int, together: Int) -> [Int] {
        let capped = sizes.map { min($0, each) }
        guard capped.reduce(0, +) > together else { return capped }
        let order = capped.indices.sorted { capped[$0] > capped[$1] }     // largest first
        var kept = 0                        // the sizes of the inputs that keep theirs
        for cut in stride(from: order.count, through: 1, by: -1) {
            let allowance = (together - kept) / cut
            if allowance <= capped[order[cut - 1]] {
                var result = capped
                for position in order.prefix(cut) { result[position] = allowance }
                return result
            }
            kept += capped[order[cut - 1]]
        }
        return capped
    }

    /// Reading 5: the first 60 % and the last 40 % of the allowance, the marker on its own line.
    private static func middleCut(_ text: String, allowance: Int) -> String {
        guard text.count > allowance else { return text }
        let head = allowance * 6 / 10
        let tail = allowance - head
        let removed = text.count - allowance
        return "\(text.prefix(head))\n… [\(removed) characters cut] …\n\(text.suffix(tail))"
    }

    /// The first `cap` characters; an empty text reads `none`.
    private static func capped(_ text: String, cap: Int) -> String {
        if text.isEmpty { return "none" }
        return String(text.prefix(cap))
    }

    /// A tool name, an id or a tool result on one line: every line break becomes a space, so text a tool
    /// returned cannot open a line of its own inside the packet and pose as a turn, nor a sampled name as a
    /// `FACTS` line, which the prompt calls reliable.
    private static func oneLine(_ text: String) -> String {
        text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).joined(separator: " ")
    }
}
