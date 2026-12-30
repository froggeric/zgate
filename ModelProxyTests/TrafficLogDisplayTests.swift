import Testing
@testable import ZGate

/// TrafficEntry display columns (wave-2 polish, 2026-11-21): the off-peak
/// route label, the input-size column, and tok/s derivability.
@Suite("TrafficLog display")
struct TrafficLogDisplayTests {

    @Test("off-peak route label names the wire model")
    func offPeakRouteLabel() {
        let withModel = TrafficEntry(
            model: "glm-5.3", routeType: .offPeak(targetModel: "GLM-5.3"),
            requestKind: .generation, httpStatus: 200)
        #expect(withModel.routeDisplayLabel == "GLM-5.3 · off-peak")
        #expect(withModel.classTargetDisplayLabel == "opus → GLM-5.3 · off-peak")

        let withoutModel = TrafficEntry(
            model: "glm-5.3", routeType: .offPeak(targetModel: nil),
            requestKind: .generation, httpStatus: 200)
        #expect(withoutModel.routeDisplayLabel == "off-peak")
    }

    @Test("input-token size column formats compactly")
    func inputTokensDisplay() {
        let none = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "m"),
            requestKind: .generation, httpStatus: 200)
        #expect(none.inputTokensDisplayText == "—")

        let small = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "m"),
            requestKind: .generation, httpStatus: 200, inputTokens: 940)
        #expect(small.inputTokensDisplayText == "940")

        let kilo = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "m"),
            requestKind: .generation, httpStatus: 200, inputTokens: 30_240)
        #expect(kilo.inputTokensDisplayText == "30.2K")

        let mega = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "m"),
            requestKind: .generation, httpStatus: 200, inputTokens: 2_400_000)
        #expect(mega.inputTokensDisplayText == "2.4M")
    }

    @Test("tok/s derivable once ttft is present — off-peak rows included")
    func tokensPerSecondWithTTFT() {
        // No ttft (previously every off-peak row): "—".
        let noTTFT = TrafficEntry(
            model: "m", routeType: .offPeak(targetModel: "m"),
            requestKind: .generation, httpStatus: 200,
            duration: 10, ttft: nil, outputTokens: 500, inputTokens: 1_000)
        #expect(noTTFT.tokensPerSecondDisplayText == "—")

        // Streaming window (ttft < duration): tokens / (duration - ttft).
        let streamed = TrafficEntry(
            model: "m", routeType: .offPeak(targetModel: "m"),
            requestKind: .generation, httpStatus: 200,
            duration: 12, ttft: 2, outputTokens: 500, inputTokens: 1_000)
        #expect(streamed.tokensPerSecondDisplayText == "50")
    }

    /// Spec §6: a request that carried the local engine's `timings` shows the engine's
    /// own decode rate — the prompt's processing is not inside it, as it is in the
    /// proxy's window (here 500 tokens over the 2.5 s after a 9.5 s prefill).
    @Test("tok/s is the engine's own rate for a request that carried its timings")
    func tokensPerSecondWithEngineTimings() {
        let engine = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "local/qwen"),
            requestKind: .generation, httpStatus: 200,
            duration: 12, ttft: 9.5, outputTokens: 500, inputTokens: 1_000,
            engineTokensPerSecond: 61.4)
        #expect(engine.tokensPerSecondDisplayText == "61")
        #expect(engine.ttftDisplayText == "10s")

        // The engine measures no rate when everything came in one emission: the
        // proxy's own count stands in.
        let unmeasured = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "local/qwen"),
            requestKind: .generation, httpStatus: 200,
            duration: 12, ttft: 9.5, outputTokens: 500, inputTokens: 1_000,
            engineTokensPerSecond: 0)
        #expect(unmeasured.tokensPerSecondDisplayText == "200")
    }

    /// `Int(_: Double)` traps above `Int.max`. A rate beyond any count — here in a row
    /// built by hand, as a corrupt file would leave one — shows a number, never a crash.
    @Test("tok/s of a rate beyond any count is clamped, never a crash")
    func tokensPerSecondOfAnAbsurdRate() {
        let absurd = TrafficEntry(
            model: "m", routeType: .mapped(targetModel: "local/qwen"),
            requestKind: .generation, httpStatus: 200,
            duration: 12, ttft: 9.5, outputTokens: 500, inputTokens: 1_000,
            engineTokensPerSecond: 1e300)
        #expect(absurd.tokensPerSecondDisplayText == "\(Int.max)")
    }

    /// The conversion every rate and duration goes through before it is shown: rounded,
    /// and held between 0 and `Int.max`.
    @Test("a figure reads as a whole count, held between 0 and Int.max")
    func roundedCount() {
        #expect(61.4.roundedCount == 61)
        #expect(3_213.25.roundedCount == 3_213)
        #expect((1e300).roundedCount == Int.max)
        #expect(Double.infinity.roundedCount == Int.max)
        #expect((-5).roundedCount == 0)
        #expect(Double.nan.roundedCount == 0)
    }
}
