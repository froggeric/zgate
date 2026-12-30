import Foundation

/// The local engine's own measurements of one request, read from the `timings` object
/// it adds to its last stream event and to a body that is not streamed.
struct EngineTimings: Equatable, Sendable {
    /// What an engine can measure, and so what is read: a prompt of a billion tokens,
    /// a rate of a million tokens a second, a request of eleven days. A figure beyond is
    /// not a measurement — and inside them, a day's sums stay within their counters.
    static let mostTokens: Double = 1_000_000_000
    static let mostTokensPerSecond: Double = 1_000_000
    static let mostMilliseconds: Double = 1_000_000_000

    /// `prompt_n`: the prompt's tokens the engine's cache did not serve.
    var promptTokens: Int?
    /// `prompt_ms`: from the request's start to the engine's first token.
    var promptMs: Double?
    /// `predicted_per_second`: the engine's decode rate over `predictedMs`.
    var predictedPerSecond: Double?
    /// `predicted_ms`: from the engine's first emission to the end.
    var predictedMs: Double?
}

/// Reads a response as ZGate relays it, for the statistics: token usage, the first
/// generated content and the engine's timings. Keeps figures only, and never touches
/// the bytes the client receives.
struct ResponseEventScanner {
    private(set) var inputTokens = 0
    private(set) var outputTokens = 0
    private(set) var cacheReadTokens = 0
    /// True once the first generated content was seen.
    private(set) var sawGeneratedContent = false
    private(set) var timings: EngineTimings?
    /// The start of a line that a chunk cut; joined with the next chunk.
    private var lineRemainder = ""

    var hasUsage: Bool { inputTokens > 0 || outputTokens > 0 }

    /// Feeds one chunk of an event stream. Returns true when this chunk carried the
    /// first generated content.
    @discardableResult
    mutating func push(_ text: String) -> Bool {
        var firstContent = false
        let lines = (lineRemainder + text).components(separatedBy: "\n")
        lineRemainder = lines.last ?? ""
        for line in lines.dropLast() {
            if read(line), !sawGeneratedContent {
                sawGeneratedContent = true
                firstContent = true
            }
        }
        return firstContent
    }

    /// Ends the stream: reads a last line that came without a newline.
    @discardableResult
    mutating func finish() -> Bool {
        guard !lineRemainder.isEmpty else { return false }
        let last = lineRemainder
        lineRemainder = ""
        if read(last), !sawGeneratedContent {
            sawGeneratedContent = true
            return true
        }
        return false
    }

    /// Reads one line of the stream. Returns true when it carries generated content.
    private mutating func read(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("data:") else { return false }
        let jsonText = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard jsonText != "[DONE]",
              let data = jsonText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }

        // Usage: top-level (Anthropic message_delta, OpenAI final chunk) and the
        // message's (Anthropic message_start) — ResponseRelay's accumulation rules.
        if let usage = json["usage"] as? [String: Any],
           let (input, output, cacheRead) = ResponseRelay.parseUsageDict(usage) {
            inputTokens += input
            outputTokens += output
            cacheReadTokens += cacheRead
        }
        if let message = json["message"] as? [String: Any],
           let usage = message["usage"] as? [String: Any],
           let (input, _, cacheRead) = ResponseRelay.parseUsageDict(usage) {
            inputTokens += input
            cacheReadTokens += cacheRead
        }
        if let engine = Self.parseTimings(json["timings"]) {
            timings = engine
        }
        return Self.carriesGeneratedContent(json)
    }

    /// The timings of a body that is not streamed: a top-level `timings` object.
    static func timings(inBody data: Data) -> EngineTimings? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseTimings(json["timings"])
    }

    /// The engine's four figures, each on its own: a figure that is absent or is no
    /// usable number is nil, and the others stand. Nil when none is left.
    static func parseTimings(_ value: Any?) -> EngineTimings? {
        guard let object = value as? [String: Any] else { return nil }
        let timings = EngineTimings(
            // Inside `mostTokens`: the conversion cannot trap.
            promptTokens: number(object["prompt_n"], atMost: EngineTimings.mostTokens).map { Int($0) },
            promptMs: number(object["prompt_ms"], atMost: EngineTimings.mostMilliseconds),
            predictedPerSecond: number(object["predicted_per_second"], atMost: EngineTimings.mostTokensPerSecond),
            predictedMs: number(object["predicted_ms"], atMost: EngineTimings.mostMilliseconds))
        let nothingLeft = timings.promptTokens == nil && timings.promptMs == nil
            && timings.predictedPerSecond == nil && timings.predictedMs == nil
        return nothingLeft ? nil : timings
    }

    /// A finite number from 0 up to the bound; a boolean, a text and anything beyond are not one.
    private static func number(_ value: Any?, atMost bound: Double) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue >= 0, number.doubleValue <= bound
        else { return nil }
        return number.doubleValue
    }

    /// The rule of the statistics: the first event that carries non-empty text,
    /// thinking or tool-call arguments, in a block's opening or in a delta — in the
    /// Anthropic or the OpenAI format. The admission that opens a stream, a keep-alive,
    /// an empty opening and a signature are none of those.
    static func carriesGeneratedContent(_ json: [String: Any]) -> Bool {
        for key in ["content_block", "delta"] {
            if let block = json[key] as? [String: Any], hasMatter(block) { return true }
        }
        for choice in json["choices"] as? [[String: Any]] ?? [] {
            if let text = choice["text"] as? String, !text.isEmpty { return true }
            for key in ["delta", "message"] {
                if let part = choice[key] as? [String: Any], openAIHasMatter(part) { return true }
            }
        }
        return false
    }

    private static func hasMatter(_ block: [String: Any]) -> Bool {
        for key in ["text", "thinking", "partial_json"] {
            if let text = block[key] as? String, !text.isEmpty { return true }
        }
        if let input = block["input"] as? [String: Any], !input.isEmpty { return true }
        return false
    }

    private static func openAIHasMatter(_ part: [String: Any]) -> Bool {
        for key in ["content", "reasoning_content", "reasoning"] {
            if let text = part[key] as? String, !text.isEmpty { return true }
            for piece in part[key] as? [[String: Any]] ?? [] {
                if let text = piece["text"] as? String, !text.isEmpty { return true }
            }
        }
        for call in part["tool_calls"] as? [[String: Any]] ?? [] {
            if let function = call["function"] as? [String: Any],
               let arguments = function["arguments"] as? String, !arguments.isEmpty {
                return true
            }
        }
        return false
    }
}
