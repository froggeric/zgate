# Splash KV Cache Fidelity, Per-Model Context & 8-Bit Recommendations

Implements `docs/specs/2026-12-15-splash-kv-cache-context-design.md` (2026-12-15).

## Expected Behavior

| Behavior | When | What happens |
|---|---|---|
| 8-bit tiers on every chip | Preset sheet / Splash tab / fresh-install seed | `UD-Q8_K_XL` is auto-recommended whenever it fits, on M1/M2 (`paperniuk/splash` `1.8.2-m1` runs the 8-bit kernels) as on M3+. The M1/M2 cap and the 8-bit warning are gone; summaries carry no RAM tiers — the quant picker shows a per-tier fit marker instead ("Fits" / "Fits with INT8 KV" / "Does not fit") |
| KV cache format per model | Spawning a preset-backed profile | ZGate passes `--kv-format <f>`: BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B (the format it was trained with). The binding stores the choice (`kvCache`: Auto / BF16 / INT8 / NVFP4 for Qwen 4); Auto serves the first format of the model's list whose estimate fits the GPU ceiling, holding the user's quant and Engram mode |
| Computed KV term | Every estimate (sheet, advisor, ceiling warning) | `kvBytes = ceil(bytesPerToken × contextLength)` replaces the flat 6 GiB / 3 GiB headroom: 65,536 / 33,280 bytes per token for Qwen 3.8 (BF16 / INT8), 7,040 / 21,760 / 11,680 for Qwen 4 (NVFP4 / BF16 / INT8) — the values measured from the engine on 2026-12-16; Qwen 4's include its block-index page. The breakdown line reads "KV cache BF16 16.0 GB at 262K ctx"; sheet and `.exceedsVRAMCeiling` judge the same number |
| Recommender order (D2) | Memory short | One ordered list: quant best→worst (gives way last) × Engram [.auto, 8G, 4G, 2G] × KV formats in fidelity order, Vision and DFlash2 on; then the floor: smallest quant, Engram off, Vision on then off, the best KV format that fits — and when none fits, the fewest-bytes format, so the engine gets the most room (ruled 2026-12-16; the spawn follows the same rule) — returned even when it does not fit. On a 48 GiB Mac Qwen 3.8 recommends `UD-Q5_K_XL` + INT8 + Vision on |
| Below-best notice | Resolved format ≠ the model's best | Non-blocking `kvCacheBelowBest` row in the sheet and the tab: "KV cache runs at INT8 instead of BF16 — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores BF16." Emitted whether the advisor or the user chose it; a `--kv-format` in extra args counts |
| Wired-limit hint | `iogpu.wired_limit_mb` unset | Also fires when the recommended wired limit would let a better KV format fit: "Raising macOS Wired VRAM to 56 GB restores BF16 KV cache." |
| Context per model | Spawn; Claude Code settings writer | `--max-context <contextLength>`: 262,144 for Qwen 3.8, 1,000,000 for Qwen 4 (what Splash's `1M` means and what Claude Code assumes for `[1m]`). If Splash's own budget cannot hold it the engine serves what fits and `/v1/models` reports the smaller window. The writer's local window: live `context_length` > active preset's `contextLength` > `defaultContextWindow` — Splash down, Qwen 3.8 is written as a 262,144 bare id instead of `local[1m]` |
| Custom profiles | Custom profile active or edited | No KV or context flag (the geometry is unknown); the tab shows "KV cache: engine default (INT8) — add --kv-format bf16 to extra arguments to change it" unless Extra args already carry a pinned `--kv-format` |

## Key Files

| File | Responsibility |
|---|---|
| `ModelProxy/Models/SplashPreset.swift` | `SplashKVFormat`, `SplashKVChoice` (with the extra-args override parser), `SplashPresetBinding.kvCache`, per-preset `kvFormats` / `kvBytesPerToken` / `contextLength`, `contextLabel` |
| `ModelProxy/Models/SplashSettings.swift` | `--kv-format` / `--max-context` emission in `serveArguments` and `launchArguments`, de-duplicated against `extraArgs` |
| `ModelProxy/Services/SplashVRAMAdvisor.swift` | `estimate(preset:binding:kvFormat:)`, `resolveKVFormat`, the ordered candidate list and floor, `tierFit`, `kvCacheBelowBest`, the wired-limit hint |
| `ModelProxy/Services/SplashManager.swift`, `ModelProxy/Services/WiredLimitService.swift` | Resolves the format against the live ceiling (`liveWiredLimitMB()`) and passes it with the preset window at spawn |
| `ModelProxy/Views/SplashPresetSheet.swift`, `ModelProxy/Views/SplashTabView.swift` | KV picker with sizes and ★, per-tier fit markers, breakdown line, custom-profile hint, menu label from `contextLength` |
| `ModelProxy/Services/ClaudeSetup.swift`, `ModelProxy/Services/ClaudeSetupModel.swift`, `ModelProxy/Views/ClaudeSetupSection.swift` | The active preset's window as a fallback rung (`Window.Source.preset`, labelled "window from active preset") |

## Boundary Conditions

- A stored binding without `kvCache` decodes as `auto`; an unknown value too. Nothing is rewritten at load.
- `extraArgs` keep winning: `--kv-format int8` in either form is not duplicated, the engine serves INT8, and the notice shows.
- A `--kv-format auto` in `extraArgs` suppresses the generated flag and the engine chooses, while the sheet's estimate shows ZGate's own pick.
- Custom and legacy profiles decode and launch exactly as in 2.13 (no new flag).
- The manager guard stays files-only; the notice never blocks Start. The Qwen 4 `>= 1.7.6` gate is unchanged.
- Not changed, by the owner's word: `--cached-states`, `--state-format`, `--max-memory`, `--prefill-mode`.
- The advisor holds the ceiling strictly (total ≤ ceiling). With the measured Qwen 4 KV sizes a 36 GiB Mac (27 GiB ceiling) is advised Vision off for Qwen 4 (`UD-Q3_K_XL`, Engram off, NVFP4): Vision on is 94,068,832 bytes over the ceiling, Vision off leaves 1,516,543,904. At a 26,000 MiB wired limit nothing fits and the minimum footprint is returned with its "exceeds current GPU memory budget" reason.

## Calibration (spec §4.7)

Measured from `/status` (`memory_plan.model.kv_page_bytes / kv_page_tokens`, plus `kv_index_page_bytes` when non-zero) in the benchmark arms under `/Volumes/ssd/ai/bench/results/`:

| Model | Format | Measured bytes/token (arm) | Constant | Ratio | Verdict |
|---|---|---|---|---|---|
| Qwen 3.8 27B | INT8 | 33,280 (`q38-gguf-q8-int8`) | 32,768 → 33,280 | 1.0156 | within 5 %; exact value adopted (ruling of 2026-12-16) |
| Qwen 3.8 27B | BF16 | 65,536 (`q38-gguf-q8-bf16`) | 65,536 | 1.0000 | within 5 % |
| Qwen 4 35B-A3B | NVFP4 | 7,040 (`q4-gguf-q8-nvfp4`) | 6,400 → 7,040 | 1.1000 | over 5 %: the catalog held the KV page alone and the engine also allocates a block-index page; measured value adopted (ruling of 2026-12-16) |
| Qwen 4 35B-A3B | BF16 | 21,760 (`q4-gguf-q8-bf16`) | 21,120 → 21,760 | 1.0303 | within 5 %; exact value adopted (ruling of 2026-12-16) |
| Qwen 4 35B-A3B | INT8 | 11,680 (`q4-gguf-q8-int8`) | 11,040 → 11,680 | 1.0580 | over 5 %: the same block-index page; measured value adopted (ruling of 2026-12-16) |

The Qwen 3.8 arms served `maximum_context_tokens` 262,144 with `context_bounds.bound = model` and `deficit_bytes = 0`; the three Qwen 4 arms reported `maximum_context_tokens` 1,000,000 on 2026-12-16.

## Change History

| Date | Change |
|---|---|
| 2026-12-15 | Initial implementation: 8-bit gate removed, per-model KV cache format with a computed KV term and the below-best notice, context window served and written per model |
| 2026-12-16 | KV bytes per token calibrated against the engine's `/status`: Qwen 3.8 INT8 33,280; Qwen 4 NVFP4 7,040, BF16 21,760, INT8 11,680. With them a 36 GiB Mac is advised Vision off for Qwen 4, where the derived figures said Vision on |
