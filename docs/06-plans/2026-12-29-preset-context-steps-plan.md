# Preset context steps and Mistral 5 Nano Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers-extended-cc:subagent-driven-development (recommended) or superpowers-extended-cc:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The max context of every Splash preset becomes a saved 100K step with a ruled recommender, and Mistral 5 Nano joins the catalog.

**Architecture:** `SplashPresetBinding` stores an optional step (`maxContextTokens`, nil = the preset's window); every estimate sizes the KV cache for the window in force; `SplashVRAMAdvisor` searches tiers × Engram × Vision × KV format × window in the ruled order; the sheet, the spawn, Claude Code's window and the popover read one resolver. One new catalog entry.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (`#expect`), xcodebuild.

**Spec:** `docs/specs/2026-12-29-preset-context-steps-design.md` — approved by the owner on 2026-12-29. Read §2.3 (the rule) and §3 (the mechanism) before Task 3.

## Global Constraints

- Test filter is always `ZGateTests/<Suite>` (sources live in `ModelProxyTests/`, never `ModelProxyTests/<Suite>`).
- One verification command for the plan (run after Tasks 3–7 and at the end):
  ```
  xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' \
    -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashPresetSheetTests \
    -only-testing:ZGateTests/SplashManagerTests -only-testing:ZGateTests/ClaudeSetupRecommendationTests \
    -only-testing:ZGateTests/LocalModelMenuTests -only-testing:ZGateTests/ConfigMigrationTests \
    -only-testing:ZGateTests/LoadedModelResolutionTests 2>&1 | grep -E "Suite|Executed|passed|failed|error:|✘" | tail -30
  ```
  Expected: every suite `passed`, no `error:`, no `✘`. A suite alone decides: the whole target has four tests that fail intermittently in parallel runs.
- Never start the owner's Splash engine, never touch ports 8123/8787, never download a weight, never `rm -rf` (use `/usr/bin/trash`), never print `$ANTHROPIC_AUTH_TOKEN`.
- Types under `ModelProxy/Models` and `ModelProxy/Services` here are `nonisolated`; new code in them keeps that. Test fixtures come from the test bundle, never from `/Volumes/ssd`.
- The step is stored as nil when it equals the preset's window (`SplashPresetBinding.storedStep`). A binding saved before this plan decodes with a nil step.
- Commits (the owner's ruling, 2026-12-29, on spec §8 point 4): the spec and the plan are committed first, then each task's green end is one commit on `feat/preset-context-steps`. Never pushed without his word.
- If an existing test outside the ones listed here turns red, do not weaken it: record the test, its output and the computed new value in the task report.

**User decisions (already made):**
- "unsloth for all, as they have been shown to reliably give better results due to their imatrix and quantisation method."
- "first reduce context down to 500k … the weights, then kv", revised: "before dropping weights, we should drop kv from bf16 to 8-bit. and then automatically calculate it dropping context by 100k or 200k would prevent dropping weights, in which case we drop context first."
- The window is a 100K grid, floor 100K, advisory under 200K, unfit steps disabled; existing profiles keep the ceiling; Vision gives way before the tier on Mistral only.
- Spec §8 approved as written: Mistral's KV is INT8 only; the tier marker is judged down to 100K and says what a fit cost; the floor keeps the ladder's order.
- The owner runs nothing locally for Mistral: its figures stay derived.

## Review Focus

1. A hand-edited step above the preset's window, zero or negative → served as the window (Task 2).
2. A row written by this build and read by 2.15.1 → the older build serves the window, no decode error: the row holds the known keys plus one optional (Task 2).
3. The recommended step is unfit for the tier the user picked → no ★ on a row that cannot be chosen (Task 7).
4. Memory shrinks after a step was saved → the over-budget message names Max context; Start stays open (Task 4).
5. A `--max-context` pin in Extra args → judged in the sheet, menu disabled, emitted once at spawn, followed by Claude Code's window (Tasks 5, 6, 7).

---

### Task 1: Mistral 5 Nano in the catalog

**Goal:** A fourth preset family with the six Unsloth tiers, gated on Splash 1.9.3, and the per-preset flag `tierOutranksVision`.

**Files:**
- Modify: `ModelProxy/Models/SplashPreset.swift:249` (new stored property), `:262` (catalog), `:415`, `:573`, `:710` (the flag on the three entries), after `:851` (the entry)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:11`, and a new test after line 226

**Acceptance Criteria:**
- [ ] `SplashPreset.catalog.map(\.id) == ["qwen3.8-27b", "qwen4-35b-a3b", "muse-glimmer-1.5-30b", "mistral-5-nano"]`
- [ ] Every Mistral file carries its size and a 64-hex SHA-256, except the draft's `config.json`; the sharded tiers total 53,382,844,864 and 58,024,759,744 B
- [ ] `kvFormats == [.int8]`, `kvBytesPerToken[.int8] == 5_160`, `supportsEngram == false`, `minimumSplashVersion == [1, 9, 3]`, `tierOutranksVision == true` (false on the other three)

**Verify:** the plan's command → `SplashPresetAndVRAMTests` passed

**Steps:**

- [ ] **Step 1: Write the failing tests.** Line 11 becomes:

```swift
        #expect(SplashPreset.catalog.map(\.id) == ["qwen3.8-27b", "qwen4-35b-a3b", "muse-glimmer-1.5-30b", "mistral-5-nano"])
```

After line 226 (the closing brace of `museGlimmerAdvisorAndVersionGate`) add:

```swift
    @Test func mistralNanoPresetWithVerifiedManifestAndNativeFP8KV() throws {
        let nano = try #require(SplashPreset.find(id: "mistral-5-nano"))
        #expect(SplashPreset.catalog.last?.id == "mistral-5-nano")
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
```

- [ ] **Step 2: Run, expect red.** `xcodebuild test … -only-testing:ZGateTests/SplashPresetAndVRAMTests` → `catalogIncludes…` and `mistralNano…` fail (the code does not compile yet: `tierOutranksVision` is unknown — that is the red).

- [ ] **Step 3: Implement.** In `SplashPreset.swift`:

(a) After line 249 (`let supportsEngram: Bool`) add:

```swift
    /// Vision gives way before the quant tier (owner 2026-12-29, Mistral 5
    /// Nano only; spec 2026-12-29 §2.3). False everywhere else: the ruling of
    /// 2026-12-16 stands, Vision goes only in the floor.
    let tierOutranksVision: Bool
```

(b) The three entries get the flag right after their `supportsEngram` line (415, 573, 710): `tierOutranksVision: false,` each. Catalog (line 262):

```swift
    static let catalog: [SplashPreset] = [.qwen38_27B, .qwen4_35B_A3B, .museGlimmer_15_30B, .mistral5Nano]
```

(c) Before the file's closing brace (after the Muse entry, line 851) add:

```swift

    private static let nanoRepo = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
    private static let nanoDraftRepo = "tlwu/NemoChonk-Nano-95B-A7B-DFlash2"

    /// Mistral 5 Nano (family NemoChonk-Nano-95B-A7B) — Splash 1.9.3
    /// (2026-12-28); the -m1 fork's port has no release yet. Manifest from
    /// the Hub's LFS metadata, 2026-12-29; not re-hashed locally. KV and the
    /// vision runtime are derived, pending /status calibration (spec
    /// 2026-12-29 §4.2). Tiers: the owner ruled Unsloth for every one.
    static let mistral5Nano = SplashPreset(
        id: "mistral-5-nano",
        name: "Mistral 5 Nano 95B A7B",
        servedModelID: "local/mistral-5-nano",
        folderName: "Mistral-5-Nano-95B-A7B",
        architectureSummary: "MoE 95B total · 6.7B active (512 experts, 10 active) · 32 linear-attention + 8 sparse-attention layers · text and images · 1M context · Preview weights under the Mistral 5 Ecosystem Open-Weight License (a MaaS business or $1B of revenue needs an agreement)",
        contextLength: 1_000_000,
        // Mistral keeps its KV in FP8 by design — Splash's INT8 slot. BF16 would
        // be an upcast of it at twice the bytes, so it is not offered.
        kvFormats: [.int8],
        // 8 layers × (256 K + 256 V + 128 indexer + 5 scales).
        kvBytesPerToken: [.int8: 5_160],
        supportsEngram: false,
        tierOutranksVision: true,
        minimumSplashVersion: [1, 9, 3],
        quants: [
            SplashQuantOption(
                id: "UD-IQ2_XXS", label: "UD-IQ2_XXS · Dynamic 2-bit XXS",
                summary: "Smallest — 36 GB Macs, text only",
                backboneBytes: 26_760_020_512, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf",
                    sizeBytes: 26_760_020_512,
                    sha256: "72a642e0b534291b6af359d08813d31d674d33cd0c5312ee035c0dc081b55839")]),
            SplashQuantOption(
                id: "UD-Q2_K_XL", label: "UD-Q2_K_XL · Dynamic 2-bit XL",
                summary: "2-bit XL — 48 GB Macs, text only",
                backboneBytes: 38_325_811_744, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q2_K_XL.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q2_K_XL.gguf",
                    sizeBytes: 38_325_811_744,
                    sha256: "fd09188dc98e3e33729367362be9d7287440c0c5a727de7b8f621d54efbad329")]),
            SplashQuantOption(
                id: "UD-IQ3_XXS", label: "UD-IQ3_XXS · Dynamic 3-bit XXS",
                summary: "Compact 3-bit",
                backboneBytes: 41_400_149_536, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ3_XXS.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ3_XXS.gguf",
                    sizeBytes: 41_400_149_536,
                    sha256: "188ff74867fc4e4658269c961164232537bb8a7bc1666b6d91a780c1a5861e29")]),
            SplashQuantOption(
                id: "UD-Q3_K_XL", label: "UD-Q3_K_XL · Dynamic 3-bit XL",
                summary: "3-bit XL",
                backboneBytes: 49_906_151_968, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q3_K_XL.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q3_K_XL.gguf",
                    sizeBytes: 49_906_151_968,
                    sha256: "47fc2bff47fa9bfa7298aac15229bb436e843fd4d1340b29928a1d7f48687821")]),
            SplashQuantOption(
                id: "UD-Q4_K_XL", label: "UD-Q4_K_XL · Dynamic 4-bit XL",
                summary: "4-bit XL — 64 GB Macs, text only",
                backboneBytes: 53_382_844_864, engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf",
                        localRelativePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf",
                        sizeBytes: 49_524_185_280,
                        sha256: "acaa1922b5c5ec587179a7781ae1d144a985b7929406e9a21c4d59dc0a594c8d"),
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00002-of-00002.gguf",
                        localRelativePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00002-of-00002.gguf",
                        sizeBytes: 3_858_659_584,
                        sha256: "c874ab8b2eac25887ac94889ef1bf966f91945e35f107f020d1f1b84b94ff5c4"),
                ]),
            SplashQuantOption(
                id: "UD-Q8_K_XL", label: "UD-Q8_K_XL · Dynamic 8-bit XL",
                summary: "Lossless — 96 GB Macs, with images",
                backboneBytes: 58_024_759_744, engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00001-of-00002.gguf",
                        localRelativePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00001-of-00002.gguf",
                        sizeBytes: 49_963_182_176,
                        sha256: "6ec65a7884ab65aa334d30bdfd8f918a779ee9d35745221f1950abf883701392"),
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00002-of-00002.gguf",
                        localRelativePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00002-of-00002.gguf",
                        sizeBytes: 8_061_577_568,
                        sha256: "9186494fce5b6b12c1dd8a3dfc8ce05d28cc10bd8b6d5e82c95be21d1b286c26"),
                ]),
        ],
        visionFile: SplashPresetFile(
            repo: nanoRepo, remotePath: "mmproj-BF16.gguf", localRelativePath: "mmproj-BF16.gguf",
            sizeBytes: 3_375_479_264,
            sha256: "6bbdcc3e5c69bc909d19fbd9f7eaaf35096018354398ec723198d932b0b1087b"),
        alternateVisionRelativePaths: [],
        visionRuntimeBytes: 4_080_218_931, // ~3.8 GiB (3.14 GiB mmproj weights + encoder buffers); derived
        dflash2Files: [
            SplashPresetFile(
                repo: nanoDraftRepo, remotePath: "config.json", localRelativePath: "DFlash2/config.json",
                sizeBytes: 1_234, sha256: nil),
            SplashPresetFile(
                repo: nanoDraftRepo, remotePath: "model.safetensors", localRelativePath: "DFlash2/model.safetensors",
                sizeBytes: 1_119_685_744,
                sha256: "928390b772c95b052c76b27d497ac7e5ba568f4556c11dc439517a38f58bcf53"),
        ],
        dflash2RelativeDir: "DFlash2",
        dflash2RuntimeBytes: 2_147_483_648, // ~2.0 GiB (1.04 GiB drafter + buffers)
        mtpSummary: "The model's own MTP head is not loaded; tlwu's DFlash 2 draft — the one upstream names for Mistral 5 Nano — verifies 8 tokens per step in parallel through Splash's DFlash 2 pipeline."
    )
```

- [ ] **Step 4: Run, expect green.** The plan's command. `catalogIncludes…` iterates the catalog; if one of its generic assertions fails for Mistral alone, record it in the report — do not weaken it.
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Models/SplashPreset.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): Mistral 5 Nano joins the preset catalog — six Unsloth tiers, native FP8 KV, gated on Splash 1.9.3; Vision gives way before the tier on this model only"`

---

### Task 2: The step on the binding, the grid, the overrides

**Goal:** `SplashPresetBinding.maxContextTokens` (Codable, nil = the window), the 100K grid, the two Extra-args pins applied together, and `SplashProfile.windowInForce`.

**Files:**
- Modify: `ModelProxy/Models/SplashPreset.swift:121-175` (binding extension and struct), after `:297` (grid helpers)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (three new tests after `mistralNanoPresetWithVerifiedManifestAndNativeFP8KV`)

**Acceptance Criteria:**
- [ ] `contextSteps` is `[100000, 200000, 262144]` for Qwen 3.8 and `[100000 … 1000000]` for the others; every preset's window is at least 200,000
- [ ] A row without the key decodes as nil; a step round-trips on or off the grid; a nil step encodes without the key; the ceiling is stored as nil
- [ ] `--max-context X`, `--max-context=X`, last wins, a non-positive or non-integer value pins nothing
- [ ] A step above the window, zero or negative is served as the window

**Verify:** the plan's command → `SplashPresetAndVRAMTests` passed

**Steps:**

- [ ] **Step 1: Write the failing tests.**

```swift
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
```

- [ ] **Step 2: Run, expect red** (does not compile: `maxContextTokens`, `contextSteps` unknown).

- [ ] **Step 3: Implement.** In `SplashPresetBinding` (lines 137-175): after `var kvCache: SplashKVChoice` add

```swift
    /// The max context as a step of the preset's grid (spec 2026-12-29 §3.1);
    /// nil is the preset's window — and what a binding saved before the field
    /// existed decodes as.
    var maxContextTokens: Int?
```

In `init`, a last parameter `maxContextTokens: Int? = nil` and `self.maxContextTokens = maxContextTokens`; `CodingKeys` gains `, maxContextTokens`; the last line of `init(from:)` is followed by

```swift
        maxContextTokens = (try? c.decodeIfPresent(Int.self, forKey: .maxContextTokens)) ?? nil
```

The synthesized `encode` leaves a nil out. Replace the extension at lines 121-130 by:

(Superseded by 074e9b7: the two parsers no longer scan Extra args on their own — both pins read through the one scan, `SplashProfile.pinnedRawValue(_:in:)` at `SplashPreset.swift:170`, so they keep one grammar.)

```swift
nonisolated extension SplashPresetBinding {
    /// The binding as the engine serves it: a `--kv-format` pinned in `extraArgs`
    /// wins at the engine, so it replaces the stored choice; else unchanged.
    func applyingKVOverride(from extraArgs: [String]) -> SplashPresetBinding {
        guard let pinned = SplashKVChoice(overrideIn: extraArgs) else { return self }
        var binding = self
        binding.kvCache = pinned
        return binding
    }

    /// The same for the window (spec 2026-12-29 §3.1): a `--max-context` pinned
    /// in `extraArgs`, the last one, replaces the stored step.
    func applyingContextOverride(from extraArgs: [String]) -> SplashPresetBinding {
        guard let pinned = SplashPresetBinding.contextOverride(in: extraArgs) else { return self }
        var binding = self
        binding.maxContextTokens = pinned
        return binding
    }

    /// Both pins applied: the binding to judge and the one to serve.
    func applyingOverrides(from extraArgs: [String]) -> SplashPresetBinding {
        applyingKVOverride(from: extraArgs).applyingContextOverride(from: extraArgs)
    }

    /// The window in force: the binding's step, else the preset's window. A
    /// step past the window, zero or negative is the window.
    func servedContextTokens(preset: SplashPreset) -> Int {
        guard let step = maxContextTokens, step > 0, step < preset.contextLength else {
            return preset.contextLength
        }
        return step
    }

    /// How a step is stored: the window is nil, so a profile at the window
    /// reads the same as one saved before the step existed.
    static func storedStep(_ tokens: Int, preset: SplashPreset) -> Int? {
        tokens == preset.contextLength ? nil : tokens
    }

    /// The `--max-context` `extraArgs` pin, in the `--flag X` or `--flag=X`
    /// form (the last one wins, as at the engine); nil when they name none or
    /// the value is not a positive integer.
    static func contextOverride(in extraArgs: [String]) -> Int? {
        var raw: String?
        for (i, arg) in extraArgs.enumerated() {
            if arg == "--max-context", i + 1 < extraArgs.count { raw = extraArgs[i + 1] }
            if arg.hasPrefix("--max-context=") { raw = String(arg.dropFirst("--max-context=".count)) }
        }
        guard let value = raw?.trimmingCharacters(in: .whitespaces),
              let tokens = Int(value), tokens > 0 else { return nil }
        return tokens
    }
}

nonisolated extension SplashProfile {
    /// The window in force of a preset-backed profile (spec 2026-12-29 §3.1):
    /// a `--max-context` pinned in Extra args, else the binding's step, else
    /// the preset's window. nil for a custom profile.
    var windowInForce: Int? {
        guard let stored = preset, let p = SplashPreset.find(id: stored.presetID) else { return nil }
        return stored.applyingOverrides(from: extraArgs).servedContextTokens(preset: p)
    }
}
```

In `SplashPreset`, after `static func contextLabel(_ tokens: Int) -> String { … }` (line 294-297), add:

```swift
    /// The window as steps of 100K (spec 2026-12-29 §2.1): every multiple up to
    /// the window, then the window itself when it is not one.
    var contextSteps: [Int] {
        var steps = Array(stride(from: 100_000, through: contextLength, by: 100_000))
        if steps.last != contextLength { steps.append(contextLength) }
        return steps
    }

    /// Where the recommender starts: 500K, or the window when it is shorter
    /// (owner 2026-12-29: not past 500K even when 1M is available).
    var recommendedStartTokens: Int { min(contextLength, 500_000) }

    /// Under this window ZGate advises, never refuses (spec 2026-12-29 §2.2).
    var advisoryFloorTokens: Int { 200_000 }

    /// "262K", "200K", "1M": the window label without "ctx".
    static func shortContextLabel(_ tokens: Int) -> String {
        String(contextLabel(tokens).dropLast(4))
    }
```

- [ ] **Step 4: Run, expect green.** The plan's command (nothing else changed: estimates still size the cache at the preset's window until Task 3).
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Models/SplashPreset.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): the max context is a step on the preset binding — a 100K grid, both Extra-args pins applied together, the window in force of a profile"`

---

### Task 3: The recommender's rule

**Goal:** Estimates size the KV cache for the window in force, and `pickBest` searches tiers × Engram × Vision × KV format × window in the order of spec §2.3, with every cell of spec §2.4 as a test.

**Files:**
- Modify: `ModelProxy/Services/SplashVRAMAdvisor.swift:18-21` (doc), `:106-124` (`Recommendation`), `:250-276` (`estimate`), `:347-356` (`recommend` return), `:358-478` (search, `tierFit`)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` — five new tests; existing tests updated as listed in Step 3b

**Acceptance Criteria:**
- [ ] Each of the 20 rows of Step 3a gives the quant, Engram mode, Vision, KV format, step, total and outcome named
- [ ] Qwen 3.8 on 32 GiB recommends `UD-Q3_K_XL` at 200K although `UD-Q4_K_M` fits at 100K
- [ ] The floor keeps the ladder's order: Muse on 24 GiB is text only, INT8, 300K; Qwen 3.8 on 24 GiB is the minimum at 100K
- [ ] The tier marker keeps its three cases and says what a fit cost

**Verify:** the plan's command → `SplashPresetAndVRAMTests` passed

**Steps:**

- [ ] **Step 1: Write the failing tests.** Add to `SplashPresetAndVRAMTests`:

```swift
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
```

- [ ] **Step 2: Run, expect red** (does not compile: `outcome`, `tierFitReport` unknown).

- [ ] **Step 3a: Implement.** In `SplashVRAMAdvisor.swift`:

`VRAMEstimate.contextTokens` doc (line 20): `/// The window the KV cache is sized for: the window in force (spec 2026-12-29 §3.2).`

`Recommendation` (after `let reason: String`):

```swift
    /// How the pick was reached: a ladder candidate, the floor, or nothing that fits.
    let outcome: PickOutcome
```

and in `recommend`'s return (line 353): `reason: pick.reason,` is followed by `outcome: pick.outcome,`.

`estimate` (lines 250-276): the doc's second sentence becomes "`kvBytes` being the cache at the window in force — the binding's step, else the preset's (spec 2026-12-29 §3.2). nil for an unknown quant or a format the model does not offer."; the body starts and ends:

```swift
        let tokens = binding.servedContextTokens(preset: preset)
        guard let q = preset.quantOption(id: binding.quant),
              let kvBytes = preset.kvBytes(for: kvFormat, contextTokens: tokens) else { return nil }
```
```swift
            contextTokens: tokens)
```

Replace lines 358-478 (from the doc comment of `engramCandidates` through the end of `tierFit`) by:

(Superseded in part: 8aac0af gives the scan its own helper, `fittingPlan`, and the floor calls `fit` with one Engram mode and one Vision flag — `floorPlan` goes; 481f2ea adds `ladderTiers` and `holds`.)

```swift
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
        let floor = ladderWindows(preset).min ?? preset.advisoryFloorTokens
        return preset.contextSteps.filter { $0 < floor }.reversed()
    }

    /// The first plan that fits for one quant tier over `windows` (spec
    /// 2026-12-29 §2.3): each Engram mode, Vision in the preset's order, then
    /// each KV format over the windows — the KV format gives way before the
    /// window moves. DFlash2 is on.
    private static func fit(
        preset: SplashPreset,
        quant: SplashQuantOption,
        ceilingBytes: Int64,
        windows: [Int]
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate)? {
        for mode in engramCandidates(preset) {
            for vision in preset.tierOutranksVision ? [true, false] : [true] {
                for kv in preset.kvFormats {
                    for window in windows {
                        let b = SplashPresetBinding(
                            presetID: preset.id, quant: quant.id,
                            visionEnabled: vision, dflash2Enabled: true, engramMode: mode,
                            maxContextTokens: .storedStep(window, preset: preset))
                        if let est = estimate(preset: preset, binding: b, kvFormat: kv),
                           est.totalBytes <= ceilingBytes {
                            return (b, kv, est)
                        }
                    }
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
        fit(preset: preset, quant: quant, ceilingBytes: ceilingBytes, windows: ladderWindows(preset))
            ?? fit(preset: preset, quant: quant, ceilingBytes: ceilingBytes, windows: lowWindows(preset))
    }

    private static func pickBest(
        preset: SplashPreset,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate, reason: String, outcome: PickOutcome) {
        // UD-* tiers only, best first; Q8_0 stays out because UD-Q8_K_XL /
        // UD-Q6_K_XL allocate better. 8-bit is allowed on every chip (spec 2026-12-15 §4.1).
        let orderedQuants = preset.quants
            .filter { $0.id.hasPrefix("UD-") }
            .reversed()
        let ladder = ladderWindows(preset)
        let low = lowWindows(preset)

        // One ordered list (spec §4.4; the windows per spec 2026-12-29 §2.3):
        // weight precision gives way last.
        for q in orderedQuants {
            if let plan = fit(preset: preset, quant: q, ceilingBytes: ceilingBytes, windows: ladder) {
                return (plan.binding, plan.kvFormat, plan.estimate,
                        describeChoice(preset: preset, binding: plan.binding), outcome: .list)
            }
        }
        // The smallest tier only: the window goes on down, to 100K.
        if let smallestTier = orderedQuants.last,
           let plan = fit(preset: preset, quant: smallestTier, ceilingBytes: ceilingBytes, windows: low) {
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
        func floorPlan(vision: Bool, windows: [Int]) -> (SplashPresetBinding, SplashKVFormat, VRAMEstimate)? {
            for kv in preset.kvFormats {
                for window in windows {
                    let b = SplashPresetBinding(
                        presetID: preset.id, quant: smallest,
                        visionEnabled: vision, dflash2Enabled: true, engramMode: floorEngram,
                        maxContextTokens: .storedStep(window, preset: preset))
                    if let est = estimate(preset: preset, binding: b, kvFormat: kv),
                       est.totalBytes <= ceilingBytes {
                        return (b, kv, est)
                    }
                }
            }
            return nil
        }
        for vision in [true, false] {
            if let plan = floorPlan(vision: vision, windows: ladder) ?? floorPlan(vision: vision, windows: low) {
                let reason = vision
                    ? "Compact fit for tight Unified Memory"
                    : "Vision disabled (--language-only) to fit within Unified Memory"
                return (plan.0, plan.1, plan.2, reason, outcome: .floor)
            }
        }
        // Nothing fits: the minimum goes out with the window at 100K.
        let floorBinding = SplashPresetBinding(
            presetID: preset.id, quant: smallest,
            visionEnabled: false, dflash2Enabled: true, engramMode: floorEngram,
            maxContextTokens: .storedStep(preset.contextSteps.first ?? preset.contextLength, preset: preset))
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
```

- [ ] **Step 3b: Update the existing tests the rule changes.** Same file, exact replacements (line numbers before Task 3's new tests are added):

| Line | Old | New |
|---|---|---|
| 188-195 | the 8-line comment "32 GiB: the measured 4-bit KV term…" | `        // 32 GiB: the 64 MiB tolerance on the reserve ceiling (owner` / `        // 2026-12-25) stays; since spec 2026-12-29 the window keeps a tier` / `        // whole — UD-Q4_K_XL at 300K, Vision on.` |
| 201 | `#expect(rec32.binding.quant == "UD-Q3_K_XL")` | `#expect(rec32.binding.quant == "UD-Q4_K_XL")` + new line `        #expect(rec32.binding.maxContextTokens == 300_000)` |
| 203 | `#expect(rec32.kvFormat == .q4_gs32_zpf16)` | `#expect(rec32.kvFormat == .int8)` |
| 206 | `.kvCacheBelowBest(format: .q4_gs32_zpf16, best: .bf16) })` | `.kvCacheBelowBest(format: .int8, best: .bf16) })` |
| 208 | `// 48 GiB: UD-Q6_K_XL fits whole by dropping KV to INT8 first.` | `// 48 GiB: UD-Q6_K_XL with the best KV format; the window starts at 500K.` |
| 212 | `#expect(rec48.kvFormat == .int8)` | `#expect(rec48.kvFormat == .bf16)` + new line `        #expect(rec48.binding.maxContextTokens == 500_000)` |
| 422-423 | `…the same UD-Q8_K_XL; the hint names the` / `…wired limit the plan needs (54.8 GiB is over the 48 GiB macOS wires by default).` | the same two lines with `51.5 GiB` |
| 427 | `"This plan needs 54.8 GB; raise the macOS Wired VRAM limit to 56 GB."` | `"This plan needs 51.5 GB; raise the macOS Wired VRAM limit to 53 GB."` |
| 428 | `58_844_459_104` | `55_324_459_104` |
| 438 | `// 48 GB Mac: Qwen4 fits UD-Q6_K_XL with a 2G Engram cache.` | `// 48 GB Mac: Qwen4 fits UD-Q6_K_XL with a 4G Engram cache at 500K.` |
| 442 | `.ssdCache2G` | `.ssdCache4G` |
| 443 | `42_322_837_600` | `40_950_321_248` |
| 652 | `"This plan needs 54.8 GB; raise the macOS Wired VRAM limit to 56 GB."` | `"This plan needs 51.5 GB; raise the macOS Wired VRAM limit to 53 GB."` |
| 653-656 | `// 36 GiB, Qwen 3.8: 25.9 GiB, under the 27 GiB default: nothing to say.` / `let q38 = SplashVRAMAdvisor.recommend(` / `preset: .qwen38_27B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)` / `#expect(q38.wiredLimitUpgradeHint == nil)` | `// 96 GiB, Qwen 3.8: 50.8 GiB, under the 72 GiB default: nothing to say.` / `let q38 = SplashVRAMAdvisor.recommend(` / `preset: .qwen38_27B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: nil)` / `#expect(q38.wiredLimitUpgradeHint == nil)` |
| 676 | `// 27.3 GiB fits the 28 GiB budget` | `// 27.8 GiB fits the 28 GiB budget` |
| 677 | `29_353_533_536` | `29_860_065_376` |
| 679 | `"This plan needs 27.3 GB; raise the macOS Wired VRAM limit to 29 GB."` | `"This plan needs 27.8 GB; raise the macOS Wired VRAM limit to 29 GB."` |
| 680 | `"wired-29353533536"` | `"wired-29860065376"` |
| 682-684 | `…the engine's` / `…margin leaves the plan 362,504,288 B short…` | the same three lines with `869,036,128 B` |
| 688 | `requiredBytes: 29_353_533_536, ceilingBytes: 28_991_029_248` | `requiredBytes: 29_860_065_376, ceilingBytes: 28_991_029_248` |

The test `recommendRetriesTheSixGigabyteLevelOnlyWhenNothingFits` (lines 603-644) and `floorTriesEngramOffThenVisionOffAtTheSmallestQuant` (798-834) are replaced whole:

```swift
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
```

```swift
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
```

- [ ] **Step 4: Run, expect green.** The plan's command. If a row of `recommendFollowsTheRulePerMacAndPreset` fails, the loop order is wrong — compare with spec §2.3 line by line; do not change a row's expected value.
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): the recommender gives up window before weights — start at 500K, each KV format over three windows, 200K the floor on the ladder; Vision gives way before the tier on Mistral only"`

---

### Task 4: The advisory, the message, the step options

**Goal:** A window under 200K raises one advisory that never blocks, the over-budget message names Max context, and `contextOptions` tells the sheet which steps fit and which tier the others need.

**Files:**
- Modify: `ModelProxy/Services/SplashVRAMAdvisor.swift` (`CompatibilityIssue` enum, `compatibilityIssues`, new `ContextOption`)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (two new tests after `tierMarkerSaysWhatAFitCost`)

**Acceptance Criteria:**
- [ ] A step of 100,000 raises `contextBelowAdvisory(tokens: 100000)`, first in the list, `blocksStart == false`, id `context-100000`; 200,000 and the window raise nothing of the kind
- [ ] The over-budget message ends "turn off Vision, or lower Max context."
- [ ] `contextOptions` on Qwen 3.8, `UD-Q4_K_M`, 32 GiB: `[fits, needs UD-Q3_K_XL, needs UD-Q3_K_XL]`; on `UD-Q3_K_XL`, 24 GiB: no step fits at any tier; a format chosen on purpose is the one judged

**Verify:** the plan's command → `SplashPresetAndVRAMTests` passed

**Steps:**

- [ ] **Step 1: Write the failing tests.**

```swift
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
```

- [ ] **Step 2: Run, expect red** (does not compile: `contextBelowAdvisory`, `contextOptions` unknown).

- [ ] **Step 3: Implement.** In `CompatibilityIssue` add the case after `wiredLimitBelowPlan`:

```swift
        /// The window in force is under 200K (spec 2026-12-29 §2.2). Advisory.
        case contextBelowAdvisory(tokens: Int)
```

In `id`: `case .contextBelowAdvisory(let tokens): return "context-\(tokens)"`. In `message`, the `exceedsVRAMCeiling` line ends `"… enable Engram SSD offload, turn off Vision, or lower Max context."` (was `… enable Engram SSD offload, or turn off Vision."`), and a new case:

```swift
            case .contextBelowAdvisory(let tokens):
                return "Max context is \(SplashPreset.contextLabel(tokens)): enough for the auto-mode judge (its largest packet is about 19K tokens), but Claude Code compacts at 70% of the window, so long sessions compact sooner."
```

In `compatibilityIssues`, after the version-gate block (`issues.append(.splashVersionTooOld(…)) }`):

```swift
        // Spec 2026-12-29 §2.2: advised against, never refused.
        let window = binding.servedContextTokens(preset: preset)
        if window < preset.advisoryFloorTokens {
            issues.append(.contextBelowAdvisory(tokens: window))
        }
```

Before `compatibilityIssues`' doc comment add:

(Superseded by 481f2ea: the nested `holds` and the inline ladder are the advisor's own — `holds` at `SplashVRAMAdvisor.swift:241`, `ladderTiers` at `:405`.)

```swift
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
        let formats = binding.kvCache.format.flatMap { preset.kvFormats.contains($0) ? $0 : nil }
        func holds(_ b: SplashPresetBinding) -> Bool {
            (formats.map { [$0] } ?? preset.kvFormats).contains { kv in
                estimate(preset: preset, binding: b, kvFormat: kv).map { $0.totalBytes <= room } ?? false
            }
        }
        let ladder = preset.quants.filter { $0.id.hasPrefix("UD-") }.reversed()
        return preset.contextSteps.map { tokens in
            var at = binding
            at.maxContextTokens = .storedStep(tokens, preset: preset)
            let fits = holds(at)
            return ContextOption(
                tokens: tokens, fits: fits,
                fittingQuant: fits ? nil : ladder.first { tier in
                    var other = at
                    other.quant = tier.id
                    return holds(other)
                }?.id)
        }
    }

```

- [ ] **Step 4: Run, expect green.** The plan's command.
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): a window under 200K raises an advisory, the over-budget message names Max context, and each step of the grid knows the tier it needs"`

---

### Task 5: The spawn passes the window in force

**Goal:** `launchContext` passes the binding's step as `--max-context`; a pin in Extra args wins and appears once.

**Files:**
- Modify: `ModelProxy/Services/SplashManager.swift:475-482`
- Test: `ModelProxyTests/SplashManagerTests.swift` (after line 633)

**Acceptance Criteria:**
- [ ] A binding with step 200,000 emits `--max-context 200000`; no step emits the window (lines 617-633 untouched and green)
- [ ] `--max-context 131072` in Extra args is emitted once and wins over the step

**Verify:** the plan's command → `SplashManagerTests` passed

**Steps:**

- [ ] **Step 1: Write the failing test.** After line 633 (`#expect(try value(pinned, "--max-context") == "262144")`) add:

```swift
        // A step saved on the binding (spec 2026-12-29 §3.3) is the window that goes.
        var stepped = try #require(SplashProfile.fromPreset(
            SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", maxContextTokens: 200_000)))
        stepped.modelDir = "/tmp/any.gguf"
        let step = try await spawn(stepped, ceiling: 20 * gib)
        #expect(try value(step, "--max-context") == "200000")
        // A window pinned in extraArgs wins over the step and is not duplicated.
        stepped.extraArgs = ["--max-context", "131072"]
        let pinnedWindow = try await spawn(stepped, ceiling: 20 * gib)
        #expect(pinnedWindow.filter { $0.hasPrefix("--max-context") }.count == 1)
        #expect(try value(pinnedWindow, "--max-context") == "131072")
```

- [ ] **Step 2: Run, expect red:** `xcodebuild test … -only-testing:ZGateTests/SplashManagerTests` → `launchPassesPresetKVFormatAndContext` fails on `"200000"` (the spawn still passes 262144).

- [ ] **Step 3: Implement.** `launchContext` (lines 468-482): the doc's first sentence becomes "Spec 2026-12-15 §4.2 and 2026-12-29 §3.3: a preset-backed profile serves its window in force and KV format — a `--max-context` or `--kv-format` pinned in `extraArgs` wins at the engine, so both are applied."; the body:

(As shipped by 803da16 the first sentence is the one quoted; what it would have dropped stays on as the second — the KV format is the binding's choice, else the best that fits the ceiling that judges this binding, owner 2026-12-16.)

```swift
    private func launchContext(_ profile: SplashProfile) -> (kvFormat: SplashKVFormat?, maxContext: Int?) {
        guard let stored = profile.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return (nil, nil) }
        let binding = stored.applyingOverrides(from: profile.extraArgs)
        return (SplashVRAMAdvisor.resolveKVFormat(
                    preset: preset, binding: binding, ceilingBytes: launchCeilingBytes(preset, binding)),
                binding.servedContextTokens(preset: preset))
    }
```

`kvContextFlags` (`SplashSettings.swift:134`) is untouched: it skips a flag Extra args already carry.

- [ ] **Step 4: Run, expect green.** The plan's command.
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Services/SplashManager.swift ModelProxyTests/SplashManagerTests.swift && git commit -m "feat(splash): the spawn passes the profile's window in force as --max-context; both Extra-args pins are applied"`

---

### Task 6: Claude Code's window, the popover's window, the tab's verdict

**Goal:** Every reader of the window uses `windowInForce`; the tab and the sheet judge the binding with both pins.

**Files:**
- Modify: `ModelProxy/Services/ClaudeSetupModel.swift:31-32`, `ModelProxy/Views/StatusPopoverModels.swift:282-284`, `ModelProxy/Views/SplashTabView.swift:397` and `:442`
- Test: `ModelProxyTests/ClaudeSetupRecommendationTests.swift` (after line 164), `ModelProxyTests/SplashPresetAndVRAMTests.swift` (one new test)

**Acceptance Criteria:**
- [ ] `ClaudeSetupModel.Context.from(config:)` gives 200,000 for a profile whose step is 200,000 and 100,000 when Extra args pin `--max-context 100000`
- [ ] `LocalModelMenu.loadedWindow` gives the step when the engine lists nothing, and the engine's figure when it lists one
- [ ] The tab's issues and Start verdict judge a binding with both pins

**Verify:** the plan's command → `ClaudeSetupRecommendationTests`, `LocalModelMenuTests`, `SplashPresetAndVRAMTests` passed

**Steps:**

- [ ] **Step 1: Write the failing tests.** In `ClaudeSetupRecommendationTests.contextTakesThePresetWindowFromTheActiveProfile`, after line 164 (`#expect(length() == 1_000_000)`) add:

```swift

        // The window in force (spec 2026-12-29 §3.1): the step saved on the
        // binding; a `--max-context` pinned in Extra args replaces it.
        let stepped = SplashProfile(name: "stepped", model: "local/qwen3.8-27b",
                                    preset: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL",
                                                                maxContextTokens: 200_000))
        config.splash = SplashSettings(activeProfileID: stepped.id, profiles: [stepped])
        #expect(length() == 200_000)

        config.splash?.profiles[0].extraArgs = ["--max-context", "100000"]
        #expect(length() == 100_000)
```

In `SplashPresetAndVRAMTests`, after `menuLabelDerivesFromThePresetWindow`:

```swift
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
```

- [ ] **Step 2: Run, expect red:** both new parts fail (262,144 where 200,000 is expected).

- [ ] **Step 3: Implement.**

`ClaudeSetupModel.swift` lines 31-32 → `splashPresetContextLength: config.splash?.activeProfile?.windowInForce)`.

`StatusPopoverModels.swift` lines 282-284 → body `profile.windowInForce`; its doc, if any, says "the window in force".

`SplashTabView.swift` 397 and 442: `stored.applyingKVOverride(from: active.extraArgs)` → `stored.applyingOverrides(from: active.extraArgs)`; `stored.applyingKVOverride(from: profile.extraArgs)` → `stored.applyingOverrides(from: profile.extraArgs)`. The comment at 396 becomes `// A --kv-format or --max-context pinned in extra args wins at the engine; judge that binding.`

- [ ] **Step 4: Run, expect green.** The plan's command.
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Services/ClaudeSetupModel.swift ModelProxy/Views/StatusPopoverModels.swift ModelProxy/Views/SplashTabView.swift ModelProxyTests/ClaudeSetupRecommendationTests.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): Claude Code's window, the popover's window and the tab's verdict follow the profile's window in force"`

---

### Task 7: The sheet's Max context menu

**Goal:** A Max context menu under the KV cache picker — one row per step, ★ on the recommended one, a row the plan cannot hold disabled and naming the tier that would — the step saved with the profile, taken from the recommendation for a new profile.

**Files:**
- Modify: `ModelProxy/Views/SplashPresetSheet.swift:17-27` (state), `:48-76` (init), `:84-96` (judged binding), `:215` (recommended line), `:228-236` (Use Recommended), `:196-201` (family picker), `:250-253` (tier marker), `:313-320` (KV picker, new menu), `:338` (issue list), `:505-524` (`kvOptions`, `judgedBinding`, new helpers)
- Test: `ModelProxyTests/SplashPresetSheetTests.swift` (two new tests before the suite's closing brace)

**Acceptance Criteria:**
- [ ] Rows for Qwen 3.8, `UD-Q4_K_M`, 36 GiB, recommended step selected: `["100K ctx", "✓ 200K ctx ★", "262K ctx"]`; with `UD-Q8_K_XL`, 100K selected: `["✓ 100K ctx — needs UD-Q5_K_XL", "200K ctx — needs UD-Q4_K_XL", "262K ctx — needs UD-Q4_K_M"]`
- [ ] The recommended step is unfit for the tier picked → its row carries no ★
- [ ] `judgedBinding` carries the step and both pins; KV rows show each format's size at the window in force
- [ ] The app target builds with the menu in place

**Verify:** the plan's command → `SplashPresetSheetTests` passed (the build proves the view)

**Steps:**

- [ ] **Step 1: Write the failing tests.**

```swift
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
```

- [ ] **Step 2: Run, expect red** (does not compile: `contextRows`, `contextSuffix` unknown).

- [ ] **Step 3: Implement.** In `SplashPresetSheet.swift`:

State (after `@State private var kvCache: SplashKVChoice`, line 22): `@State private var maxContextTokens: Int`.

Init: after `_kvCache = State(initialValue: binding.kvCache)` (line 55) add `_maxContextTokens = State(initialValue: binding.maxContextTokens ?? preset.contextLength)`; after `_kvCache = State(initialValue: rec.binding.kvCache)` (line 72) add `_maxContextTokens = State(initialValue: rec.binding.maxContextTokens ?? preset.contextLength)`.

`currentBinding` (line 94): `kvCache: kvCache),` becomes `kvCache: kvCache, maxContextTokens: .storedStep(maxContextTokens, preset: currentPreset)),`.

(Since a84a4b8 this base binding is the sheet's `pickerBinding`, and `currentBinding` is `judgedBinding(base: pickerBinding, extraArgs:)`.)

Family picker (after `kvCache = rec.kvCache`, line 200): `maxContextTokens = rec.binding.maxContextTokens ?? p.contextLength`.

Recommended line (215): `Text("Recommended for this Mac: \(recommendation.binding.quant)\(Self.contextSuffix(preset: currentPreset, binding: recommendation.binding))")`.

"Use Recommended" (after `kvCache = rec.kvCache`, line 234): `maxContextTokens = rec.maxContextTokens ?? currentPreset.contextLength`.

Tier marker (250-253):

```swift
                    let fit = SplashVRAMAdvisor.tierFitReport(
                        preset: currentPreset, quant: q.id,
                        physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
                    Text("\(q.label) (\(sizeStr)) — \(fit.label())\(star)").tag(q.id)
```

KV picker (314): `Self.kvOptions(preset: currentPreset, resolved: autoKVFormat, contextTokens: currentBinding.servedContextTokens(preset: currentPreset))`. After the KV caption (line 320) add:

```swift
            LabeledContent("Max context") {
                Menu {
                    ForEach(contextRows) { row in
                        Button(row.label) { maxContextTokens = row.tokens }
                            .disabled(!row.fits)
                    }
                } label: {
                    Text(pinnedContextTokens.map { "\(SplashPreset.contextLabel($0)) (Extra args)" }
                         ?? SplashPreset.contextLabel(maxContextTokens))
                }
                .fixedSize()
                .disabled(pinnedContextTokens != nil)
            }
            Text("The largest window Splash sizes the KV cache for; Claude Code compacts at 70% of it. A smaller step lets a larger quant fit. A --max-context in Extra args wins over this menu.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let advisory = issues.first(where: Self.isWindowAdvisory) {
                Text(advisory.message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
```

Issue list (338): `ForEach(issues)` → `ForEach(issues.filter { !Self.isWindowAdvisory($0) })`.

Computed properties (after `matchesRecommendation`):

```swift
    /// The window pinned under Extra args, when there is one: the menu then
    /// shows it and does not move.
    private var pinnedContextTokens: Int? {
        SplashPresetBinding.contextOverride(in: SplashProfile.parseExtraArgs(extraArgsRaw))
    }

    private var contextRows: [ContextRow] {
        Self.contextRows(
            preset: currentPreset, binding: currentBinding,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
            selected: maxContextTokens, recommended: recommendation.binding)
    }
```

Static helpers — `kvOptions` gains a third parameter and sizes at the window:

```swift
    nonisolated static func kvOptions(
        preset: SplashPreset, resolved: SplashKVFormat, contextTokens: Int? = nil
    ) -> [KVOption] {
        let window = contextTokens ?? preset.contextLength
        var rows = [KVOption(choice: .auto, label: "Auto (resolves to \(resolved.label))")]
        for format in preset.kvFormats {
            let size = String(format: "%.1f GB", Double(preset.kvBytes(for: format, contextTokens: window) ?? 0) / Double(SplashVRAMAdvisor.gib))
            let star = (format == resolved) ? " ★" : ""
            rows.append(KVOption(
                choice: SplashKVChoice(format),
                label: "\(format.label) · \(size) at \(SplashPreset.contextLabel(window))\(star)"))
        }
        return rows
    }
```

`judgedBinding`'s body: `return base.applyingOverrides(from: extraArgs)`; its doc: "The binding the sheet judges: the one on screen, with a `--kv-format` or a `--max-context` pinned in Extra args applied, since the engine serves those whatever the pickers say." New:

```swift
    nonisolated static func isWindowAdvisory(_ issue: SplashVRAMAdvisor.CompatibilityIssue) -> Bool {
        if case .contextBelowAdvisory = issue { return true }
        return false
    }

    /// One row of the Max context menu (spec 2026-12-29 §3.5).
    nonisolated struct ContextRow: Equatable, Identifiable, Sendable {
        let tokens: Int
        let fits: Bool
        let label: String
        var id: Int { tokens }
    }

    /// Rows of the Max context menu: a step that fits is plain, the recommended
    /// one carries the ★, the selected one the ✓; a step the plan cannot hold
    /// names the tier that would hold it.
    nonisolated static func contextRows(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int,
        selected: Int,
        recommended: SplashPresetBinding
    ) -> [ContextRow] {
        let star = recommended.servedContextTokens(preset: preset)
        return SplashVRAMAdvisor.contextOptions(
            preset: preset, binding: binding, physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
            .map { option in
                let name = SplashPreset.contextLabel(option.tokens)
                let text: String
                if option.fits {
                    text = name + (option.tokens == star ? " ★" : "")
                } else {
                    text = "\(name) — \(option.fittingQuant.map { "needs \($0)" } ?? "no tier fits")"
                }
                return ContextRow(
                    tokens: option.tokens, fits: option.fits,
                    label: (option.tokens == selected ? "✓ " : "") + text)
            }
    }

    /// " at 200K ctx" when a recommendation's window is under the preset's; else "".
    nonisolated static func contextSuffix(preset: SplashPreset, binding: SplashPresetBinding) -> String {
        let window = binding.servedContextTokens(preset: preset)
        return window == preset.contextLength ? "" : " at \(SplashPreset.contextLabel(window))"
    }
```

`commitSave` (472-485) needs no change: it saves `currentBinding`, which carries the step.

(Superseded by a84a4b8, the final review's minor 8: the save writes `savedBinding(onScreen: pickerBinding, extraArgs:)` — the binding the sheet judges, with the step of the pickers. A `--max-context` pinned in Extra args is judged and served, never stored, so it does not outlive its removal; `SplashPresetSheetTests.swift` pins it.)

- [ ] **Step 4: Run, expect green.** The plan's command; the app target must build.
- [ ] **Step 5: Commit** (on the owner's word): `git add ModelProxy/Views/SplashPresetSheet.swift ModelProxyTests/SplashPresetSheetTests.swift && git commit -m "feat(splash): a Max context menu in the preset sheet — every step of the grid, the recommended one marked, a step the plan cannot hold disabled with the tier it needs"`

---

### Task 8: Documents

**Goal:** The five documents say what shipped.

**Files:**
- Modify: `CHANGELOG.md` (after line 6), `README.md` (lines 388-390 and after 404), `docs/05-features/2026-12-15-splash-kv-cache-context.md`, `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`, `docs/00-AI-CONTEXT.md` (after line 151)

**Acceptance Criteria:**
- [ ] `CHANGELOG.md` has an `## Unreleased` section dated 2026-12-29 with both changes
- [ ] README's preset list names Mistral 5 Nano, and a paragraph explains Max context
- [ ] Both feature documents carry the new rows and a change-history line; `00-AI-CONTEXT.md` points at the spec

**Verify:** `grep -n "Max context" CHANGELOG.md README.md docs/05-features/2026-12-15-splash-kv-cache-context.md | wc -l` → at least 4

**Steps:**

- [ ] **Step 1: `CHANGELOG.md`.** After the line `2.6, CFBundleVersion 4).` add:

```markdown
## Unreleased

### 2026-12-29 — the max context is a 100K step, and Mistral 5 Nano joins the presets

- **Max context is a choice.** Every preset's window is now a ladder of 100K
  steps, from 100K to the model's window, and the preset sheet has a
  **Max context** menu. A smaller step lets a larger quant fit: the recommendation
  starts at 500K (or the model's window) and gives up window before weights —
  a 32 GB Mac now gets Qwen 3.8 27B as `UD-Q3_K_XL` at 200K with 8 GB left for
  macOS, where it had 6 GB. A step the chosen quant cannot hold is disabled and
  names the quant that would; under 200K ZGate advises. Profiles saved before
  keep their window until "Use Recommended" is clicked.
- **Mistral 5 Nano 95B A7B** (`unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF`):
  six Unsloth Dynamic tiers, `UD-IQ2_XXS` to `UD-Q8_K_XL`; text and images;
  requires Splash `>= 1.9.3` (the `-m1` fork has no release for it yet). On
  36–64 GB Macs the recommendation runs it text only, as upstream's own table
  does. Its memory figures are derived and wait for a calibration.
```

- [ ] **Step 2: `README.md`.** Line 390 `requires Splash `>= 1.9.1`; eight-tier ladder `UD-Q2_K_XL` → BF16,` is followed by the paragraph's end; in the list that begins line 388, after the Muse Glimmer item's closing parenthesis, add ` and **Mistral 5 Nano 95B A7B** (1M ctx, text and images, requires Splash `>= 1.9.3`; six-tier ladder `UD-IQ2_XXS` → `UD-Q8_K_XL`)`. After the paragraph that ends with the context-window sentence (line 404 and its continuation), add:

```markdown
The window is a ladder of 100K steps (**Max context** in the preset sheet, from
100K to the model's window). The recommendation starts at 500K (or the model's
window) and gives up window before weights, so a 32 GB Mac runs Qwen 3.8 27B
as `UD-Q3_K_XL` at 200K; a step the chosen quant cannot hold is disabled and
says which quant it needs, and under 200K ZGate advises (Claude Code compacts
at 70% of the window).
```

- [ ] **Step 3: `docs/05-features/2026-12-15-splash-kv-cache-context.md`.** In the Expected Behavior table add two rows before `| Custom profiles`:

```markdown
| Max context as a step | Preset sheet → Max context; spawn; Claude Code settings writer | The window is a step of 100K saved on the binding (`maxContextTokens`, nil = the preset's window): `--max-context` passes it, every estimate sizes the KV cache for it, Claude Code's window follows it. A step the plan cannot hold is disabled and names the tier that would hold it; under 200K the advisory `contextBelowAdvisory` says so and never blocks Start |
| Recommender order with the window | Memory short | Start at min(window, 500K). Per `UD-*` tier, largest first, first fit: each Engram mode, Vision (on, then off on Mistral 5 Nano only), then each KV format over the start, the step below and the step two below, never under 200K; at the smallest tier 200K then 100K; then the floor (smallest tier, Engram off, Vision on then off) in the same order; then the 6 GB level. Weights give way last. Spec: `docs/specs/2026-12-29-preset-context-steps-design.md` |
```

In Change History add: `| 2026-12-29 | The window is a 100K step on the binding; the recommender gives up window before weights (start at 500K, or the model's window when it is lower); Mistral 5 Nano added with INT8-only KV (its figures are derived). Spec `docs/specs/2026-12-29-preset-context-steps-design.md` |`

- [ ] **Step 4: `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`.** In the `Built-in presets` row, after the Muse Glimmer item, add `and **Mistral 5 Nano 95B A7B** (`unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF` + `mmproj-BF16.gguf` + `tlwu/NemoChonk-Nano-95B-A7B-DFlash2`, 1M ctx, Splash `>= 1.9.3`, six `UD-` tiers with two sharded)`. In Change History add: `| 2026-12-29 | Mistral 5 Nano 95B A7B preset: six-tier Unsloth ladder `UD-IQ2_XXS` → `UD-Q8_K_XL`, tlwu's DFlash 2 draft, native FP8 KV (INT8 only); Vision gives way before the tier on this model only. See `2026-12-29-preset-context-steps-design.md` |`

- [ ] **Step 5: `docs/00-AI-CONTEXT.md`.** After the line ending `format, context window and 8-bit recommendations: `docs/05-features/2026-12-15-splash-kv-cache-context.md`.` add:

```markdown
Since 2026-12-29 the window is a 100K step saved on `SplashPresetBinding`
(`maxContextTokens`, nil = the preset's window; a `--max-context` in Extra args
wins). The spawn reads it as `servedContextTokens(preset:)` on the binding
with both pins applied (`launchContext`); Claude Code's window and the
popover read `SplashProfile.windowInForce`, the same value.
`SplashVRAMAdvisor` gives up window before weights (start at 500K, or the
model's window; per tier, each KV format over three windows; 200K the floor
on the ladder). A fourth family after Qwen 3.8 27B, Qwen 4 35B-A3B and Muse
Glimmer 1.5 30B, **Mistral 5 Nano 95B A7B** (`local/mistral-5-nano`,
Splash `>= 1.9.3`), runs text only under 96 GB and has `tierOutranksVision`.
Spec: `docs/specs/2026-12-29-preset-context-steps-design.md`; feature notes:
`docs/05-features/2026-12-15-splash-kv-cache-context.md`.
```

- [ ] **Step 6: Verify** with the command above.
- [ ] **Step 7: Commit** (on the owner's word): `git add CHANGELOG.md README.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/00-AI-CONTEXT.md && git commit -m "docs: the max context as a 100K step and Mistral 5 Nano in the feature notes, README, changelog and AI context"`

---

### Task 9: Whole verification

**Goal:** Every suite the plan touches is green in one run, and the branch holds only the plan's files.

**Files:**
- Inspect: `git status --short`, `git diff --stat a5e0b48`

**Acceptance Criteria:**
- [ ] The plan's command prints `passed` for the seven suites and no `error:`
- [ ] `git diff --stat a5e0b48` lists only: `SplashPreset.swift`, `SplashVRAMAdvisor.swift`, `SplashManager.swift`, `ClaudeSetupModel.swift`, `StatusPopoverModels.swift`, `SplashTabView.swift`, `SplashPresetSheet.swift`, the four test files, the five documents, the spec and this plan (with its `.tasks.json`)

**Verify:** the plan's command, then `git status --short && git diff --stat a5e0b48 | tail -20`

**Steps:**

- [ ] **Step 1:** Run the plan's command once. A red suite: run it alone (`-only-testing:ZGateTests/<Suite>`); alone-green is the known flake of the whole target — record it, change nothing.
- [ ] **Step 2:** `git status --short && git diff --stat a5e0b48 | tail -20`; anything else on the branch is named in the report.
- [ ] **Step 3:** Report to the owner: suites and counts, the files on the branch, what is uncommitted, and the one check no test makes — open Settings → Splash → a preset on his Mac and look at the Max context menu (rows, ★, a disabled row's tier, the orange line under 200K).
