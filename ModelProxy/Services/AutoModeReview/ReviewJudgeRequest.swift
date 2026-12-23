import Foundation

/// One judge turn (spec §4.4): a non-streaming `/v1/messages` request body that ZGate builds itself.
/// It holds the review packet, which stays in memory: never logged, never stored.
nonisolated struct ReviewJudgeRequest: Equatable, Sendable {
    var model: String                        // the rung's alias, as a client names it
    var maxTokens: Int                       // a first look: 512 for one action, 160 more per extra one; a second: 2_048 at least
    var disableThinking: Bool
    var system: String                       // one text block
    var user: String                         // one user message

    /// The Anthropic-format JSON of one non-streaming judge turn: `model`, `max_tokens`, `stream: false`,
    /// `system` (one text block with one ephemeral cache breakpoint) and `messages` (one user text block);
    /// `thinking: {"type": "disabled"}` only when `disableThinking`. Never `tools`, never `safeguards`,
    /// so a judge turn cannot trigger a review.
    func bodyData() throws -> Data {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": false,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": [["role": "user", "content": [["type": "text", "text": user]]]],
        ]
        if disableThinking {
            body["thinking"] = ["type": "disabled"]
        }
        // Sorted keys: the same request gives the same bytes, so the judge's prompt cache sees the same prefix.
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}
