import Foundation
import Testing
@testable import ZGate

/// Pure rows and lines behind the preset sheet's KV cache controls (spec 2026-12-15 §4.5).
@Suite struct SplashPresetSheetTests {
    private let gib: UInt64 = 1_073_741_824

    @Test func kvOptionsShowSizesAndStarTheResolvedFormat() {
        let q38 = SplashPreset.qwen38_27B
        let q38Q8 = SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL")
        let bf16 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(bf16 == .bf16)
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: bf16).map { $0.label } == [
            "Auto (resolves to BF16)", "BF16 · 16.0 GB at 262K ctx ★", "INT8 · 8.0 GB at 262K ctx"])
        let int8 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 64 * gib, wiredLimitMB: 0)
        #expect(int8 == .int8)
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: int8).map { $0.label } == [
            "Auto (resolves to INT8)", "BF16 · 16.0 GB at 262K ctx", "INT8 · 8.0 GB at 262K ctx ★"])
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: int8).map { $0.choice } == [.auto, .bf16, .int8])

        let q4 = SplashPreset.qwen4_35B_A3B
        let nvfp4 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q4, binding: SplashPresetBinding(presetID: q4.id, quant: "UD-Q8_K_XL"),
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(nvfp4 == .nvfp4)
        #expect(SplashPresetSheet.kvOptions(preset: q4, resolved: nvfp4).map { $0.label } == [
            "Auto (resolves to NVFP4)", "NVFP4 · 6.0 GB at 1M ctx ★",
            "BF16 · 19.7 GB at 1M ctx", "INT8 · 10.3 GB at 1M ctx"])
    }

    @Test func breakdownLinePrintsTheKVCacheTerm() {
        let q38 = SplashPreset.qwen38_27B
        let est = SplashVRAMAdvisor.estimate(
            preset: q38, binding: SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL"), kvFormat: .bf16)
        let line = est.map { SplashPresetSheet.breakdownLine(estimate: $0, supportsEngram: q38.supportsEngram) }
        #expect(line?.hasPrefix("Backbone ") == true)
        #expect(line?.hasSuffix("Vision 1.5 GB + DFlash2 4 GB + KV cache BF16 16.0 GB at 262K ctx") == true)
        #expect(line?.contains("KV headroom") == false)
    }

    @Test func judgedBindingFollowsAKVFormatPinnedInExtraArgs() {
        let base = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        #expect(SplashPresetSheet.judgedBinding(base: base, extraArgs: ["--kv-format=int8"]).kvCache == .int8)
        #expect(SplashPresetSheet.judgedBinding(base: base, extraArgs: []).kvCache == .auto)
    }
}
