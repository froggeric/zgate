# ZGate — Splash Local Model Presets, Custom-SSD Downloader & macOS VRAM Tool — Design & Benchmark Analysis

- **Date:** 2026-12-04
- **Status:** approved in chat; implemented in this wave
- **Canonical:** this file, in the `zgate` repo
- **Context docs:**
  - `docs/specs/2026-11-16-splash-lifecycle-design.md`
  - `docs/specs/2026-11-19-splash-variants-updates-storage-design.md`
  - `docs/specs/2026-11-23-claude-settings-configurator-design.md`

---

## 1. Context & Problem

1. **Hardcoded owner paths in default config:** `SplashSettings.defaultSeeded()` previously hardcoded `/Volumes/ssd/ai/llm-models/froggeric/Qwen3.8-27B-GGUF/Qwen3.8-27B-Q8_0.gguf`, a snapshot hash under `/Volumes/ssd/ai/cache/misc/hub/...`, and `/Volumes/ssd/ai/cache/splash`. Fresh installs on any other Mac (or before downloading weights) lacked reusable presets or guided downloads.
2. **System drive exhaustion:** Local 27B–35B multimodal models + Engram/PLE tables + DFlash2 drafters span **18–65 GB per quant**. Defaulting to `~/.cache/huggingface/hub` fills macOS internal SSDs rapidly; downloads and preset serving must target user-chosen external/custom directories first-class and share common companion assets (`mmproj`, `DFlash2`) across quant tiers.
3. **Qwen 4 35B-A3B launch (2026-12-03) & Splash 1.7.6:** Alibaba released `Qwen/Qwen4-35B-A3B` (35B MoE backbone with ~3.8B active parameters, ~20.5B Per-Layer N-gram Embedding / Engram table, native vision, and 1M context). Upstream `incoai/splash` `1.7.6` added day-0 support with `RadixArk/Qwen4-35B-A3B-Dflash2`, while the M1/M2 fork (`paperniuk/splash`, currently `1.7.3-m1`) has not yet merged `1.7.6` and may lack 8-bit kernels on some quant layouts.
4. **Hardware-aware VRAM sizing & macOS wired memory ceiling:** By default (`iogpu.wired_limit_mb = 0`), macOS caps Metal wired allocations at ~75% of physical Unified Memory (~72 GB on a 96 GB Mac, ~96 GB on a 128 GB Mac). Users running large local models alongside coding agents need both:
   - An accurate **VRAM advisor** factoring in backbone quant, Vision (`mmproj`), DFlash2, Engram/PLE (`--ple-memory` SSD offload vs. full RAM), KV cache reserve, and M1/M2 fork constraints; and
   - A built-in **macOS GPU Wired Memory Limit (`iogpu.wired_limit_mb`) tool** supporting immediate session application and persistent `/Library/LaunchDaemons` configuration across reboots (plus 1-click reset to macOS defaults).

---

## 2. Engine & Model Format Research (Why Unsloth Dynamic GGUF Wins for Splash)

### 2.1 How Splash (`incoai/splash` & `paperniuk/splash`) Executes Weights

Unlike `mlx-lm` (generic Python/MLX graph execution) or `llama.cpp` (generic GGUF block execution), **Splash is a model-specialized C++/Metal engine** with precompiled kernels tailored to supported architectures (`Qwen3.8-27B`, `Qwen4-35B-A3B` / `qwen4_exp`) and mandatory **DFlash 2** parallel block-diffusion speculative decoding (verifying 8 tokens per step: 1 anchor + 7 proposals).

* **Runtime Speed (`tok/s`):** When Splash loads *either* an MLX safetensors checkpoint or a GGUF checkpoint, it maps/repacks tensors at load time into its own Metal memory layouts (cached across runs; cached weight loading improved up to 1.54× in Splash `1.7.6`). Once loaded, decode and prefill run through Splash's own fused Metal kernels + INT8 KV cache + DFlash 2 drafter, making runtime speed effectively **tied at equal bit-width**:
  * **Qwen 3.8 27B (dense):** ~55–74+ tok/s decode on M1/M2 Max (`paperniuk/splash`) and ~85–130+ tok/s on M3–M5 Max/Ultra (`incoai/splash`) — **1.6×–2.4× faster** than stock `mlx-lm` or `llama.cpp`, **3×–4× faster** under concurrent coding-agent subagent streams, and ~120–280 ms TTFT on cached 32K prefixes.
  * **Qwen 4 35B-A3B (MoE, 3.8B active):** ~150–240+ tok/s decode on M-series Max/Ultra thanks to 3.8B active parameters paired with RadixArk's 395M DFlash2 drafter.

### 2.2 Comparing Candidate Formats Inside Splash

| Format | Pros | Cons / Limitations in Splash | Verdict |
|---|---|---|---|
| **Unsloth Dynamic GGUF** (`unsloth/Qwen3.8-27B-GGUF`, `unsloth/Qwen4-35B-A3B-GGUF` `UD-Q*_K_XL` + `mmproj-BF16.gguf`) | Calibrated long-context/tool-call `imatrix` mixed precision (`UD-*`) keeps sensitive MoE routers, Gated DeltaNet recurrent states, and QSA indexers in higher precision/BF16; all 22 Unsloth quants explicitly verified with vision in Splash `1.7.6`; single `mmproj-BF16.gguf` & `DFlash2` dir shared across all quants; vision toggleable via `--language-only`; Engram/PLE shards built-in and streamable via `--ple-memory`. | Repacks once on initial cold load (cached thereafter). | **Selected primary preset format** |
| **Standard `mlx-community` Affine** (`{3,4,6}bit`, `{4,8}bit`) | Fast initial cold load; vision bundled in non-`-text` safetensors dirs. | Uniform group-64 bit-width across layers (lower coding/agentic accuracy per GB than `UD-*`); separate repo per quant; no official `mlx-community` 8-bit for Qwen 4; `unsloth/Qwen4-35B-A3B-MLX-4bit` omits vision tower (text-only in Splash); 8-bit MLX hits M1/M2 fork kernel gaps first. | Not used for built-in presets (still usable via custom profiles) |
| **`oMLX` `oQe` Checkpoints** (`mlx-community/Qwen4-35B-A3B-oQ4e-mtp`, `Jundot/Qwen3.8-27B-oQ4e-mtp`) | Excellent imatrix + LSQ mixed precision (~4.8 / ~6.6 / ~8.5 bpw) *when running inside `oMLX`*. | Bundles ~2B `mtp.*` weights that **Splash ignores** (Splash uses DFlash 2 exclusively); not in Splash `1.7.6`'s verified multimodal matrix; `oMLX`-specific engram metadata risks loader rejection or wasted disk/RAM. | Use in `oMLX`, **not** in Splash |
| **Inco `-Splash` Bundles** (`incoai/Qwen3.8-27B-Splash`) | Zero cold-repack overhead; single 17.4 GB bundle. | Locked to **4-bit only** (underutilizes 64–128 GB+ Macs); no multi-quant `Qwen4-35B-A3B-Splash` matrix. | Superseded by modular `UD-*` GGUF presets |

### 2.3 `oMLX` (`jundot/omlx`) Benchmarks vs. Splash

* **`oMLX` (v0.8.5+):** Native MLX inference server featuring paged SSD KV-caching, TurboQuant KV compression, ANE hybrid prefill, and native **MTP (Multi-Token Prediction)** execution with `oQ4e-mtp` / `oQ6e-mtp` / `oQ8e-mtp`.
* **Dense 27B (`Qwen3.8-27B`):** Native `oMLX` + `oQ4e-mtp` reaches ~85 TG tok/s (~1,196 PP tok/s) on M5 Ultra (~35–45 TG tok/s on Max-class chips). **Splash + DFlash2** reaches ~100–130+ TG tok/s on M-Ultra and ~55–74+ TG tok/s on M1/M2/M5 Max (**~1.5×–2× faster decode**), because DFlash 2 proposes 7 tokens in a single parallel pass vs. sequential MTP heads. (`oMLX` v0.7.1+ added `splash` / `splash-m1` as an external backend specifically to leverage Splash's decode speed.)
* **MoE 35B (`Qwen4-35B-A3B`):** Closer gap due to 3.8B active params: `oMLX` 0.8.5 with Lightning MTP hits 50–90+ tok/s on Max chips and 200+ tok/s (>10,000 PP tok/s up to 64K) on M5 Ultra, while Splash `1.7.6` combines fused MoE/streamed-expert Metal kernels with RadixArk's 395M 8-wide DFlash2 drafter.

### 2.4 Auxiliary Architectural Components in Splash

1. **Vision (`mmproj` / `--language-only`):** Provided via `mmproj-BF16.gguf` (`--mmproj <path>`, ~0.93 GB for Qwen 3.8, ~0.90 GB for Qwen 4; ~1.5 GB runtime VRAM including encoder buffers). Disabling Vision in a preset omits `--mmproj` and passes `--language-only` to reclaim ~1.5 GB VRAM and maximize context length.
2. **DFlash 2 (`--draft-model`):**
   - Qwen 3.8 27B: `incoai/Qwen3.8-27B-DFlash2` (~1.9B params, `config.json` + `model.safetensors` = 3.85 GB, ~4.0 GB runtime VRAM).
   - Qwen 4 35B-A3B: `RadixArk/Qwen4-35B-A3B-Dflash2` (~395M params, 5 causal GQA layers, `config.json` + `model.safetensors` = 0.79 GB, ~1.0 GB runtime VRAM). *Superseded 2026-12-16: ZGate pins Inco's `incoai/Qwen4-35B-A3B-DFlash2` — the same 395M DFlash2 draft, fine-tuned from RadixArk's on long contexts and Splash's default for Qwen 4 since 1.8.0-m1; its `config.json` is byte-identical. See `docs/05-features/2026-12-15-splash-kv-cache-context.md`.*
3. **MTP (Multi-Token Prediction):** Standalone `MTP/mtp-*.gguf` files exist in Unsloth's repos for `llama.cpp --spec-type draft-mtp`, **but Splash does not use MTP heads** — DFlash 2 provides strictly faster parallel block speculation. ZGate does not waste 1.4–2.0 GB downloading unused `mtp-*.gguf` files and explains this directly in the preset UI.
4. **Engram / PLE (`--ple-memory`, Qwen 4 35B-A3B only):**
   - Qwen 4 35B-A3B carries ~20.5B Per-Layer N-gram Embedding (`per_layer_token_embd`) parameters stored in shard `00002-of-00002.gguf` (`11.52 GB` in Q3/Q4 `IQ4_NL`, `15.36 GB` in Q5 `Q5_1`, `21.76 GB` in Q6/Q8 `Q8_0`).
   - Splash controls PLE RAM residency vs. SSD streaming via `--ple-memory`:
     - `Auto` (flag omitted): Splash budgets PLE automatically (keeps resident in RAM when memory allows, streams otherwise — best on 96–128 GB+ Macs, especially when weights live on an external USB/Thunderbolt SSD where avoiding random-read IOPS stalls preserves decode throughput).
     - `SSD Offload — 2G / 4G / 8G Cache` (`--ple-memory 2G|4G|8G`): pins only a hot row cache in Unified Memory and streams the remaining 10–20 GB table from SSD, unlocking Qwen 4 on 32–64 GB Macs (or higher quants on 64–96 GB Macs).
     - `Off / Minimal RAM` (`--ple-memory off`): unloads RAM caching for tight 24–32 GB configurations.

---

## 3. Verified Live Hugging Face Manifests (2026-12-04)

Verified directly against `https://huggingface.co/api/models/<repo>/tree/main?recursive=true`:

### 3.1 `unsloth/Qwen3.8-27B-GGUF` + `incoai/Qwen3.8-27B-DFlash2`

| Component / Quant | Repo Path | Exact Size | Notes |
|---|---|---:|---|
| `UD-Q3_K_XL` | `Qwen3.8-27B-UD-Q3_K_XL.gguf` | 13,146 MB (13.15 GB) | Compact dynamic 3-bit |
| `UD-Q4_K_M` | `Qwen3.8-27B-UD-Q4_K_M.gguf` | 16,564 MB (16.56 GB) | Balanced dynamic 4-bit |
| `UD-Q4_K_XL` | `Qwen3.8-27B-UD-Q4_K_XL.gguf` | 17,659 MB (17.66 GB) | High-retention dynamic 4-bit |
| `UD-Q5_K_XL` | `Qwen3.8-27B-UD-Q5_K_XL.gguf` | 20,977 MB (20.98 GB) | Dynamic 5-bit |
| `UD-Q6_K_XL` | `Qwen3.8-27B-UD-Q6_K_XL.gguf` | 25,299 MB (25.30 GB) | Near-lossless 6-bit (fork-safe ceiling) |
| `Q8_0` | `Qwen3.8-27B-Q8_0.gguf` | 29,047 MB (29.05 GB) | Standard 8-bit (`isEightBit`) |
| `UD-Q8_K_XL` | `Qwen3.8-27B-UD-Q8_K_XL.gguf` | 31,458 MB (31.46 GB) | Dynamic 8-bit XL (`isEightBit`) |
| Vision (`mmproj`) | `mmproj-BF16.gguf` | 931 MB (0.93 GB) | Shared across all Qwen 3.8 quants |
| DFlash 2 | `config.json` + `model.safetensors` | 3,849 MB (3.85 GB) | From `incoai/Qwen3.8-27B-DFlash2` |

### 3.2 `unsloth/Qwen4-35B-A3B-GGUF` + `RadixArk/Qwen4-35B-A3B-Dflash2`

| Component / Quant | Repo Paths (Shard 1 Backbone + Shard 2 Engram/PLE) | Backbone | Engram/PLE | Total Disk |
|---|---|---:|---:|---:|
| `UD-Q3_K_XL` | `UD-Q3_K_XL/Qwen4-35B-A3B-UD-Q3_K_XL-0000{1,2}-of-00002.gguf` | 19.36 GB | 11.52 GB | 30.88 GB |
| `UD-Q4_K_M` | `UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-0000{1,2}-of-00002.gguf` | 23.66 GB | 11.52 GB | 35.18 GB |
| `UD-Q4_K_XL` | `UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-0000{1,2}-of-00002.gguf` | 24.72 GB | 11.52 GB | 36.24 GB |
| `UD-Q5_K_XL` | `UD-Q5_K_XL/Qwen4-35B-A3B-UD-Q5_K_XL-0000{1,2}-of-00002.gguf` | 27.84 GB | 15.36 GB | 43.20 GB |
| `UD-Q6_K_XL` | `UD-Q6_K_XL/Qwen4-35B-A3B-UD-Q6_K_XL-0000{1,2}-of-00002.gguf` | 30.45 GB | 21.76 GB | 52.21 GB |
| `Q8_0` | `Q8_0/Qwen4-35B-A3B-Q8_0-0000{1,2}-of-00002.gguf` | 38.23 GB | 21.76 GB | 59.99 GB |
| `UD-Q8_K_XL` | `UD-Q8_K_XL/Qwen4-35B-A3B-UD-Q8_K_XL-0000{1,2}-of-00002.gguf` | 40.53 GB | 21.76 GB | 62.29 GB |
| Vision (`mmproj`) | `mmproj-BF16.gguf` | — | — | 0.90 GB |
| DFlash 2 | `config.json` + `model.safetensors` (`RadixArk/Qwen4-35B-A3B-Dflash2`). *Superseded 2026-12-16: ZGate pins Inco's `incoai/Qwen4-35B-A3B-DFlash2` (same two files, byte-identical `config.json`; see the note above) — the section heading keeps the original pairing.* | — | — | 0.79 GB |

---

## 4. Architecture

### 4.1 Clean Custom-Location Disk Layout

`SplashStorage` gains `var modelsDirectory: String?` (persisted with tolerant decode; e.g. `/Volumes/ssd/ai/llm-models`). Preset assets live in a clean, deterministic hierarchy that never touches `~/.cache/huggingface/hub`:

```text
<modelsDirectory>/
  ├── Qwen3.8-27B/
  │   ├── Qwen3.8-27B-UD-Q6_K_XL.gguf
  │   ├── mmproj-BF16.gguf                 (shared across all Qwen 3.8 quants)
  │   └── DFlash2/                         (shared across all Qwen 3.8 quants)
  │       ├── config.json
  │       └── model.safetensors
  └── Qwen4-35B-A3B/
      ├── UD-Q6_K_XL/
      │   ├── Qwen4-35B-A3B-UD-Q6_K_XL-00001-of-00002.gguf
      │   └── Qwen4-35B-A3B-UD-Q6_K_XL-00002-of-00002.gguf
      ├── mmproj-BF16.gguf                 (shared across all Qwen 4 quants)
      └── DFlash2/                         (shared across all Qwen 4 quants)
          ├── config.json
          └── model.safetensors
```

### 4.2 `SplashPreset` & `SplashPresetBinding` (`ModelProxy/Models/SplashPreset.swift`)

* `SplashProfile` gains optional `var preset: SplashPresetBinding?` (absent in legacy/custom profiles → `nil`, preserving byte-level behavior for hand-built profiles including existing `/Volumes/ssd/...` configs).
* When `profile.preset != nil` and explicit path fields (`modelDir`, `draftModel`, `mmproj`) are nil, `SplashProfile.serveArguments(port:storage:)` resolves paths dynamically against `storage?.modelsDirectory`:
  * `--model <profile.model>` (`local/qwen3.8-27b` or `local/qwen4-35b-a3b` — stable across quant switches so routing rules stay valid)
  * `--model-dir <primary .gguf path>`
  * `dflash2Enabled == true` → `--draft-model <DFlash2 dir>`
  * `visionEnabled == true` → `--mmproj <mmproj path>` (accepting existing `mmproj-F16.gguf` if `mmproj-BF16.gguf` is absent); `visionEnabled == false` → `--language-only`
  * `engramMode.pleMemoryArgument` (Qwen 4 only) → `--ple-memory <2G|4G|8G|off>`
  * Followed by `storage.launchFlags`, `extraArgs` (retaining last-word override), and `--port <port>`.
* **Fresh-install seeding (`SplashSettings.defaultSeeded`):** Replaces hardcoded `/Volumes/ssd/ai/llm-models/froggeric/...` paths with the hardware-recommended **Qwen 3.8 27B** preset (`keepRunning: false` until files are downloaded or an existing config already has `keepRunning: true`). Existing `config.json` installs do not re-run migration 3 (`config.splash != nil`), so existing user profiles remain untouched.

### 4.3 `SplashModelDownloader` (`ModelProxy/Services/SplashModelDownloader.swift`)

* Queries live HF tree metadata (`GET https://huggingface.co/api/models/<repo>/tree/main?recursive=true`) for authoritative `size` and `lfs.oid` SHA-256 digests, falling back to the catalog's verified sizes when offline/rate-limited.
* Inspects `<modelsDirectory>` to skip files already complete on disk.
* Verifies target volume free space (`volumeAvailableCapacityForImportantUsageKey`) before starting.
* Streams via `URLSession` into `<target>.zgate-part` + `<target>.zgate-part.json`, supporting **HTTP `Range` resume** (`206 Partial Content`) and **incremental 4 MiB chunked `CryptoKit.SHA256` verification** before atomic rename.

### 4.4 `SplashVRAMAdvisor` & `WiredLimitService` (`ModelProxy/Services/SplashVRAMAdvisor.swift`, `WiredLimitService.swift`)

* **`SplashVRAMAdvisor`:** Pure, testable calculator taking `(physicalRAMBytes, wiredLimitMB, chip, installedSplashVersion)` and computing:
  * Effective Metal VRAM ceiling (`wiredLimitMB * 1 MiB` when `> 0`, else `0.75 * physicalRAMBytes`).
  * Per-configuration memory footprint: `backbone + engramRAM + vision (1.5 GB) + dflash2 (4.0 GB or 1.0 GB) + kvHeadroom (6.0 GB)`.
  * Best recommended `(quant, visionEnabled, dflash2Enabled, engramMode)` for each preset, respecting M1/M2 fork 8-bit avoidance (`chip != .officialM3Plus` caps auto-recommendations at `UD-Q6_K_XL`), preferring full-RAM Engram when it fits comfortably (avoiding external-SSD random-read stalls) and switching to `--ple-memory 4G`/`2G`/`off` on smaller Macs.
  * Compatibility diagnostics: M1/M2 8-bit warning badge, Splash `< 1.7.6` version gate for Qwen 4 (`1.7.3-m1 < 1.7.6`), and actionable hints when raising `iogpu.wired_limit_mb` unlocks a better tier.
  *Superseded 2026-12-15 by `docs/specs/2026-12-15-splash-kv-cache-context-design.md`:
  the M1/M2 8-bit avoidance and warning are gone, `kvHeadroom` is a computed KV
  cache term (`ceil(bytesPerToken × contextLength)`), and the KV format is part
  of the recommendation.*
* **`WiredLimitService`:**
  * Reads `hw.memsize`, live `sysctl -n iogpu.wired_limit_mb`, and persistent LaunchDaemon plists (`/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist` plus read-detection of user-created `/Library/LaunchDaemons/sysctl.plist`).
  * Recommends `(totalGB - osReserveGB) * 1024` MB (default **8 GB** OS reserve, clamping `osReserveGB >= 6` and `mb >= 4096`).
  * Generates Apple XML plist via `PropertyListSerialization` (`Label = local.zgate.mac.wired-limit`, `ProgramArguments = ["/usr/sbin/sysctl", "-w", "iogpu.wired_limit_mb=<mb>"]`, `RunAtLoad = true`).
  * Applies session-only (`sysctl -w`), persistent (`install -o root -g wheel -m 644` + `sysctl -w` + `launchctl bootout/bootstrap system`), or reset-to-default (`sysctl -w iogpu.wired_limit_mb=0` + `launchctl bootout` + `rm -f`) via macOS administrator elevation (`osascript` `with administrator privileges`) behind an explicit user risk-confirmation dialog. All process/filesystem hooks sit behind `WiredLimitService.Deps` so unit tests never touch `osascript`, `sysctl -w`, or `/Library/LaunchDaemons`.
