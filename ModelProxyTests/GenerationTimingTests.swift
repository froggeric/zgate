import Foundation
import Testing
@testable import ZGate

/// The counters one model's timed requests add up to (spec §3.3), and the speeds
/// the Statistics tab reads from them (spec §2): totals over totals.
@Suite struct GenerationTimingTests {

    private static let engine = EngineTimings(
        promptTokens: 3_202, promptMs: 1_000, predictedPerSecond: 30, predictedMs: 1_500)

    /// One generation request: how long it ran, when its first content came, its output.
    private func request(
        duration: Double, firstContentAfter: Double?, output: Int, engine: EngineTimings? = nil
    ) -> GenerationTimingTotals {
        var totals = GenerationTimingTotals()
        totals.add(duration: duration, firstContentAfter: firstContentAfter, outputTokens: output, engine: engine)
        return totals
    }

    // MARK: - What one request adds

    /// Spec §3.3: a request with a first generated content counts for TTFT, Decode and Gen.
    @Test func aRequestWithContentCountsForEveryFigure() {
        let totals = request(duration: 12, firstContentAfter: 2, output: 100)
        #expect(totals == GenerationTimingTotals(
            timedRequests: 1, ttftSeconds: 2, decodeSeconds: 10, timedOutputTokens: 100,
            genSeconds: 12, genOutputTokens: 100))
    }

    /// Spec §3.1: a response with no content has no TTFT and no Decode, and still counts for Gen.
    @Test func aRequestWithoutContentCountsForGenOnly() {
        let totals = request(duration: 5, firstContentAfter: nil, output: 40)
        #expect(totals.timedRequests == 0)
        #expect(totals.decodeSeconds == 0)
        #expect(totals.meanTTFT == nil)
        #expect(totals.decodeTokensPerSecond == nil)
        #expect(totals.generatedTokensPerSecond == 8)
    }

    /// Spec §3.3: the engine's `prompt_n`, `prompt_ms`, `predicted_per_second` × `predicted_ms` and `predicted_ms`.
    @Test func aRequestWithTimingsAddsTheEnginesFigures() {
        let totals = request(duration: 3, firstContentAfter: 1, output: 47, engine: Self.engine)
        #expect(totals.enginePrefillTokens == 3_202)
        #expect(totals.enginePrefillMs == 1_000)
        #expect(totals.engineDecodeTokenMs == 45_000)  // 30 tok/s × 1,500 ms
        #expect(totals.engineDecodeMs == 1_500)
    }

    /// The engine reports no rate when everything came in its first emission: that
    /// interval adds no time, or the row's rate would be diluted by seconds without tokens.
    @Test func anUnmeasuredEngineRateAddsNoTime() {
        let singleEmission = EngineTimings(promptTokens: 50, promptMs: 200, predictedPerSecond: 0, predictedMs: 0)
        let totals = request(duration: 1, firstContentAfter: 0.3, output: 8, engine: singleEmission)
        #expect(totals.enginePrefillTokens == 50)
        #expect(totals.enginePrefillMs == 200)
        #expect(totals.engineDecodeTokenMs == 0)
        #expect(totals.engineDecodeMs == 0)
        #expect(totals.decodeTokensPerSecond != nil)
    }

    /// Spec §3.2: each pair counts when it is whole. A rate the engine did not send
    /// costs the engine's decode figure, and the prompt's stand; the other way round too.
    @Test func aMissingFigureCostsItsPairOnly() {
        let noRate = EngineTimings(promptTokens: 3_202, promptMs: 1_000)
        let totals = request(duration: 3, firstContentAfter: 1, output: 47, engine: noRate)
        #expect(totals.enginePrefillTokens == 3_202)
        #expect(totals.prefillTokensPerSecond == 3_202)
        #expect(totals.engineDecodeMs == 0)
        #expect(totals.decodeTokensPerSecond == 47.0 / 2.0)  // the proxy's window stands in

        let rateOnly = EngineTimings(predictedPerSecond: 30, predictedMs: 1_500)
        let other = request(duration: 3, firstContentAfter: 1, output: 47, engine: rateOnly)
        #expect(other.enginePrefillTokens == 0)
        #expect(other.enginePrefillMs == 0)
        #expect(other.prefillTokensPerSecond == nil)
        #expect(other.decodeTokensPerSecond == 30)
    }

    // MARK: - Totals over totals

    /// Spec §2: every figure is all tokens over all seconds of the same requests, never
    /// an average of per-request speeds. 100 tokens in 1 s, then 10 tokens in 9 s.
    @Test func speedsAreTotalsOverTotals() {
        var totals = request(duration: 2, firstContentAfter: 1, output: 100)
        totals.add(duration: 11, firstContentAfter: 2, outputTokens: 10, engine: nil)
        #expect(totals.decodeTokensPerSecond == 11)  // 110 over 10 s; the mean of 100 and 1.1 would be 50.6
        #expect(totals.meanTTFT == 1.5)
        #expect(totals.generatedTokensPerSecond == 110.0 / 13.0)
    }

    /// Spec §3.2: with `timings` the row shows the engine's figures; without, the proxy's.
    @Test func theEnginesFiguresStandForTheRow() {
        var mixed = request(duration: 2, firstContentAfter: 1, output: 100)
        mixed.add(duration: 3, firstContentAfter: 1, outputTokens: 47, engine: Self.engine)
        #expect(mixed.decodeTokensPerSecond == 30)
        #expect(mixed.prefillTokensPerSecond == 3_202)

        var unmeasured = request(duration: 2, firstContentAfter: 1, output: 100)
        unmeasured.add(duration: 3, firstContentAfter: 1, outputTokens: 47, engine: nil)
        #expect(unmeasured.decodeTokensPerSecond == 147.0 / 3.0)
        #expect(unmeasured.prefillTokensPerSecond == nil)
    }

    /// Two engines' rates weigh by their time: 100 tok/s over 1 s and 10 tok/s over 9 s read 19.
    @Test func theEnginesRatesWeighByTime() {
        let fast = EngineTimings(promptTokens: 0, promptMs: 10, predictedPerSecond: 100, predictedMs: 1_000)
        let slow = EngineTimings(promptTokens: 0, promptMs: 10, predictedPerSecond: 10, predictedMs: 9_000)
        var totals = request(duration: 2, firstContentAfter: 0.1, output: 100, engine: fast)
        totals.add(duration: 10, firstContentAfter: 0.1, outputTokens: 90, engine: slow)
        #expect(totals.decodeTokensPerSecond == 19)
    }

    /// No seconds to divide by: no speed, never infinity.
    @Test func nothingToDivideByReadsAsNoSpeed() {
        var totals = GenerationTimingTotals()
        totals.add(duration: 0, firstContentAfter: 0, outputTokens: 5, engine: nil)
        #expect(totals.decodeTokensPerSecond == nil)
        #expect(totals.generatedTokensPerSecond == nil)
        #expect(totals.prefillTokensPerSecond == nil)
    }

    // MARK: - Days add up

    /// Spec §2 and §4: a period is the sum of its days.
    @Test func twoDaysSumTheirCounters() {
        var yesterday = request(duration: 4, firstContentAfter: 1, output: 60, engine: Self.engine)
        yesterday.add(totals: request(duration: 6, firstContentAfter: 3, output: 30))
        #expect(yesterday.timedRequests == 2)
        #expect(yesterday.ttftSeconds == 4)
        #expect(yesterday.decodeSeconds == 6)
        #expect(yesterday.timedOutputTokens == 90)
        #expect(yesterday.genSeconds == 10)
        #expect(yesterday.genOutputTokens == 90)
        #expect(yesterday.engineDecodeMs == 1_500)
        #expect(yesterday.meanTTFT == 2)
        #expect(yesterday.decodeTokensPerSecond == 30)
    }

    // MARK: - The day file

    /// Spec §4: the 42 existing files load as they lie — an absent object decodes as no timings.
    @Test func aRecordWithoutTimingsDecodesAsNone() throws {
        let old = Data(#"{"inputTokens":10,"outputTokens":5,"cacheReadTokens":2}"#.utf8)
        let record = try JSONDecoder().decode(ModelTokenRecord.self, from: old)
        #expect(record.inputTokens == 10)
        #expect(record.timing == GenerationTimingTotals.none)
        #expect(record.timing.decodeTokensPerSecond == nil)
    }

    /// Spec §4: a line without timings stays as long as it was, and one with them keeps them.
    @Test func aLineWithoutTimingsEncodesAsBefore() throws {
        let plain = try JSONEncoder().encode(ModelTokenRecord(inputTokens: 10, outputTokens: 5, cacheReadTokens: 2))
        // The encoder owns the key order; the keys and the length are what stay.
        let keys = try #require(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(Set(keys.keys) == ["inputTokens", "outputTokens", "cacheReadTokens"])
        #expect(plain.count == 55)  // {"inputTokens":10,"outputTokens":5,"cacheReadTokens":2}

        let timed = ModelTokenRecord(
            inputTokens: 10, outputTokens: 5, cacheReadTokens: 2,
            timing: request(duration: 4, firstContentAfter: 1, output: 5, engine: Self.engine))
        let decoded = try JSONDecoder().decode(ModelTokenRecord.self, from: JSONEncoder().encode(timed))
        #expect(decoded == timed)
    }

    /// A file written by a later build, with a counter this one does not know, still loads.
    @Test func anUnknownCounterIsIgnored() throws {
        let later = Data(
            #"{"inputTokens":1,"outputTokens":1,"timing":{"timedRequests":3,"medianTTFTSeconds":0.4}}"#.utf8)
        let record = try JSONDecoder().decode(ModelTokenRecord.self, from: later)
        #expect(record.timing.timedRequests == 3)
        #expect(record.timing.ttftSeconds == 0)
    }
}
