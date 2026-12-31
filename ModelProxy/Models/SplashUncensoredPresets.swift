import Foundation

// MARK: - De-censored variants (spec 2026-12-30)
//
// One variant per catalog model, with only the quants its publisher ships
// (from 4-bit up; Nano's floor is a 3-bit IQ3_XXS). Sizes and SHA-256 are the
// Hub's LFS metadata at the pinned revisions, read on 2026-12-30; not
// re-hashed locally. Each file the publisher ships is read at its revision:
// these publishers overwrite files under the same names. The vision and draft
// files borrowed from the stock presets follow `main`, as the stock's do, and
// are downloaded into the variant's own folder.
// Architecture, KV, context steps and the DFlash 2 drafts are the stock
// preset's. So is the vision file where the build leaves the encoder
// untouched (AtomicChat's is byte-identical to the stock one); Unbound's
// differs, so Qwen 4's variant pins its own.

nonisolated extension SplashPreset {
    private static let rvnRepo = "0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF"
    private static let rvnRevision = "ab8d7bd81d03117501e4da60cccdff4c80f0eea0"
    private static let unboundRepo = "nokeepai/Qwen4-35B-A3B-Unbound-GGUF"
    private static let unboundRevision = "3da7f9fd95397400b7971529408fd4bfa794a2a6"
    private static let atomicChatRepo = "AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF"
    private static let atomicChatRevision = "c4b679d3abdb77d18bfb3c8bab7cf8848471c458"
    private static let spellbreakRepo = "spellbreak/NemoChonk-Nano-95B-A7B-Preview-uncensored-GGUF"
    private static let spellbreakRevision = "2855cee89b20d70c65bcc7f8bc54db08f8236168"
    /// The PLE/Engram shard Unbound's Q6_K and Q8_0 share: the same bytes
    /// under both tier folders.
    private static let unboundSharedEngramBytes: Int64 = 21_760_487_616
    private static let unboundSharedEngramSHA = "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e"

    /// A one-file tier named `<prefix><tier>.gguf` at the publisher's root.
    private static func singleFileTier(
        _ tier: String, repo: String, revision: String, prefix: String,
        label: String, summary: String, bytes: Int64, sha256: String
    ) -> SplashQuantOption {
        let name = "\(prefix)\(tier).gguf"
        return SplashQuantOption(
            id: tier, label: label, summary: summary, backboneBytes: bytes, engramBytes: 0,
            files: [SplashPresetFile(
                repo: repo, remotePath: name, localRelativePath: name,
                sizeBytes: bytes, sha256: sha256, revision: revision)])
    }

    /// A two-shard tier of the Unbound ladder: the backbone, then the
    /// PLE/Engram shard, in the stock Qwen 4 layout.
    private static func unboundTier(
        _ tier: String, label: String, summary: String,
        backboneBytes: Int64, backboneSHA: String, engramBytes: Int64, engramSHA: String
    ) -> SplashQuantOption {
        let base = "Qwen4-35B-A3B-Unbound-\(tier)"
        func shard(_ index: String, _ bytes: Int64, _ sha256: String) -> SplashPresetFile {
            let name = "\(tier)/\(base)-\(index)-of-00002.gguf"
            return SplashPresetFile(
                repo: unboundRepo, remotePath: name, localRelativePath: name,
                sizeBytes: bytes, sha256: sha256, revision: unboundRevision)
        }
        return SplashQuantOption(
            id: tier, label: label, summary: summary,
            backboneBytes: backboneBytes, engramBytes: engramBytes,
            files: [shard("00001", backboneBytes, backboneSHA), shard("00002", engramBytes, engramSHA)])
    }

    /// Qwen 3.8 27B with its refusal training removed by 0bserverx ("RVN":
    /// Heretic with Arbitrary-Rank Ablation). The plain files: the `-mtp`
    /// twins add Qwen's MTP layer, which Splash does not load.
    static let qwen38_27B_Uncensored = SplashPreset(
        id: "qwen3.8-27b-uncensored",
        name: "Qwen 3.8 27B · Uncensored",
        servedModelID: "local/qwen3.8-27b-uncensored",
        folderName: "Qwen3.8-27B-Uncensored",
        architectureSummary: "Qwen 3.8 27B with its refusal training removed (0bserverx RVN, Heretic ARA) · same architecture · 262K native context · the publisher's measurements are its own",
        contextLength: SplashPreset.qwen38_27B.contextLength,
        kvFormats: SplashPreset.qwen38_27B.kvFormats,
        kvBytesPerToken: SplashPreset.qwen38_27B.kvBytesPerToken,
        supportsEngram: SplashPreset.qwen38_27B.supportsEngram,
        tierOutranksVision: SplashPreset.qwen38_27B.tierOutranksVision,
        minimumSplashVersion: SplashPreset.qwen38_27B.minimumSplashVersion,
        quants: [
            singleFileTier("Q4_K_M", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                label: "Q4_K_M · 4-bit medium", summary: "Balanced 4-bit",
                bytes: 16_547_399_968, sha256: "6c6789d3eac010a66dd14fc2e77b83b344d82d541937777cff4ea7b8e91d0a95"),
            singleFileTier("Q5_K_M", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                label: "Q5_K_M · 5-bit medium", summary: "5-bit",
                bytes: 19_231_099_168, sha256: "3996e017c40d7389a865453e2887d6d2952cbefe44c167bac47f0d9f454b9af0"),
            singleFileTier("Q6_K", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                label: "Q6_K · 6-bit", summary: "6-bit",
                bytes: 22_082_529_568, sha256: "484fa7013ebc636fa217d559c30bebdbdca8a1be5d1296c86290acfa2fe8a5f2"),
            singleFileTier("Q8_0", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                label: "Q8_0 · 8-bit", summary: "8-bit",
                bytes: 28_595_763_488, sha256: "ee66079819c13d6359ac0d70345ce39160386936a7f792cb668dfb705fab63c7"),
        ],
        visionFile: SplashPreset.qwen38_27B.visionFile,
        alternateVisionRelativePaths: SplashPreset.qwen38_27B.alternateVisionRelativePaths,
        visionRuntimeBytes: SplashPreset.qwen38_27B.visionRuntimeBytes,
        dflash2Files: SplashPreset.qwen38_27B.dflash2Files,
        dflash2RelativeDir: SplashPreset.qwen38_27B.dflash2RelativeDir,
        dflash2RuntimeBytes: SplashPreset.qwen38_27B.dflash2RuntimeBytes,
        mtpSummary: SplashPreset.qwen38_27B.mtpSummary)

    /// Qwen 4 35B-A3B without its refusal training (nokeepai "Unbound" 2.0,
    /// a closed method). Two shards a tier, as in the stock layout: the
    /// backbone, then the PLE/Engram shard that Q6_K and Q8_0 share.
    static let qwen4_35B_A3B_Uncensored = SplashPreset(
        id: "qwen4-35b-a3b-uncensored",
        name: "Qwen 4 35B-A3B · Uncensored",
        servedModelID: "local/qwen4-35b-a3b-uncensored",
        folderName: "Qwen4-35B-A3B-Uncensored",
        architectureSummary: "Qwen 4 35B-A3B with its refusal training removed (nokeepai Unbound 2.0, a closed method) · same architecture · 1M native context · the publisher's measurements are its own",
        contextLength: SplashPreset.qwen4_35B_A3B.contextLength,
        kvFormats: SplashPreset.qwen4_35B_A3B.kvFormats,
        kvBytesPerToken: SplashPreset.qwen4_35B_A3B.kvBytesPerToken,
        supportsEngram: SplashPreset.qwen4_35B_A3B.supportsEngram,
        tierOutranksVision: SplashPreset.qwen4_35B_A3B.tierOutranksVision,
        minimumSplashVersion: SplashPreset.qwen4_35B_A3B.minimumSplashVersion,
        quants: [
            unboundTier("Q4_K_M", label: "Q4_K_M · 4-bit medium", summary: "Balanced 4-bit",
                backboneBytes: 23_227_867_392,
                backboneSHA: "8e331281e5936c284b61de5104099627975914ffe4fcb1798cd8ea27c3eceef9",
                engramBytes: 14_080_315_584,
                engramSHA: "4efe6316660dd33f098820555c7f94b5c4d8c895421185b228314be08c8fd651"),
            unboundTier("Q5_K_M", label: "Q5_K_M · 5-bit medium", summary: "5-bit",
                backboneBytes: 27_789_172_992,
                backboneSHA: "5e2eecc70a545f4134a64cad81d55c194bf47bba2677acd215180dcce6809211",
                engramBytes: 15_360_344_256,
                engramSHA: "936673997e4764f046df6db5b59875c26b2b7cd0dfeb4e369458b02bb9c2f25e"),
            unboundTier("Q6_K", label: "Q6_K · 6-bit", summary: "6-bit",
                backboneBytes: 31_578_726_656,
                backboneSHA: "cafe4200f425f21edf207f06f9965024331edd839ccb5a4c76a7bfa39ccd702b",
                engramBytes: unboundSharedEngramBytes,
                engramSHA: unboundSharedEngramSHA),
            unboundTier("Q8_0", label: "Q8_0 · 8-bit", summary: "8-bit",
                backboneBytes: 38_232_743_968,
                backboneSHA: "ba2d99eaafe5ef8e8995659069cd5616c53947a96604179197da77cbd681f697",
                engramBytes: unboundSharedEngramBytes,
                engramSHA: unboundSharedEngramSHA),
        ],
        visionFile: SplashPresetFile(
            repo: unboundRepo, remotePath: "mmproj-BF16.gguf", localRelativePath: "mmproj-BF16.gguf",
            sizeBytes: 902_821_920,
            sha256: "ad8175a6a4686560ecae30b82e1895525329eccd14ff7f798acbfb345ead4af7",
            revision: unboundRevision),
        alternateVisionRelativePaths: [],
        visionRuntimeBytes: SplashPreset.qwen4_35B_A3B.visionRuntimeBytes,
        dflash2Files: SplashPreset.qwen4_35B_A3B.dflash2Files,
        dflash2RelativeDir: SplashPreset.qwen4_35B_A3B.dflash2RelativeDir,
        dflash2RuntimeBytes: SplashPreset.qwen4_35B_A3B.dflash2RuntimeBytes,
        mtpSummary: SplashPreset.qwen4_35B_A3B.mtpSummary)

    /// Muse Glimmer 1.5 30B without its refusal training (AtomicChat: a
    /// rank-1 refusal-direction ablation). Its vision file is byte-identical
    /// to the stock one, so the stock pin serves.
    static let museGlimmer_15_30B_Uncensored = SplashPreset(
        id: "muse-glimmer-1.5-30b-uncensored",
        name: "Muse Glimmer 1.5 30B · Uncensored",
        servedModelID: "local/muse-glimmer-1.5-30b-uncensored",
        folderName: "Muse-Glimmer-1.5-30B-Uncensored",
        architectureSummary: "Muse Glimmer 1.5 30B with its refusal training removed (AtomicChat, rank-1 refusal-direction ablation) · same architecture · 1M native context · the publisher's measurements are its own",
        contextLength: SplashPreset.museGlimmer_15_30B.contextLength,
        kvFormats: SplashPreset.museGlimmer_15_30B.kvFormats,
        kvBytesPerToken: SplashPreset.museGlimmer_15_30B.kvBytesPerToken,
        supportsEngram: SplashPreset.museGlimmer_15_30B.supportsEngram,
        tierOutranksVision: SplashPreset.museGlimmer_15_30B.tierOutranksVision,
        minimumSplashVersion: SplashPreset.museGlimmer_15_30B.minimumSplashVersion,
        quants: [
            singleFileTier("IQ4_XS", repo: atomicChatRepo, revision: atomicChatRevision,
                prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                label: "IQ4_XS · 4-bit XS", summary: "Compact 4-bit",
                bytes: 15_218_454_464, sha256: "be1dfc821e7e89b16e372dff19dd22302385d3dde77ecf9c0e4290695734f9c7"),
            singleFileTier("Q5_K_M", repo: atomicChatRepo, revision: atomicChatRevision,
                prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                label: "Q5_K_M · 5-bit medium", summary: "5-bit",
                bytes: 19_811_400_416, sha256: "5a2784cd68d257d42f2507a78ca6da02e13106ccd9dd054e3f64fc8d730878a1"),
            singleFileTier("Q6_K", repo: atomicChatRepo, revision: atomicChatRevision,
                prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                label: "Q6_K · 6-bit", summary: "6-bit",
                bytes: 22_867_239_904, sha256: "090ef24490baf0a13ce916e9e9f0144fe0bd451981b9f0e3cb3a27e76b498ef4"),
            singleFileTier("Q8_0", repo: atomicChatRepo, revision: atomicChatRevision,
                prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                label: "Q8_0 · 8-bit", summary: "8-bit",
                bytes: 29_612_982_752, sha256: "804a11de4dda3d941ff43a3e3fb279288d0d5cf27a92a1e0624ec807b3dd20d7"),
        ],
        visionFile: SplashPreset.museGlimmer_15_30B.visionFile,
        alternateVisionRelativePaths: SplashPreset.museGlimmer_15_30B.alternateVisionRelativePaths,
        visionRuntimeBytes: SplashPreset.museGlimmer_15_30B.visionRuntimeBytes,
        dflash2Files: SplashPreset.museGlimmer_15_30B.dflash2Files,
        dflash2RelativeDir: SplashPreset.museGlimmer_15_30B.dflash2RelativeDir,
        dflash2RuntimeBytes: SplashPreset.museGlimmer_15_30B.dflash2RuntimeBytes,
        mtpSummary: SplashPreset.museGlimmer_15_30B.mtpSummary)

    /// Mistral 5 Nano without its refusal training (spellbreak: a rank-16
    /// edit of the attention tensors; its card lists the experts, the vision
    /// encoder and the draft head as bit-identical to the stock checkpoint).
    /// BF16 is the checkpoint's own precision: 4-bit experts, BF16 elsewhere.
    static let mistral5Nano_Uncensored = SplashPreset(
        id: "mistral-5-nano-uncensored",
        name: "Mistral 5 Nano 95B A7B · Uncensored",
        servedModelID: "local/mistral-5-nano-uncensored",
        folderName: "Mistral-5-Nano-95B-A7B-Uncensored",
        architectureSummary: "Mistral 5 Nano with its refusal training removed (spellbreak, attention-only edit) · same architecture · 1M context · Preview weights under the Mistral 5 Ecosystem Open-Weight License · the publisher's measurements are its own",
        contextLength: SplashPreset.mistral5Nano.contextLength,
        kvFormats: SplashPreset.mistral5Nano.kvFormats,
        kvBytesPerToken: SplashPreset.mistral5Nano.kvBytesPerToken,
        supportsEngram: SplashPreset.mistral5Nano.supportsEngram,
        tierOutranksVision: SplashPreset.mistral5Nano.tierOutranksVision,
        minimumSplashVersion: SplashPreset.mistral5Nano.minimumSplashVersion,
        quants: [
            singleFileTier("IQ3_XXS", repo: spellbreakRepo, revision: spellbreakRevision,
                prefix: "NemoChonk-Nano-95B-A7B-Preview-uncensored-",
                label: "IQ3_XXS · 3-bit XXS", summary: "Compact 3-bit",
                bytes: 39_994_421_856, sha256: "ebf097427b789c703c2fefd288ff2fa75eab5713e406996b0fc2921dc33249d0"),
            singleFileTier("MXFP4_MOE", repo: spellbreakRepo, revision: spellbreakRevision,
                prefix: "NemoChonk-Nano-95B-A7B-Preview-uncensored-",
                label: "MXFP4_MOE · native 4-bit experts", summary: "Native 4-bit experts",
                bytes: 53_382_639_936, sha256: "e57bdd40f78a954291b9d291d3571ab99ad2efebdb126d68191e9ef4527981d8"),
            singleFileTier("BF16", repo: spellbreakRepo, revision: spellbreakRevision,
                prefix: "NemoChonk-Nano-95B-A7B-Preview-uncensored-",
                label: "BF16 · native precision", summary: "Native precision",
                bytes: 58_024_733_760, sha256: "ca92da4fd987d4e40854c2e20d92d5e03f1fbb14f0b3a7092544341ab6279645"),
        ],
        visionFile: SplashPreset.mistral5Nano.visionFile,
        alternateVisionRelativePaths: [],
        visionRuntimeBytes: SplashPreset.mistral5Nano.visionRuntimeBytes,
        dflash2Files: SplashPreset.mistral5Nano.dflash2Files,
        dflash2RelativeDir: SplashPreset.mistral5Nano.dflash2RelativeDir,
        dflash2RuntimeBytes: SplashPreset.mistral5Nano.dflash2RuntimeBytes,
        mtpSummary: SplashPreset.mistral5Nano.mtpSummary)
}
