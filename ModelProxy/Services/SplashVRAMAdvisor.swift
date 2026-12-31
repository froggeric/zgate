import Foundation

/// Hardware-aware Unified Memory / Metal VRAM calculator, preset recommender,
/// and version compatibility checker. Pure & `nonisolated` so both UI views
/// and unit tests evaluate configurations deterministically.
nonisolated enum SplashVRAMAdvisor {
    static let gib: Int64 = 1_073_741_824
    static let mib: Int64 = 1_048_576

    struct VRAMEstimate: Equatable, Sendable {
        let backboneBytes: Int64
        let engramRAMBytes: Int64
        let engramDiskBytes: Int64
        let visionBytes: Int64
        let dflash2Bytes: Int64
        /// The KV cache format this estimate is for.
        let kvFormat: SplashKVFormat
        /// `ceil(bytesPerToken × contextTokens)` (spec 2026-12-15 §4.3).
        let kvBytes: Int64
        /// The window the KV cache is sized for: the window in force (spec 2026-12-29 §3.2).
        let contextTokens: Int

        var totalBytes: Int64 {
            backboneBytes + engramRAMBytes + visionBytes + dflash2Bytes + kvBytes
        }

        var engramSavedBytes: Int64 {
            max(0, engramDiskBytes - engramRAMBytes)
        }

        /// "KV cache BF16 16.0 GB at 262K ctx" (spec §4.3); GB are binary, as
        /// the sheet's other figures.
        var kvLine: String {
            let size = String(format: "%.1f GB", Double(kvBytes) / Double(SplashVRAMAdvisor.gib))
            return "KV cache \(kvFormat.label) \(size) at \(SplashPreset.contextLabel(contextTokens))"
        }
    }

    enum CompatibilityIssue: Equatable, Sendable, Identifiable {
        /// Hard gate on Start (pre-downloading to disk remains allowed).
        case splashVersionTooOld(required: String, installed: String, isFork: Bool)
        /// Selected configuration exceeds current Metal wired memory ceiling.
        case exceedsVRAMCeiling(requiredBytes: Int64, ceilingBytes: Int64)
        /// The KV cache runs below the model's best format (spec 2026-12-15 §4.5). Advisory.
        case kvCacheBelowBest(format: SplashKVFormat, best: SplashKVFormat)
        /// The binding's plan fits only with less than 8 GB left for macOS
        /// (owner 2026-12-16). Advisory; the ladder stops at 6 GB.
        case tightMemoryReserve(reserveGB: Int)
        /// The binding's plan fits the budget but needs more than the engine's
        /// budget on what macOS wires by default in ZGate's model (spec §4.8,
        /// item 4). Advisory.
        case wiredLimitBelowPlan(needBytes: Int64)
        /// The window in force is under 200K (spec 2026-12-29 §2.2). Advisory.
        case contextBelowAdvisory(tokens: Int)

        var id: String {
            switch self {
            case .splashVersionTooOld(let req, let inst, _): return "ver-\(req)-\(inst)"
            case .exceedsVRAMCeiling(let r, let c): return "vram-\(r)-\(c)"
            case .kvCacheBelowBest(let f, let b): return "kv-\(f.rawValue)-\(b.rawValue)"
            case .tightMemoryReserve(let reserve): return "reserve-\(reserve)"
            case .wiredLimitBelowPlan(let need): return "wired-\(need)"
            case .contextBelowAdvisory(let tokens): return "context-\(tokens)"
            }
        }

        var blocksStart: Bool {
            if case .splashVersionTooOld = self { return true }
            return false
        }

        var message: String {
            switch self {
            case .splashVersionTooOld(let required, let installed, let isFork):
                if isFork {
                    return "Requires Splash \(required)+ (installed fork: \(installed)). You can download files to your SSD now; serving unlocks automatically once paperniuk/splash updates to \(required)+."
                }
                return "Requires Splash \(required)+ (installed: \(installed)). Click Update in the Binary section above before starting."
            case .exceedsVRAMCeiling(let req, let ceil):
                let reqStr = ByteCountFormatter.string(fromByteCount: req, countStyle: .memory)
                let ceilStr = ByteCountFormatter.string(fromByteCount: ceil, countStyle: .memory)
                return "Estimated \(reqStr) exceeds available \(ceilStr) GPU memory — pick a smaller quant, enable Engram SSD offload, turn off Vision, or lower Max context."
            case .kvCacheBelowBest(let format, let best):
                return "KV cache runs at \(format.label) instead of \(best.label) — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores \(best.label)."
            case .tightMemoryReserve(let reserve):
                return "\(reserve) GB left for macOS: close most other applications while the model runs."
            case .wiredLimitBelowPlan(let need):
                let gb = Double(need) / Double(SplashVRAMAdvisor.gib)
                return "This plan needs \(String(format: "%.1f GB", gb)); raise the macOS Wired VRAM limit to \(wiredLimitGB(for: need)) GB."
            case .contextBelowAdvisory(let tokens):
                return "Max context is \(SplashPreset.contextLabel(tokens)): enough for the auto-mode judge (its largest packet is about 19K tokens), but Claude Code compacts at 70% of the window, so long sessions compact sooner."
            }
        }
    }

    /// Whether one quant tier fits this Mac, and with which KV format (spec §4.5).
    enum TierFit: Equatable, Sendable {
        case fitsBestKV(SplashKVFormat)
        case fitsLowerKV(SplashKVFormat)
        case doesNotFit

        var label: String {
            switch self {
            case .fitsBestKV: return "Fits"
            case .fitsLowerKV(let format): return "Fits with \(format.label) KV"
            case .doesNotFit: return "Does not fit"
            }
        }
    }

    struct Recommendation: Equatable, Sendable {
        /// `kvCache` is `.auto`: the choice follows the Mac's memory at spawn.
        let binding: SplashPresetBinding
        /// The format `binding` resolves to on this Mac.
        let kvFormat: SplashKVFormat
        let estimate: VRAMEstimate
        let ceilingBytes: Int64
        let reason: String
        /// How the pick was reached: a ladder candidate, the floor, or nothing that fits.
        let outcome: PickOutcome
        /// GB left for macOS by the budget that judged the pick (owner
        /// 2026-12-16): 8 whenever a wired limit is set, else the first level
        /// of `reserveLadderGB` at which a pick that fit nowhere with 8 GB comes to fit.
        let reserveGB: Int
        /// Non-nil when `wiredLimitMB == 0` and a plan that fits needs more than
        /// the budget Splash gives itself on macOS's default wiring (75% of memory less
        /// its margin): names the smallest wired limit to set whose budget holds the
        /// plan. The issue list of the preset sheet carries the same advisory for the
        /// binding on screen.
        let wiredLimitUpgradeHint: String?
    }

    /// How a `pickBest` result was reached (spec §4.4). The reason strings say
    /// it in words; code compares this.
    enum PickOutcome: Equatable, Sendable {
        /// A candidate of the ordered list fits the ceiling.
        case list
        /// The smallest quant with Engram off fits, Vision on or off.
        case floor
        /// Nothing fits: the minimum footprint goes out anyway (spec §4.6).
        case minimumFootprint

        var fits: Bool { self != .minimumFootprint }
    }

    static func systemMemoryBytes() -> UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    /// GB left for macOS when no wired limit is set (owner 2026-12-16): 8
    /// first, then 6 — the lowest level; there is no 4 GB level.
    static let reserveLadderGB: [Int] = [WiredLimitService.defaultOSReserveGB,
                                         WiredLimitService.minimumOSReserveGB]

    /// The budget Splash gives itself: its working set less a margin of
    /// `max(1 GiB, 2%)` (the engine's own log line, "working-set margin (max of
    /// 1 GiB or 2%)"; measured 2026-12-16 on 1.8.2-m1: 80 GiB less
    /// 1,717,986,918 B). The working set is the wired limit when one is set.
    static func engineBudgetBytes(workingSetBytes: Int64) -> Int64 {
        max(0, workingSetBytes - max(gib, Int64(Double(workingSetBytes) * 0.02)))
    }

    /// The smallest whole-GB wired limit whose engine budget holds `estimateBytes`.
    static func wiredLimitGB(for estimateBytes: Int64) -> Int {
        var gb = max(1, Int((Double(estimateBytes) / Double(gib)).rounded(.up)))
        while gb < 4096 && engineBudgetBytes(workingSetBytes: Int64(gb) * gib) < estimateBytes {
            gb += 1
        }
        return gb
    }

    /// Slack on the reserve ceiling (owner 2026-12-25): a plan within 64 MiB
    /// of "memory − reserve" counts as fitting, so a whole weight tier is not
    /// dropped over a rounding-sized overshoot — macOS's 8 GB reserve absorbs
    /// it. The engine-budget path (wired limit set) carries none: the engine
    /// refuses plans past its own budget, so none is advised.
    static let fitToleranceBytes: Int64 = 64 * 1_048_576

    /// Effective Metal wired allocation ceiling: an explicit `iogpu.wired_limit_mb`
    /// when `> 0`, less the engine's margin (owner 2026-12-16), else physical
    /// memory minus `reserveGB` for macOS, plus the 64 MiB fit tolerance.
    static func ceilingBytes(
        physicalRAMBytes: UInt64, wiredLimitMB: Int, reserveGB: Int
    ) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return engineBudgetBytes(workingSetBytes: min(physical, Int64(wiredLimitMB) * mib))
        }
        return max(0, physical - Int64(reserveGB) * gib + fitToleranceBytes)
    }

    /// Level 0 of the ladder: a wired limit when set, else memory − 8 GB.
    static func effectiveVRAMCeilingBytes(physicalRAMBytes: UInt64, wiredLimitMB: Int) -> Int64 {
        ceilingBytes(physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
                     reserveGB: reserveLadderGB[0])
    }

    /// What macOS wires by default in ZGate's model: ~75% of physical memory.
    static func defaultWiredBytes(physicalRAMBytes: UInt64) -> Int64 {
        Int64(Double(Int64(min(physicalRAMBytes, UInt64(Int64.max)))) * 0.75)
    }

    /// The advisory that names the wired limit a fitting plan needs: nil when a
    /// limit is set, or the plan fits the budget Splash gives itself on macOS's
    /// default wiring in ZGate's model (75% of memory, less the engine's margin).
    /// The caller judges whether the plan fits (§4.8, item 4).
    static func wiredLimitHint(
        estimateBytes: Int64, physicalRAMBytes: UInt64, wiredLimitMB: Int
    ) -> CompatibilityIssue? {
        guard wiredLimitMB <= 0 else { return nil }
        let defaultBudget = engineBudgetBytes(
            workingSetBytes: defaultWiredBytes(physicalRAMBytes: physicalRAMBytes))
        guard estimateBytes > defaultBudget else { return nil }
        return .wiredLimitBelowPlan(needBytes: estimateBytes)
    }

    /// The level that judges a plan (owner 2026-12-16): with a wired limit set
    /// there is one, the limit less the engine's margin; without one, the first
    /// level of `reserveLadderGB` at which `fits(ceiling)` holds — 8 GB left,
    /// then 6 GB. When no level holds it, level 0 is returned, so a warning
    /// carries the full gap.
    static func judgingLevel(
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int,
        fits: (Int64) -> Bool
    ) -> (ceilingBytes: Int64, reserveGB: Int) {
        let first = reserveLadderGB[0]
        for level in wiredLimitMB > 0 ? [first] : reserveLadderGB {
            let ceiling = ceilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: level)
            if fits(ceiling) {
                return (ceiling, level)
            }
        }
        return (ceilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: first), first)
    }

    /// Whether a fixed binding's plan fits under `ceilingBytes`: in the format
    /// it names when the model offers it, else in any format the model offers.
    private static func holds(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        ceilingBytes: Int64
    ) -> Bool {
        let named = binding.kvCache.format.flatMap { preset.kvFormats.contains($0) ? $0 : nil }
        return (named.map { [$0] } ?? preset.kvFormats).contains { format in
            guard let est = estimate(preset: preset, binding: binding, kvFormat: format) else { return false }
            return est.totalBytes <= ceilingBytes
        }
    }

    /// The level that judges one binding: the first at which its plan fits —
    /// the format it names, else any format the model offers. `reserveGB` 6
    /// means the plan fits only with 6 GB left for macOS.
    static func judgingCeiling(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> (ceilingBytes: Int64, reserveGB: Int) {
        judgingLevel(physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB) { ceiling in
            holds(preset: preset, binding: binding, ceilingBytes: ceiling)
        }
    }

    /// Memory footprint of `binding` with the KV cache in `kvFormat` (spec
    /// 2026-12-15 §4.3): `backbone + engramRAM + vision + dflash2 + kvBytes`,
    /// `kvBytes` being the cache at the window in force — the binding's step,
    /// else the preset's (spec 2026-12-29 §3.2). nil for an unknown quant or a
    /// format the model does not offer.
    static func estimate(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        kvFormat: SplashKVFormat
    ) -> VRAMEstimate? {
        let tokens = binding.servedContextTokens(preset: preset)
        guard let q = preset.quantOption(id: binding.quant),
              let kvBytes = preset.kvBytes(for: kvFormat, contextTokens: tokens) else { return nil }
        let engramDisk = preset.supportsEngram ? q.engramBytes : 0
        let engramRAM = preset.supportsEngram
            ? binding.engramMode.ramFootprintBytes(fullTableBytes: q.engramBytes)
            : 0
        let vision = binding.visionEnabled ? preset.visionRuntimeBytes : 0
        let dflash = binding.dflash2Enabled ? preset.dflash2RuntimeBytes : 0
        return VRAMEstimate(
            backboneBytes: q.backboneBytes,
            engramRAMBytes: engramRAM,
            engramDiskBytes: engramDisk,
            visionBytes: vision,
            dflash2Bytes: dflash,
            kvFormat: kvFormat,
            kvBytes: kvBytes,
            contextTokens: tokens)
    }

    /// The format a binding serves with (spec §4.3): the user's choice when the
    /// model offers it; otherwise the first of `kvFormats` whose estimate fits
    /// the ceiling, holding the user's quant and Engram mode; the fewest-bytes
    /// format when none fits (`.exceedsVRAMCeiling` then says so).
    static func resolveKVFormat(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        ceilingBytes: Int64
    ) -> SplashKVFormat {
        if let chosen = binding.kvCache.format, preset.kvFormats.contains(chosen) {
            return chosen
        }
        for format in preset.kvFormats {
            // The same binding naming this format, so the one rule judges it.
            var candidate = binding
            candidate.kvCache = SplashKVChoice(format)
            if holds(preset: preset, binding: candidate, ceilingBytes: ceilingBytes) {
                return format
            }
        }
        return preset.smallestKVFormat
    }

    static func resolveKVFormat(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> SplashKVFormat {
        resolveKVFormat(
            preset: preset, binding: binding,
            ceilingBytes: judgingCeiling(
                preset: preset, binding: binding,
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB).ceilingBytes)
    }

    /// Picks the highest-quality tier of the preset's ladder (`UD-*` where it
    /// has them, else all its tiers; spec 2026-12-30 §3) that fits the Mac's
    /// effective GPU VRAM ceiling (spec 2026-12-15 §4.4).
    /// `chip` is kept for callers; it no longer changes the pick.
    static func recommend(
        preset: SplashPreset,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current
    ) -> Recommendation {
        var pick = pickBest(preset: preset, ceilingBytes: ceilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
            reserveGB: reserveLadderGB[0]))
        var reserveGB = reserveLadderGB[0]
        // No wired limit and nothing fits with 8 GB left (owner 2026-12-16):
        // try the lower levels and keep the first pick that fits. A plan that
        // fits at level 0 — list or floor — is never pushed; a minimum-footprint
        // result again changes nothing: level 0's stays.
        if wiredLimitMB <= 0, pick.outcome == .minimumFootprint {
            for level in reserveLadderGB.dropFirst() {
                let retry = pickBest(preset: preset, ceilingBytes: ceilingBytes(
                    physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: level))
                if retry.outcome.fits {
                    (pick, reserveGB) = (retry, level)
                    break
                }
            }
        }

        // A plan that fits but needs more than the engine's budget on what
        // macOS wires by default in ZGate's model: the owner has to raise the
        // wired limit for it.
        let hint: String? = pick.outcome.fits ? wiredLimitHint(
            estimateBytes: pick.estimate.totalBytes,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)?.message : nil

        return Recommendation(
            binding: pick.binding,
            kvFormat: pick.kvFormat,
            estimate: pick.estimate,
            ceilingBytes: ceilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: reserveGB),
            reason: pick.reason,
            outcome: pick.outcome,
            reserveGB: reserveGB,
            wiredLimitUpgradeHint: hint)
    }

    /// Engram modes the ordered list tries (spec §4.4): a RAM row cache of at
    /// least 2 GiB, so a higher quant never forces uncached SSD streaming;
    /// `.off` is reserved for the floor.
    private static func engramCandidates(_ preset: SplashPreset) -> [SplashEngramMode] {
        preset.supportsEngram ? [.auto, .ssdCache8G, .ssdCache4G, .ssdCache2G] : [.auto]
    }

    /// The windows the ladder tries for one tier (spec 2026-12-29 §2.3), best
    /// first: the start, the step below it and the step two below, none under 200K.
    private static func ladderWindows(_ preset: SplashPreset) -> [Int] {
        let steps = preset.contextSteps
        let start = steps.firstIndex(of: preset.recommendedStartTokens) ?? steps.count - 1
        return steps[max(0, start - 2)...start].reversed().filter { $0 >= preset.advisoryFloorTokens }
    }

    /// The windows under the ladder's lowest, down to 100K: where only the
    /// smallest tier and the floor go.
    private static func lowWindows(_ preset: SplashPreset) -> [Int] {
        let floor = ladderWindows(preset).min() ?? preset.advisoryFloorTokens
        return preset.contextSteps.filter { $0 < floor }.reversed()
    }

    /// The ladder's tiers (spec §4.4), largest first: UD-* only where the
    /// preset has them, because UD-Q8_K_XL / UD-Q6_K_XL allocate better than
    /// Q8_0. A de-censored variant ships standard names instead, so all its
    /// tiers are its ladder (spec 2026-12-30 §3). 8-bit is allowed on every
    /// chip (spec 2026-12-15 §4.1).
    private static func ladderTiers(_ preset: SplashPreset) -> [SplashQuantOption] {
        let ud = preset.quants.filter { $0.id.hasPrefix("UD-") }
        return Array((ud.isEmpty ? preset.quants : ud).reversed())
    }

    /// The one predicate of spec 2026-12-29 §2.3, "this plan fits": the first
    /// plan that holds `ceilingBytes` for one quant, one Vision flag and one
    /// Engram mode — each KV format in fidelity order over `windows`, best
    /// first, so the KV format gives way before the window moves. DFlash2 is on.
    private static func fittingPlan(
        preset: SplashPreset,
        quant: String,
        vision: Bool,
        engram: SplashEngramMode,
        ceilingBytes: Int64,
        windows: [Int]
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate)? {
        for kv in preset.kvFormats {
            for window in windows {
                let b = SplashPresetBinding(
                    presetID: preset.id, quant: quant,
                    visionEnabled: vision, dflash2Enabled: true, engramMode: engram,
                    maxContextTokens: SplashPresetBinding.storedStep(window, preset: preset))
                if let est = estimate(preset: preset, binding: b, kvFormat: kv),
                   est.totalBytes <= ceilingBytes {
                    return (b, kv, est)
                }
            }
        }
        return nil
    }

    /// The first plan that fits for one quant tier over `windows` (spec
    /// 2026-12-29 §2.3): each Engram mode, Vision in the preset's order, then
    /// each KV format over the windows — the KV format gives way before the
    /// window moves. DFlash2 is on. The ladder leaves `engramModes` and
    /// `visions` nil — every mode, the preset's Vision order; the floor names
    /// one of each.
    private static func fit(
        preset: SplashPreset,
        quant: String,
        ceilingBytes: Int64,
        windows: [Int],
        engramModes: [SplashEngramMode]? = nil,
        visions: [Bool]? = nil
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate)? {
        for mode in engramModes ?? engramCandidates(preset) {
            for vision in visions ?? (preset.tierOutranksVision ? [true, false] : [true]) {
                if let plan = fittingPlan(
                    preset: preset, quant: quant, vision: vision, engram: mode,
                    ceilingBytes: ceilingBytes, windows: windows) {
                    return plan
                }
            }
        }
        return nil
    }

    /// What one quant tier can do on this budget: the ladder windows, then the
    /// ones under them down to 100K.
    private static func firstFit(
        preset: SplashPreset,
        quant: SplashQuantOption,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate)? {
        fit(preset: preset, quant: quant.id, ceilingBytes: ceilingBytes, windows: ladderWindows(preset))
            ?? fit(preset: preset, quant: quant.id, ceilingBytes: ceilingBytes, windows: lowWindows(preset))
    }

    private static func pickBest(
        preset: SplashPreset,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate, reason: String, outcome: PickOutcome) {
        let orderedQuants = ladderTiers(preset)
        let ladder = ladderWindows(preset)
        let low = lowWindows(preset)

        // One ordered list (spec §4.4; the windows per spec 2026-12-29 §2.3):
        // weight precision gives way last.
        for q in orderedQuants {
            if let plan = fit(preset: preset, quant: q.id, ceilingBytes: ceilingBytes, windows: ladder) {
                return (plan.binding, plan.kvFormat, plan.estimate,
                        describeChoice(preset: preset, binding: plan.binding), outcome: .list)
            }
        }
        // The smallest tier only: the window goes on down, to 100K.
        if let smallestTier = orderedQuants.last,
           let plan = fit(preset: preset, quant: smallestTier.id, ceilingBytes: ceilingBytes, windows: low) {
            return (plan.binding, plan.kvFormat, plan.estimate,
                    describeChoice(preset: preset, binding: plan.binding), outcome: .list)
        }

        // Floor (spec §4.4, "as today"): the smallest quant with Engram off,
        // Vision on then off; each Vision keeps the ladder's order — a KV format
        // over its windows — over the ladder windows first, then the ones under
        // them (spec 2026-12-29 §2.3). When nothing fits the fewest-bytes format
        // goes out anyway; with the window asked for explicitly, Splash then
        // refuses to start (spec §4.6).
        let smallest = preset.quants.first?.id ?? "UD-Q3_K_XL"
        let floorEngram: SplashEngramMode = preset.supportsEngram ? .off : .auto
        for vision in [true, false] {
            if let plan = fit(preset: preset, quant: smallest, ceilingBytes: ceilingBytes, windows: ladder,
                              engramModes: [floorEngram], visions: [vision])
                ?? fit(preset: preset, quant: smallest, ceilingBytes: ceilingBytes, windows: low,
                       engramModes: [floorEngram], visions: [vision]) {
                let reason = vision
                    ? "Compact fit for tight Unified Memory"
                    : "Vision disabled (--language-only) to fit within Unified Memory"
                return (plan.binding, plan.kvFormat, plan.estimate, reason, outcome: .floor)
            }
        }
        // Nothing fits: the minimum goes out with the window at 100K.
        let floorBinding = SplashPresetBinding(
            presetID: preset.id, quant: smallest,
            visionEnabled: false, dflash2Enabled: true, engramMode: floorEngram,
            maxContextTokens: SplashPresetBinding.storedStep(preset.contextSteps.first ?? preset.contextLength, preset: preset))
        let floorKV = preset.smallestKVFormat
        // Every catalog format has its bytes-per-token row
        // (everyCatalogKVFormatHasItsBytesPerToken). If one ever does not, the
        // floor goes out without a KV term rather than trapping the proxy.
        let minimumReason = "Minimum footprint preset (exceeds current GPU memory budget)"
        guard let floorEst = estimate(preset: preset, binding: floorBinding, kvFormat: floorKV) else {
            return (floorBinding, floorKV,
                    VRAMEstimate(backboneBytes: preset.quantOption(id: smallest)?.backboneBytes ?? 0,
                                 engramRAMBytes: 0, engramDiskBytes: 0, visionBytes: 0,
                                 dflash2Bytes: preset.dflash2RuntimeBytes, kvFormat: floorKV,
                                 kvBytes: 0, contextTokens: floorBinding.servedContextTokens(preset: preset)),
                    minimumReason, outcome: .minimumFootprint)
        }
        return (floorBinding, floorKV, floorEst, minimumReason, outcome: .minimumFootprint)
    }

    private static func describeChoice(
        preset: SplashPreset,
        binding: SplashPresetBinding
    ) -> String {
        var parts = ["Best fit for local VRAM"]
        if preset.supportsEngram {
            if binding.engramMode == .auto {
                parts.append("full Engram in RAM (no SSD read bottleneck)")
            } else {
                parts.append("Engram \(binding.engramMode.shortLabel)")
            }
        }
        // Spec 2026-12-29 §3.2: said when the window is under the start.
        let window = binding.servedContextTokens(preset: preset)
        if window < preset.recommendedStartTokens {
            parts.append("context \(SplashPreset.shortContextLabel(window)): "
                + "\(SplashPreset.shortContextLabel(preset.recommendedStartTokens)) does not fit")
        }
        return parts.joined(separator: " · ")
    }

    /// What one quant tier costs this Mac (spec 2026-12-29 §3.2): the marker of
    /// the tier row and what its first fit gave up.
    struct TierFitReport: Equatable, Sendable {
        let fit: TierFit
        let visionEnabled: Bool
        let contextTokens: Int

        /// "Fits", "Fits with INT8 KV", "Fits without Vision", "Fits with INT8
        /// KV at 100K ctx", "Does not fit".
        func label(advisoryFloorTokens: Int = 200_000) -> String {
            guard fit != .doesNotFit else { return fit.label }
            var parts = ["Fits"]
            if case .fitsLowerKV(let format) = fit { parts.append("with \(format.label) KV") }
            if !visionEnabled { parts.append("without Vision") }
            if contextTokens < advisoryFloorTokens { parts.append("at \(SplashPreset.contextLabel(contextTokens))") }
            return parts.joined(separator: " ")
        }
    }

    /// Whether one quant tier fits this Mac, at either reserve level, and what
    /// the first fit cost: Vision on, DFlash2 on, each Engram mode with the KV
    /// formats in fidelity order over the ladder windows, then the ones under
    /// them (spec 2026-12-29 §3.2).
    static func tierFitReport(
        preset: SplashPreset,
        quant: String,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> TierFitReport {
        guard let q = preset.quantOption(id: quant) else {
            return TierFitReport(fit: .doesNotFit, visionEnabled: true, contextTokens: preset.contextLength)
        }
        // The marker is judged like the recommendation (owner 2026-12-16): at
        // the first level at which the tier's plan fits.
        let judged = judgingLevel(physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB) { ceiling in
            firstFit(preset: preset, quant: q, ceilingBytes: ceiling) != nil
        }
        guard let plan = firstFit(preset: preset, quant: q, ceilingBytes: judged.ceilingBytes) else {
            return TierFitReport(fit: .doesNotFit, visionEnabled: true, contextTokens: preset.contextLength)
        }
        let best = preset.kvFormats.first
        return TierFitReport(
            fit: plan.kvFormat == best ? .fitsBestKV(plan.kvFormat) : .fitsLowerKV(plan.kvFormat),
            visionEnabled: plan.binding.visionEnabled,
            contextTokens: plan.estimate.contextTokens)
    }

    /// The marker alone (spec 2026-12-15 §4.5).
    static func tierFit(
        preset: SplashPreset,
        quant: String,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> TierFit {
        tierFitReport(
            preset: preset, quant: quant,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB).fit
    }

    /// One step of the grid as the sheet's Max context menu shows it (spec
    /// 2026-12-29 §3.2).
    struct ContextOption: Equatable, Sendable, Identifiable {
        let tokens: Int
        /// The binding's plan holds at this step, at either reserve level.
        let fits: Bool
        /// When it does not: the largest ladder tier that holds at this step
        /// with the binding's other choices; nil when none does.
        let fittingQuant: String?
        var id: Int { tokens }
    }

    /// Every step of the preset's grid for `binding` on this Mac. "Holds" is
    /// judged at the most generous reserve level, as the tier marker is.
    static func contextOptions(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> [ContextOption] {
        // A wired limit set ignores the reserve, so the last level is the room.
        let room = ceilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
            reserveGB: reserveLadderGB.last ?? reserveLadderGB[0])
        let ladder = ladderTiers(preset)
        return preset.contextSteps.map { tokens in
            var at = binding
            at.maxContextTokens = SplashPresetBinding.storedStep(tokens, preset: preset)
            let fits = holds(preset: preset, binding: at, ceilingBytes: room)
            return ContextOption(
                tokens: tokens, fits: fits,
                fittingQuant: fits ? nil : ladder.first { tier in
                    var other = at
                    other.quant = tier.id
                    return holds(preset: preset, binding: other, ceilingBytes: room)
                }?.id)
        }
    }

    /// Evaluates version and memory diagnostics for a preset configuration.
    static func compatibilityIssues(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current,
        installedSplashVersion: String? = nil
    ) -> [CompatibilityIssue] {
        var issues: [CompatibilityIssue] = []

        if let minVer = preset.minimumSplashVersion,
           let installedRaw = installedSplashVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !installedRaw.isEmpty,
           let parsed = SplashVersion.parseTag(installedRaw) ?? SplashVersion.parse(installedRaw),
           SplashVersion.isOlder(parsed, than: minVer) {
            let reqStr = minVer.map(String.init).joined(separator: ".")
            issues.append(.splashVersionTooOld(
                required: reqStr, installed: installedRaw, isFork: chip != .officialM3Plus))
        }

        // Spec 2026-12-29 §2.2: advised against, never refused.
        let window = binding.servedContextTokens(preset: preset)
        if window < preset.advisoryFloorTokens {
            issues.append(.contextBelowAdvisory(tokens: window))
        }

        // One fit basis (spec §4.3) and one judging level (owner 2026-12-16):
        // the first reserve level at which the binding's plan fits — the one
        // the sheet and the spawn use.
        let judged = judgingCeiling(
            preset: preset, binding: binding,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let kvFormat = resolveKVFormat(preset: preset, binding: binding, ceilingBytes: judged.ceilingBytes)
        if let best = preset.kvFormats.first, kvFormat != best {
            // Whenever the served format is not the model's best, whether the
            // advisor chose it or the user did (spec §4.5).
            issues.append(.kvCacheBelowBest(format: kvFormat, best: best))
        }
        if wiredLimitMB <= 0, judged.reserveGB != reserveLadderGB[0] {
            // The plan fits only with less than 8 GB left for macOS.
            issues.append(.tightMemoryReserve(reserveGB: judged.reserveGB))
        }

        if let est = estimate(preset: preset, binding: binding, kvFormat: kvFormat) {
            if est.totalBytes > judged.ceilingBytes {
                issues.append(.exceedsVRAMCeiling(
                    requiredBytes: est.totalBytes, ceilingBytes: judged.ceilingBytes))
            } else if let hint = wiredLimitHint(
                estimateBytes: est.totalBytes,
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB) {
                // It fits the budget, but macOS wires less than that by default.
                issues.append(hint)
            }
        }

        return issues
    }
}
