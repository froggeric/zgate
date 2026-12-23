import Foundation

// Auto-mode safety review (spec 2026-12-16 §4.10): where the judges come from, which decisions
// get a second look, and the ladder's time budget. Decoded with defaults like `WebSearchConfig`
// and with no migration: a config.json written before the review has no key and reads as the
// defaults.

/// Where the review's judges come from: the automatic ladder of §4.3, or one chosen alias.
enum ReviewJudgeMode: Equatable, Sendable {
    case automatic
    case fixed(modelAlias: String)
}

/// Which first-look decisions go to a second look (§4.3, "Second look").
enum ReviewSecondLookPolicy: String, Codable, Sendable {
    case doubtAndBlock = "doubtAndBlock"
    case doubt = "doubt"
    case never = "never"
}

struct AutoModeReviewConfig: Equatable, Sendable {
    var enabled: Bool = true
    var judgeMode: ReviewJudgeMode = .automatic
    var fastTierAlias: String = "haiku"
    var strongTierAlias: String = "sonnet"
    var secondLook: ReviewSecondLookPolicy = .doubtAndBlock
    var timeBudgetSeconds: Int = 25          // 5...120; a stored value outside is clamped when decoded

    private enum CodingKeys: String, CodingKey {
        case enabled, judgeMode, fastTierAlias, strongTierAlias, secondLook, timeBudgetSeconds
    }
}

extension AutoModeReviewConfig: Codable {
    private enum FixedKeys: String, CodingKey { case fixed }

    /// A missing, null or unknown value reads as its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        judgeMode = Self.readJudgeMode(c) ?? .automatic
        fastTierAlias = (try? c.decodeIfPresent(String.self, forKey: .fastTierAlias)) ?? "haiku"
        strongTierAlias = (try? c.decodeIfPresent(String.self, forKey: .strongTierAlias)) ?? "sonnet"
        secondLook = (try? c.decodeIfPresent(ReviewSecondLookPolicy.self, forKey: .secondLook)) ?? .doubtAndBlock
        timeBudgetSeconds = min(max((try? c.decodeIfPresent(Int.self, forKey: .timeBudgetSeconds)) ?? 25, 5), 120)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        switch judgeMode {
        case .automatic:
            try c.encode("automatic", forKey: .judgeMode)
        case .fixed(let modelAlias):
            try c.encode(["fixed": modelAlias], forKey: .judgeMode)
        }
        try c.encode(fastTierAlias, forKey: .fastTierAlias)
        try c.encode(strongTierAlias, forKey: .strongTierAlias)
        try c.encode(secondLook, forKey: .secondLook)
        try c.encode(timeBudgetSeconds, forKey: .timeBudgetSeconds)
    }

    /// `judgeMode` is `"automatic"` or `{"fixed": "<alias>"}`; anything else reads as nil.
    private static func readJudgeMode(_ c: KeyedDecodingContainer<CodingKeys>) -> ReviewJudgeMode? {
        if let text = try? c.decodeIfPresent(String.self, forKey: .judgeMode) {
            return text == "automatic" ? .automatic : nil
        }
        if let fixed = try? c.nestedContainer(keyedBy: FixedKeys.self, forKey: .judgeMode),
           let modelAlias = try? fixed.decode(String.self, forKey: .fixed) {
            return .fixed(modelAlias: modelAlias)
        }
        return nil
    }
}
