# Splash presets: the max context as a 100K step, and Mistral 5 Nano — design

Status: proposed 2026-12-29, waiting for the owner's review. Branch `feat/preset-context-steps`, off `a5e0b48` (2.15.1).
Supersedes nothing: it extends spec 2026-12-15 (KV cache and context), whose estimate and budget rules stay.

## 1. Goal

Two parts, one change.

1. **The window becomes a choice.** Today a preset carries one window (`SplashPreset.contextLength`) and every plan is charged the KV cache for that window. A Mac that cannot hold a tier at the full window is sent down a tier, although the same tier would fit with a smaller window. The window becomes a step of 100K that a profile saves, with a rule that says which step to recommend.
2. **Mistral 5 Nano joins the catalog**, as the fourth family, with the Unsloth ladder the owner chose.

What the owner asked for, in his words: allow, recommend, limit and warn "what max context size is possible in 100k increment", because "100k could be sufficient if all we want to use the local model for is the auto classifier", and because it "would also permit the user to use bigger quants by restricting/controlling the max context size used". Applied to every preset, the new one included.

The example that motivates it, computed with today's code: a 32 GB Mac gets Qwen 3.8 27B as `UD-Q3_K_XL` with INT8 KV and only 6 GB left for macOS. The same tier fits with 8 GB left once the window is 200K instead of 262K.

## 2. The rule

### 2.1 The grid

`SplashPreset.contextSteps` is every multiple of 100,000 up to the preset's window, then the window itself when it is not one: `[100K, 200K, 262,144]` for Qwen 3.8, `[100K … 1,000,000]` for the other three. The preset's window stays the ceiling.

- **100K is the floor** because the largest packet ZGate's auto-mode judge sends is 75,200 characters, about 19K tokens (`ReviewPacketBuilder.swift:6-26`).
- **Below 200K is advised against**, never refused. Claude Code compacts at 70% of the window it is given, so 100K leaves 70K of work before a compaction; 200K leaves 140K.

### 2.2 Allow, recommend, limit, warn

| | Behaviour |
|---|---|
| Allow | Any step of the grid may be saved. A profile saved before this change has no step and serves the ceiling. |
| Recommend | §2.3. The recommendation is shown; nothing is changed on an existing profile until the owner clicks "Use Recommended". |
| Limit | A step the profile's plan cannot hold on this Mac cannot be chosen: the sheet shows it disabled, with the tier that would hold it. A plan that is over the budget by another route (a tier raised after the step was chosen, a hand-written flag, less memory) is reported as today, and its message names the window among the levers. Splash stops a start whose explicit `--max-context` its memory cannot hold (its 1.9.3 documentation). |
| Warn | A step below 200K raises one advisory, in the sheet and wherever the preset's issues are listed. It never blocks Start. |

### 2.3 The order of the recommender

Weights give way last; the window and the KV format alternate. Budget and reserve levels are those of spec 2026-12-15 and the ruling of 2026-12-16: memory less 8 GiB plus the 64 MiB fit tolerance, then less 6 GiB.

Notation: `start` is `min(ceiling, 500K)`. "The ladder windows" are `start`, the step below it and the step two below it, none under 200K. "The ladder tiers" are the `UD-*` tiers, largest first, as today; Q8_0 stays out. The first plan that fits the budget wins.

```
for tier in ladder tiers, largest first:
    for engram in [.auto, .ssdCache8G, .ssdCache4G, .ssdCache2G]:        # today's order; [.auto] alone when the model has no Engram
        for vision in vision order of the preset (below):
            for kv in preset.kvFormats:                                    # fidelity order, as today
                for window in ladder windows:                              # start, −100K, −200K
                    if plan(tier, engram, vision, kv, window) fits: return it
# the smallest tier only: the window goes on down, one step at a time
same four loops on the smallest tier, with the window at each step under the ladder's lowest: 200K, then 100K
# the floor, as today: the smallest tier with Engram off; Vision gives way only here.
# Each Vision keeps the ladder's order — a KV format over its windows — over the ladder
# windows first, then the steps under 200K.
Engram off (`.off` when the model has an Engram table, `.auto` otherwise):
    for vision in [on, off]:
        for kv in fidelity order:
            for window in ladder windows:                     # start, −100K, −200K
                if it fits: return it (outcome `.floor`)
        for kv in fidelity order:
            for window in 200K, then 100K:
                if it fits: return it (outcome `.floor`)
# nothing fits at 8 GB: the same search again at 6 GB, as today
# still nothing: the minimum-footprint binding goes out, with the window at 100K (outcome `.minimumFootprint`)
```

The vision order of a preset is a per-preset flag, `SplashPreset.tierOutranksVision`:

- `false` (Qwen 3.8, Qwen 4, Muse Glimmer — the ruling of 2026-12-16 stands): Vision is on everywhere on the ladder; it gives way only in the floor, after Engram.
- `true` (Mistral 5 Nano only): within a tier, Vision is tried on, then off, before the tier gives way. Upstream's own table sends a 36 GB and a 48 GB Mac to `--language-only` to keep every expert in memory, and the owner ruled the same on 2026-12-29.

DFlash2 is on in every plan, as today: it is not a lever.

The floor's two blocks were not in the table the owner approved, which starts at 32 GB. They keep the ladder's order and reach Macs under 32 GB; §8 asks for his word on them.

### 2.4 What the rule gives, per Mac

Budget memory − 8 GiB, no wired limit, every file whole in memory. Vision is on unless the cell says "text only".

| Mac | Qwen 3.8 27B | Qwen 4 35B A3B | Muse Glimmer 1.5 30B | Mistral 5 Nano |
|---|---|---|---|---|
| 32 GB | Q3_K_XL · INT8 · 200K | Q3_K_XL · SSD 2G · NVFP4 · 200K | Q4_K_XL · INT8 · 300K | does not fit |
| 36 GB | Q4_K_M · INT8 · 200K | Q3_K_XL · SSD 4G · NVFP4 · 500K | Q5_K_M · INT8 · 400K | IQ2_XXS · text only · 200K |
| 48 GB | Q6_K_XL · INT8 · 262K | Q6_K_XL · SSD 4G · NVFP4 · 500K | Q6_K_XL · BF16 · 500K | Q2_K_XL · text only · 400K |
| 64 GB | Q8_K_XL · BF16 · 262K | Q8_K_XL · SSD 8G · NVFP4 · 500K | Q6_K_XL · BF16 · 500K | Q4_K_XL · text only · 500K |
| 96 GB | Q8_K_XL · BF16 · 262K | Q8_K_XL · Engram in RAM · NVFP4 · 500K | Q6_K_XL · BF16 · 500K | Q8_K_XL · INT8 · 500K |

Every cell keeps 8 GiB for macOS. The Mistral column rests on the derived figures of §4.2. The Qwen 4 column uses the catalog's figures as they stand (NVFP4 7,040, BF16 21,760, INT8 11,680 B per token); the smaller measured figures of the KV fix that waits in the benchmark track (6,400 / 21,120 / 11,040) leave every cell unchanged.

### 2.5 What does not change

- `resolveKVFormat` (Auto picks the first format that fits), `judgingCeiling`, the wired-limit advisory and the reserve ladder.
- A `--kv-format` or a `--max-context` written by hand in a profile's Extra args wins at the engine.
- Custom profiles (no preset) get neither flag: their geometry is unknown.

## 3. Mechanism

### 3.1 Model

`ModelProxy/Models/SplashPreset.swift`

- `SplashPreset` gains `contextSteps: [Int]` (§2.1), `recommendedStartTokens: Int` (`min(contextLength, 500_000)`), `advisoryFloorTokens: Int` (200,000) and the stored flag `tierOutranksVision: Bool` (false on the three entries, true on Mistral).
- `SplashPresetBinding` gains `maxContextTokens: Int?`: the step, nil for the ceiling. `init` takes it last with the default nil; `CodingKeys` and `init(from:)` read it with `decodeIfPresent`, so a row saved by 2.15.1 or earlier decodes as nil. The synthesized `encode` leaves a nil out, so a row written at the ceiling is byte-identical to today's. There is no migration and no downgrade gate: the key is optional and unknown keys are ignored.
- **A step equal to the ceiling is stored as nil**, on save and in a recommendation. An old profile and a new one at the ceiling then compare equal, which is what the sheet's "Use Recommended" button reads.
- **The window in force** of a profile is one value, read by every consumer: a `--max-context` pinned in Extra args (the last one, `--flag X` or `--flag=X`, as `SplashKVChoice(overrideIn:)` reads the KV pin), else the binding's step, else the ceiling. `applyingContextOverride(from:)` sits beside `applyingKVOverride(from:)` (line 124); `servedContextTokens(preset:)` is the value. A pinned value is served as written, on the grid or not.

### 3.2 Advisor

`ModelProxy/Services/SplashVRAMAdvisor.swift`

- `estimate` (line 254) sizes the KV cache for the window in force: `kvBytes` and the new `contextTokens` of the estimate follow the binding. `kvLine` ("KV cache INT8 6.2 GB at 200K ctx") follows by itself.
- `firstFit` (line 368) and `pickBest` (line 387) become the search of §2.3. `pickBest` returns a binding whose `maxContextTokens` is the step it found.
- `recommend` keeps its signature. `Recommendation.binding` carries the step, so `SplashSettings.defaultSeeded` (line 239), the sheet's new-profile path (line 62) and its family picker (line 191) take it without new code. `reason` says so when the step is below `start`: "context 200K: 262K does not fit".
- `tierFit` (line 461), the marker beside each tier in the sheet, keeps its meaning — does this tier fit this Mac — and is judged over the same search, down to 100K. A fit carries what it cost: `Fits`, `Fits with INT8 KV`, `Fits without Vision`, `Fits with INT8 KV at 100K ctx`, `Does not fit`.
- `compatibilityIssues` (line 481) gains `contextBelowAdvisory(tokens: Int)`, advisory, for a window in force under 200K; the message of `exceedsVRAMCeiling` gains "or lower Max context". Its callers pass the binding as the engine serves it, both overrides applied, as the KV one is applied today.
- New: `contextOptions(preset:binding:physicalRAMBytes:wiredLimitMB:) -> [ContextOption]`, one per step of the grid: `tokens`, `fits` (the binding's plan holds at that step, at either reserve level, as the tier marker is judged), and, when it does not, `fittingQuant`: the largest ladder tier that holds at that step with the binding's other choices (Engram mode, Vision, DFlash2, KV), nil when none does.

### 3.3 Spawn

`ModelProxy/Services/SplashManager.swift:475` — `launchContext` applies both overrides and passes `servedContextTokens` as `--max-context`. `kvContextFlags` (`SplashSettings.swift:134`) still skips a flag that Extra args already carry, so a pin appears once.

### 3.4 The window elsewhere

- `ClaudeSetupModel.swift:31` builds the fallback window from the window in force of the active profile. The order of sources in `ClaudeSetup.swift:115-121` stays: a window set in ZGate, then what the running engine reports (`context_length`, which the engine sets from `--max-context`), then the preset, then the default. While the engine runs, its figure wins, so a new step reaches Claude Code at the engine's next start.
- `StatusPopoverModels.window(_:)` (line 282) returns the window in force; `loadedWindow` (line 355) keeps the engine's figure first. The menu label reads it, as today.

### 3.5 The sheet

`ModelProxy/Views/SplashPresetSheet.swift`

- A new profile, a change of family and "Use Recommended" take the recommended step (lines 68, 196, 228).
- "Max context" follows the "KV cache" picker (after line 320) in Capabilities & Acceleration: one row per step, the recommended step marked ★, a row the plan cannot hold disabled and labelled with the tier that would hold it ("400K — needs UD-Q5_K_M") or with "no tier fits". Rows that cannot be chosen are disabled; the widget is whichever of `Picker` or `Menu` can disable a row.
- A caption under it: the largest window Splash sizes the KV cache for, Claude Code compacts at 70% of it, and a `--max-context` in Extra args wins over the picker. Under 200K the advisory stands under it in orange, the sheet's colour for an advisory.
- When Extra args pin the window, the picker shows the pinned value and is disabled.
- The save path writes the step as §3.1 stores it.

### 3.6 Compatibility

- Existing profiles: no step, the ceiling served, nothing changes at spawn. The sheet shows the recommendation, which may differ: the button is then enabled, as for any profile that is not at the recommendation.
- `config.json`: one optional key inside a profile's `preset` object. No schema version moves.
- Tests that pin today's spawn (`SplashManagerTests.swift:617-633`) keep their values: a binding without a step serves the ceiling.

## 4. Mistral 5 Nano

### 4.1 The preset

`SplashPreset.mistral5Nano`, last in `catalog`. `id` `mistral-5-nano`, `name` "Mistral 5 Nano 95B A7B", `servedModelID` `local/mistral-5-nano`, `folderName` `Mistral-5-Nano-95B-A7B`, `contextLength` 1,000,000 (the model's window is 1,048,576; the ceiling is the last step), `supportsEngram` false (its token table is the embedding, 1.61 GB, not a separable shard), `minimumSplashVersion` `[1, 9, 3]`, `tierOutranksVision` true.

The weights: `mistralai/NemoChonk-Nano-95B-A7B-Preview`, announced 2026-12-17, the only checkpoint. 95.2B parameters, 6.7B active: 28 mixture-of-experts feed-forwards (512 experts, 10 active), 32 linear-attention mixers, 8 sparse-attention layers with one KV head of 256, 4 dense feed-forwards. Text and images. "Preview": no final release has been announced. Mistral 5 Ecosystem Open-Weight License, a modified MIT: a model-as-a-service business or more than $1B of revenue needs an agreement. The sheet's `architectureSummary` says both.

### 4.2 Constants

The owner's ruling: Unsloth for every tier, "as they have been shown to reliably give better results due to their imatrix and quantisation method". Repo `unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF`, tiers smallest first. Sources: `/Volumes/ssd/ai/zgate-work/mistral-nano/hub/repo-01.json` (weights, vision) and `repo-06.json` (draft).

| Tier | Bytes | SHA-256 |
|---|---:|---|
| UD-IQ2_XXS | 26,760,020,512 | `72a642e0b534291b6af359d08813d31d674d33cd0c5312ee035c0dc081b55839` |
| UD-Q2_K_XL | 38,325,811,744 | `fd09188dc98e3e33729367362be9d7287440c0c5a727de7b8f621d54efbad329` |
| UD-IQ3_XXS | 41,400,149,536 | `188ff74867fc4e4658269c961164232537bb8a7bc1666b6d91a780c1a5861e29` |
| UD-Q3_K_XL | 49,906,151,968 | `47fc2bff47fa9bfa7298aac15229bb436e843fd4d1340b29928a1d7f48687821` |
| UD-Q4_K_XL, shard 1 of 2 | 49,524,185,280 | `acaa1922b5c5ec587179a7781ae1d144a985b7929406e9a21c4d59dc0a594c8d` |
| UD-Q4_K_XL, shard 2 of 2 | 3,858,659,584 | `c874ab8b2eac25887ac94889ef1bf966f91945e35f107f020d1f1b84b94ff5c4` |
| UD-Q8_K_XL, shard 1 of 2 | 49,963,182,176 | `6ec65a7884ab65aa334d30bdfd8f918a779ee9d35745221f1950abf883701392` |
| UD-Q8_K_XL, shard 2 of 2 | 8,061,577,568 | `9186494fce5b6b12c1dd8a3dfc8ce05d28cc10bd8b6d5e82c95be21d1b286c26` |

The two sharded tiers live in a folder of their name: `UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf`; `--model-dir` takes shard 1, as for Qwen 4. UD-Q8_K_XL is 54.03 GiB and lossless.

- Vision: `mmproj-BF16.gguf`, 3,375,479,264 B, SHA-256 `6bbdcc3e5c69bc909d19fbd9f7eaaf35096018354398ec723198d932b0b1087b`; `visionRuntimeBytes` 3.8 GiB (4,080,218,931 B).
- Draft: `tlwu/NemoChonk-Nano-95B-A7B-DFlash2`, the draft upstream names for the model. `config.json` 1,234 B, no hash; `model.safetensors` 1,119,685,744 B, SHA-256 in `repo-06.json` (it starts `928390b772c95b05`). `dflash2RelativeDir` `DFlash2`, `dflash2RuntimeBytes` 2 GiB. `mtpSummary`: the model's own MTP head is not loaded; with this draft it writes code and edits faster.
- KV cache: `kvFormats` `[.int8]`, `kvBytesPerToken` `[.int8: 5_160]`. Mistral keeps its KV in FP8 by design, which is Splash's `int8` slot, and upstream's documentation gives "5.2 KB a token", the same figure. BF16 is not offered: it would be an upcast of a cache the model was built to hold in FP8, at twice the bytes, and the advisor would call it the better format.

**Derived, not calibrated.** The bytes per token come from the geometry (8 layers × (256 K + 256 V + 128 indexer + 5 scales)); the vision runtime from the file plus the margin the other presets carry. Every other preset's figures were measured against the engine's `/status`. These are to be measured the same way once the `-m1` fork runs the model; until then the Mistral column of §2.4 is an estimate. A request's own state (129 MiB) is not charged, as no preset charges per-request memory.

### 4.3 M1 and M2 Macs

The fork `paperniuk/splash` is at `1.9.2-m1.1`; its port of Mistral 5 Nano is PR #217, open with no date. The version gate does the rest: an M1/M2 Mac sees the preset with today's message for a fork ("You can download files to your SSD now; serving unlocks once paperniuk/splash updates to 1.9.3+"). Whole-file runs reported from local builds of the PR run at 33–54 tok/s; streamed experts about 10 tok/s with terabytes of SSD reads, which is why "does not fit" below 36 GB means what it says and no plan streams experts.

## 5. Tests

Filter `ZGateTests/<Suite>` (never `ModelProxyTests/`). New cases join the suites that already cover each unit.

`ZGateTests/SplashPresetAndVRAMTests`

1. Catalog: four ids, `mistral-5-nano` last; every Mistral file has its size and a 64-hex SHA-256, except the draft's `config.json`; the two sharded tiers total 53,382,844,864 and 58,024,759,744 B; `supportsEngram` false; version gate: fork `1.9.2-m1.1` raises `splashVersionTooOld(isFork: true)`, `1.9.3` raises nothing.
2. Grid: Qwen 3.8 `[100000, 200000, 262144]`; Mistral `[100000 … 1000000]`; every preset's window is at least 200,000; `recommendedStartTokens` is 262,144 for Qwen 3.8 and 500,000 for the others.
3. Binding: JSON without the key decodes as nil; `200000` round-trips; a nil step encodes without the key; a step equal to the preset's ceiling is stored as nil; an off-grid value (`150000`) round-trips and is served.
4. `applyingContextOverride` and `servedContextTokens`: `--max-context 131072` and `--max-context=131072`, the last one wins, a value that is not a positive integer is ignored, the binding's step when there is no pin, the ceiling when there is neither.
5. `estimate`: Qwen 3.8, INT8, step 200,000 gives `kvBytes` 6,656,000,000 and `contextTokens` 200,000; no step gives 8,724,152,320.
6. `recommend`: each cell of §2.4 as one case — tier, Engram mode, Vision, KV format, step, outcome, and `reserveGB` 8.
7. Below the ladder: Muse at 24 GB is the floor, text only, INT8, 300K; Muse at 20 GB is the floor, text only, 4-bit KV, 100K, `reserveGB` 6; Qwen 3.8 at 24 GB is `minimumFootprint` with the window at 100K.
8. The ladder never goes under 200K: Qwen 3.8 at 32 GB recommends Q3_K_XL at 200K, although Q4_K_M fits at 100K.
9. `tierFit`: Qwen 3.8 at 32 GB — Q3_K_XL fits with INT8, Q4_K_M fits with INT8 at 100K, Q6_K_XL does not fit; Mistral at 48 GB — Q2_K_XL fits without Vision at 400K; IQ3_XXS fits without Vision as well.
10. `contextOptions`: Qwen 3.8 at 36 GB with Q4_K_M — all three steps hold, judged at either reserve level as the marker is; at 32 GB with Q4_K_M, 100K holds and 200K and 262,144 do not, each naming `UD-Q3_K_XL`; at 24 GB with Q3_K_XL and Vision on, no step holds at any tier; Q6_K_XL with BF16 chosen at 48 GB holds at 100K and 200K — its 262,144 names `UD-Q5_K_XL`.
11. `compatibilityIssues`: a step of 100,000 raises `contextBelowAdvisory(100000)`, which does not block Start; the ceiling raises nothing of the kind; the over-budget message names the window.
12. `reason`: says "context 200K" for Qwen 3.8 at 32 GB; says nothing of the window at 64 GB.

`ZGateTests/SplashManagerTests`

13. Spawn: a binding with step 200,000 emits `--max-context 200000`; no step emits the ceiling (the cases at lines 617–633 stay green untouched); a pin in Extra args is emitted once and wins (lines 312–329 stay green untouched).

`ZGateTests/ClaudeSetupRecommendationTests`

14. Engine down: the window ZGate writes for `local` is the step in force; with `--max-context 100000` pinned it is 100,000. Engine up: the engine's figure still wins.

`ZGateTests/SplashPresetAndVRAMTests`

15. The menu label shows the step in force when the engine reports nothing.

One verification command for all of it:

```
xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' \
  -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashManagerTests \
  -only-testing:ZGateTests/ClaudeSetupRecommendationTests -only-testing:ZGateTests/LocalModelMenuTests \
  -only-testing:ZGateTests/ConfigMigrationTests -only-testing:ZGateTests/LoadedModelResolutionTests
```

## 6. Documents

`docs/05-features/2026-12-15-splash-kv-cache-context.md` (the window as a lever, the rule, the new issue), `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md` (the fourth family), `README.md` (the model table and the lines on context), `CHANGELOG.md` (Unreleased), `docs/00-AI-CONTEXT.md`.

## 7. Out of scope

- A quality figure per tier (the owner: later).
- Plans that stream experts from the SSD, for Mistral below 36 GB (the owner: later).
- DFlash2 off as a lever; the per-request state of Mistral; steps that are not multiples of 100K.
- Measuring the Mistral constants: the owner's run, once the fork ships.
- The fork's release, the download of any weight, MLX checkpoints, the model library (track B).

## 8. For the owner to confirm

1. Mistral's KV cache is offered as INT8 only (§4.2), not as BF16 and INT8.
2. The tier marker is judged down to 100K and says what a fit cost (§3.2: "Fits without Vision", "at 100K ctx").
3. The floor's order, for Macs under 32 GB (the last two blocks of §2.3): each Vision keeps the ladder's order, the ladder windows first, then 200K and 100K.
4. Whether the spec, the plan and the commits of this branch are made on your word once, or asked for each time.
