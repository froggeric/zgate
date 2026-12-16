import Foundation
import Testing
@testable import ZGate

@Suite struct SplashPresetAndVRAMTests {
    private let gib: UInt64 = 1_073_741_824

    // MARK: - Catalog integrity

    @Test func catalogIncludesQwen38AndQwen4WithVerifiedDigests() {
        #expect(SplashPreset.catalog.map(\.id) == ["qwen3.8-27b", "qwen4-35b-a3b"])

        let q38 = SplashPreset.qwen38_27B
        #expect(q38.contextLength == 262_144)
        #expect(q38.kvFormats == [.bf16, .int8])
        #expect(q38.kvBytes(for: .bf16) == 17_179_869_184)        // 16 GiB at 262,144
        #expect(q38.kvBytes(for: .int8) == 8_589_934_592)         // 8 GiB
        #expect(q38.kvBytes(for: .nvfp4) == nil)                  // Qwen 3.8 has no NVFP4
        #expect(q38.contextLabel == "262K ctx")
        #expect(!q38.supportsEngram)
        #expect(q38.minimumSplashVersion == nil)
        #expect(q38.dflash2Files.first?.repo == "incoai/Qwen3.8-27B-DFlash2")

        let q4 = SplashPreset.qwen4_35B_A3B
        #expect(q4.contextLength == 1_000_000)                    // what Splash's 1M means (spec §4.6)
        #expect(q4.kvFormats == [.nvfp4, .bf16, .int8])
        #expect(q4.kvBytes(for: .nvfp4) == 6_400_000_000)
        #expect(q4.kvBytes(for: .bf16) == 21_120_000_000)
        #expect(q4.kvBytes(for: .int8) == 11_040_000_000)
        #expect(q4.contextLabel == "1M ctx")
        #expect(q4.supportsEngram)
        #expect(q4.minimumSplashVersion == [1, 7, 6])
        #expect(q4.dflash2Files.first?.repo == "RadixArk/Qwen4-35B-A3B-Dflash2")

        for preset in SplashPreset.catalog {
            for quant in preset.quants {
                #expect(!quant.files.isEmpty)
                for file in quant.files {
                    #expect(file.sizeBytes > 0)
                    #expect(file.sha256?.count == 64)
                }
            }
            #expect(preset.visionFile.sha256?.count == 64)
            let safetensors = preset.dflash2Files.first { $0.remotePath.hasSuffix(".safetensors") }
            #expect(safetensors?.sha256?.count == 64)
        }
        for preset in SplashPreset.catalog {
            for format in preset.kvFormats {
                #expect((preset.kvBytesPerToken[format] ?? 0) > 0, "\(preset.id) \(format.rawValue)")
            }
        }
        #expect(SplashPreset.contextLabel(131_072) == "131K ctx")
    }

    // MARK: - CLI flag composition & custom SSD paths

    @Test func qwen4PresetComposesShardedModelDirAndEngramFlags() throws {
        let binding = SplashPresetBinding(
            presetID: "qwen4-35b-a3b",
            quant: "UD-Q4_K_XL",
            visionEnabled: true,
            dflash2Enabled: true,
            engramMode: .ssdCache4G)
        let profile = try #require(SplashProfile.fromPreset(binding))
        let storage = SplashStorage(
            modelsDirectory: "/Volumes/ssd/ai/llm-models",
            persistentCache: true,
            cacheDir: "/Volumes/ssd/ai/cache/splash",
            maxCacheDisk: "20G")

        let argv = profile.serveArguments(
            port: 8123, storage: storage, kvFormat: .nvfp4, maxContext: 1_000_000,
            fileExists: { _ in false })
        #expect(argv == [
            "serve",
            "--model", "local/qwen4-35b-a3b",
            "--model-dir", "/Volumes/ssd/ai/llm-models/Qwen4-35B-A3B/UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf",
            "--draft-model", "/Volumes/ssd/ai/llm-models/Qwen4-35B-A3B/DFlash2",
            "--mmproj", "/Volumes/ssd/ai/llm-models/Qwen4-35B-A3B/mmproj-BF16.gguf",
            "--ple-memory", "4G",
            "--kv-format", "nvfp4",
            "--max-context", "1000000",
            "--persistent-cache", "--cache-dir", "/Volumes/ssd/ai/cache/splash",
            "--max-cache-disk", "20G",
            "--port", "8123",
        ])
    }

    @Test func disablingVisionEmitsLanguageOnlyAndOmitsMmproj() throws {
        let binding = SplashPresetBinding(
            presetID: "qwen3.8-27b",
            quant: "UD-Q4_K_XL",
            visionEnabled: false,
            dflash2Enabled: false,
            engramMode: .auto)
        var profile = try #require(SplashProfile.fromPreset(binding))
        profile.extraArgs = ["--max-memory", "32G"]
        let storage = SplashStorage(modelsDirectory: "/ext/models")

        let argv = profile.serveArguments(
            port: 8123, storage: storage, kvFormat: .bf16, maxContext: 262_144,
            fileExists: { _ in false })
        #expect(argv == [
            "serve",
            "--model", "local/qwen3.8-27b",
            "--model-dir", "/ext/models/Qwen3.8-27B/Qwen3.8-27B-UD-Q4_K_XL.gguf",
            "--language-only",
            "--kv-format", "bf16",
            "--max-context", "262144",
            "--max-memory", "32G",
            "--port", "8123",
        ])
    }

    @Test func extraArgsOverridePleMemoryWithoutDuplicatingFlag() throws {
        let binding = SplashPresetBinding(
            presetID: "qwen4-35b-a3b",
            quant: "UD-Q4_K_XL",
            visionEnabled: true,
            dflash2Enabled: true,
            engramMode: .ssdCache2G)
        var profile = try #require(SplashProfile.fromPreset(binding))
        profile.extraArgs = ["--ple-memory", "6G"]
        let argv = profile.serveArguments(
            port: 8123,
            storage: SplashStorage(modelsDirectory: "/ext/models"),
            fileExists: { _ in false })
        let pleIndices = argv.indices.filter { argv[$0] == "--ple-memory" }
        #expect(pleIndices.count == 1)
        #expect(argv[pleIndices[0] + 1] == "6G")
    }

    @Test func extraArgsOverrideKVFormatAndMaxContextWithoutDuplicatingFlags() throws {
        var profile = try #require(SplashProfile.fromPreset(
            SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")))
        let storage = SplashStorage(modelsDirectory: "/ext/models")

        // `--flag=X` for the KV format, `--flag X` for the context.
        profile.extraArgs = ["--kv-format=int8", "--max-context", "131072"]
        let equals = profile.serveArguments(
            port: 8123, storage: storage, kvFormat: .bf16, maxContext: 262_144, fileExists: { _ in false })
        #expect(equals.filter { $0 == "--kv-format" }.isEmpty)
        #expect(equals.filter { $0.hasPrefix("--kv-format=") } == ["--kv-format=int8"])
        #expect(equals.filter { $0.hasPrefix("--max-context=") }.isEmpty)
        let ctx = try #require(equals.indices.filter { equals[$0] == "--max-context" }.first)
        #expect(equals.indices.filter { equals[$0] == "--max-context" }.count == 1)
        #expect(equals[ctx + 1] == "131072")

        // `--flag X` for the KV format, `--flag=X` for the context.
        profile.extraArgs = ["--kv-format", "int8", "--max-context=131072"]
        let spaced = profile.serveArguments(
            port: 8123, storage: storage, kvFormat: .bf16, maxContext: 262_144, fileExists: { _ in false })
        #expect(spaced.filter { $0 == "--kv-format" }.count == 1)
        let kv = try #require(spaced.firstIndex(of: "--kv-format"))
        #expect(spaced[kv + 1] == "int8")
        #expect(spaced.filter { $0.hasPrefix("--max-context") } == ["--max-context=131072"])
    }

    @Test func extraArgsKVOverrideIsParsedInBothForms() {
        #expect(SplashKVChoice(overrideIn: ["--kv-format", "int8"]) == .int8)
        #expect(SplashKVChoice(overrideIn: ["--kv-format=nvfp4"]) == .nvfp4)
        // The last one wins, as at the engine; `auto` and unknown values pin nothing.
        #expect(SplashKVChoice(overrideIn: ["--kv-format=int8", "--kv-format", "bf16"]) == .bf16)
        #expect(SplashKVChoice(overrideIn: ["--kv-format", "auto"]) == nil)
        #expect(SplashKVChoice(overrideIn: ["--kv-format", "fp8"]) == nil)
        #expect(SplashKVChoice(overrideIn: ["--max-context", "1M"]) == nil)
        #expect(SplashKVChoice(overrideIn: []) == nil)
        #expect(SplashKVChoice(.int8).format == .int8)
        #expect(SplashKVChoice.auto.format == nil)
    }

    @Test func menuLabelDerivesFromThePresetWindow() {
        #expect(SplashPreset.contextLabel(262_144) == "262K ctx")
        #expect(SplashPreset.contextLabel(1_000_000) == "1M ctx")
        #expect(SplashPreset.qwen4_35B_A3B.contextLabel == "1M ctx")
    }

    // MARK: - Missing files & alternate mmproj detection

    @Test func missingFilesSharesVisionAndDFlashAcrossQuants() {
        let q4 = SplashPreset.qwen4_35B_A3B
        let b4 = SplashPresetBinding(presetID: q4.id, quant: "UD-Q4_K_XL")
        let b6 = SplashPresetBinding(presetID: q4.id, quant: "UD-Q6_K_XL")

        // Simulate UD-Q4_K_XL fully downloaded on /ssd/models.
        var diskSizes: [String: Int64] = [:]
        let root = q4.presetRoot(modelsDirectory: "/ssd/models")
        for f in q4.requiredFiles(for: b4) {
            diskSizes[f.destinationURL(presetRoot: root).path] = f.sizeBytes
        }

        #expect(q4.missingFiles(for: b4, modelsDirectory: "/ssd/models", fileSizeAt: { diskSizes[$0] }).isEmpty)

        // Switching to UD-Q6_K_XL only needs the 2 Q6 shards — mmproj and DFlash2 are reused!
        let missingForQ6 = q4.missingFiles(
            for: b6, modelsDirectory: "/ssd/models", fileSizeAt: { diskSizes[$0] })
        #expect(missingForQ6.count == 2)
        #expect(missingForQ6.allSatisfy { $0.localRelativePath.hasPrefix("UD-Q6_K_XL/") })
    }

    @Test func existingMmprojF16SatisfiesVisionRequirement() {
        let q38 = SplashPreset.qwen38_27B
        let binding = SplashPresetBinding(presetID: q38.id, quant: "Q8_0", visionEnabled: true, dflash2Enabled: false)
        let root = q38.presetRoot(modelsDirectory: "/ssd/models")
        let diskSizes: [String: Int64] = [
            root.appendingPathComponent("Qwen3.8-27B-Q8_0.gguf").path: 29_047_086_048,
            root.appendingPathComponent("mmproj-F16.gguf").path: 928_000_000,
        ]
        let missing = q38.missingFiles(
            for: binding, modelsDirectory: "/ssd/models", fileSizeAt: { diskSizes[$0] })
        #expect(missing.isEmpty)
        let resolved = q38.resolvedPaths(
            for: binding, modelsDirectory: "/ssd/models", fileExists: { diskSizes[$0] != nil })
        #expect(resolved?.mmproj == "/ssd/models/Qwen3.8-27B/mmproj-F16.gguf")
    }

    // MARK: - VRAM recommender across Mac Unified Memory tiers

    @Test func recommendsEightBitOnEveryChip() {
        // 96 GB M2 Max (fork): 8-bit is allowed on every chip (spec 2026-12-15 §4.1) → UD-Q8_K_XL.
        let m2Max96_q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(m2Max96_q38.binding.quant == "UD-Q8_K_XL")
        #expect(m2Max96_q38.binding.visionEnabled && m2Max96_q38.binding.dflash2Enabled)

        let m2Max96_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(m2Max96_q4.binding.quant == "UD-Q8_K_XL")
        #expect(m2Max96_q4.binding.engramMode == .auto)

        // 96 GB M3 Max (official): the same UD-Q8_K_XL.
        let m3Max96_q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(m3Max96_q38.binding.quant == "UD-Q8_K_XL")

        let m3Max96_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(m3Max96_q4.binding.quant == "UD-Q8_K_XL")

        // 64 GB M2 Max (fork, 48 GiB default ceiling): Qwen4 picks UD-Q6_K_XL with 8G Engram cache.
        let m2Max64_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(m2Max64_q4.binding.quant == "UD-Q6_K_XL")
        #expect(m2Max64_q4.binding.engramMode == .ssdCache8G)

        // 64 GB M3 Max (official, 48 GiB default ceiling): picks UD-Q6_K_XL by default, AND surfaces
        // wiredLimitUpgradeHint showing raising wired VRAM to 56 GB unlocks UD-Q8_K_XL!
        let m3Max64_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(m3Max64_q4.binding.quant == "UD-Q6_K_XL")
        #expect(m3Max64_q4.wiredLimitUpgradeHint?.contains("UD-Q8_K_XL") == true)

        // 48 GB Mac: Qwen4 fits UD-Q4_K_XL with Engram SSD offload.
        let mac48_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(mac48_q4.binding.quant == "UD-Q4_K_XL")
        #expect(mac48_q4.binding.engramMode != .auto)

        // 24 GB Mac: Qwen3.8 picks compact UD-Q3_K_XL.
        let mac24_q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(mac24_q38.binding.quant == "UD-Q3_K_XL")
    }

    // MARK: - Compatibility gates (Qwen4 Splash >= 1.7.6)

    @Test func compatibilityGatesQwen4OnOlderFork() {
        let q4Binding = SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL")

        let oldForkIssues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen4_35B_A3B,
            binding: q4Binding,
            physicalRAMBytes: 96 * gib,
            wiredLimitMB: 0,
            chip: .forkM1M2,
            installedSplashVersion: "1.7.3-m1")
        #expect(oldForkIssues.contains {
            if case .splashVersionTooOld(let req, let inst, let isFork) = $0 {
                return req == "1.7.6" && inst == "1.7.3-m1" && isFork
            }
            return false
        })
        #expect(oldForkIssues.contains { $0.blocksStart })

        // Once fork updates to 1.7.6-m1 and the quant fits, zero issues on 96 GB.
        let updatedForkIssues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen4_35B_A3B,
            binding: SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q6_K_XL"),
            physicalRAMBytes: 96 * gib,
            wiredLimitMB: 0,
            chip: .forkM1M2,
            installedSplashVersion: "1.7.6-m1")
        #expect(updatedForkIssues.isEmpty)
    }

    // MARK: - Manager missing-files startup guard

    @Test @MainActor func managerRefusesToSpawnPresetWithMissingFiles() async throws {
        let manager = SplashManager(
            binaryPathProvider: { URL(fileURLWithPath: "/usr/bin/true") },
            clock: ManualSplashClock(),
            probe: { _ in true })
        let binding = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q4_K_XL")
        let profile = try #require(SplashProfile.fromPreset(binding))
        manager.applySettings(SplashSettings(
            keepRunning: true,
            activeProfileID: profile.id,
            profiles: [profile],
            storage: SplashStorage(modelsDirectory: nil)))

        await manager.start(profile: profile)
        #expect(manager.state == .stopped)
        #expect(manager.launchCount == 0)
        #expect(manager.log.lines.contains { $0.contains("preset file(s) missing") })
    }
}
