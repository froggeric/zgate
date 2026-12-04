import Foundation

/// Hardware-aware Unified Memory / Metal VRAM calculator, preset recommender,
/// and chip/version compatibility checker. Pure & `nonisolated` so both UI
/// views and unit tests evaluate configurations deterministically.
nonisolated enum SplashVRAMAdvisor {
    static let gib: Int64 = 1_073_741_824
    static let mib: Int64 = 1_048_576
    static let defaultKVHeadroomBytes: Int64 = 6 * gib
    static let minimalKVHeadroomBytes: Int64 = 3 * gib

    struct VRAMEstimate: Equatable, Sendable {
        let backboneBytes: Int64
        let engramRAMBytes: Int64
        let engramDiskBytes: Int64
        let visionBytes: Int64
        let dflash2Bytes: Int64
        let kvHeadroomBytes: Int64

        var totalBytes: Int64 {
            backboneBytes + engramRAMBytes + visionBytes + dflash2Bytes + kvHeadroomBytes
        }

        var engramSavedBytes: Int64 {
            max(0, engramDiskBytes - engramRAMBytes)
        }
    }

    enum CompatibilityIssue: Equatable, Sendable, Identifiable {
        /// Hard gate on Start (pre-downloading to disk remains allowed).
        case splashVersionTooOld(required: String, installed: String, isFork: Bool)
        /// Advisory warning on M1/M2 fork when an 8-bit quant is chosen.
        case forkEightBitWarning(quant: String)
        /// Selected configuration exceeds current Metal wired memory ceiling.
        case exceedsVRAMCeiling(requiredBytes: Int64, ceilingBytes: Int64, fitsIfWiredLimitRaised: Bool)

        var id: String {
            switch self {
            case .splashVersionTooOld(let req, let inst, _): return "ver-\(req)-\(inst)"
            case .forkEightBitWarning(let q): return "fork8-\(q)"
            case .exceedsVRAMCeiling(let r, let c, _): return "vram-\(r)-\(c)"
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
            case .forkEightBitWarning(let quant):
                return "\(quant) is an 8-bit quant — the M1/M2 splash-m1 fork may not support all 8-bit kernels yet. UD-Q6_K_XL is recommended on M1/M2."
            case .exceedsVRAMCeiling(let req, let ceil, let fitsRaised):
                let reqStr = ByteCountFormatter.string(fromByteCount: req, countStyle: .memory)
                let ceilStr = ByteCountFormatter.string(fromByteCount: ceil, countStyle: .memory)
                if fitsRaised {
                    return "Estimated \(reqStr) exceeds macOS's current \(ceilStr) GPU wired limit — raise the macOS Wired VRAM limit below (or pick a smaller quant / Engram SSD offload)."
                }
                return "Estimated \(reqStr) exceeds available \(ceilStr) GPU memory — pick a smaller quant, enable Engram SSD offload, or turn off Vision."
            }
        }
    }

    struct Recommendation: Equatable, Sendable {
        let binding: SplashPresetBinding
        let estimate: VRAMEstimate
        let ceilingBytes: Int64
        let reason: String
        /// Non-nil when `wiredLimitMB == 0` and raising `iogpu.wired_limit_mb` unlocks a better tier/mode.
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

    static func estimate(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        kvHeadroomBytes: Int64 = defaultKVHeadroomBytes
    ) -> VRAMEstimate? {
        guard let q = preset.quantOption(id: binding.quant) else { return nil }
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
            kvHeadroomBytes: kvHeadroomBytes)
    }

    /// Picks the highest-quality Unsloth Dynamic (`UD-*`) configuration that fits
    /// within the Mac's effective GPU VRAM ceiling, respecting M1/M2 fork 8-bit limits.
    static func recommend(
        preset: SplashPreset,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current
    ) -> Recommendation {
        let primary = pickBest(
            preset: preset,
            ceilingBytes: effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB),
            chip: chip)

        var hint: String?
        if wiredLimitMB <= 0 {
            let boostedMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let boostedCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: boostedMB)
            if boostedCeiling > primary.ceilingBytes {
                let boosted = pickBest(preset: preset, ceilingBytes: boostedCeiling, chip: chip)
                if boosted.binding.quant != primary.binding.quant {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB unlocks \(boosted.binding.quant)."
                } else if preset.supportsEngram,
                          primary.binding.engramMode != .auto,
                          boosted.binding.engramMode == .auto {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB keeps the full Engram table in RAM without SSD streaming."
                }
            }
        }

        return Recommendation(
            binding: primary.binding,
            estimate: primary.estimate,
            ceilingBytes: primary.ceilingBytes,
            reason: primary.reason,
            wiredLimitUpgradeHint: hint)
    }

    private static func pickBest(
        preset: SplashPreset,
        ceilingBytes: Int64,
        chip: SplashChip?
    ) -> (binding: SplashPresetBinding, estimate: VRAMEstimate, ceilingBytes: Int64, reason: String) {
        let allowEightBit = (chip == .officialM3Plus)
        // Prefer calibrated UD-* tiers from highest precision downward; exclude Q8_0
        // from auto-pick because UD-Q8_K_XL / UD-Q6_K_XL offer superior dynamic allocation.
        let orderedQuants = preset.quants
            .filter { $0.id.hasPrefix("UD-") && (allowEightBit || !$0.isEightBit) }
            .reversed()

        // Pass 1 keeps at least a 2 GiB RAM row-cache for Engram tables so a
        // higher quant never forces uncached SSD thrashing (--ple-memory off);
        // .off is reserved for Pass 2 on tight-RAM (24–32 GB) Macs.
        let engramCandidates: [SplashEngramMode] = preset.supportsEngram
            ? [.auto, .ssdCache8G, .ssdCache4G, .ssdCache2G]
            : [.auto]

        // Pass 1: full multimodal + DFlash2 + comfortable 6 GiB KV headroom.
        for q in orderedQuants {
            for mode in engramCandidates {
                let b = SplashPresetBinding(
                    presetID: preset.id, quant: q.id,
                    visionEnabled: true, dflash2Enabled: true, engramMode: mode)
                if let est = estimate(preset: preset, binding: b, kvHeadroomBytes: defaultKVHeadroomBytes),
                   est.totalBytes <= ceilingBytes {
                    let reason = describeChoice(preset: preset, binding: b, chip: chip)
                    return (b, est, ceilingBytes, reason)
                }
            }
        }

        // Pass 2: tight Unified Memory (24–32 GB Macs) — try 3 GiB KV headroom, then text-only.
        for vision in [true, false] {
            for q in orderedQuants {
                let mode: SplashEngramMode = preset.supportsEngram ? .off : .auto
                let b = SplashPresetBinding(
                    presetID: preset.id, quant: q.id,
                    visionEnabled: vision, dflash2Enabled: true, engramMode: mode)
                if let est = estimate(preset: preset, binding: b, kvHeadroomBytes: minimalKVHeadroomBytes),
                   est.totalBytes <= ceilingBytes {
                    let reason = vision
                        ? "Compact fit for tight Unified Memory"
                        : "Vision disabled (--language-only) to fit within Unified Memory"
                    return (b, est, ceilingBytes, reason)
                }
            }
        }

        // Floor fallback: smallest quant with minimal footprint.
        let smallest = preset.quants.first?.id ?? "UD-Q3_K_XL"
        let fallbackBinding = SplashPresetBinding(
            presetID: preset.id,
            quant: smallest,
            visionEnabled: false,
            dflash2Enabled: true,
            engramMode: preset.supportsEngram ? .off : .auto)
        let fallbackEst = estimate(
            preset: preset, binding: fallbackBinding, kvHeadroomBytes: minimalKVHeadroomBytes)!
        return (
            fallbackBinding,
            fallbackEst,
            ceilingBytes,
            "Minimum footprint preset (exceeds current GPU memory budget)"
        )
    }

    private static func describeChoice(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        chip: SplashChip?
    ) -> String {
        var parts = ["Best fit for local VRAM"]
        if chip != .officialM3Plus, binding.quant == "UD-Q6_K_XL" {
            parts.append("capped at 6-bit for M1/M2 fork compatibility")
        }
        if preset.supportsEngram {
            if binding.engramMode == .auto {
                parts.append("full Engram in RAM (no SSD read bottleneck)")
            } else {
                parts.append("Engram \(binding.engramMode.shortLabel)")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Evaluates version, fork, and memory diagnostics for a preset configuration.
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

        if chip != .officialM3Plus,
           let q = preset.quantOption(id: binding.quant),
           q.isEightBit {
            issues.append(.forkEightBitWarning(quant: q.id))
        }

        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        if let est = estimate(preset: preset, binding: binding, kvHeadroomBytes: minimalKVHeadroomBytes),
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
