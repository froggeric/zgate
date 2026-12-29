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
            "Auto (resolves to BF16)", "BF16 · 16.0 GB at 262K ctx ★", "INT8 · 8.1 GB at 262K ctx"])
        // A 47,000 MiB wired limit on 64 GiB: BF16 does not fit, INT8 does (with no
        // limit the 56 GiB budget takes BF16 since 2026-12-16).
        let int8 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 64 * gib, wiredLimitMB: 47_000)
        #expect(int8 == .int8)
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: int8).map { $0.label } == [
            "Auto (resolves to INT8)", "BF16 · 16.0 GB at 262K ctx", "INT8 · 8.1 GB at 262K ctx ★"])
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: int8).map { $0.choice } == [.auto, .bf16, .int8])

        let q4 = SplashPreset.qwen4_35B_A3B
        let nvfp4 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q4, binding: SplashPresetBinding(presetID: q4.id, quant: "UD-Q8_K_XL"),
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(nvfp4 == .nvfp4)
        #expect(SplashPresetSheet.kvOptions(preset: q4, resolved: nvfp4).map { $0.label } == [
            "Auto (resolves to NVFP4)", "NVFP4 · 6.6 GB at 1M ctx ★",
            "BF16 · 20.3 GB at 1M ctx", "INT8 · 10.9 GB at 1M ctx"])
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

    @Test func maxContextRowsNameTheTierAStepNeeds() {
        let gib: UInt64 = 1_073_741_824
        let q38 = SplashPreset.qwen38_27B
        let binding = SplashPresetBinding(presetID: q38.id, quant: "UD-Q4_K_M")
        let recommended = SplashVRAMAdvisor.recommend(
            preset: q38, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil).binding
        #expect(recommended.maxContextTokens == 200_000)
        #expect(SplashPresetSheet.contextRows(
            preset: q38, binding: binding, physicalRAMBytes: 36 * gib, wiredLimitMB: 0,
            selected: 200_000, recommended: recommended).map(\.label) == [
            "100K ctx", "✓ 200K ctx ★", "262K ctx",
        ])
        // The recommended step is unfit for the tier the user picked: no ★ on a
        // row that cannot be chosen (Review Focus 3).
        #expect(SplashPresetSheet.contextRows(
            preset: q38, binding: SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL"),
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0,
            selected: 100_000, recommended: recommended).map(\.label) == [
            "✓ 100K ctx — needs UD-Q5_K_XL", "200K ctx — needs UD-Q4_K_XL", "262K ctx — needs UD-Q4_K_M",
        ])
        #expect(SplashPresetSheet.contextSuffix(preset: q38, binding: recommended) == " at 200K ctx")
        #expect(SplashPresetSheet.contextSuffix(preset: q38, binding: binding) == "")
    }

    @Test func theJudgedBindingCarriesTheStepAndBothPins() {
        let q38 = SplashPreset.qwen38_27B
        let stepped = SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL", maxContextTokens: 200_000)
        #expect(SplashPresetSheet.judgedBinding(base: stepped, extraArgs: []).maxContextTokens == 200_000)
        #expect(SplashPresetSheet.judgedBinding(base: stepped, extraArgs: ["--max-context=100000"]).maxContextTokens == 100_000)
        // The KV rows size each format at the window in force.
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: .int8, contextTokens: 200_000).map(\.label) == [
            "Auto (resolves to INT8)", "BF16 · 12.2 GB at 200K ctx", "INT8 · 6.2 GB at 200K ctx ★",
        ])
    }

    @Test func theSavedStepIsThePickersNeverThePinInExtraArgs() {
        let q38 = SplashPreset.qwen38_27B
        let atWindow = SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL")
        let stepped = SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL", maxContextTokens: 200_000)
        // No pin: the step on screen is saved as it is.
        #expect(SplashPresetSheet.savedBinding(onScreen: atWindow, extraArgs: []).maxContextTokens == nil)
        #expect(SplashPresetSheet.savedBinding(onScreen: stepped, extraArgs: []).maxContextTokens == 200_000)
        // A pin equal to the window is no step: nil is saved, not the number.
        #expect(SplashPresetSheet.savedBinding(
            onScreen: atWindow, extraArgs: ["--max-context=262144"]).maxContextTokens == nil)
        // An off-grid pin is judged and served, never stored (spec §3.1, §3.5):
        // it does not outlive its removal from Extra args.
        #expect(SplashPresetSheet.judgedBinding(
            base: stepped, extraArgs: ["--max-context", "131072"]).maxContextTokens == 131_072)
        #expect(SplashPresetSheet.savedBinding(
            onScreen: stepped, extraArgs: ["--max-context", "131072"]).maxContextTokens == 200_000)
    }
}
