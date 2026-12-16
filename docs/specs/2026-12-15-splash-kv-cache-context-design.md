# ZGate — Splash KV Cache Fidelity, Per-Model Context & 8-Bit Recommendations — Design

- **Date:** 2026-12-15
- **Status:** approved — direction in chat and written spec accepted by the owner on 2026-12-15 (§9 settled: Vision stays on, the weight tier gives way first)
- **Canonical:** this file, in the `zgate` repo
- **Context docs:**
  - `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md` (presets, VRAM advisor — partly superseded here)
  - `docs/specs/2026-11-16-splash-lifecycle-design.md` (§2 "INT8 KV cache is the default and preferred" — superseded here)
  - `docs/specs/2026-11-23-claude-settings-configurator-design.md` (Claude Code settings writer)

---

## 1. Context & Problem

Three owner requests on the Splash tab, all on the preset flow shipped in 2.13:

1. **8-bit gate is obsolete.** The owner runs `UD-Q8_K_XL` on an M2 Max with Splash `1.8.2-m1`; 8-bit quants work. ZGate still caps automatic recommendations at 6-bit on M1/M2 and warns on 8-bit.
2. **KV cache fidelity.** Splash stores the KV cache as INT8 by default. ZGate never passes the flag, and budgets a flat 6 GiB for KV whatever the model, context or format. The owner wants BF16 by default, the real KV size in the memory math, and a smaller KV format allowed on low-memory Macs only with the user's awareness.
3. **Context per model.** The presets carry 262,144 (Qwen 3.8 27B) and about 1M (Qwen 4 35B-A3B), but nothing acts on those values.

## 2. Grounding Facts

Verified on this machine (M2 Max, 96 GiB, `iogpu.wired_limit_mb = 81920`, Splash `1.8.2-m1`) unless marked.

| Fact | Source |
|---|---|
| `--kv-format {int8,bf16,nvfp4}`, default `int8`; "bf16 uses about twice the memory; nvfp4, for Qwen4-35B-A3B alone, stores the 4-bit KV the model was trained with, in about 0.58 times int8's memory" | `splash-m1 serve --help` |
| `--max-context TOKENS`: K = 1024 tokens, M = 1,000,000 tokens, at most 1048576; default "auto, the native window when memory holds it"; past the native window YaRN "changes answers at every length" | `splash-m1 serve --help` |
| Qwen 3.8 27B: 64 layers, 16 with a KV cache (hybrid linear attention), 4 KV heads, K = V = 256 → 32,768 KV values per token; native window 262,144; 1M only through YaRN | GGUF header, `config.json`, model card |
| Qwen 4 35B-A3B: 40 layers, 10 with a KV cache, 2 KV heads, K = V = 256 → 10,240 KV values per token; native window 1,048,576 | GGUF header, `config.json`, model card |
| Recommender: `allowEightBit = (chip == .officialM3Plus)` filters the tier list; `.forkEightBitWarning` is emitted on M1/M2 | `ModelProxy/Services/SplashVRAMAdvisor.swift:159-163, 262-266` |
| Memory model: `backbone + engramRAM + vision + dflash2 + kvHeadroom`, with `kvHeadroom` a flat 6 GiB (3 GiB in the tight passes) | `SplashVRAMAdvisor.swift:9-10, 20-22` |
| `serveArguments` passes no `--kv-format` and no `--max-context`; only `--language-only`, `--ple-memory` and `--port` are de-duplicated against `extraArgs` | `ModelProxy/Models/SplashSettings.swift:77-122` |
| `contextLength` is read at exactly one site, a menu label whose non-1M branch is the literal "262K ctx" | `ModelProxy/Views/SplashTabView.swift:512` |
| The Claude Code settings writer takes the local window from the live `/v1/models` `context_length`, else `defaultContextWindow` (1,000,000) — so with Splash down it writes a 1M window for Qwen 3.8 | `ModelProxy/Services/ClaudeSetup.swift:97-125` |

KV sizes measured from Splash's `/status` in the benchmark arms (§4.7, 2026-12-16): the KV page plus the block-index page per 32 tokens, which every Qwen 4 format carries and Qwen 3.8 does not. They supersede the figures derived earlier from the GGUF geometry and from Splash's `docs/server.md` (INT8 11,040 and NVFP4 6,400 bytes per token):

| Model | Context | INT8 | BF16 | NVFP4 |
|---|---|---|---|---|
| Qwen 3.8 27B | 262,144 | 8.1 GiB | 16 GiB | not supported |
| Qwen 4 35B-A3B | 1,000,000 | 10.9 GiB | 20.3 GiB | 6.6 GiB |

## 3. Decisions (owner, 2026-12-15)

| # | Decision |
|---|---|
| D1 | Default KV format per model: **BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B** (its trained format). |
| D2 | When memory is short, **weight precision gives way last**: the KV format drops (to INT8) before the weight tier, with a visible notice. |

Related and specified elsewhere: the MLX-vs-GGUF and Flash Next benchmark (throwaway, results under `/Volumes/ssd/ai/bench/`), and the auto-mode review emulation (`docs/specs/2026-12-15-auto-mode-review-emulation-design.md`).

## 4. Design

### 4.1 Eight-Bit Quants (item 1)

- `pickBest`: delete `allowEightBit` and the `isEightBit` clause of the tier filter (`SplashVRAMAdvisor.swift:159-163`). The `UD-` prefix filter stays, so `Q8_0` is never auto-picked over `UD-Q8_K_XL`.
- Delete `CompatibilityIssue.forkEightBitWarning`, its text and its emission (`:33, :57-58, :262-266`); delete the "capped at 6-bit for M1/M2 fork compatibility" reason (`:228-230`); fix the comments at `:32, :115, :160-161`.
- Delete `SplashQuantOption.isEightBit` and its 14 constructor arguments (`SplashPreset.swift:139`): it has no reader left.
- Preset summaries lose the fork wording and the hard-coded RAM tiers (the fit is now computed per Mac, §4.4). New texts for the four 8-bit rows: "Uniform 8-bit, all tensors", "Maximum-precision dynamic 8-bit", and for Qwen 4 the same with "+ Q8_0 Engram". "Top fork-safe tier" becomes "near-lossless coding and agentic quality".
- Result on the owner's Mac: both presets recommend `UD-Q8_K_XL` with the full Engram table.

### 4.2 KV Cache Setting (item 2)

- New `SplashPreset.kvFormats: [SplashKVFormat]` in fidelity order and `kvBytesPerToken: [SplashKVFormat: Double]`:
  - Qwen 3.8 27B: `[.bf16, .int8]`, 65,536 / 33,280 bytes.
  - Qwen 4 35B-A3B: `[.nvfp4, .bf16, .int8]`, 7,040 / 21,760 / 11,680 bytes.
- New binding field `SplashPresetBinding.kvCache: SplashKVChoice` with `case auto, bf16, int8, nvfp4`. `auto` decodes when the key is absent, so the owner's stored bindings (five keys) keep decoding and get the new default. `roundTripIsLossless` covers it.
- `serveArguments` and `launchArguments` gain an optional `kvFormat: SplashKVFormat?` and `maxContext: Int?`. When non-nil they emit `--kv-format <f>` and `--max-context <n>` after the `--ple-memory` block and before the storage flags, each de-duplicated against `extraArgs` in both the `--flag X` and `--flag=X` forms (the `--ple-memory` pattern, `SplashSettings.swift:108-113`). With both nil the output is byte-identical to today, so plain profiles are unchanged (`ConfigMigrationTests.swift:353-362`).
- `SplashManager.beginStart` passes `preset.kvFormats`-resolved format and `preset.contextLength`. Custom profiles (`preset == nil`) get neither flag: their geometry is unknown, so their fit cannot be judged. The Splash tab shows one line for them: "KV cache: engine default (INT8) — add `--kv-format bf16` to extra arguments to change it".

### 4.3 Memory Model (item 2)

- `estimate(preset:binding:kvFormat:)` replaces the two headroom constants. `kvBytes = ceil(bytesPerToken × contextLength)`; `VRAMEstimate` gains `kvFormat`, `kvBytes` and `contextTokens`, and the breakdown line prints "KV cache BF16 16.0 GB at 262K ctx".
- `SplashVRAMAdvisor.resolveKVFormat(preset:binding:…)` turns `auto` into a format: the first entry of `kvFormats` whose estimate fits the ceiling, holding the user's quant and Engram mode; if none fits, the fewest-bytes format and the existing `.exceedsVRAMCeiling` advisory (ruled 2026-12-16; the floor of §4.4 and the spawn follow this one rule). *Dated 2026-12-16 (§4.8): "the ceiling" is the first level of the reserve ladder at which the binding's plan fits — 8 GB left, then 6 GB with the §4.5 tight-memory notice.*
- The sheet's fit test and the `.exceedsVRAMCeiling` check use the same computed estimate (today they disagree: 6 GiB vs 3 GiB).
- The wired-limit hint also fires when the recommended wired limit would let a better KV format fit. *Superseded 2026-12-16 (§4.8): with no wired limit set the hint fires when a plan that fits needs more than the 75% of memory ZGate models as macOS's default, and names the limit to set.*

### 4.4 Recommender Order (item 2, decision D2)

One ordered candidate list replaces Pass 1 / Pass 2 / headroom constants:

```
for quant in best … worst:                         // weight precision: gives way last
  for engram in [.auto, .ssdCache8G, .ssdCache4G, .ssdCache2G]:   // speed only: gives way first
    for kv in preset.kvFormats:                    // fidelity: gives way second, with notice
      Vision on, DFlash2 on → first estimate that fits the ceiling wins
Floor (as today): smallest quant, Engram off, then Vision off, best KV format that fits,
returned even when it does not fit (with the window asked for explicitly, Splash 1.8.2-m1 then refuses to start; corrected 2026-12-16, §4.6).
```

*Dated 2026-12-16 (§4.8): "the ceiling" of the list and the floor above is memory − 8 GB when no wired limit is set, and a pick that fits nowhere is retried at 6 GB.*

Worked on a 48 GiB Mac (36 GiB ceiling), Qwen 3.8 27B: Q8 and Q6 do not fit at any KV format; **Q5 + INT8 + Vision + DFlash2 fits** and is recommended, with the notice of §4.5. *Superseded 2026-12-16: at 40 GiB (48 − 8) Q6 + INT8 + Vision + DFlash2 fits and is recommended.* On the owner's Mac nothing changes except the KV format: Qwen 3.8 Q8 + BF16 ≈ 51 GiB, Qwen 4 Q8 + full Engram + NVFP4 ≈ 66 GiB.

### 4.5 Notice (item 2, awareness)

- New non-blocking `CompatibilityIssue.kvCacheBelowBest(format:best:)`: "KV cache runs at INT8 instead of BF16 — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores BF16." It is emitted whenever the resolved format is not `kvFormats[0]`, whether the advisor chose it or the user did.
- It renders through the existing issue rows in the preset sheet (`SplashPresetSheet.swift:295-303`) and the Splash tab (`SplashTabView.swift:538-546`); no new view.
- The preset sheet gets a "KV cache" picker (Auto / BF16 / INT8 / NVFP4 for Qwen 4). Each option shows its size at the model's native context ("BF16 · 16.0 GB at 262K"); the option Auto resolves to carries the ★.
- The quant picker shows a per-tier fit marker computed by the advisor ("Fits" / "Fits with INT8 KV" / "Does not fit") in place of the RAM tiers removed from the summaries. *Since 2026-12-16 (§4.8) a tier is judged at the first reserve level at which its plan fits.*

### 4.6 Context (item 3)

- `SplashPreset.contextLength` becomes the window ZGate serves and writes: 262,144 for Qwen 3.8 27B; **1,000,000** for Qwen 4 35B-A3B (was 1,048,576). 1,000,000 is what Splash's `1M` means and what Claude Code assumes for a `[1m]` id; the 48,576-token difference sits below the compaction threshold. Both are at or below the native window, so YaRN never turns on.
- `serveArguments` passes `--max-context <contextLength>` (§4.2). If Splash's own budget cannot hold it, the engine refuses to start: with an explicit `--max-context`, Splash 1.8.2-m1 exits with `--max-context 262144 exceeds the 69681 tokens the model and --max-memory allow; omit it or pass at most 69681` (Qwen 3.8 BF16 under a `--max-memory` of the fixed runtime plus a quarter of the KV; verified 2026-12-16). It serves a smaller window only when `--max-context` is omitted. An earlier draft of this line promised a served smaller window. The advisor's fit judgment is what keeps a start alive, and its ceilings sit above the engine's hard budget (its recommended working set less max(1 GiB, 2%), measured the same day) by that margin: a follow-up this plan does not close.
- The Claude Code settings writer gains one fallback rung: live Splash `context_length` > **active preset's `contextLength`** > `defaultContextWindow`. With Splash down, Qwen 3.8 is now written as a 262,144 window instead of 1M.
- Menu label: "262K ctx" / "1M ctx" derived from `contextLength` (K = 1024, M = 1,000,000) instead of the literal.

### 4.7 Calibration Against the Engine

The bytes-per-token constants are derived from GGUF geometry. The overnight benchmark reads `/status` for `UD-Q8_K_XL` at INT8, BF16 and NVFP4 with `--max-context` pinned. Its first task is to compare measured KV bytes with the table in §2 and replace any constant that differs by more than 5 percent, in the catalog and in this spec. `qwen4exp.attention.compress_ratios = 4` could lower the Qwen 4 figures; the measurement decides.

### 4.8 Model Budget Without a Wired Limit (owner, 2026-12-16)

1. No wired limit set (`iogpu.wired_limit_mb` = 0): the model budget is memory − 8 GB (until 2026-12-16: 75% of memory). 28 GB on a 36 GB Mac, so Qwen 4 at 1M context keeps Vision.
2. If nothing fits with 8 GB left, the pick is retried with 6 GB left and the later level is kept only when its pick fits, with the non-blocking notice `tightMemoryReserve`: "6 GB left for macOS: close most other applications while the model runs." A plan that fits with 8 GB left — a list fit or the floor — is never pushed. 6 GB is the lowest level: there is no 4 GB level.
3. A wired limit set by the owner stays the budget, exactly as before: no band above it.
4. The wired-limit hint stays, on a new condition: no limit set, a plan that fits, and an estimate over the 75% of memory ZGate models as macOS's default wiring. "This plan needs X GB; raise the macOS Wired VRAM limit to N GB.", N the need rounded up to whole GB. It is an advisory of the binding on screen (`wiredLimitBelowPlan`, non-blocking): the Splash tab and the preset sheet both show it, for the recommended plan and for one the owner chose alike; the sheet does not repeat it beside the recommended plan when the binding on screen already carries it. The 75% figure is not printed: it is ZGate's model of macOS's default wiring (unverified above 36 GB; owner follow-up).
5. One level judges a binding everywhere — the sheet, the tab, the tier markers and the spawn: the first level at which its plan fits. A binding that fits nowhere keeps the `.exceedsVRAMCeiling` advisory at level 0's ceiling.
6. *Dated 2026-12-16; it supersedes "exactly as before" in item 3 and "N the need rounded up to whole GB" in item 4.* Splash keeps a margin for itself — its budget is the working set less max(1 GiB, 2%); the engine's own log line, measured 2026-12-16 (80 GiB less 1.72 GB on a 96 GiB Mac). ZGate judges a wired limit you set by that budget, and its "raise the Wired VRAM limit" line names the smallest whole-GB limit whose budget holds the plan. Without a limit the hint fires where that budget ends on the 75% wiring (47 GiB on a 64 GB Mac).

Budget in GiB with no wired limit, first level then second: 16 GB → 8 then 10; 24 → 16 then 18; 32 → 24 then 26; 36 → 28 then 30; 48 → 40 then 42; 64 → 56 then 58; 96 → 88 then 90.

## 5. Boundary Conditions

- Stored configs: bindings without `kvCache` decode as `auto`; `SplashProfile`'s hand-written `init(from:)` gains `decodeIfPresent` with a nil default; nothing is rewritten at load.
- `extraArgs` keep winning: a profile with `--kv-format int8` in `extraArgs` still serves INT8, and the sheet shows the notice.
- Custom and legacy profiles decode and launch exactly as in 2.13.
- The manager guard stays files-only (`SplashManager.swift:307-316`); the new notice never blocks Start. The Qwen 4 `>= 1.7.6` gate is unchanged.
- Not changed, by the owner's word: `--cached-states` (INT8 codes by default), `--state-format`, `--max-memory`, `--prefill-mode`.

## 6. Tests

Suite filter is always `ZGateTests/<Suite>`.

| Test | Change |
|---|---|
| `SplashPresetAndVRAMTests.recommenderRespectsChipEightBitGateAndEngramOffload` | Rename to `…recommendsEightBitOnEveryChip`: 96 GiB fork → `UD-Q8_K_XL` + `.auto` for both presets |
| `SplashPresetAndVRAMTests` (new) | `kvFormatDropsBeforeTheWeightTier`: 48 GiB, Qwen 3.8 → `UD-Q5_K_XL` + INT8 + Vision on, and the notice is present |
| `SplashPresetAndVRAMTests` (new) | `resolveKVFormatHoldsTheUsersQuant`: 64 GiB, Q8 forced → INT8 + notice; 96 GiB → BF16, no notice |
| `SplashPresetAndVRAMTests` (new) | `qwen4ResolvesNvfp4AndNeverEmitsItForQwen38` |
| `SplashPresetAndVRAMTests` exact-argv tests (`:56-66, :81-88`) | Gain `--kv-format X --max-context N`; one new case: `extraArgs` override without duplication |
| `SplashPresetAndVRAMTests.compatibilityGatesQwen4OnOlderForkAndWarnsEightBit` | Drop the warning assertions; keep the version gate |
| `SplashSettingsTests.seededProfileUsesRecommendedPresetWithoutHardcodedPaths` | Seed on 96 GiB fork is `UD-Q8_K_XL` |
| `SplashSettingsTests.decodeToleratesPartialSplashObject` | Binding without `kvCache` decodes as `auto` |
| `SplashPresetAndVRAMTests.catalogIncludesQwen38AndQwen4WithVerifiedDigests` | Qwen 4 `contextLength` is 1,000,000 |
| `ClaudeSetupRecommendationTests` (new) | `localWindowFallsBackToTheActivePresetWhenSplashIsDown`: 262,144 bare id for a Qwen 3.8 preset; `local[1m]` for a Qwen 4 preset |

Verification, one script, run once per change: `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS'` with `-only-testing` for `SplashPresetAndVRAMTests`, `SplashSettingsTests`, `SplashStorageTests`, `SplashStorageSectionTests`, `SplashTabModelTests`, `SplashModelsClientTests`, `ConfigMigrationTests`, `ClaudeSetupRecommendationTests`, `ClaudeSetupMigrationTests`, `ClaudeSetupPlannerTests`, `ClaudeSetupReviewerTests`, one tally line each. Then one live check: spawn the argv of §4.2 on an isolated port and read `context_length` and the KV format from `/v1/models` and `/status`.

## 7. Non-Goals

- MLX checkpoints or Qwen 3.8 Flash Next as presets: decided by the benchmark, in a later spec.
- `--cached-states` / `--state-format`: not measured, not changed.
- KV format or context control for custom profiles.

## 8. Documentation to Touch

- `README.md:327-328`, `docs/00-AI-CONTEXT.md:135-136` (8-bit cap wording).
- `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md:12-13, :25`: rows updated, not rewritten history.
- `docs/specs/2026-11-16-splash-lifecycle-design.md:76-79` and `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md:147-148`: a dated "superseded by" note.
- `CHANGELOG.md`: a new entry at release time.
- A new `docs/05-features/` page after implementation (the repo rule: ask the owner first).
- Outside this repo, the owner's call: the global `CLAUDE.md` documents `local` at 262,144; with Qwen 4 active the configurator writes `local[1m]`.

## 9. Open Question for Review

On a 48 GiB Mac the order of §4.4 recommends Q5 + INT8 + Vision on. Keeping the weight tier above Vision would instead give Q6 + INT8 + Vision off. The spec follows the example shown when decision D2 was made; say if Q6 without Vision is preferred.

## Change History

| Date | Change |
|---|---|
| 2026-12-15 | Spec written and approved |
| 2026-12-16 | §4.8 added: without a wired limit the model budget is memory − 8 GB, retried at 6 GB with a notice; dated notes in §4.3, §4.4 and §4.5 |
| 2026-12-16 | §4.8 item 6: a wired limit set is judged as the engine's budget, the working set less max(1 GiB, 2%), and the hint names the smallest whole-GB limit whose budget holds the plan |
