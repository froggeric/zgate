import Foundation
import Testing
@testable import ZGate

/// The event scan behind the statistics (spec §3.1–3.2 and §11): what counts as the
/// first generated content, and the local engine's `timings`.
@Suite struct ResponseEventScannerTests {

    // MARK: - Fixtures

    /// The frames of a local request in the engine's own shape (Splash 1.9.3-m1): the
    /// stream opens at admission, a ping carries the prompt's progress while it is
    /// processed, the block opens empty, then the deltas come; the last event carries
    /// `usage` and `timings`.
    private static let messageStart =
        "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":31,\"cache_read_input_tokens\":12}}}\n\n"
    private static let ping =
        "event: ping\ndata: {\"type\":\"ping\",\"prompt_progress\":{\"processed\":400,\"total\":3214}}\n\n"
    private static let emptyOpening =
        "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
    private static let textDelta =
        "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"H\"}}\n\n"
    private static let blockStop =
        "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
    private static let messageDelta =
        "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":47},\"timings\":{\"prompt_n\":3202,\"prompt_ms\":996.5,\"prompt_per_second\":3214.3,\"predicted_n\":47,\"predicted_ms\":1500.0,\"predicted_per_second\":30.5,\"cache_n\":12}}\n\n"
    private static let messageStop =
        "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"

    private static let engineTimings = EngineTimings(
        promptTokens: 3_202, promptMs: 996.5, predictedPerSecond: 30.5, predictedMs: 1_500)

    /// An SSE `data:` line carrying `event`.
    private static func line(_ event: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: event)) ?? Data()
        return "data: \(String(decoding: data, as: UTF8.self))\n\n"
    }

    // MARK: - First generated content

    /// Spec §3.1: the admission, a keep-alive and an empty opening are not content.
    @Test func theFirstGeneratedContentIsTheFirstDelta() {
        let frames = [
            Self.messageStart, Self.ping, Self.emptyOpening, Self.textDelta,
            Self.blockStop, Self.messageDelta, Self.messageStop,
        ]
        var scanner = ResponseEventScanner()
        var firstContent: [Bool] = []
        for frame in frames {
            firstContent.append(scanner.push(frame))
        }
        #expect(firstContent == [false, false, false, true, false, false, false])
        #expect(scanner.sawGeneratedContent)

        #expect(scanner.inputTokens == 43)  // folded: 31 fresh and 12 re-read
        #expect(scanner.cacheReadTokens == 12)
        #expect(scanner.outputTokens == 47)
        #expect(scanner.timings == Self.engineTimings)
    }

    /// Spec §3.1: non-empty text, thinking or tool-call arguments, in an opening or
    /// in a delta, in either format.
    @Test func textThinkingAndToolCallArgumentsCountAsContent() {
        let content: [(shape: String, event: [String: Any])] = [
            ("a text opening", ["type": "content_block_start", "content_block": ["type": "text", "text": "Ready"]]),
            ("a text delta", ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "H"]]),
            ("a thinking delta", ["type": "content_block_delta", "delta": ["type": "thinking_delta", "thinking": "hmm"]]),
            ("a tool-call argument delta", [
                "type": "content_block_delta", "delta": ["type": "input_json_delta", "partial_json": "{\"city\"}"],
            ]),
            ("a tool call that opens with arguments", [
                "type": "content_block_start",
                "content_block": ["type": "tool_use", "id": "toolu_1", "name": "lookup", "input": ["city": "Paris"]],
            ]),
            ("an OpenAI content delta", ["type": "chat.completion.chunk", "choices": [["index": 0, "delta": ["content": "H"]]]]),
            ("an OpenAI reasoning delta", [
                "type": "chat.completion.chunk", "choices": [["index": 0, "delta": ["reasoning_content": "hmm"]]],
            ]),
            ("an OpenAI tool-call argument delta", [
                "type": "chat.completion.chunk",
                "choices": [["index": 0, "delta": ["tool_calls": [["index": 0, "function": ["arguments": "{\"ci\""]]]]]],
            ]),
        ]
        for (shape, event) in content {
            var scanner = ResponseEventScanner()
            let found = scanner.push(Self.line(event))
            #expect(found, "no content found in \(shape)")
        }
    }

    /// Spec §3.1: what is not generated content — empty strings, a signature, the
    /// message's stop, a ping, an empty tool-call opening.
    @Test func everythingElseIsNotContent() {
        let notContent: [(shape: String, event: [String: Any])] = [
            ("an empty text delta", ["type": "content_block_delta", "delta": ["type": "text_delta", "text": ""]]),
            ("an empty thinking delta", ["type": "content_block_delta", "delta": ["type": "thinking_delta", "thinking": ""]]),
            ("an empty argument delta", [
                "type": "content_block_delta", "delta": ["type": "input_json_delta", "partial_json": ""],
            ]),
            ("a signature delta", [
                "type": "content_block_delta", "delta": ["type": "signature_delta", "signature": "EqQBCg"],
            ]),
            ("a tool call that opens without arguments", [
                "type": "content_block_start",
                "content_block": ["type": "tool_use", "id": "toolu_1", "name": "lookup", "input": [String: Any]()],
            ]),
            ("the stop reason", [
                "type": "message_delta", "delta": ["stop_reason": "end_turn", "stop_sequence": NSNull()],
            ]),
            ("a ping", ["type": "ping", "prompt_progress": ["processed": 1]]),
            ("an OpenAI chunk with empty content", [
                "type": "chat.completion.chunk", "choices": [["index": 0, "delta": ["content": ""], "finish_reason": "stop"]],
            ]),
        ]
        for (shape, event) in notContent {
            var scanner = ResponseEventScanner()
            let found = scanner.push(Self.line(event))
            #expect(!found, "\(shape) read as content")
        }
    }

    /// Spec §3.1: a stream that ends before any content has no first content, and its
    /// usage still reads.
    @Test func aStreamWithoutContentHasNoFirstContent() {
        var scanner = ResponseEventScanner()
        let atStart = scanner.push(Self.messageStart)
        #expect(!atStart)
        let atPing = scanner.push(Self.ping)
        #expect(!atPing)
        let atEnd = scanner.push(Self.messageDelta)
        #expect(!atEnd)
        #expect(!scanner.sawGeneratedContent)
        #expect(scanner.outputTokens == 47)
    }

    // MARK: - Chunk boundaries

    /// A frame is not a chunk: the engine and the vendors may cut an event anywhere.
    @Test func aLineCutByAChunkBoundaryStillReads() {
        let cut = Self.textDelta.index(Self.textDelta.startIndex, offsetBy: 70)
        var scanner = ResponseEventScanner()
        let beforeTheCut = scanner.push(String(Self.textDelta[..<cut]))
        #expect(!beforeTheCut)
        let afterTheCut = scanner.push(String(Self.textDelta[cut...]))
        #expect(afterTheCut)

        // The final event, cut inside its usage and timings.
        var final = ResponseEventScanner()
        let finalCut = Self.messageDelta.index(Self.messageDelta.startIndex, offsetBy: 120)
        let firstHalf = final.push(String(Self.messageDelta[..<finalCut]))
        #expect(!firstHalf)
        let secondHalf = final.push(String(Self.messageDelta[finalCut...]))
        #expect(!secondHalf)
        #expect(final.outputTokens == 47)
        #expect(final.timings == Self.engineTimings)
    }

    /// Two events in one chunk: the first one with content answers for the chunk.
    @Test func severalEventsInOneChunkReadInOrder() {
        var scanner = ResponseEventScanner()
        let chunk = Self.messageStart + Self.emptyOpening + Self.textDelta + Self.messageDelta
        let found = scanner.push(chunk)
        #expect(found)
        #expect(scanner.inputTokens == 43)  // folded: 31 fresh and 12 re-read
        #expect(scanner.outputTokens == 47)
        #expect(scanner.timings == Self.engineTimings)
    }

    /// A stream that ends without a final newline still reads its last line.
    @Test func finishReadsTheLastLineOfAStreamWithoutANewline() {
        var scanner = ResponseEventScanner()
        let beforeTheEnd = scanner.push(String(Self.textDelta.dropLast(2)))
        #expect(!beforeTheEnd)
        let atTheEnd = scanner.finish()
        #expect(atTheEnd)
    }

    // MARK: - The engine's timings

    private static let engineTimingsObject: [String: Any] = [
        "prompt_n": 3_202, "prompt_ms": 996.5, "predicted_per_second": 30.5, "predicted_ms": 1_500.0,
    ]

    /// What survives of the four figures: nil for one that is absent or unusable.
    private typealias Kept = (promptTokens: Int?, promptMs: Double?, rate: Double?, decodeMs: Double?)

    /// What a reading holds of the four figures.
    private func figures(in timings: EngineTimings?) -> Kept {
        (timings?.promptTokens ?? nil, timings?.promptMs ?? nil,
         timings?.predictedPerSecond ?? nil, timings?.predictedMs ?? nil)
    }

    /// Spec §3.2, and why the bounds are the parser's: `Int(_: Double)` traps above
    /// `Int.max`, and two absurd figures multiply into an infinity the day file cannot
    /// hold. A figure beyond what an engine can measure is not read; the others stand.
    @Test func absurdFiguresAreNotRead() {
        let absurd: [(shape: String, key: String, value: Double, kept: Kept)] = [
            ("a prompt beyond any counter", "prompt_n", 1e19, (nil, 996.5, 30.5, 1_500)),
            ("a rate beyond any engine", "predicted_per_second", 1e300, (3_202, 996.5, nil, 1_500)),
            ("a request longer than any clock keeps", "prompt_ms", 3e16, (3_202, nil, 30.5, 1_500)),
            ("a decode time longer than any clock keeps", "predicted_ms", 3e16, (3_202, 996.5, 30.5, nil)),
        ]
        for (shape, key, value, kept) in absurd {
            var object = Self.engineTimingsObject
            object[key] = value
            var scanner = ResponseEventScanner()
            _ = scanner.push(Self.line(["type": "message_delta", "timings": object]))
            #expect(figures(in: scanner.timings) == kept, "\(shape)")
        }
    }

    /// Spec §3.2: read defensively, one figure at a time. A figure that is absent or is
    /// not a usable number costs its own pair — a `null` rate leaves the prompt's
    /// figures standing — and an object with no usable figure is no timing.
    @Test func timingsAreReadDefensively() {
        var engine = ResponseEventScanner()
        _ = engine.push(Self.line(["type": "message_delta", "timings": Self.engineTimingsObject]))
        #expect(engine.timings == Self.engineTimings)

        let read: [(shape: String, timings: [String: Any], kept: Kept)] = [
            ("a null rate", [
                "prompt_n": 3_202, "prompt_ms": 996.5, "predicted_per_second": NSNull(), "predicted_ms": 1_500.0,
            ], (3_202, 996.5, nil, 1_500)),
            ("a missing decode time", [
                "prompt_n": 3_202, "prompt_ms": 996.5, "predicted_per_second": 30.5,
            ], (3_202, 996.5, 30.5, nil)),
            ("a text for a count", [
                "prompt_n": "3202", "prompt_ms": 996.5, "predicted_per_second": 30.5, "predicted_ms": 1_500.0,
            ], (nil, 996.5, 30.5, 1_500)),
            ("a boolean for a time", [
                "prompt_n": 3_202, "prompt_ms": true, "predicted_per_second": 30.5, "predicted_ms": 1_500.0,
            ], (3_202, nil, 30.5, 1_500)),
            ("a negative time", [
                "prompt_n": 3_202, "prompt_ms": -1.0, "predicted_per_second": 30.5, "predicted_ms": 1_500.0,
            ], (3_202, nil, 30.5, 1_500)),
            ("a negative rate", [
                "prompt_n": 3_202, "prompt_ms": 996.5, "predicted_per_second": -30.5, "predicted_ms": 1_500.0,
            ], (3_202, 996.5, nil, 1_500)),
        ]
        for (shape, timings, kept) in read {
            var scanner = ResponseEventScanner()
            _ = scanner.push(Self.line(["type": "message_delta", "timings": timings]))
            #expect(figures(in: scanner.timings) == kept, "\(shape)")
        }

        let rejected: [(shape: String, timings: Any)] = [
            ("not an object", "not an object"),
            ("an object with no usable figure", ["prompt_n": "3202", "prompt_ms": -1.0, "predicted_ms": true]),
        ]
        for (shape, timings) in rejected {
            var scanner = ResponseEventScanner()
            _ = scanner.push(Self.line(["type": "message_delta", "timings": timings]))
            #expect(scanner.timings == nil, "\(shape) read as timings")
        }
    }

    /// Spec §3.2: a response without `timings` has none, and a later event without
    /// the object does not erase the one read.
    @Test func anEventWithoutTimingsErasesNothing() {
        var none = ResponseEventScanner()
        _ = none.push(Self.messageStart + Self.textDelta + Self.messageStop)
        #expect(none.timings == nil)

        var scanner = ResponseEventScanner()
        _ = scanner.push(Self.messageDelta)
        _ = scanner.push(Self.messageStop)
        #expect(scanner.timings == Self.engineTimings)
    }

    /// Spec §11: a non-streamed local body yields its timings.
    @Test func aNonStreamedBodyYieldsItsTimings() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "type": "message",
            "usage": ["input_tokens": 31, "output_tokens": 47],
            "timings": Self.engineTimingsObject,
        ])
        #expect(ResponseEventScanner.timings(inBody: body) == Self.engineTimings)

        let vendorBody = try JSONSerialization.data(withJSONObject: [
            "type": "message", "usage": ["input_tokens": 31, "output_tokens": 47], "content": [],
        ])
        #expect(ResponseEventScanner.timings(inBody: vendorBody) == nil)
        #expect(ResponseEventScanner.timings(inBody: Data("not json".utf8)) == nil)
    }
}
