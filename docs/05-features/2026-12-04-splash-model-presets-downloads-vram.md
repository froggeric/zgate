# Splash Model Presets, Custom-SSD Downloader & macOS VRAM Tool

Implements `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md` (2026-12-04).

## Expected Behavior

| Behavior | When | What happens |
|---|---|---|
| Built-in presets | Splash tab → Add from Preset / Preset Editor | Offers **Qwen 3.8 27B** (`unsloth/Qwen3.8-27B-GGUF` + `mmproj-BF16.gguf` + `incoai/Qwen3.8-27B-DFlash2`, 262K ctx) and **Qwen 4 35B-A3B** (`unsloth/Qwen4-35B-A3B-GGUF` + `mmproj-BF16.gguf` + `incoai/Qwen4-35B-A3B-DFlash2` since 2026-12-16 (Splash's default draft; was `RadixArk/Qwen4-35B-A3B-Dflash2`), 1M ctx, 20.5B Engram/PLE). Standardized on Unsloth Dynamic GGUF (`UD-Q3_K_XL` → `UD-Q8_K_XL` + `Q8_0`) for maximum coding/tool-call accuracy per GB inside Splash's repacked Metal kernels. **Muse Glimmer 1.5 30B** (2026-12-25) follows the same recipe in `unsloth/Muse-Glimmer-1.5-30B-GGUF` — a single-file ladder `UD-Q2_K_XL` (12.4 GB) → `BF16` (55.7 GB; `UD-Q4_K_XL` is Meta's own INT4-Q4_K to within 320 bytes of GGUF header), shared `mmproj-BF16.gguf`, draft `meta-models/Muse-Glimmer-1.5-30B-INT4-assistant` (the same two-file safetensors layout as the DFlash2 repos), 1M ctx, requires Splash `>= 1.9.1` and **Mistral 5 Nano 95B A7B** (`unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF` + `mmproj-BF16.gguf` + `tlwu/NemoChonk-Nano-95B-A7B-DFlash2`, 1M ctx, Splash `>= 1.9.3`, six `UD-` tiers with two sharded) |
| Custom models directory | Splash tab → Storage / Preset setup | User-chosen `SplashStorage.modelsDirectory` (e.g. external SSD `/Volumes/ssd/ai/llm-models`). Preset downloads place files under `<modelsDirectory>/<PresetFolder>/…` and wire `--model-dir`, `--draft-model`, and `--mmproj` explicitly so `~/.cache/huggingface/hub` on the system drive is never filled; `mmproj-BF16.gguf` and `DFlash2/` are shared across quant tiers of the same family |
| Feature toggles (Vision, DFlash2, MTP, Engram) | Per-preset profile | **Vision** on → `--mmproj <mmproj-BF16.gguf>`; off → `--language-only` (saves ~1.5 GB VRAM). **DFlash 2** on → `--draft-model <DFlash2 dir>` (parallel 8-wide block speculation; supersedes sequential MTP heads in Splash, so unused `mtp-*.gguf` files are not downloaded). **Engram / PLE** (Qwen 4 only) → `Auto` (full RAM when possible, best for external SSDs), `SSD Offload (2G / 4G / 8G cache)` (`--ple-memory 2G\|4G\|8G`), or `Off` (`--ple-memory off`) |
| Hardware VRAM recommender | Opening Preset sheet / Splash tab | Reads physical Unified Memory (`hw.memsize`), live macOS GPU wired ceiling (`sysctl iogpu.wired_limit_mb`, or memory − 8 GB without one, retried at 6 GB with a warning — 2026-12-16; 75% until then), chip family (`SplashChip`), and installed Splash version. Recommends the highest-precision quant + Engram mode that fits with Vision, DFlash2, and a KV cache term computed per model, format and window (2026-12-15; until then a flat 6 GB KV headroom). Since 2026-12-29 the window is part of the recommendation: a 100K step from min(window, 500K) down, given up before the weights |
| Fork & version compatibility gates | Splash < 1.7.6 | **Qwen 4 35B-A3B** checks installed Splash `>= 1.7.6`: if older (e.g. `1.7.3-m1`), pre-downloading to SSD works immediately while Start blocks/explains until Splash updates to `1.7.6+`. The M1/M2 8-bit cap and warning were removed on 2026-12-15 (fork `1.8.2-m1` runs 8-bit kernels); a non-blocking notice now reports a KV cache running below the model's best format |
| Resumable verified downloader | Missing preset files / Download button | Queries HF `/api/models/<repo>/tree/main?recursive=true` for exact sizes and LFS SHA-256 (`lfs.oid`, with built-in catalog fallback; a file pinned to a revision keeps its catalog size and SHA-256 and downloads from `resolve/<commit>/`), skips already-complete files on disk, checks target volume free space, streams to `.zgate-part` with HTTP `Range` resume (`206 Partial Content`), and verifies streaming 4 MiB chunked SHA-256 before atomic move |
| Missing-files Start guard | Starting a preset profile with missing files or unset `modelsDirectory` | Refuses to spawn `splash` into a crash loop; surfaces the missing files and one-click folder picker + download action in the Splash tab |
| macOS GPU Wired Memory Limit (`iogpu.wired_limit_mb`) tool | Splash tab → VRAM & Memory | Displays physical RAM, current kernel `iogpu.wired_limit_mb` (0 = ~75% macOS default), and LaunchDaemon persistence status (`/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist` plus read-detection of `/Library/LaunchDaemons/sysctl.plist`). Offers recommended `(TotalGB - ReserveGB) * 1024` MB calculator (default 8 GB OS reserve, floor 6 GB), **Apply Until Reboot**, **Apply & Persist Across Reboots** (writes XML plist + loads daemon + sets `sysctl -w` immediately), **Reset to macOS Default**, and **Copy CLI Commands**, gated by an explicit "use at your own risk" confirmation |
| Fresh-install seed | No existing `config.json` (`splash == nil`) | Seeds the hardware-recommended Qwen 3.8 27B preset (`local/qwen3.8-27b`) with no hardcoded `/Volumes/ssd/…` paths (`keepRunning: false` until files exist). Existing `config.json` installs keep their configured profiles untouched; switching the active profile keeps `ClaudeSetupLocalRule` (`local`) synced when already seeded |

Four de-censored variants (2026-12-30) follow the stock models in the catalog,
one per model, listed for everyone and never on a default route. Each offers
only the quants its publisher ships (from 4-bit up; Nano's smallest is a 3-bit
IQ3_XXS), and each of its own files is read at a pinned revision; the vision and
draft files borrowed from the stock presets follow `main`. A variant has its own
folder and downloads its own copies of those. Architecture, KV, context steps
and drafts are the stock preset's. A preset without `UD-*` tiers is advised on
all its own tiers.
Boundary: a build without these presets that opens a profile bound to one
shows the sheet's fallback preset (Qwen 3.8).

## Key Files

| File | Responsibility |
|---|---|
| `ModelProxy/Models/SplashPreset.swift` | Preset catalog (`qwen3.8-27b`, `qwen4-35b-a3b`, `muse-glimmer-1.5-30b`, `mistral-5-nano`), verified HF file manifests, `SplashPresetBinding`, `SplashEngramMode`, custom-directory path resolution & missing-file inspection |
| `ModelProxy/Models/SplashUncensoredPresets.swift` | The four de-censored variants (`qwen3.8-27b-uncensored`, `qwen4-35b-a3b-uncensored`, `muse-glimmer-1.5-30b-uncensored`, `mistral-5-nano-uncensored`), each of its own files at a pinned revision |
| `ModelProxy/Models/SplashSettings.swift`, `ModelProxy/Models/SplashStorage.swift` | `SplashProfile.preset` binding, `SplashStorage.modelsDirectory`, dynamic `serveArguments(port:storage:)`, path-free `defaultSeeded` |
| `ModelProxy/Services/SplashVRAMAdvisor.swift` | Unified Memory / wired-limit VRAM budget math (KV term per format), quant, Engram, KV-format and window-step recommender (the step since 2026-12-29, given up before the weights), the memory − 8 GB budget and its 6 GB retry (2026-12-16), KV-below-best, tight-memory and `contextBelowAdvisory` (under 200K) notices & per-preset Splash version gating: `>= 1.7.6` for Qwen 4 (2026-12-15), `>= 1.9.3` for Mistral 5 Nano (2026-12-29) |
| `ModelProxy/Services/SplashModelDownloader.swift` | Live HF tree metadata resolution, free-space preflight, HTTP `Range` resumable `.zgate-part` streaming, chunked SHA-256 verification |
| `ModelProxy/Services/WiredLimitService.swift` | `hw.memsize` & `iogpu.wired_limit_mb` probing, LaunchDaemon plist generation/inspection, admin-privileged session/persistent apply & reset |
| `ModelProxy/Views/SplashPresetSheet.swift`, `ModelProxy/Views/SplashWiredLimitSection.swift`, `ModelProxy/Views/SplashTabView.swift`, `ModelProxy/Views/SplashStorageSection.swift` | Preset configurator & VRAM breakdown sheet, inline download progress & missing-file guard, custom models directory picker, macOS wired-VRAM adjustment UI |

## Boundary Conditions

- Custom/legacy profiles (`preset == nil`, including existing `/Volumes/ssd/ai/llm-models/froggeric/...` profiles) decode and launch identically to previous releases.
- `extraArgs` on a preset-backed profile still emit last and override preset/storage flags.
- `WiredLimitService` clamps OS reserve to `>= 6 GB` (and wired limit `>= 4096 MB`) so an accidental edit can never starve macOS kernel memory at boot.
- All downloader network I/O and `WiredLimitService` privileged commands sit behind injectable `Deps` closures; unit tests never hit Hugging Face, `osascript`, `sysctl -w`, or `/Library/LaunchDaemons`.

## Change History

| Date | Change |
|---|---|
| 2026-12-04 | Initial implementation: Qwen 3.8 27B & Qwen 4 35B-A3B Unsloth Dynamic GGUF presets, custom-SSD resumable HF downloader, VRAM/Engram recommender, fork/version gates, and persistent `iogpu.wired_limit_mb` LaunchDaemon tool |
| 2026-12-15 | Eight-bit cap and warning removed; the flat KV headroom became a computed KV cache term with a per-model format; the preset window is served and written. See `2026-12-15-splash-kv-cache-context.md` |
| 2026-12-25 | Muse Glimmer 1.5 30B preset: eight-tier unsloth UD ladder, Meta INT4 assistant draft, new KV format `q4_gs32_zpf16` (`SplashKVFormat`/`SplashKVChoice`); KV bytes/token `/status`-calibrated the same day — 13,312 BF16 (engine-exact) / 6,864 INT8 / 4,160 4-bit — and a 64 MiB fit tolerance on the reserve ceiling so a weight tier is not dropped over a rounding-sized overshoot. The readiness deadline in `SplashManager` became silence-based (every engine output line slides it; a hung engine still dies in 120 s), so Muse's ~6-minute Neural Engine first start survives; `logLineCount:` is the test seam |
| 2026-12-29 | Mistral 5 Nano 95B A7B preset: six-tier Unsloth ladder `UD-IQ2_XXS` → `UD-Q8_K_XL`, tlwu's DFlash 2 draft, native FP8 KV (INT8 only); Vision gives way before the tier on this model only. See `2026-12-29-preset-context-steps-design.md` |
| 2026-12-30 | Four de-censored variants join the catalog after the stock models, one per model, each file at a pinned revision; a preset without `UD-*` tiers is advised on all its own tiers. Spec: `docs/specs/2026-12-30-uncensored-variants-design.md`. |
