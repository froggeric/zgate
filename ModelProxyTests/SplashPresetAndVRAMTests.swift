import Foundation
import Testing
@testable import ZGate

@Suite struct SplashPresetAndVRAMTests {
    private let gib: UInt64 = 1_073_741_824

    // MARK: - Catalog integrity

    @Test func catalogIncludesQwen38AndQwen4WithVerifiedDigests() {
        #expect(SplashPreset.catalog.map(\.id) == [
            "qwen3.8-27b", "qwen4-35b-a3b", "muse-glimmer-1.5-30b", "mistral-5-nano",
            "qwen3.8-27b-uncensored", "qwen4-35b-a3b-uncensored",
            "muse-glimmer-1.5-30b-uncensored", "mistral-5-nano-uncensored"])

        let q38 = SplashPreset.qwen38_27B
        #expect(q38.contextLength == 262_144)
        #expect(q38.kvFormats == [.bf16, .int8])
        #expect(q38.kvBytes(for: .bf16) == 17_179_869_184)        // 16 GiB at 262,144
        #expect(q38.kvBytes(for: .int8) == 8_724_152_320)         // 8.1 GiB
        #expect(q38.kvBytes(for: .nvfp4) == nil)                  // Qwen 3.8 has no NVFP4

        // A window that overflows an Int64 gives nil, never a trap.
        #expect(q38.kvBytes(for: .bf16, contextTokens: .max) == nil)
        #expect(q38.kvBytes(for: .bf16, contextTokens: 0) == 0)
        #expect(q38.contextLabel == "262K ctx")
        #expect(!q38.supportsEngram)
        #expect(q38.minimumSplashVersion == nil)
        #expect(q38.dflash2Files.first?.repo == "incoai/Qwen3.8-27B-DFlash2")

        let q4 = SplashPreset.qwen4_35B_A3B
        #expect(q4.contextLength == 1_000_000)                    // what Splash's 1M means (spec §4.6)
        #expect(q4.kvFormats == [.nvfp4, .bf16, .int8])
        #expect(q4.kvBytes(for: .nvfp4) == 7_040_000_000)
        #expect(q4.kvBytes(for: .bf16) == 21_760_000_000)
        #expect(q4.kvBytes(for: .int8) == 11_680_000_000)
        #expect(q4.contextLabel == "1M ctx")
        #expect(q4.supportsEngram)
        #expect(q4.minimumSplashVersion == [1, 7, 6])
        #expect(q4.dflash2Files.first?.repo == "incoai/Qwen4-35B-A3B-DFlash2")
        // Inco's draft (owner 2026-12-16): Splash's default for Qwen 4 since 1.8.0-m1.
        #expect(q4.dflash2Files.map(\.repo) == ["incoai/Qwen4-35B-A3B-DFlash2", "incoai/Qwen4-35B-A3B-DFlash2"])
        let draft = q4.dflash2Files.first { $0.remotePath.hasSuffix(".safetensors") }
        #expect(draft?.sizeBytes == 790_326_328)
        #expect(draft?.sha256 == "9b707b7f542bedc150929ccaa303f1d9a86214d9ea8dabdb24f09189373881a1")
        #expect(q4.mtpSummary.hasPrefix("Inco's 395M DFlash 2 drafter"))
        // Shard 1 of every quant: Unsloth's MTP re-release of 2026-12-07, re-pinned 2026-12-16 from
        // the Hub's LFS metadata at revision 3260a77d; the sizes did not move.
        let shard1Bytes: [String: Int64] = [
            "UD-Q3_K_XL": 19_360_743_520, "UD-Q4_K_M": 23_664_328_800,
            "UD-Q4_K_XL": 24_719_106_144, "UD-Q5_K_XL": 27_838_636_640,
            "UD-Q6_K_XL": 30_450_999_392, "Q8_0": 38_232_743_776,
            "UD-Q8_K_XL": 40_530_169_952,
        ]
        let shard1SHA = [
            "UD-Q3_K_XL": "8f74f0d5a9dda914c5dc2046249002d529cdbb84155559514921779d68b61810",
            "UD-Q4_K_M": "d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433",
            "UD-Q4_K_XL": "df7f699db92f4950ec820c89925eb40d912ea6a4c3f0388610b37ffe8a9421e6",
            "UD-Q5_K_XL": "22db74d363c3e30d1c5d6aee2a73cecbf845cb4d072119bafe2b942cd26639a3",
            "UD-Q6_K_XL": "106ea147064cf7844dd3c078c294542cdf71280bb71cd9fed33a3cfebbf41f33",
            "Q8_0": "6c05843b3969dfe5cddd363859390cbd3c945442feee71928c03a15ac539ba04",
            "UD-Q8_K_XL": "30782cc438e6bf541166a1794252426276413fcb038ad1acd742ebc543011ee8",
        ]
        #expect(Set(shard1SHA.keys) == Set(q4.quants.map(\.id)))
        for quant in shard1SHA.keys.sorted() {
            let shard1 = q4.quantOption(id: quant)?.files.first { $0.remotePath.hasSuffix("-00001-of-00002.gguf") }
            #expect(shard1?.sha256 == shard1SHA[quant], "\(quant)")
            #expect(shard1?.sizeBytes == shard1Bytes[quant], "\(quant)")
        }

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

    // MARK: - Muse Glimmer 1.5 30B (Splash 1.9.1-m1)

    /// Manifest from the Hub's LFS metadata, 2026-12-25 (unsloth/Muse-Glimmer-1.5-30B-GGUF
    /// and meta-models/Muse-Glimmer-1.5-30B-INT4-assistant). KV from the config geometry:
    /// 52 layers = 13 full-attention + 39 sliding-window (2,048), 2 KV heads × 128 head_dim.
    @Test func museGlimmerPresetWithVerifiedManifestAndHybridKV() {
        let muse = SplashPreset.museGlimmer_15_30B
        #expect(muse.name == "Muse Glimmer 1.5 30B")
        #expect(muse.servedModelID == "local/muse-glimmer-1.5-30b")
        #expect(muse.folderName == "Muse-Glimmer-1.5-30B")
        #expect(muse.contextLength == 1_000_000)
        #expect(muse.contextLabel == "1M ctx")
        #expect(muse.kvFormats == [.bf16, .int8, .q4_gs32_zpf16])
        #expect(muse.kvBytesPerToken[.bf16] == 13_312)          // 13 × 2 × 2 × 128 × 2 B; engine-exact per /status 2026-12-25
        #expect(muse.kvBytesPerToken[.int8] == 6_864)           // derived 6,656 + 16 B per full-attention layer; /status 2026-12-25
        #expect(muse.kvBytesPerToken[.q4_gs32_zpf16] == 4_160)  // derived 3,744 + 32 B per full-attention layer; /status 2026-12-25
        #expect(muse.kvBytes(for: .bf16) == 13_312_000_000)
        #expect(muse.kvBytes(for: .int8) == 6_864_000_000)
        #expect(muse.kvBytes(for: .q4_gs32_zpf16) == 4_160_000_000)
        #expect(muse.smallestKVFormat == .q4_gs32_zpf16)
        #expect(!muse.supportsEngram)
        #expect(muse.minimumSplashVersion == [1, 9, 1])

        // Eight-tier single-file ladder from Unsloth; UD-Q4_K_XL is Meta's own
        // INT4-Q4_K republished (312 B of GGUF header apart).
        #expect(muse.quants.map(\.id) == [
            "UD-Q2_K_XL", "UD-Q3_K_XL", "UD-Q4_K_XL", "UD-Q5_K_M",
            "UD-Q5_K_XL", "UD-Q6_K_XL", "Q8_0", "BF16",
        ])
        let manifest: [String: (Int64, String)] = [
            "UD-Q2_K_XL": (12_439_331_104, "757a054e63a25605232c29a333909737d67536b99e1ba04416fdcd706ce95b26"),
            "UD-Q3_K_XL": (14_115_152_160, "8a52c27e22b8b87391d601a379ba122d27dc7e23b97ac7a477e85ea34cf8e5e0"),
            "UD-Q4_K_XL": (15_686_273_120, "638bff03d01a73b9a6efb869f8044e629f42664e947d1fc41956cdc192d584fa"),
            "UD-Q5_K_M": (19_194_299_168, "522167651d54599f1531eff28071d08617be6128256eb2079afae07f0662f349"),
            "UD-Q5_K_XL": (21_777_060_128, "875403b2b9fa8764ad62953b323f196814361ef3067f50e645f329f31869cb54"),
            "UD-Q6_K_XL": (26_245_435_936, "0ebdc4f468f57a18a26afb9bb1d62cef9afb8d98d88c2dc669a6632412606bfc"),
            "Q8_0": (29_612_982_336, "3ecb6a111c87cd1ebf51898b2f5472d2d4faeb639ca9dfa058d34fac19a3e77f"),
            "BF16": (55_725_521_120, "f370c4c7b51cf69b9e53070555a724067efb1e11ac64b324cc17e802dd953e87"),
        ]
        for (id, want) in manifest {
            let q = muse.quantOption(id: id)
            #expect(q?.files.count == 1, "\(id)")
            #expect(q?.files.first?.remotePath == "Muse-Glimmer-1.5-30B-\(id).gguf", "\(id)")
            #expect(q?.files.first?.sizeBytes == want.0, "\(id)")
            #expect(q?.files.first?.sha256 == want.1, "\(id)")
            #expect(q?.engramBytes == 0, "\(id)")
        }
        #expect(abs(muse.quantOption(id: "UD-Q4_K_XL")!.totalDiskBytes - 15_686_273_440) < 1_000)

        // Vision: BF16 mmproj, same convention as the Qwen presets.
        #expect(muse.visionFile.remotePath == "mmproj-Muse-Glimmer-1.5-30B-BF16.gguf")
        #expect(muse.visionFile.sizeBytes == 3_852_786_720)
        #expect(muse.visionFile.sha256 == "96ae317bb6741636efe642451abe709c223b6d435977b0ba3134e0483ad2f057")

        // Draft: Meta's INT4 assistant — the two-file safetensors layout the
        // incoai DFlash2 repos use, so the DFlash2/ dir plumbing is unchanged.
        #expect(muse.dflash2RelativeDir == "DFlash2")
        #expect(muse.dflash2Files.map(\.repo) == [
            "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant",
            "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant",
        ])
        let draft = muse.dflash2Files.first { $0.remotePath.hasSuffix(".safetensors") }
        #expect(draft?.sizeBytes == 1_750_416_504)
        #expect(draft?.sha256 == "65247c973f2469b9766c89d3792a57f58977aef0231b0509dab86810ba5d962e")
        #expect(muse.mtpSummary.hasPrefix("Meta's INT4"))

        // A binding's file set: quant + vision + two draft files, all local to the preset folder.
        let binding = SplashPresetBinding(presetID: "muse-glimmer-1.5-30b", quant: "UD-Q4_K_XL")
        #expect(muse.requiredFiles(for: binding).count == 4)
        let paths = muse.resolvedPaths(
            for: binding, modelsDirectory: "/models",
            fileExists: { _ in true })
        #expect(paths?.modelDir == "/models/Muse-Glimmer-1.5-30B/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf")
        #expect(paths?.draftModel == "/models/Muse-Glimmer-1.5-30B/DFlash2")
    }

    @Test func museKVChoiceParsesOverrideAndRoundTrips() throws {
        #expect(SplashKVFormat(rawValue: "q4_gs32_zpf16") == .q4_gs32_zpf16)
        #expect(SplashKVChoice(overrideIn: ["--kv-format=q4_gs32_zpf16"]) == .q4_gs32_zpf16)
        #expect(SplashKVChoice(overrideIn: ["--kv-format", "Q4_GS32_ZPF16"]) == .q4_gs32_zpf16)
        let binding = SplashPresetBinding(
            presetID: "muse-glimmer-1.5-30b", quant: "UD-Q4_K_XL", kvCache: .q4_gs32_zpf16)
        let back = try JSONDecoder().decode(SplashPresetBinding.self, from: JSONEncoder().encode(binding))
        #expect(back.kvCache == .q4_gs32_zpf16)
        #expect(binding.applyingKVOverride(from: ["--kv-format=q4_gs32_zpf16"]).kvCache == .q4_gs32_zpf16)
    }

    @Test func museGlimmerAdvisorAndVersionGate() throws {
        let muse = SplashPreset.museGlimmer_15_30B
        let q4XL = SplashPresetBinding(presetID: "muse-glimmer-1.5-30b", quant: "UD-Q4_K_XL")
        // 96 GiB: the BEST format fits — Muse's KV is compact (13 full layers ×
        // 2 KV heads × 128 dim), ~13 GB at BF16 across the whole 1M window.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: muse, binding: q4XL, physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .bf16)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: muse, binding: q4XL, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: nil).isEmpty)
        // Estimate at the full window, vision + draft on, 4-bit KV.
        let est = SplashVRAMAdvisor.estimate(preset: muse, binding: q4XL, kvFormat: .q4_gs32_zpf16)
        #expect(est?.kvBytes == 4_160_000_000)
        #expect(est?.totalBytes == 27_362_465_888)
        // 32 GiB: the 64 MiB tolerance on the reserve ceiling (owner
        // 2026-12-25) stays; since spec 2026-12-29 the window keeps a tier
        // whole — UD-Q4_K_XL at 300K, Vision on.
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 32 * gib, wiredLimitMB: 0, reserveGB: 8)
            == 24 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes)
        let rec32 = SplashVRAMAdvisor.recommend(
            preset: muse, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(rec32.binding.quant == "UD-Q4_K_XL")
        #expect(rec32.binding.maxContextTokens == 300_000)
        #expect(rec32.reserveGB == 8)
        #expect(rec32.kvFormat == .int8)
        let issues32 = SplashVRAMAdvisor.compatibilityIssues(
            preset: muse, binding: rec32.binding, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(issues32.contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
        #expect(!issues32.contains { $0.blocksStart })
        // 48 GiB: UD-Q6_K_XL with the best KV format; the window starts at 500K.
        let rec48 = SplashVRAMAdvisor.recommend(
            preset: muse, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(rec48.binding.quant == "UD-Q6_K_XL")
        #expect(rec48.kvFormat == .bf16)
        #expect(rec48.binding.maxContextTokens == 500_000)
        // Version gate: needs 1.9.1 (Meta INT4 draft); fork tags parse.
        let old = SplashVRAMAdvisor.compatibilityIssues(
            preset: muse,
            binding: SplashPresetBinding(presetID: "muse-glimmer-1.5-30b", quant: "UD-Q2_K_XL"),
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0,
            chip: .forkM1M2, installedSplashVersion: "1.8.2-m1.1")
        #expect(old.contains {
            if case .splashVersionTooOld(let req, let inst, let isFork) = $0 {
                return req == "1.9.1" && inst == "1.8.2-m1.1" && isFork
            }
            return false
        })
        #expect(old.contains { $0.blocksStart })
    }

    @Test func mistralNanoPresetWithVerifiedManifestAndNativeFP8KV() throws {
        let nano = try #require(SplashPreset.find(id: "mistral-5-nano"))
        #expect(SplashPreset.catalog[3].id == "mistral-5-nano")
        #expect(nano.name == "Mistral 5 Nano 95B A7B")
        #expect(nano.servedModelID == "local/mistral-5-nano")
        #expect(nano.folderName == "Mistral-5-Nano-95B-A7B")
        #expect(nano.contextLength == 1_000_000)
        // Mistral keeps its KV in FP8 by design — Splash's INT8 slot. Upstream's
        // documentation says "5.2 KB a token"; the figure is derived, not yet
        // calibrated against /status (spec 2026-12-29 §4.2).
        #expect(nano.kvFormats == [.int8])
        #expect(nano.kvBytesPerToken[.int8] == 5_160)
        #expect(nano.kvBytes(for: .int8) == 5_160_000_000)
        #expect(nano.smallestKVFormat == .int8)
        #expect(!nano.supportsEngram)
        #expect(nano.minimumSplashVersion == [1, 9, 3])
        #expect(nano.tierOutranksVision)
        #expect(!SplashPreset.qwen38_27B.tierOutranksVision)
        #expect(!SplashPreset.qwen4_35B_A3B.tierOutranksVision)
        #expect(!SplashPreset.museGlimmer_15_30B.tierOutranksVision)

        // Unsloth's ladder, smallest first; the two largest come in two shards
        // inside a folder of their name.
        #expect(nano.quants.map(\.id) == [
            "UD-IQ2_XXS", "UD-Q2_K_XL", "UD-IQ3_XXS", "UD-Q3_K_XL", "UD-Q4_K_XL", "UD-Q8_K_XL",
        ])
        let root = "NemoChonk-Nano-95B-A7B-Preview-"
        let manifest: [String: (Int64, Int, [String])] = [
            "UD-IQ2_XXS": (26_760_020_512, 1, ["72a642e0b534291b6af359d08813d31d674d33cd0c5312ee035c0dc081b55839"]),
            "UD-Q2_K_XL": (38_325_811_744, 1, ["fd09188dc98e3e33729367362be9d7287440c0c5a727de7b8f621d54efbad329"]),
            "UD-IQ3_XXS": (41_400_149_536, 1, ["188ff74867fc4e4658269c961164232537bb8a7bc1666b6d91a780c1a5861e29"]),
            "UD-Q3_K_XL": (49_906_151_968, 1, ["47fc2bff47fa9bfa7298aac15229bb436e843fd4d1340b29928a1d7f48687821"]),
            "UD-Q4_K_XL": (53_382_844_864, 2, ["acaa1922b5c5ec587179a7781ae1d144a985b7929406e9a21c4d59dc0a594c8d",
                                             "c874ab8b2eac25887ac94889ef1bf966f91945e35f107f020d1f1b84b94ff5c4"]),
            "UD-Q8_K_XL": (58_024_759_744, 2, ["6ec65a7884ab65aa334d30bdfd8f918a779ee9d35745221f1950abf883701392",
                                             "9186494fce5b6b12c1dd8a3dfc8ce05d28cc10bd8b6d5e82c95be21d1b286c26"]),
        ]
        for (id, want) in manifest {
            let q = try #require(nano.quantOption(id: id))
            #expect(q.files.count == want.1 && q.engramBytes == 0, "\(id)")
            #expect(q.backboneBytes == want.0 && q.totalDiskBytes == want.0, "\(id)")
            #expect(q.files.map { $0.sha256 ?? "" } == want.2, "\(id)")
            for (i, file) in q.files.enumerated() {
                let folder = want.1 == 1 ? "" : "\(id)/"
                let shard = want.1 == 1 ? "" : String(format: "-%05d-of-%05d", i + 1, want.1)
                let path = folder + root + id + shard + ".gguf"
                #expect(file.repo == "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF", "\(id)")
                #expect(file.remotePath == path && file.localRelativePath == path, "\(id)")
            }
        }
        #expect(nano.quantOption(id: "UD-Q4_K_XL")?.primaryLocalRelativePath
            == "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf")

        // Vision and the draft upstream names for the model.
        #expect(nano.visionFile.remotePath == "mmproj-BF16.gguf")
        #expect(nano.visionFile.sizeBytes == 3_375_479_264)
        #expect(nano.visionFile.sha256 == "6bbdcc3e5c69bc909d19fbd9f7eaaf35096018354398ec723198d932b0b1087b")
        #expect(nano.visionRuntimeBytes == 4_080_218_931)
        #expect(nano.dflash2Files.map(\.repo) == ["tlwu/NemoChonk-Nano-95B-A7B-DFlash2", "tlwu/NemoChonk-Nano-95B-A7B-DFlash2"])
        #expect(nano.dflash2Files.map(\.localRelativePath) == ["DFlash2/config.json", "DFlash2/model.safetensors"])
        #expect(nano.dflash2Files.map(\.sizeBytes) == [1_234, 1_119_685_744])
        #expect(nano.dflash2Files.map(\.sha256) == [nil, "928390b772c95b052c76b27d497ac7e5ba568f4556c11dc439517a38f58bcf53"])
        #expect(nano.dflash2RelativeDir == "DFlash2" && nano.dflash2RuntimeBytes == 2_147_483_648)

        // The fork is at 1.9.2-m1.1: an M1/M2 Mac can download, not serve.
        let binding = SplashPresetBinding(presetID: nano.id, quant: "UD-Q8_K_XL")
        let fork = SplashVRAMAdvisor.compatibilityIssues(
            preset: nano, binding: binding, physicalRAMBytes: 96 * gib, wiredLimitMB: 0,
            chip: .forkM1M2, installedSplashVersion: "1.9.2-m1.1")
        #expect(fork.contains {
            if case .splashVersionTooOld(let req, let inst, let isFork) = $0 {
                return req == "1.9.3" && inst == "1.9.2-m1.1" && isFork
            }
            return false
        })
        #expect(fork.contains { $0.blocksStart })
        let current = SplashVRAMAdvisor.compatibilityIssues(
            preset: nano, binding: binding, physicalRAMBytes: 96 * gib, wiredLimitMB: 0,
            chip: .officialM3Plus, installedSplashVersion: "1.9.3")
        #expect(!current.contains { if case .splashVersionTooOld = $0 { return true }; return false })
    }

    @Test func everyPresetHasAStepGridFrom100K() {
        #expect(SplashPreset.qwen38_27B.contextSteps == [100_000, 200_000, 262_144])
        #expect(SplashPreset.museGlimmer_15_30B.contextSteps == Array(stride(from: 100_000, through: 1_000_000, by: 100_000)))
        for preset in SplashPreset.catalog {
            #expect(preset.contextLength >= 200_000, "\(preset.id)")
            #expect(preset.contextSteps.first == 100_000, "\(preset.id)")
            #expect(preset.contextSteps.last == preset.contextLength, "\(preset.id)")
            #expect(preset.recommendedStartTokens == min(preset.contextLength, 500_000), "\(preset.id)")
            #expect(preset.advisoryFloorTokens == 200_000, "\(preset.id)")
        }
        #expect(SplashPreset.shortContextLabel(262_144) == "262K")
        #expect(SplashPreset.shortContextLabel(1_000_000) == "1M")
    }

    @Test func bindingStepDecodesRoundTripsAndStoresTheWindowAsNil() throws {
        let q38 = SplashPreset.qwen38_27B
        // A row saved before the step existed.
        let old = try JSONDecoder().decode(SplashPresetBinding.self, from: Data(
            #"{"presetID":"qwen3.8-27b","quant":"UD-Q8_K_XL","kvCache":"auto"}"#.utf8))
        #expect(old.maxContextTokens == nil && old.servedContextTokens(preset: q38) == 262_144)
        #expect(SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL").maxContextTokens == nil)
        // A step round-trips, on the grid or not, and is what the binding serves.
        for step in [200_000, 150_000] {
            let data = try JSONEncoder().encode(
                SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL", maxContextTokens: step))
            let back = try JSONDecoder().decode(SplashPresetBinding.self, from: data)
            #expect(back.maxContextTokens == step && back.servedContextTokens(preset: q38) == step)
        }
        // The window is stored as nil, and a nil step encodes without the key: the
        // row holds the keys 2.15.1 knows and nothing more.
        #expect(SplashPresetBinding.storedStep(262_144, preset: q38) == nil)
        #expect(SplashPresetBinding.storedStep(200_000, preset: q38) == 200_000)
        let data = try JSONEncoder().encode(SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL"))
        let keys = Set(try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        #expect(keys == ["presetID", "quant", "visionEnabled", "dflash2Enabled", "engramMode", "kvCache"])
        #expect(SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL", maxContextTokens: nil) == old)
        // A hand-edited step past the window, zero or negative serves the window.
        for stray in [5_000_000, 0, -1] {
            #expect(SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL", maxContextTokens: stray)
                .servedContextTokens(preset: q38) == 262_144)
        }
    }

    @Test func contextOverrideIsParsedInBothFormsAndApplied() {
        #expect(SplashPresetBinding.contextOverride(in: ["--max-context", "200000"]) == 200_000)
        #expect(SplashPresetBinding.contextOverride(in: ["--max-context=131072"]) == 131_072)
        // The last one wins, as at the engine; a value that is not a positive integer pins nothing.
        #expect(SplashPresetBinding.contextOverride(in: ["--max-context", "100000", "--max-context=200000"]) == 200_000)
        #expect(SplashPresetBinding.contextOverride(in: ["--max-context", "1M"]) == nil)
        #expect(SplashPresetBinding.contextOverride(in: ["--max-context", "0"]) == nil)
        #expect(SplashPresetBinding.contextOverride(in: ["--max-context"]) == nil)
        #expect(SplashPresetBinding.contextOverride(in: []) == nil)
        let q38 = SplashPreset.qwen38_27B
        let base = SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL", kvCache: .int8, maxContextTokens: 200_000)
        #expect(base.applyingContextOverride(from: ["--max-context=100000"]).servedContextTokens(preset: q38) == 100_000)
        #expect(base.applyingContextOverride(from: []).servedContextTokens(preset: q38) == 200_000)
        // Both pins: what the engine serves.
        let both = base.applyingOverrides(from: ["--kv-format", "bf16", "--max-context", "131072"])
        #expect(both.kvCache == .bf16 && both.servedContextTokens(preset: q38) == 131_072)
        // A profile's window in force; nil for a custom profile.
        var profile = SplashProfile.fromPreset(base)!
        #expect(profile.windowInForce == 200_000)
        profile.extraArgs = ["--max-context=100000"]
        #expect(profile.windowInForce == 100_000)
        #expect(SplashProfile(name: "custom", model: "local/x").windowInForce == nil)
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
        // Format names match as case-insensitively as `auto` does.
        #expect(SplashKVChoice(overrideIn: ["--kv-format=BF16"]) == .bf16)
        #expect(SplashKVChoice(overrideIn: ["--kv-format", "Int8"]) == .int8)
        #expect(SplashKVChoice(.int8).format == .int8)
        #expect(SplashKVChoice.auto.format == nil)
    }

    @Test func menuLabelDerivesFromThePresetWindow() {
        #expect(SplashPreset.contextLabel(262_144) == "262K ctx")
        #expect(SplashPreset.contextLabel(1_000_000) == "1M ctx")
        #expect(SplashPreset.qwen4_35B_A3B.contextLabel == "1M ctx")
    }

    @Test func loadedWindowFollowsTheStepWhenTheEngineListsNothing() throws {
        var profile = try #require(SplashProfile.fromPreset(
            SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", maxContextTokens: 200_000)))
        #expect(LocalModelMenu.loadedWindow(profile: profile, engineModels: []) == 200_000)
        profile.extraArgs = ["--max-context=131072"]
        #expect(LocalModelMenu.loadedWindow(profile: profile, engineModels: []) == 131_072)
        // What the engine reports still wins.
        let served = SplashModelInfo(id: profile.model, contextLength: 262_144, vision: true, reasoningEfforts: [])
        #expect(LocalModelMenu.loadedWindow(profile: profile, engineModels: [served]) == 262_144)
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

        // 64 GB M2 Max (fork, 56 GiB budget): Qwen4 picks UD-Q8_K_XL with an 8G Engram cache.
        let m2Max64_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(m2Max64_q4.binding.quant == "UD-Q8_K_XL")
        #expect(m2Max64_q4.binding.engramMode == .ssdCache8G)

        // 64 GB M3 Max (official, 56 GiB budget): the same UD-Q8_K_XL; the hint names the
        // wired limit the plan needs (51.5 GiB is over the 48 GiB macOS wires by default).
        let m3Max64_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(m3Max64_q4.binding.quant == "UD-Q8_K_XL")
        #expect(m3Max64_q4.wiredLimitUpgradeHint == "This plan needs 51.5 GB; raise the macOS Wired VRAM limit to 53 GB.")
        #expect(m3Max64_q4.estimate.totalBytes == 55_324_459_104)

        // 64 GiB, Qwen 3.8 (56 GiB budget): Q8 with BF16, Vision on; over the 48 GiB
        // macOS wires by default.
        let mac64_q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: nil)
        #expect(mac64_q38.binding.quant == "UD-Q8_K_XL" && mac64_q38.kvFormat == .bf16)
        #expect(mac64_q38.binding.visionEnabled && mac64_q38.binding.dflash2Enabled)
        #expect(mac64_q38.estimate.totalBytes == 54_543_440_896)

        // 48 GB Mac: Qwen4 fits UD-Q6_K_XL with a 4G Engram cache at 500K.
        let mac48_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(mac48_q4.binding.quant == "UD-Q6_K_XL")
        #expect(mac48_q4.binding.engramMode == .ssdCache4G)
        #expect(mac48_q4.estimate.totalBytes == 40_950_321_248)

        // 24 GB Mac: nothing fits Qwen3.8; the minimum footprint is UD-Q3_K_XL.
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

    // MARK: - KV format and context window (spec 2026-12-15 §4.3-4.5)

    @Test func kvFormatDropsBeforeTheWeightTier() {
        // 48 GiB Mac (40 GiB budget), Qwen 3.8: Q8 fits at no KV format;
        // Q6 + INT8 + Vision + DFlash2 does (decision D2).
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(rec.binding.quant == "UD-Q6_K_XL")
        #expect(rec.binding.visionEnabled && rec.binding.dflash2Enabled)
        #expect(rec.binding.kvCache == .auto)
        #expect(rec.kvFormat == .int8)
        #expect(rec.estimate.kvBytes == 8_724_152_320)
        #expect(rec.estimate.totalBytes == 39_928_794_016)
        let issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: rec.binding,
            physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(issues.contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
        #expect(!issues.contains { if case .exceedsVRAMCeiling = $0 { return true }; return false })
        #expect(!issues.contains { $0.blocksStart })   // the notice never blocks Start
    }

    @Test func resolveKVFormatHoldsTheUsersQuant() {
        let forcedQ8 = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        // 64 GiB with a 47,000 MiB wired limit: BF16 needs 54.5 GB, so INT8 it is — with the notice.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 64 * gib, wiredLimitMB: 47_000) == .int8)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8,
            physicalRAMBytes: 64 * gib, wiredLimitMB: 47_000, chip: nil
        ).contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
        // 96 GiB (88 GiB budget): BF16, nothing to report.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .bf16)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8,
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: nil).isEmpty)
        // A format the user chose on purpose is honoured, with the same notice.
        let chosen = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", kvCache: .int8)
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: chosen, physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .int8)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: chosen,
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: nil
        ) == [.kvCacheBelowBest(format: .int8, best: .bf16)])
        // A user's lower format that still exceeds the ceiling lists both, notice first.
        let both = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B,
            binding: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", kvCache: .int8),
            physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(both.first == .kvCacheBelowBest(format: .int8, best: .bf16))
        #expect(both.dropFirst().allSatisfy { if case .exceedsVRAMCeiling = $0 { return true }; return false })
        #expect(both.count == 2)
    }

    @Test func qwen4ResolvesNvfp4AndNeverEmitsItForQwen38() {
        let q4Q8 = SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL")
        // 96 GiB: NVFP4, the trained format.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen4_35B_A3B, binding: q4Q8, physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .nvfp4)
        // 32 GiB: nothing fits. NVFP4 is Qwen 4's smallest format too, so the
        // best one is kept and the ceiling advisory says so; Start stays open.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen4_35B_A3B, binding: q4Q8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0) == .nvfp4)
        let tight = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen4_35B_A3B, binding: q4Q8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(!tight.contains { if case .kvCacheBelowBest = $0 { return true }; return false })
        #expect(tight.contains { if case .exceedsVRAMCeiling = $0 { return true }; return false })
        #expect(!tight.contains { $0.blocksStart })
        // Qwen 3.8 has no NVFP4: a stored choice of it falls back to Auto.
        let stray = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", kvCache: .nvfp4)
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: stray, physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .bf16)
        #expect(SplashVRAMAdvisor.estimate(preset: .qwen38_27B, binding: stray, kvFormat: .nvfp4) == nil)
    }

    @Test func sheetAndCeilingWarningShareOneFitBasis() {
        // 32 GiB (24 GiB budget), Qwen 3.8 Q8 forced. BF16's estimate, the one
        // the sheet's breakdown prints for BF16 — not a 3 GiB headroom.
        let forcedQ8 = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        let est = SplashVRAMAdvisor.estimate(preset: .qwen38_27B, binding: forcedQ8, kvFormat: .bf16)
        #expect(est?.kvBytes == 17_179_869_184)
        #expect(est?.contextTokens == 262_144)
        #expect(est?.kvLine == "KV cache BF16 16.0 GB at 262K ctx")
        #expect(est?.totalBytes == 54_543_440_896)
        let issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        // Nothing fits, so the format judged is the fewest-bytes one, INT8 (ruled
        // 2026-12-16): the below-best notice comes first, and the ceiling warning
        // carries INT8's estimate — the same one the sheet judges.
        #expect(issues == [
            .kvCacheBelowBest(format: .int8, best: .bf16),
            .exceedsVRAMCeiling(requiredBytes: 46_087_724_032, ceilingBytes: 25_836_912_640),
        ])
        #expect(SplashVRAMAdvisor.estimate(
            preset: .qwen38_27B, binding: forcedQ8, kvFormat: .int8)?.totalBytes == 46_087_724_032)
        let notice = SplashVRAMAdvisor.CompatibilityIssue.kvCacheBelowBest(format: .int8, best: .bf16)
        #expect(notice.message == "KV cache runs at INT8 instead of BF16 — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores BF16.")
        #expect(!notice.blocksStart)
    }

    @Test func budgetWithoutAWiredLimitIsMemoryMinusEightThenSixGigabytes() {
        // Owner 2026-12-16: 8 GB for macOS first; 6 GB is the lowest level.
        #expect(SplashVRAMAdvisor.reserveLadderGB == [8, 6])
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0, reserveGB: 8)
            == 28 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes)
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0, reserveGB: 6)
            == 30 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes)
        // A wired limit set by the owner is the budget less the engine's margin: no
        // band above it (26,000 MiB less the 1 GiB floor).
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, reserveGB: 6) == 26_189_234_176)
        // Level 0 of the ladder.
        #expect(SplashVRAMAdvisor.effectiveVRAMCeilingBytes(
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
            == 88 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes)
        // What macOS wires by default in ZGate's model.
        #expect(SplashVRAMAdvisor.defaultWiredBytes(physicalRAMBytes: 36 * gib) == 27 * 1_073_741_824)
    }

    @Test func recommendRetriesTheSixGigabyteLevelOnlyWhenNothingFits() {
        // 36 GiB, Qwen 4 (spec 2026-12-29 §2.3): a list candidate fits at 28 GiB
        // once the window starts at 500K, so nothing is retried.
        let listed = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        #expect(listed.reserveGB == 8
            && listed.ceilingBytes == 28 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes)
        #expect(listed.binding.quant == "UD-Q3_K_XL" && listed.binding.engramMode == .ssdCache4G)
        #expect(listed.reason == "Best fit for local VRAM · Engram SSD (4G cache)")

        // 32 GiB, Qwen 3.8: the list fits at 24 GiB with the window at 200K, so
        // 6 GB is not spent.
        let visionOn = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(visionOn.binding.quant == "UD-Q3_K_XL" && visionOn.binding.visionEnabled)
        #expect(visionOn.kvFormat == .int8 && visionOn.reserveGB == 8)
        #expect(visionOn.estimate.totalBytes == 25_707_973_536)
        #expect(visionOn.wiredLimitUpgradeHint == "This plan needs 23.9 GB; raise the macOS Wired VRAM limit to 25 GB.")
        // The plan is over what macOS wires by default, so the advisory ends the list.
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: visionOn.binding,
            physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
            == [.kvCacheBelowBest(format: .int8, best: .bf16), .wiredLimitBelowPlan(needBytes: 25_707_973_536)])

        // 20 GiB, Muse Glimmer: nothing fits at 12 GiB; the floor fits at 14 GiB —
        // the smallest tier, text only, 4-bit KV at 100K — so that level is kept.
        let tight = SplashVRAMAdvisor.recommend(
            preset: .museGlimmer_15_30B, physicalRAMBytes: 20 * gib, wiredLimitMB: 0, chip: nil)
        #expect(tight.reserveGB == 6 && tight.outcome == .floor)
        #expect(tight.binding.quant == "UD-Q2_K_XL" && !tight.binding.visionEnabled)
        #expect(tight.kvFormat == .q4_gs32_zpf16 && tight.binding.maxContextTokens == 100_000)
        #expect(tight.estimate.totalBytes == 15_002_814_752)
        // Fitting only at 6 GB is what the warning reports; the plan is under what
        // macOS wires by default (15 GiB), so no wired-limit advisory follows.
        let tightIssues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .museGlimmer_15_30B, binding: tight.binding,
            physicalRAMBytes: 20 * gib, wiredLimitMB: 0, chip: nil)
        #expect(tightIssues.contains { $0 == .tightMemoryReserve(reserveGB: 6) })
        #expect(!tightIssues.contains { if case .wiredLimitBelowPlan = $0 { return true }; return false })
        let warning = SplashVRAMAdvisor.CompatibilityIssue.tightMemoryReserve(reserveGB: 6)
        #expect(warning.message == "6 GB left for macOS: close most other applications while the model runs.")
        #expect(!warning.blocksStart && warning.id == "reserve-6")

        // A minimum-footprint result again changes nothing: level 0 stays.
        let minimum = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(minimum.reason == "Minimum footprint preset (exceeds current GPU memory budget)")
        #expect(minimum.reserveGB == 8
            && minimum.ceilingBytes == 16 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes)

        // A wired limit set is the budget less the engine's margin: one level, no
        // retry above it — and the window is what fits it.
        let limited = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, chip: nil)
        #expect(limited.reserveGB == 8 && limited.ceilingBytes == 26_189_234_176)
        #expect(limited.binding.engramMode == .ssdCache2G && limited.binding.maxContextTokens == 200_000)
        #expect(limited.reason == "Best fit for local VRAM · Engram SSD (2G cache) · context 200K: 500K does not fit")
    }

    @Test func wiredLimitHintNamesTheLimitThePlanNeeds() {
        // 64 GiB, Qwen 4: Q8 with an 8G Engram cache fits the 56 GiB budget but
        // needs more than the 48 GiB macOS wires by default in ZGate's model.
        let q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(q4.binding.quant == "UD-Q8_K_XL")
        #expect(q4.wiredLimitUpgradeHint == "This plan needs 51.5 GB; raise the macOS Wired VRAM limit to 53 GB.")
        // 96 GiB, Qwen 3.8: 50.8 GiB, under the 72 GiB default: nothing to say.
        let q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: nil)
        #expect(q38.wiredLimitUpgradeHint == nil)
        // A wired limit set: no hint. A plan that fits nowhere: none either, since
        // no limit the owner could set would hold it.
        #expect(SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 50_000,
            chip: nil).wiredLimitUpgradeHint == nil)
        #expect(SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0,
            chip: nil).wiredLimitUpgradeHint == nil)
    }

    @Test func wiredLimitHintIsAnAdvisoryOfTheBindingOnScreen() {
        // Spec §4.8, item 4 (2026-12-16): the tab and a binding the owner chose get
        // the advisory the recommended-plan block of the sheet names, not only
        // `recommend`.
        let q4 = SplashPreset.qwen4_35B_A3B
        let recommended = SplashVRAMAdvisor.recommend(
            preset: q4, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil).binding
        let issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: q4, binding: recommended, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        // 27.8 GiB fits the 28 GiB budget and is over the 27 GiB macOS wires by default.
        #expect(issues == [.wiredLimitBelowPlan(needBytes: 29_860_065_376)])
        let advisory = issues.first
        #expect(advisory?.message == "This plan needs 27.8 GB; raise the macOS Wired VRAM limit to 29 GB.")
        #expect(advisory?.id == "wired-29860065376" && advisory?.blocksStart == false)
        // The same binding under a wired limit at its need (28,672 MiB): the engine's
        // margin leaves the plan 869,036,128 B short, so the list is the ceiling
        // advisory, never a wired-limit one. At 29,696 MiB — the smallest whole-GB
        // limit whose budget holds the plan — there is nothing to say.
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: q4, binding: recommended,
            physicalRAMBytes: 36 * gib, wiredLimitMB: 28_672, chip: nil)
            == [.exceedsVRAMCeiling(requiredBytes: 29_860_065_376, ceilingBytes: 28_991_029_248)])
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: q4, binding: recommended,
            physicalRAMBytes: 36 * gib, wiredLimitMB: 29_696, chip: nil).isEmpty)
        // 36 GiB, Qwen 3.8: 27.1 GiB is over the 26 GiB budget of the 27 GiB macOS wires
        // by default. The below-best notice stays, beside the wired-limit advisory.
        let q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil).binding
        let q38Issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: q38, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        #expect(q38Issues.contains { if case .kvCacheBelowBest = $0 { return true }; return false })
        #expect(q38Issues.contains { $0 == .wiredLimitBelowPlan(needBytes: 29_125_839_776) })
        // 32 GiB, Qwen 4 Q8: nothing fits, so the ceiling advisory at level 0, and no
        // wired-limit advisory beside it.
        let q8 = SplashPresetBinding(presetID: q4.id, quant: "UD-Q8_K_XL")
        let tight = SplashVRAMAdvisor.compatibilityIssues(
            preset: q4, binding: q8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(tight.contains {
            if case .exceedsVRAMCeiling(_, let ceiling) = $0 {
                return ceiling == 24 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes
            }
            return false
        })
        #expect(!tight.contains { if case .wiredLimitBelowPlan = $0 { return true }; return false })
    }

    @Test func engineBudgetIsTheWorkingSetLessItsMargin() {
        // Measured on 1.8.2-m1 with the limit at 80 GiB (2026-12-16):
        // 85,899,345,920 less 1,717,986,918.
        #expect(SplashVRAMAdvisor.engineBudgetBytes(workingSetBytes: Int64(80 * gib)) == 84_181_359_002)
        // Below a 50 GiB working set the margin is its 1 GiB floor.
        #expect(SplashVRAMAdvisor.engineBudgetBytes(workingSetBytes: Int64(26 * gib)) == 25 * 1_073_741_824)
        #expect(SplashVRAMAdvisor.engineBudgetBytes(workingSetBytes: Int64(gib)) == 0)
        // 26,000 MiB on a 36 GiB Mac: 27,262,976,000 less 1,073,741,824.
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, reserveGB: 6) == 26_189_234_176)
        // No wired limit: the owner's budget with the 64 MiB fit tolerance.
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0, reserveGB: 8)
            == Int64(28 * gib) + SplashVRAMAdvisor.fitToleranceBytes)
    }

    @Test func wiredLimitHintNamesTheSmallestLimitThatHoldsThePlan() {
        // 27.33 GiB: 28 GB leaves the engine 27 GiB, short by a third; 29 GB leaves 28 GiB.
        #expect(SplashVRAMAdvisor.wiredLimitGB(for: 29_353_533_536) == 29)
        // 25.86 GiB: 26 GB leaves 25 GiB; 27 GB leaves 26 GiB.
        #expect(SplashVRAMAdvisor.wiredLimitGB(for: 27_776_125_856) == 27)
        // 54.78 GiB: 55 GB leaves 53.9 GiB; 56 GB leaves 54.88 GiB.
        #expect(SplashVRAMAdvisor.wiredLimitGB(for: 58_844_459_104) == 56)
        // Without a wired limit the advisory starts where the engine's budget on the
        // default wiring ends: 75% of 64 GiB less the 1 GiB floor.
        #expect(SplashVRAMAdvisor.wiredLimitHint(
            estimateBytes: Int64(47 * gib) + 1, physicalRAMBytes: 64 * gib, wiredLimitMB: 0) != nil)
        #expect(SplashVRAMAdvisor.wiredLimitHint(
            estimateBytes: Int64(47 * gib), physicalRAMBytes: 64 * gib, wiredLimitMB: 0) == nil)
    }

    @Test func judgedBindingTakesTheFirstLevelItsPlanFits() {
        let q4 = SplashPreset.qwen4_35B_A3B
        let floor = SplashPresetBinding(
            presetID: q4.id, quant: "UD-Q3_K_XL", visionEnabled: false, dflash2Enabled: true, engramMode: .off)
        // The floor with Vision off fits nowhere at 24 GiB and fits at 26 GiB.
        #expect(SplashVRAMAdvisor.judgingCeiling(
            preset: q4, binding: floor, physicalRAMBytes: 32 * gib, wiredLimitMB: 0)
            == (ceilingBytes: 26 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes, reserveGB: 6))
        // Q8 with the full Engram table fits nowhere: level 0 judges it.
        let q8 = SplashPresetBinding(presetID: q4.id, quant: "UD-Q8_K_XL")
        #expect(SplashVRAMAdvisor.judgingCeiling(
            preset: q4, binding: q8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0)
            == (ceilingBytes: 24 * 1_073_741_824 + SplashVRAMAdvisor.fitToleranceBytes, reserveGB: 8))
        // A wired limit is one level, whatever the reserve.
        #expect(SplashVRAMAdvisor.judgingCeiling(
            preset: q4, binding: floor, physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000)
            == (ceilingBytes: 26_189_234_176, reserveGB: 8))
        // The issue list follows: the warning, not the ceiling advisory; the plan is
        // over what macOS wires by default, so the advisory ends the list.
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: q4, binding: floor, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
            == [.tightMemoryReserve(reserveGB: 6), .wiredLimitBelowPlan(needBytes: 27_742_920_800)])
        // A tier marker is judged the same way: this tier fits only at 6 GB.
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q3_K_XL", physicalRAMBytes: 32 * gib, wiredLimitMB: 0)
            == .fitsLowerKV(.int8))
    }

    @Test func tierFitMarksEachQuantRow() {
        let best = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q8_K_XL", physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(best == .fitsBestKV(.bf16) && best.label == "Fits")
        // 48 GiB (40 GiB budget): Q6 fits with INT8 only; Q8 at 64 GiB now fits with BF16.
        let lower = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q6_K_XL", physicalRAMBytes: 48 * gib, wiredLimitMB: 0)
        #expect(lower == .fitsLowerKV(.int8) && lower.label == "Fits with INT8 KV")
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q8_K_XL", physicalRAMBytes: 64 * gib, wiredLimitMB: 0) == .fitsBestKV(.bf16))
        let none = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q6_K_XL", physicalRAMBytes: 24 * gib, wiredLimitMB: 0)
        #expect(none == .doesNotFit && none.label == "Does not fit")
        // A quant the preset does not offer has no row to mark.
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "no-such-quant", physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .doesNotFit)
        let q4 = SplashVRAMAdvisor.tierFit(
            preset: .qwen4_35B_A3B, quant: "UD-Q8_K_XL", physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(q4 == .fitsBestKV(.nvfp4) && q4.label == "Fits")
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen4_35B_A3B, quant: "Q8_0", physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .fitsBestKV(.nvfp4))
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen4_35B_A3B, quant: "UD-Q8_K_XL", physicalRAMBytes: 24 * gib, wiredLimitMB: 0) == .doesNotFit)
    }

    @Test func floorTriesEngramOffThenVisionOffAtTheSmallestQuant() {
        // Spec 2026-12-29 §2.3: the floor is the smallest quant with Engram off,
        // Vision on then off, each KV format over the ladder windows first, then
        // the steps under them. Qwen 4 on 30 GiB (22 GiB budget): no list
        // candidate fits; Vision on fits at 100K, so nothing is retried.
        let compact = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 30 * gib, wiredLimitMB: 0, chip: nil)
        #expect(compact.outcome == .floor)
        #expect(compact.binding.quant == "UD-Q3_K_XL" && compact.binding.engramMode == .off)
        #expect(compact.binding.visionEnabled && compact.binding.dflash2Enabled)
        #expect(compact.kvFormat == .nvfp4 && compact.binding.maxContextTokens == 100_000)
        #expect(compact.reserveGB == 8 && compact.estimate.totalBytes == 23_017_533_536)
        #expect(compact.reason == "Compact fit for tight Unified Memory")
        // 28 GiB (20 GiB budget): Vision on fits nowhere; Vision off does, at 100K.
        let visionOff = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 28 * gib, wiredLimitMB: 0, chip: nil)
        #expect(visionOff.outcome == .floor)
        #expect(visionOff.binding.quant == "UD-Q3_K_XL" && visionOff.binding.engramMode == .off)
        #expect(!visionOff.binding.visionEnabled && visionOff.binding.dflash2Enabled)
        #expect(visionOff.kvFormat == .nvfp4 && visionOff.binding.maxContextTokens == 100_000)
        #expect(visionOff.reserveGB == 8 && visionOff.estimate.totalBytes == 21_406_920_800)
        #expect(visionOff.reason == "Vision disabled (--language-only) to fit within Unified Memory")

        // A 20,000 MiB wired ceiling: nothing fits, Vision off included; the
        // minimum is returned instead, with the window at 100K.
        let noVision = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 20_000, chip: nil)
        #expect(noVision.outcome == .minimumFootprint)
        #expect(noVision.binding.quant == "UD-Q3_K_XL" && noVision.binding.engramMode == .off)
        #expect(!noVision.binding.visionEnabled && noVision.binding.dflash2Enabled)
        #expect(noVision.binding.maxContextTokens == 100_000)
        #expect(noVision.reason == "Minimum footprint preset (exceeds current GPU memory budget)")

        // 24 GiB Qwen 3.8 (16 GiB budget): nothing fits; the minimum is returned anyway.
        let minimum = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(minimum.binding.quant == "UD-Q3_K_XL" && !minimum.binding.visionEnabled)
        #expect(minimum.kvFormat == .int8)
        #expect(minimum.estimate.totalBytes == 20_769_360_800)
        #expect(minimum.reason == "Minimum footprint preset (exceeds current GPU memory budget)")
        // Nothing fits: the spawn resolves the same fewest-bytes format.
        #expect(SplashVRAMAdvisor.resolveKVFormat(preset: .qwen38_27B, binding: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"), ceilingBytes: 25_769_803_776) == .int8)
    }

    /// The invariant `pickBest`'s floor and the catalog tests stand on: every
    /// format a preset lists has its bytes-per-token row, and no row is orphaned.
    @Test func everyCatalogKVFormatHasItsBytesPerToken() {
        for preset in SplashPreset.catalog {
            #expect(Set(preset.kvBytesPerToken.keys) == Set(preset.kvFormats), "\(preset.id)")
        }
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

    @Test func estimateSizesTheKVCacheForTheWindowInForce() throws {
        let q38 = SplashPreset.qwen38_27B
        let stepped = SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL", maxContextTokens: 200_000)
        let est = try #require(SplashVRAMAdvisor.estimate(preset: q38, binding: stepped, kvFormat: .int8))
        #expect(est.kvBytes == 6_656_000_000 && est.contextTokens == 200_000)
        #expect(est.kvLine == "KV cache INT8 6.2 GB at 200K ctx")
        #expect(est.totalBytes == 25_707_973_536)
        // No step: the preset's window, as before.
        let plain = try #require(SplashVRAMAdvisor.estimate(
            preset: q38, binding: SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL"), kvFormat: .int8))
        #expect(plain.kvBytes == 8_724_152_320 && plain.contextTokens == 262_144)
    }

    /// Spec 2026-12-29 §2.4, one row per Mac and preset: budget memory − 8 GiB,
    /// Vision on unless the row says otherwise. `step` nil is the preset's window.
    @Test func recommendFollowsTheRulePerMacAndPreset() throws {
        typealias Row = (preset: String, gib: UInt64, quant: String, engram: SplashEngramMode,
                         vision: Bool, kv: SplashKVFormat, step: Int?, total: Int64,
                         outcome: SplashVRAMAdvisor.PickOutcome)
        let rows: [Row] = [
            ("qwen3.8-27b", 32, "UD-Q3_K_XL", .auto, true, .int8, 200_000, 25_707_973_536, .list),
            ("qwen3.8-27b", 36, "UD-Q4_K_M", .auto, true, .int8, 200_000, 29_125_839_776, .list),
            ("qwen3.8-27b", 48, "UD-Q6_K_XL", .auto, true, .int8, nil, 39_928_794_016, .list),
            ("qwen3.8-27b", 64, "UD-Q8_K_XL", .auto, true, .bf16, nil, 54_543_440_896, .list),
            ("qwen3.8-27b", 96, "UD-Q8_K_XL", .auto, true, .bf16, nil, 54_543_440_896, .list),
            ("qwen4-35b-a3b", 32, "UD-Q3_K_XL", .ssdCache2G, true, .nvfp4, 200_000, 25_600_581_728, .list),
            ("qwen4-35b-a3b", 36, "UD-Q3_K_XL", .ssdCache4G, true, .nvfp4, 500_000, 29_860_065_376, .list),
            ("qwen4-35b-a3b", 48, "UD-Q6_K_XL", .ssdCache4G, true, .nvfp4, 500_000, 40_950_321_248, .list),
            ("qwen4-35b-a3b", 64, "UD-Q8_K_XL", .ssdCache8G, true, .nvfp4, 500_000, 55_324_459_104, .list),
            ("qwen4-35b-a3b", 96, "UD-Q8_K_XL", .auto, true, .nvfp4, 500_000, 68_495_012_128, .list),
            ("muse-glimmer-1.5-30b", 32, "UD-Q4_K_XL", .auto, true, .int8, 300_000, 25_261_665_888, .list),
            ("muse-glimmer-1.5-30b", 36, "UD-Q5_K_M", .auto, true, .int8, 400_000, 29_456_091_936, .list),
            ("muse-glimmer-1.5-30b", 48, "UD-Q6_K_XL", .auto, true, .bf16, 500_000, 40_417_628_704, .list),
            ("muse-glimmer-1.5-30b", 64, "UD-Q6_K_XL", .auto, true, .bf16, 500_000, 40_417_628_704, .list),
            ("muse-glimmer-1.5-30b", 96, "UD-Q6_K_XL", .auto, true, .bf16, 500_000, 40_417_628_704, .list),
            ("mistral-5-nano", 32, "UD-IQ2_XXS", .auto, false, .int8, 100_000, 29_423_504_160, .minimumFootprint),
            ("mistral-5-nano", 36, "UD-IQ2_XXS", .auto, false, .int8, 200_000, 29_939_504_160, .list),
            ("mistral-5-nano", 48, "UD-Q2_K_XL", .auto, false, .int8, 400_000, 42_537_295_392, .list),
            ("mistral-5-nano", 64, "UD-Q4_K_XL", .auto, false, .int8, 500_000, 58_110_328_512, .list),
            ("mistral-5-nano", 96, "UD-Q8_K_XL", .auto, true, .int8, 500_000, 66_832_462_323, .list),
        ]
        for row in rows {
            let name = Comment(rawValue: "\(row.preset) on \(row.gib) GiB")
            let preset = try #require(SplashPreset.find(id: row.preset))
            let rec = SplashVRAMAdvisor.recommend(
                preset: preset, physicalRAMBytes: row.gib * gib, wiredLimitMB: 0, chip: nil)
            #expect(rec.binding.quant == row.quant, name)
            #expect(rec.binding.engramMode == row.engram && rec.binding.visionEnabled == row.vision
                && rec.binding.dflash2Enabled, name)
            #expect(rec.kvFormat == row.kv && rec.binding.maxContextTokens == row.step, name)
            #expect(rec.estimate.totalBytes == row.total
                && rec.estimate.contextTokens == (row.step ?? preset.contextLength), name)
            #expect(rec.outcome == row.outcome && rec.reserveGB == 8, name)
        }
    }

    @Test func theLadderNeverGoesUnder200K() {
        // Qwen 3.8 on 32 GiB: UD-Q4_K_M fits only at 100K, which the ladder does
        // not try for a tier that is not the smallest; UD-Q3_K_XL at 200K wins.
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(rec.binding.quant == "UD-Q3_K_XL" && rec.binding.maxContextTokens == 200_000)
        #expect(rec.reason == "Best fit for local VRAM · context 200K: 262K does not fit")
        #expect(rec.estimate.totalBytes == 25_707_973_536)
        // At 64 GiB the window is the preset's and the reason says nothing of it.
        let roomy = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: nil)
        #expect(roomy.binding.maxContextTokens == nil && roomy.reason == "Best fit for local VRAM")
    }

    @Test func belowTheLadderTheWindowGoesTo100KThenTheFloor() {
        // Muse on 24 GiB (16 GiB budget): no tier fits with Vision on; the floor
        // is text only with INT8 at 300K — the ladder's order, the best format
        // that fits over the ladder windows first.
        let muse = SplashVRAMAdvisor.recommend(
            preset: .museGlimmer_15_30B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: nil)
        #expect(muse.outcome == .floor && muse.reserveGB == 8)
        #expect(muse.binding.quant == "UD-Q2_K_XL" && !muse.binding.visionEnabled)
        #expect(muse.kvFormat == .int8 && muse.binding.maxContextTokens == 300_000)
        #expect(muse.estimate.totalBytes == 16_646_014_752)
        #expect(muse.reason == "Vision disabled (--language-only) to fit within Unified Memory")
        // Qwen 3.8 on 24 GiB: nothing fits at either level; the minimum carries 100K.
        let q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(q38.outcome == .minimumFootprint && q38.reserveGB == 8)
        #expect(q38.binding.quant == "UD-Q3_K_XL" && !q38.binding.visionEnabled)
        #expect(q38.binding.maxContextTokens == 100_000 && q38.estimate.totalBytes == 20_769_360_800)
    }

    @Test func tierMarkerSaysWhatAFitCost() {
        func report(_ presetID: String, _ quant: String, _ gigabytes: UInt64) -> SplashVRAMAdvisor.TierFitReport {
            SplashVRAMAdvisor.tierFitReport(
                preset: SplashPreset.find(id: presetID)!, quant: quant,
                physicalRAMBytes: gigabytes * gib, wiredLimitMB: 0)
        }
        let fits = report("qwen3.8-27b", "UD-Q3_K_XL", 32)
        #expect(fits.fit == .fitsLowerKV(.int8) && fits.label() == "Fits with INT8 KV")
        #expect(fits.visionEnabled && fits.contextTokens == 200_000)
        // Judged down to 100K, and it says so.
        #expect(report("qwen3.8-27b", "UD-Q4_K_M", 32).label() == "Fits with INT8 KV at 100K ctx")
        #expect(report("qwen3.8-27b", "UD-Q6_K_XL", 32).label() == "Does not fit")
        // Mistral gives up Vision before the tier.
        let textOnly = report("mistral-5-nano", "UD-Q2_K_XL", 48)
        #expect(textOnly.fit == .fitsBestKV(.int8) && textOnly.label() == "Fits without Vision")
        #expect(!textOnly.visionEnabled && textOnly.contextTokens == 400_000)
        #expect(report("mistral-5-nano", "UD-IQ3_XXS", 48).label() == "Fits without Vision")
        #expect(report("qwen3.8-27b", "no-such-quant", 96).label() == "Does not fit")
    }

    @Test func aWindowUnder200KRaisesAnAdvisoryThatNeverBlocks() {
        let q38 = SplashPreset.qwen38_27B
        let low = SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL", maxContextTokens: 100_000)
        let issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: q38, binding: low, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(issues.first == .contextBelowAdvisory(tokens: 100_000))
        #expect(issues.first?.message == "Max context is 100K ctx: enough for the auto-mode judge (its largest packet is about 19K tokens), but Claude Code compacts at 70% of the window, so long sessions compact sooner.")
        #expect(issues.first?.id == "context-100000" && issues.first?.blocksStart == false)
        #expect(!issues.contains { $0.blocksStart })
        // 200K and the window raise nothing of the kind.
        for binding in [SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL", maxContextTokens: 200_000),
                        SplashPresetBinding(presetID: q38.id, quant: "UD-Q3_K_XL")] {
            #expect(!SplashVRAMAdvisor.compatibilityIssues(
                preset: q38, binding: binding, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
                .contains { if case .contextBelowAdvisory = $0 { return true }; return false })
        }
        // The over-budget message names the window among the levers (Review
        // Focus 4: memory shrank after the step was saved).
        let over = SplashVRAMAdvisor.compatibilityIssues(
            preset: q38, binding: SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL"),
            physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(over.contains { $0.message.hasSuffix("turn off Vision, or lower Max context.") })
    }

    @Test func contextOptionsNameTheTierAStepNeeds() {
        let q38 = SplashPreset.qwen38_27B
        func options(_ quant: String, _ gigabytes: UInt64, kv: SplashKVChoice = .auto) -> [SplashVRAMAdvisor.ContextOption] {
            SplashVRAMAdvisor.contextOptions(
                preset: q38, binding: SplashPresetBinding(presetID: q38.id, quant: quant, kvCache: kv),
                physicalRAMBytes: gigabytes * gib, wiredLimitMB: 0)
        }
        // "Holds" is judged at either reserve level, as the tier marker is. 32 GiB
        // with UD-Q4_K_M: 100K holds, 200K and the window need UD-Q3_K_XL.
        #expect(options("UD-Q4_K_M", 32).map(\.fits) == [true, false, false])
        #expect(options("UD-Q4_K_M", 32).map(\.fittingQuant) == [nil, "UD-Q3_K_XL", "UD-Q3_K_XL"])
        // 36 GiB with UD-Q4_K_M: the window holds with 6 GB left, so it is a choice.
        #expect(options("UD-Q4_K_M", 36).map(\.fits) == [true, true, true])
        // 24 GiB with UD-Q3_K_XL and Vision on: no step fits at any tier.
        #expect(options("UD-Q3_K_XL", 24).map(\.fits) == [false, false, false])
        #expect(options("UD-Q3_K_XL", 24).map(\.fittingQuant) == [nil, nil, nil])
        // A format chosen on purpose is the one judged: BF16 at 48 GiB.
        let bf16 = options("UD-Q6_K_XL", 48, kv: .bf16)
        #expect(bf16.map(\.fits) == [true, true, false])
        #expect(bf16.map(\.fittingQuant) == [nil, nil, "UD-Q5_K_XL"])
    }

    /// A pinned revision rides in the URL; a file without one follows `main`.
    @Test func presetFileResolvesAtItsPinnedRevision() {
        let pinned = SplashPresetFile(
            repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
            sizeBytes: 1, sha256: String(repeating: "0", count: 64), revision: "abc123")
        #expect(pinned.id == "org/repo:a/b.gguf")
        #expect(pinned.downloadURL.absoluteString
            == "https://huggingface.co/org/repo/resolve/abc123/a/b.gguf?download=true")
        let loose = SplashPresetFile(
            repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
            sizeBytes: 1, sha256: nil)
        #expect(loose.downloadURL.absoluteString
            == "https://huggingface.co/org/repo/resolve/main/a/b.gguf?download=true")
    }

    /// Sizes and SHA-256 are the Hub's LFS metadata at the pinned revisions, 2026-12-30.
    @Test func uncensoredVariantsCarryPinnedManifests() throws {
        let rvn = try #require(SplashPreset.find(id: "qwen3.8-27b-uncensored"))
        #expect(rvn.name == "Qwen 3.8 27B · Uncensored")
        #expect(rvn.servedModelID == "local/qwen3.8-27b-uncensored")
        #expect(rvn.folderName == "Qwen3.8-27B-Uncensored")
        #expect(rvn.quants.map(\.id) == ["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"])
        #expect(rvn.quants.map(\.totalDiskBytes) == [
            16_547_399_968, 19_231_099_168, 22_082_529_568, 28_595_763_488])
        #expect(rvn.quants.first?.files.first?.remotePath == "RVN-Q4_K_M.gguf")
        #expect(rvn.quants.first?.files.first?.sha256
            == "6c6789d3eac010a66dd14fc2e77b83b344d82d541937777cff4ea7b8e91d0a95")
        #expect(rvn.quants.last?.files.first?.sha256
            == "ee66079819c13d6359ac0d70345ce39160386936a7f792cb668dfb705fab63c7")
        #expect(rvn.visionFile == SplashPreset.qwen38_27B.visionFile)
        #expect(rvn.dflash2Files == SplashPreset.qwen38_27B.dflash2Files)

        let unbound = try #require(SplashPreset.find(id: "qwen4-35b-a3b-uncensored"))
        #expect(unbound.name == "Qwen 4 35B-A3B · Uncensored")
        #expect(unbound.servedModelID == "local/qwen4-35b-a3b-uncensored")
        #expect(unbound.folderName == "Qwen4-35B-A3B-Uncensored")
        #expect(unbound.quants.map(\.id) == ["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"])
        #expect(unbound.quants.map(\.backboneBytes) == [
            23_227_867_392, 27_789_172_992, 31_578_726_656, 38_232_743_968])
        #expect(unbound.quants.map(\.engramBytes) == [
            14_080_315_584, 15_360_344_256, 21_760_487_616, 21_760_487_616])
        // Q6_K and Q8_0 share the PLE/Engram shard.
        let sharedShardSHA = "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e"
        #expect(unbound.quants[2].files[1].sha256 == sharedShardSHA)
        #expect(unbound.quants[3].files[1].sha256 == sharedShardSHA)
        #expect(unbound.quants[3].files.map(\.remotePath) == [
            "Q8_0/Qwen4-35B-A3B-Unbound-Q8_0-00001-of-00002.gguf",
            "Q8_0/Qwen4-35B-A3B-Unbound-Q8_0-00002-of-00002.gguf"])
        #expect(unbound.supportsEngram)
        #expect(unbound.visionFile.revision == "3da7f9fd95397400b7971529408fd4bfa794a2a6")
        #expect(unbound.visionFile.sizeBytes == 902_821_920)
        #expect(unbound.visionFile.sha256 == "ad8175a6a4686560ecae30b82e1895525329eccd14ff7f798acbfb345ead4af7")
        #expect(unbound.dflash2Files == SplashPreset.qwen4_35B_A3B.dflash2Files)

        let muse = try #require(SplashPreset.find(id: "muse-glimmer-1.5-30b-uncensored"))
        #expect(muse.name == "Muse Glimmer 1.5 30B · Uncensored")
        #expect(muse.servedModelID == "local/muse-glimmer-1.5-30b-uncensored")
        #expect(muse.folderName == "Muse-Glimmer-1.5-30B-Uncensored")
        #expect(muse.quants.map(\.id) == ["IQ4_XS", "Q5_K_M", "Q6_K", "Q8_0"])
        #expect(muse.quants.map(\.totalDiskBytes) == [
            15_218_454_464, 19_811_400_416, 22_867_239_904, 29_612_982_752])
        #expect(muse.quants.first?.files.first?.remotePath == "Muse-Glimmer-1.5-30B-Uncensored-IQ4_XS.gguf")
        #expect(muse.quants.first?.files.first?.sha256
            == "be1dfc821e7e89b16e372dff19dd22302385d3dde77ecf9c0e4290695734f9c7")
        #expect(muse.visionFile == SplashPreset.museGlimmer_15_30B.visionFile)
        #expect(muse.kvBytesPerToken == SplashPreset.museGlimmer_15_30B.kvBytesPerToken)

        let nano = try #require(SplashPreset.find(id: "mistral-5-nano-uncensored"))
        #expect(nano.name == "Mistral 5 Nano 95B A7B · Uncensored")
        #expect(nano.servedModelID == "local/mistral-5-nano-uncensored")
        #expect(nano.folderName == "Mistral-5-Nano-95B-A7B-Uncensored")
        #expect(nano.quants.map(\.id) == ["IQ3_XXS", "MXFP4_MOE", "BF16"])
        #expect(nano.quants.map(\.backboneBytes) == [39_994_421_856, 53_382_639_936, 58_024_733_760])
        #expect(nano.quants.first?.files.first?.remotePath
            == "NemoChonk-Nano-95B-A7B-Preview-uncensored-IQ3_XXS.gguf")
        #expect(nano.quants.first?.files.first?.sha256
            == "ebf097427b789c703c2fefd288ff2fa75eab5713e406996b0fc2921dc33249d0")
        #expect(nano.minimumSplashVersion == [1, 9, 3])
        #expect(nano.tierOutranksVision)
        #expect(nano.visionFile == SplashPreset.mistral5Nano.visionFile)
        #expect(nano.dflash2Files == SplashPreset.mistral5Nano.dflash2Files)

        // Every file a publisher ships is at its variant's own pinned revision.
        let pins = [
            "qwen3.8-27b-uncensored": "ab8d7bd81d03117501e4da60cccdff4c80f0eea0",
            "qwen4-35b-a3b-uncensored": "3da7f9fd95397400b7971529408fd4bfa794a2a6",
            "muse-glimmer-1.5-30b-uncensored": "c4b679d3abdb77d18bfb3c8bab7cf8848471c458",
            "mistral-5-nano-uncensored": "2855cee89b20d70c65bcc7f8bc54db08f8236168",
        ]
        for preset in SplashPreset.catalog.suffix(4) {
            let pin = try #require(pins[preset.id], "\(preset.id)")
            for file in preset.quants.flatMap(\.files) {
                #expect(file.revision == pin, "\(preset.id) \(file.remotePath)")
            }
        }
    }

    /// A preset without `UD-*` tiers is advised on its own tiers, largest
    /// first, down to its smallest in the floor. More memory never picks a
    /// smaller tier; both ends are reached — the floor at 8 GiB, Q8_0 at 192.
    @Test func recommenderClimbsTheWholeLadderOfAVariant() throws {
        let rvn = try #require(SplashPreset.find(id: "qwen3.8-27b-uncensored"))
        let muse = try #require(SplashPreset.find(id: "muse-glimmer-1.5-30b-uncensored"))
        var last = -1
        for gigabytes: UInt64 in [8, 16, 32, 64, 96, 128, 192] {
            let rec = SplashVRAMAdvisor.recommend(
                preset: rvn, physicalRAMBytes: gigabytes * gib, wiredLimitMB: 0, chip: .forkM1M2)
            let tier = try #require(rvn.quantOption(id: rec.binding.quant), "\(gigabytes) GB: \(rec.binding.quant)")
            let index = try #require(rvn.quants.firstIndex { $0.id == tier.id })
            let notSmaller = index >= last
            #expect(notSmaller, "\(gigabytes) GB: \(tier.id) after index \(last)")
            last = index
        }
        let big = SplashVRAMAdvisor.recommend(
            preset: rvn, physicalRAMBytes: 192 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(big.binding.quant == "Q8_0")
        // 8 GiB holds the floor only: the smallest tier, with Vision off.
        let small = SplashVRAMAdvisor.recommend(
            preset: rvn, physicalRAMBytes: 8 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(small.binding.quant == "Q4_K_M")
        #expect(!small.binding.visionEnabled)
        let tiny = SplashVRAMAdvisor.recommend(
            preset: muse, physicalRAMBytes: 8 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(tiny.binding.quant == "IQ4_XS")
    }

    /// A variant's Max context menu names its own tiers — never a `UD-*` name.
    /// Its steps are the stock model's: 100K, 200K and the 262K window.
    @Test func contextOptionsNameAVariantTierAStepNeeds() {
        let rvn = SplashPreset.qwen38_27B_Uncensored
        func options(_ quant: String, _ gigabytes: UInt64) -> [SplashVRAMAdvisor.ContextOption] {
            SplashVRAMAdvisor.contextOptions(
                preset: rvn, binding: SplashPresetBinding(presetID: rvn.id, quant: quant),
                physicalRAMBytes: gigabytes * gib, wiredLimitMB: 0)
        }
        // 32 GiB with the Q4_K_M floor: 100K holds, the rest does not, and no
        // tier is below the floor to be named.
        #expect(options("Q4_K_M", 32).map(\.fits) == [true, false, false])
        #expect(options("Q4_K_M", 32).map(\.fittingQuant) == [nil, nil, nil])
        // Q6_K and Q8_0 hold nothing at 32 GiB: 100K is named for Q4_K_M, the
        // larger steps for no tier.
        #expect(options("Q6_K", 32).map(\.fits) == [false, false, false])
        #expect(options("Q6_K", 32).map(\.fittingQuant) == ["Q4_K_M", nil, nil])
        #expect(options("Q8_0", 32).map(\.fittingQuant) == ["Q4_K_M", nil, nil])
        // 40 GiB: the largest tier that holds at the step, Q8_0 names Q6_K for
        // the first two steps and Q5_K_M for the window.
        #expect(options("Q6_K", 40).map(\.fittingQuant) == [nil, nil, "Q5_K_M"])
        #expect(options("Q8_0", 40).map(\.fits) == [false, false, false])
        #expect(options("Q8_0", 40).map(\.fittingQuant) == ["Q6_K", "Q6_K", "Q5_K_M"])
        // 48 GiB: every step holds with the largest tier, so none is named.
        #expect(options("Q8_0", 48).map(\.fits) == [true, true, true])
        #expect(options("Q8_0", 48).map(\.fittingQuant) == [nil, nil, nil])
    }
}
