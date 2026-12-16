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
        /// The window the KV cache is sized for: the preset's `contextLength`.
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
        case exceedsVRAMCeiling(requiredBytes: Int64, ceilingBytes: Int64, fitsIfWiredLimitRaised: Bool)
        /// The KV cache runs below the model's best format (spec 2026-12-15 §4.5). Advisory.
        case kvCacheBelowBest(format: SplashKVFormat, best: SplashKVFormat)

        var id: String {
            switch self {
            case .splashVersionTooOld(let req, let inst, _): return "ver-\(req)-\(inst)"
            case .exceedsVRAMCeiling(let r, let c, _): return "vram-\(r)-\(c)"
            case .kvCacheBelowBest(let f, let b): return "kv-\(f.rawValue)-\(b.rawValue)"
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
            case .exceedsVRAMCeiling(let req, let ceil, let fitsRaised):
                let reqStr = ByteCountFormatter.string(fromByteCount: req, countStyle: .memory)
                let ceilStr = ByteCountFormatter.string(fromByteCount: ceil, countStyle: .memory)
                if fitsRaised {
                    return "Estimated \(reqStr) exceeds macOS's current \(ceilStr) GPU wired limit — raise the macOS Wired VRAM limit below (or pick a smaller quant / Engram SSD offload)."
                }
                return "Estimated \(reqStr) exceeds available \(ceilStr) GPU memory — pick a smaller quant, enable Engram SSD offload, or turn off Vision."
            case .kvCacheBelowBest(let format, let best):
                return "KV cache runs at \(format.label) instead of \(best.label) — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores \(best.label)."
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
        /// Non-nil when `wiredLimitMB == 0` and raising `iogpu.wired_limit_mb`
        /// unlocks a better tier, keeps the Engram table in RAM, or restores a
        /// better KV format.
        let wiredLimitUpgradeHint: String?
    }

    static func systemMemoryBytes() -> UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    /// Effective Metal wired allocation ceiling: explicit `iogpu.wired_limit_mb`
    /// when `> 0`, else macOS's default ~75% of physical Unified Memory.
    static func effectiveVRAMCeilingBytes(physicalRAMBytes: UInt64, wiredLimitMB: Int) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return min(physical, Int64(wiredLimitMB) * mib)
        }
        return Int64(Double(physical) * 0.75)
    }

    /// Memory footprint of `binding` with the KV cache in `kvFormat` (spec
    /// 2026-12-15 §4.3): `backbone + engramRAM + vision + dflash2 + kvBytes`,
    /// `kvBytes` being the cache at the preset's window. nil for an unknown
    /// quant or a format the model does not offer.
    static func estimate(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        kvFormat: SplashKVFormat
    ) -> VRAMEstimate? {
        guard let q = preset.quantOption(id: binding.quant),
              let kvBytes = preset.kvBytes(for: kvFormat) else { return nil }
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
            contextTokens: preset.contextLength)
    }

    /// The format a binding serves with (spec §4.3): the user's choice when the
    /// model offers it; otherwise the first of `kvFormats` whose estimate fits
    /// the ceiling, holding the user's quant and Engram mode; the best format
    /// when none fits (`.exceedsVRAMCeiling` then says so).
    static func resolveKVFormat(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        ceilingBytes: Int64
    ) -> SplashKVFormat {
        if let chosen = binding.kvCache.format, preset.kvFormats.contains(chosen) {
            return chosen
        }
        for format in preset.kvFormats {
            if let est = estimate(preset: preset, binding: binding, kvFormat: format),
               est.totalBytes <= ceilingBytes {
                return format
            }
        }
        return preset.kvFormats.first ?? .int8
    }

    static func resolveKVFormat(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> SplashKVFormat {
        resolveKVFormat(
            preset: preset, binding: binding,
            ceilingBytes: effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB))
    }

    /// Picks the highest-quality Unsloth Dynamic (`UD-*`) configuration that
    /// fits the Mac's effective GPU VRAM ceiling (spec 2026-12-15 §4.4).
    /// `chip` is kept for callers; it no longer changes the pick.
    static func recommend(
        preset: SplashPreset,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current
    ) -> Recommendation {
        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let primary = pickBest(preset: preset, ceilingBytes: ceiling)

        var hint: String?
        if wiredLimitMB <= 0 {
            let boostedMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let boostedCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: boostedMB)
            if boostedCeiling > ceiling {
                let boosted = pickBest(preset: preset, ceilingBytes: boostedCeiling)
                if boosted.binding.quant != primary.binding.quant {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB unlocks \(boosted.binding.quant)."
                } else if preset.supportsEngram,
                          primary.binding.engramMode != .auto,
                          boosted.binding.engramMode == .auto {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB keeps the full Engram table in RAM without SSD streaming."
                } else if boosted.kvFormat != primary.kvFormat {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB restores \(boosted.kvFormat.label) KV cache."
                }
            }
        }

        return Recommendation(
            binding: primary.binding,
            kvFormat: primary.kvFormat,
            estimate: primary.estimate,
            ceilingBytes: ceiling,
            reason: primary.reason,
            wiredLimitUpgradeHint: hint)
    }

    /// Engram modes the ordered list tries (spec §4.4): a RAM row cache of at
    /// least 2 GiB, so a higher quant never forces uncached SSD streaming;
    /// `.off` is reserved for the floor.
    private static func engramCandidates(_ preset: SplashPreset) -> [SplashEngramMode] {
        preset.supportsEngram ? [.auto, .ssdCache8G, .ssdCache4G, .ssdCache2G] : [.auto]
    }

    /// The first candidate of the ordered list for one quant tier that fits:
    /// Vision on, DFlash2 on, each Engram mode with the KV formats in fidelity
    /// order (spec §4.4).
    private static func firstFit(
        preset: SplashPreset,
        quant: SplashQuantOption,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate)? {
        for mode in engramCandidates(preset) {
            let b = SplashPresetBinding(
                presetID: preset.id, quant: quant.id,
                visionEnabled: true, dflash2Enabled: true, engramMode: mode)
            for kv in preset.kvFormats {
                if let est = estimate(preset: preset, binding: b, kvFormat: kv),
                   est.totalBytes <= ceilingBytes {
                    return (b, kv, est)
                }
            }
        }
        return nil
    }

    private static func pickBest(
        preset: SplashPreset,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate, reason: String) {
        // UD-* tiers only, best first; Q8_0 stays out because UD-Q8_K_XL /
        // UD-Q6_K_XL allocate better. 8-bit is allowed on every chip (spec 2026-12-15 §4.1).
        let orderedQuants = preset.quants
            .filter { $0.id.hasPrefix("UD-") }
            .reversed()

        // One ordered list (spec §4.4): weight precision gives way last.
        for q in orderedQuants {
            if let fit = firstFit(preset: preset, quant: q, ceilingBytes: ceilingBytes) {
                return (fit.binding, fit.kvFormat, fit.estimate,
                        describeChoice(preset: preset, binding: fit.binding))
            }
        }

        // Floor (spec §4.4, "as today"): the smallest quant with Engram off,
        // Vision on then off, the best KV format that fits. When nothing fits
        // the fewest-bytes format goes out anyway: the engine then serves a
        // smaller window (spec §4.6).
        let smallest = preset.quants.first?.id ?? "UD-Q3_K_XL"
        let floorEngram: SplashEngramMode = preset.supportsEngram ? .off : .auto
        for vision in [true, false] {
            let b = SplashPresetBinding(
                presetID: preset.id, quant: smallest,
                visionEnabled: vision, dflash2Enabled: true, engramMode: floorEngram)
            let kv = resolveKVFormat(preset: preset, binding: b, ceilingBytes: ceilingBytes)
            if let est = estimate(preset: preset, binding: b, kvFormat: kv),
               est.totalBytes <= ceilingBytes {
                let reason = vision
                    ? "Compact fit for tight Unified Memory"
                    : "Vision disabled (--language-only) to fit within Unified Memory"
                return (b, kv, est, reason)
            }
        }
        let floorBinding = SplashPresetBinding(
            presetID: preset.id, quant: smallest,
            visionEnabled: false, dflash2Enabled: true, engramMode: floorEngram)
        let floorKV = preset.kvFormats.min {
            (preset.kvBytes(for: $0) ?? Int64.max) < (preset.kvBytes(for: $1) ?? Int64.max)
        } ?? .int8
        // Every catalog format has its bytes-per-token row
        // (everyCatalogKVFormatHasItsBytesPerToken). If one ever does not, the
        // floor goes out without a KV term rather than trapping the proxy.
        guard let floorEst = estimate(preset: preset, binding: floorBinding, kvFormat: floorKV) else {
            return (floorBinding, floorKV,
                    VRAMEstimate(backboneBytes: preset.quantOption(id: smallest)?.backboneBytes ?? 0,
                                 engramRAMBytes: 0, engramDiskBytes: 0, visionBytes: 0,
                                 dflash2Bytes: preset.dflash2RuntimeBytes, kvFormat: floorKV,
                                 kvBytes: 0, contextTokens: preset.contextLength),
                    "Minimum footprint preset (exceeds current GPU memory budget)")
        }
        return (floorBinding, floorKV, floorEst,
                "Minimum footprint preset (exceeds current GPU memory budget)")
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
        return parts.joined(separator: " · ")
    }

    /// Whether one quant tier fits this Mac with Vision and DFlash2 on, and
    /// with which KV format (spec §4.5): the first candidate of the ordered
    /// list for that tier, else `.doesNotFit`.
    static func tierFit(
        preset: SplashPreset,
        quant: String,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> TierFit {
        guard let q = preset.quantOption(id: quant),
              let best = preset.kvFormats.first else { return .doesNotFit }
        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        guard let fit = firstFit(preset: preset, quant: q, ceilingBytes: ceiling) else {
            return .doesNotFit
        }
        return fit.kvFormat == best ? .fitsBestKV(fit.kvFormat) : .fitsLowerKV(fit.kvFormat)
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

        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let kvFormat = resolveKVFormat(preset: preset, binding: binding, ceilingBytes: ceiling)
        if let best = preset.kvFormats.first, kvFormat != best {
            // Whenever the served format is not the model's best, whether the
            // advisor chose it or the user did (spec §4.5).
            issues.append(.kvCacheBelowBest(format: kvFormat, best: best))
        }

        // One fit basis (spec §4.3): the same computed estimate the sheet shows.
        if let est = estimate(preset: preset, binding: binding, kvFormat: kvFormat),
           est.totalBytes > ceiling {
            let maxWiredMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let maxCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: maxWiredMB)
            issues.append(.exceedsVRAMCeiling(
                requiredBytes: est.totalBytes,
                ceilingBytes: ceiling,
                fitsIfWiredLimitRaised: wiredLimitMB <= 0 && est.totalBytes <= maxCeiling))
        }

        return issues
    }
}
