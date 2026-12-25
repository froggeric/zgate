# Splash KV Cache Fidelity, Per-Model Context & 8-Bit Recommendations

Implements `docs/specs/2026-12-15-splash-kv-cache-context-design.md` (2026-12-15).

## Expected Behavior

| Behavior | When | What happens |
|---|---|---|
| 8-bit tiers on every chip | Preset sheet / Splash tab / fresh-install seed | `UD-Q8_K_XL` is auto-recommended whenever it fits, on M1/M2 (`paperniuk/splash` `1.8.2-m1` runs the 8-bit kernels) as on M3+. The M1/M2 cap and the 8-bit warning are gone; summaries carry no RAM tiers — the quant picker shows a per-tier fit marker instead ("Fits" / "Fits with INT8 KV" / "Does not fit") |
| KV cache format per model | Spawning a preset-backed profile | ZGate passes `--kv-format <f>`: BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B (the format it was trained with), BF16 / INT8 / `q4_gs32_zpf16` for Muse Glimmer (BF16 best, INT8 the engine default; the 4-bit format's sliding-window layers stay BF16, so short chats can use more than INT8 — upstream 1.9.1). The binding stores the choice (`kvCache`: Auto / BF16 / INT8 / NVFP4 for Qwen 4; Auto / BF16 / INT8 / Q4_GS32_ZPF16 for Muse Glimmer); Auto serves the first format of the model's list whose estimate fits the GPU ceiling, holding the user's quant and Engram mode |
| Computed KV term | Every estimate (sheet, advisor, ceiling warning) | `kvBytes = ceil(bytesPerToken × contextLength)` replaces the flat 6 GiB / 3 GiB headroom: 65,536 / 33,280 bytes per token for Qwen 3.8 (BF16 / INT8), 7,040 / 21,760 / 11,680 for Qwen 4 (NVFP4 / BF16 / INT8) — the values measured from the engine on 2026-12-16; Qwen 4's include its block-index page. Muse Glimmer (2026-12-25): 13,312 / 6,864 / 4,160 (BF16 / INT8 / Q4_GS32_ZPF16), measured from the engine's `/status` the same day (no index page in any arm) — BF16 is engine-exact against the GGUF geometry (13 full-attention layers × 2 KV heads × 128 head_dim; the 4-bit format is group-size 32 with an fp16 zero point), INT8 and the 4-bit format carry 16 / 32 extra bytes per token per full-attention layer over their derived figures 6,656 / 3,744 (ratios 1.03 / 1.11). The breakdown line reads "KV cache BF16 16.0 GB at 262K ctx"; sheet and `.exceedsVRAMCeiling` judge the same number |
| Recommender order (D2) | Memory short | One ordered list: quant best→worst (gives way last) × Engram [.auto, 8G, 4G, 2G] × KV formats in fidelity order, Vision and DFlash2 on; then the floor: smallest quant, Engram off, Vision on then off, the best KV format that fits — and when none fits, the fewest-bytes format, so the engine gets the most room (ruled 2026-12-16; the spawn follows the same rule) — returned even when it does not fit. The budget is memory − 8 GB when no wired limit is set, retried at 6 GB only when nothing fits there (2026-12-16). On a 48 GiB Mac Qwen 3.8 recommends `UD-Q6_K_XL` + INT8 + Vision on |
| Tight-memory warning | A binding whose plan fits only with 6 GB left for macOS | Non-blocking `tightMemoryReserve` row in the sheet and the tab: "6 GB left for macOS: close most other applications while the model runs." A wired limit set by the owner is the budget — the limit less the engine's own margin since 2026-12-16 — with no retry above it; 6 GB is the lowest level (2026-12-16) |
| Below-best notice | Resolved format ≠ the model's best | Non-blocking `kvCacheBelowBest` row in the sheet and the tab: "KV cache runs at INT8 instead of BF16 — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores BF16." Emitted whether the advisor or the user chose it; a `--kv-format` in extra args counts |
| Wired-limit hint | `iogpu.wired_limit_mb` unset | Fires when a plan that fits needs more than the budget Splash gives itself on the 75% of memory ZGate models as macOS's default wiring: "This plan needs 54.8 GB; raise the macOS Wired VRAM limit to 56 GB." The number named is the smallest whole-GB limit whose budget holds the plan: Splash keeps a margin for itself — its budget is the working set less max(1 GiB, 2%); the engine's own log line, measured 2026-12-16 (80 GiB less 1.72 GB on a 96 GiB Mac). ZGate judges a wired limit you set by that budget, and its "raise the Wired VRAM limit" line names the smallest whole-GB limit whose budget holds the plan. Without a limit the hint fires where that budget ends (47 GiB on a 64 GB Mac; until 2026-12-16 the number was the need rounded up, 55 GB). A non-blocking `wiredLimitBelowPlan` row for the binding on screen, in the tab and in the sheet; the sheet's recommended-plan block repeats it only for another binding (2026-12-16; until then it compared the 75% pick with the memory − 8 GB pick and showed only in the sheet) |
| Context per model | Spawn; Claude Code settings writer | `--max-context <contextLength>`: 262,144 for Qwen 3.8, 1,000,000 for Qwen 4 (what Splash's `1M` means and what Claude Code assumes for `[1m]`). If Splash's own budget cannot hold it the engine refuses to start (Splash 1.8.2-m1 with an explicit `--max-context`: `--max-context 262144 exceeds the 69681 tokens the model and --max-memory allow; omit it or pass at most 69681`); it serves a smaller window only when `--max-context` is omitted. The writer's local window: live `context_length` > active preset's `contextLength` > `defaultContextWindow` — Splash down, Qwen 3.8 is written as a 262,144 bare id instead of `local[1m]` |
| Draft model | Downloading or spawning the Qwen 4 preset | `--draft-model` is Inco's DFlash2 draft, `incoai/Qwen4-35B-A3B-DFlash2` (790,326,328 B `model.safetensors` and a `config.json` byte-identical to RadixArk's, so the `>= 1.7.6` gate stays): Splash's default for Qwen 4 since 1.8.0-m1, fine-tuned from RadixArk's on long contexts. A Mac still holding RadixArk's file lists `DFlash2/model.safetensors` as missing (0.79 GB) until the downloader replaces it in place; the files-only guard refuses Start meanwhile (2026-12-16) |
| Custom profiles | Custom profile active | No KV or context flag (the geometry is unknown); the tab shows "KV cache: engine default (INT8) — add --kv-format bf16 to extra arguments to change it" unless Extra args already carry a pinned `--kv-format` |

## Key Files

| File | Responsibility |
|---|---|
| `ModelProxy/Models/SplashPreset.swift` | `SplashKVFormat`, `SplashKVChoice` (with the extra-args override parser), `SplashPresetBinding.kvCache`, per-preset `kvFormats` / `kvBytesPerToken` / `contextLength`, `contextLabel` |
| `ModelProxy/Models/SplashSettings.swift` | `--kv-format` / `--max-context` emission in `serveArguments` and `launchArguments`, de-duplicated against `extraArgs` |
| `ModelProxy/Services/SplashVRAMAdvisor.swift` | `estimate(preset:binding:kvFormat:)`, `resolveKVFormat`, the ordered candidate list and floor, `ceilingBytes(physicalRAMBytes:wiredLimitMB:reserveGB:)` and `reserveLadderGB` (memory − 8 GB, then 6 GB, without a wired limit), `judgingCeiling`, `tierFit`, `kvCacheBelowBest`, `tightMemoryReserve`, the wired-limit hint |
| `ModelProxy/Services/SplashManager.swift`, `ModelProxy/Services/WiredLimitService.swift` | Resolves the format against the live ceiling (`liveWiredLimitMB()`) and passes it with the preset window at spawn |
| `ModelProxy/Views/SplashPresetSheet.swift`, `ModelProxy/Views/SplashTabView.swift` | KV picker with sizes and ★, per-tier fit markers, breakdown line, custom-profile hint, menu label from `contextLength` |
| `ModelProxy/Services/ClaudeSetup.swift`, `ModelProxy/Services/ClaudeSetupModel.swift`, `ModelProxy/Views/ClaudeSetupSection.swift` | The active preset's window as a fallback rung (`Window.Source.preset`, labelled "window from active preset") |

## Boundary Conditions

- A stored binding without `kvCache` decodes as `auto`; an unknown value too. Nothing is rewritten at load.
- `extraArgs` keep winning: `--kv-format int8` in either form is not duplicated, the engine serves INT8, and the notice shows.
- A `--kv-format auto` in `extraArgs` suppresses the generated flag and the engine chooses, while the sheet's estimate shows ZGate's own pick.
- A `--max-context` pinned in Extra args changes the window the engine serves, not the window ZGate sizes the KV cache for.
- Custom and legacy profiles decode and launch exactly as in 2.13 (no new flag).
- The manager guard stays files-only; the notice never blocks Start. The Qwen 4 `>= 1.7.6` gate is unchanged.
- Not changed, by the owner's word: `--cached-states`, `--state-format`, `--max-memory`, `--prefill-mode`.
- The advisor holds the ceiling strictly (total ≤ ceiling). Without a wired limit the ceiling is memory − 8 GB, and when nothing fits there the pick is retried at memory − 6 GB, kept only when it fits, with the tight-memory warning (2026-12-16; until then 75% of memory, which advised Vision off for Qwen 4 on a 36 GiB Mac). At a 26,000 MiB wired limit nothing fits and the minimum footprint is returned with its "exceeds current GPU memory budget" reason.

## Calibration (spec §4.7)

Measured from `/status` (`memory_plan.model.kv_page_bytes / kv_page_tokens`, plus `kv_index_page_bytes` when non-zero) in the benchmark arms under `/Volumes/ssd/ai/bench/results/` — the 2026-12-25 Muse arms under `/Volumes/ssd/ai/zgate-work/muse-kv-calib/` (one real `splash-m1 serve` start per format on port 8199):

| Model | Format | Measured bytes/token (arm) | Constant | Ratio | Verdict |
|---|---|---|---|---|---|
| Qwen 3.8 27B | INT8 | 33,280 (`q38-gguf-q8-int8`) | 32,768 → 33,280 | 1.0156 | within 5 %; exact value adopted (ruling of 2026-12-16) |
| Qwen 3.8 27B | BF16 | 65,536 (`q38-gguf-q8-bf16`) | 65,536 | 1.0000 | within 5 % |
| Qwen 4 35B-A3B | NVFP4 | 7,040 (`q4-gguf-q8-nvfp4`) | 6,400 → 7,040 | 1.1000 | over 5 %: the catalog held the KV page alone and the engine also allocates a block-index page; measured value adopted (ruling of 2026-12-16) |
| Qwen 4 35B-A3B | BF16 | 21,760 (`q4-gguf-q8-bf16`) | 21,120 → 21,760 | 1.0303 | within 5 %; exact value adopted (ruling of 2026-12-16) |
| Qwen 4 35B-A3B | INT8 | 11,680 (`q4-gguf-q8-int8`) | 11,040 → 11,680 | 1.0580 | over 5 %: the same block-index page; measured value adopted (ruling of 2026-12-16) |
| Muse Glimmer 1.5 30B | BF16 | 13,312 (`muse-kv-calib/bf16`) | 13,312 | 1.0000 | engine-exact against the GGUF geometry |
| Muse Glimmer 1.5 30B | INT8 | 6,864 (`muse-kv-calib/int8`) | 6,656 → 6,864 | 1.0313 | within 5 %; exact value adopted — 16 extra bytes per token per full-attention layer |
| Muse Glimmer 1.5 30B | Q4_GS32_ZPF16 | 4,160 (`muse-kv-calib/q4_gs32_zpf16`) | 3,744 → 4,160 | 1.1111 | over 5 %: 32 extra bytes per token per full-attention layer (group scales and fp16 zero points ride in the page); measured value adopted |

The Qwen 3.8 arms served `maximum_context_tokens` 262,144 with `context_bounds.bound = model` and `deficit_bytes = 0`; the three Qwen 4 arms reported `maximum_context_tokens` 1,000,000 on 2026-12-16. Muse Glimmer's three figures were measured the same way on 2026-12-25: three real starts of the shipped UD-Q4_K_XL quant with Inco's INT4 draft, one per KV format.

## Change History

| Date | Change |
|---|---|
| 2026-12-15 | Initial implementation: 8-bit gate removed, per-model KV cache format with a computed KV term and the below-best notice, context window served and written per model |
| 2026-12-16 | KV bytes per token calibrated against the engine's `/status`: Qwen 3.8 INT8 33,280; Qwen 4 NVFP4 7,040, BF16 21,760, INT8 11,680. With them a 36 GiB Mac is advised Vision off for Qwen 4, where the derived figures said Vision on |
| 2026-12-16 | Model budget without a wired limit: memory − 8 GB instead of 75%, retried at 6 GB with a tight-memory warning when nothing fits there; a wired limit set by the owner stays the budget. Qwen 4 keeps Vision on a 36 GiB Mac; the wired-limit hint names the limit the plan needs |
| 2026-12-16 | Qwen 4's draft is Inco's (`incoai/Qwen4-35B-A3B-DFlash2`, Splash's default since 1.8.0-m1) in place of RadixArk's; the seven Qwen 4 shard-1 digests re-pinned from the Hub's LFS metadata at revision 3260a77d (Unsloth's MTP re-release of 2026-12-07, sizes unchanged) |
| 2026-12-16 | Final verification at `d7723d5`: 13 suites, 168 tests; the live check printed the expected lines for Qwen 3.8 BF16 (262,144) and Qwen 4 NVFP4 with Inco's draft (1,000,000). Corrected the Context row: with an explicit `--max-context` the engine refuses to start when its budget cannot hold the window, instead of serving a smaller window. Measured in the same run: the engine's hard budget is its recommended working set less max(1 GiB, 2%) (80 GiB less 1.72 GB on a 96 GiB Mac), and the advisor's ceilings sit above it by that margin — a follow-up for the owner |
| 2026-12-16 | The engine's margin (owner 2026-12-16): a wired limit set is judged as the engine's budget — the working set less max(1 GiB, 2%) — wherever a ceiling is computed (sheet, tab, tier markers, spawn), and the wired-limit hint names the smallest whole-GB limit whose budget holds the plan: 56 GB for the 54.8 GB Qwen 4 plan, where it said 55. Without a limit the hint fires where that budget ends on the 75% wiring (47 GiB on a 64 GB Mac). Closes the follow-up of the row above |
| 2026-12-25 | Muse Glimmer 1.5 30B adds `SplashKVFormat.q4_gs32_zpf16` (and the matching `SplashKVChoice`); its three bytes-per-token figures are geometry-derived and pending calibration |
| 2026-12-25 | Muse Glimmer's KV figures calibrated against the engine's `/status` (one start per format): BF16 13,312 (engine-exact), INT8 6,864 (derived 6,656), 4-bit 4,160 (derived 3,744; the extra bytes are the full-attention layers' group scales and fp16 zero points); no block-index page in any arm. BF16 unchanged; INT8 and 4-bit adopt the measured values |
