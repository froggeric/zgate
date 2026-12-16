# Splash KV Cache Fidelity, Per-Model Context & 8-Bit Recommendations — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers-extended-cc:subagent-driven-development (recommended) or superpowers-extended-cc:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the M1/M2 8-bit cap, give each Splash preset a KV cache format (BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B) with a computed KV memory term and a notice when INT8 is served, and serve and write each preset's own context window (262,144 and 1,000,000).

**Architecture:** The catalog carries the new data (`kvFormats`, `kvBytesPerToken`, `contextLength`), the binding stores the user's `kvCache` choice, `serveArguments` emits `--kv-format` / `--max-context`, `SplashVRAMAdvisor` computes the KV term and resolves the format, `SplashManager` passes the resolved pair at spawn, the sheet and tab show it, and the Claude Code settings writer gains one fallback rung. No new type outside `SplashPreset.swift`; every change is covered by a pure-function Swift Testing test.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (`@Suite`, `@Test`, `#expect`, `#require`), splash-m1 1.8.2-m1 (`--kv-format {int8,bf16,nvfp4}`, `--max-context TOKENS`, `/status`, `/v1/models`).

**Spec:** `docs/specs/2026-12-15-splash-kv-cache-context-design.md` (approved 2026-12-15). Site map used to locate the code: `/tmp/zgate-work/research/code-splash.md`; flag texts: `/tmp/zgate-work/research/splash-serve-help.txt`. Every line number below was opened in the working tree at commit `c9f0a73` (2.13 build 1); where a task edits the same lines an earlier task already moved, the task says so and gives verbatim old/new text instead.

## Global Constraints

- **Tests** are Swift Testing (`@Suite`, `@Test`, `#expect`, `#require`). Sources live in `ModelProxyTests/` but compile into the **ZGateTests** target: filter with `ZGateTests/<Suite>`, never `ModelProxyTests/<Suite>` (that filter matches nothing and passes vacuously). Every verify command is `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/<Suite> 2>&1 | tail -15`, and the expected output names the tests that pass.
- **Hand-written Codable:** `SplashPresetBinding.init(from:)` gives tolerant defaults; `SplashProfile` has custom `init(from:)` / `encode(to:)`. A new field decodes with `decodeIfPresent` and a default, and is covered by `roundTripIsLossless` (Task 2 adds an explicit non-default round trip).
- **`serveArguments` and `launchArguments` stay equal for plain profiles** (`ModelProxyTests/ConfigMigrationTests.swift:353-362`): both gain the same two optional parameters, both default nil, both emit nothing for a profile without a preset.
- **`extraArgs` keep the last word:** a new flag is emitted only when `extraArgs` carries neither `--flag` nor `--flag=…` (the `--ple-memory` pattern, `ModelProxy/Models/SplashSettings.swift:108-113`).
- **The manager guard stays files-only** (`ModelProxy/Services/SplashManager.swift:307-316`); the new notice never blocks Start (`blocksStart` stays true only for `.splashVersionTooOld`). The Qwen 4 `>= 1.7.6` gate is unchanged.
- **Not changed, by the owner's word:** `--cached-states`, `--state-format`, `--max-memory`, `--prefill-mode`. No flag is passed above `contextLength` (above the native window Splash turns YaRN on).
- **One verification script for the whole plan** (Task 10): every suite the plan touches, one tally line each, run once per change, never per suite-by-suite re-runs inside a task.
- **Read the exact lines before any Edit; `old_string` must match verbatim** (en dashes in the summaries are U+2013). Mechanical edits go through the script the task gives.
- **Scope of this plan's writes:** only the files named in each task. `CHANGELOG.md` is left to the release. Never touch `~/Library/Application Support/ZGate`, `~/.claude/settings.json`, `/Volumes/ssd/ai/bench`, `/tmp/zgate-work/automode-probe` (read-only use of `/Volumes/ssd/ai/bench/results` in Task 8 is allowed). Never print `$ANTHROPIC_AUTH_TOKEN` or any environment variable.
- **Commit steps:** each task ends with a commit step. Those commands run **only on the execution branch and only if the owner chooses commits at handoff**; the planning step committed nothing, and an executor told not to commit skips the step and records the task as done-without-commit.
- **Task map against the spec:** §4.1 → Task 1; §4.2 catalog/binding + §4.6 `contextLength` → Task 2; §4.2 flags → Task 3; §4.3–4.5 advisor → Task 4; §4.2 spawn → Task 5; §4.5 UI + §4.6 menu label → Task 6; §4.6 writer → Task 7; §4.7 → Task 8; §8 → Task 9; §6 → Task 10, which runs last; §4.8, the model budget without a wired limit (owner 2026-12-16) → Task 11; Qwen 4's draft and the re-pinned shard-1 digests (owner 2026-12-16) → Task 12, both after Task 9 and before Task 10. Item 1 is its own task because the catalog's `isEightBit` has its only readers in the advisor: deleting the field and its two reads must land in one commit for the tree to build.

**User decisions (already made):**
- D1: default KV format per model — BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B (its trained format).
- D2: when memory is short, weight precision gives way last — the KV format drops (to INT8) before the weight tier, with a visible notice.
- §9 settled: Vision stays on, the weight tier gives way first (48 GiB, Qwen 3.8 → `UD-Q5_K_XL` + INT8 + Vision on, not Q6 + Vision off).
- "Top fork-safe tier" summaries become "near-lossless coding and agentic quality"; the four 8-bit rows become "Uniform 8-bit, all tensors" / "Maximum-precision dynamic 8-bit" (+ "Q8_0 Engram" for Qwen 4).
- `--cached-states`, `--state-format`, `--max-memory`, `--prefill-mode` are not changed.

**Readings of the spec this plan applies (recorded so a reviewer can object):**
- §4.4's floor line "smallest quant, Engram off, then Vision off, best KV format that fits" is implemented as today's tight passes held to the smallest quant: Engram `.off`, Vision on then off, the first KV format that fits; when nothing fits, Vision off with the **fewest-bytes** format (INT8 for Qwen 3.8, NVFP4 for Qwen 4) is returned anyway, reason "Minimum footprint preset (exceeds current GPU memory budget)". *Ruled 2026-12-16 (final review, commit 8d9f5eb): when nothing fits, the KV format is the fewest-bytes one (`SplashPreset.smallestKVFormat`), the same in the floor and at the spawn.*
- §4.4's loops are implemented exactly as written (`for engram { for kv { … } }`). For the catalog's constants the two possible nestings pick the same candidate, because Qwen 4's best format (NVFP4) is also its smallest and Qwen 3.8 has one Engram mode.
- §4.6's menu label keeps the text "262K ctx": the label divides by 1,000 (262,144 → 262K). Splash's K = 1024 is the `--max-context` parser's unit; the flag itself gets the plain token count.
- `resolveKVFormat` keeps the user's explicit choice even when it does not fit (the `.exceedsVRAMCeiling` advisory says so); it falls back to Auto only for a format the model does not offer.
- The recommended binding stores `kvCache: .auto`, so raising the wired limit restores the better format at the next spawn without editing the profile; `Recommendation.kvFormat` carries the resolved format for display.

## Review Focus

1. **A stored binding without `kvCache`** (the owner's five-key bindings) → decodes as `auto` and serves BF16 / NVFP4; never a decode failure that resets the whole config. → Task 2, `bindingWithoutKVCacheKeyDecodesAsAuto` and `kvChoiceRoundTripsThroughTheConfig`.
2. **`extraArgs` carrying `--kv-format=int8`** on a preset profile → the engine serves INT8, the flag is not duplicated, and the sheet and the tab show the below-best notice. → Task 3 `extraArgsOverrideKVFormatAndMaxContextWithoutDuplicatingFlags`; Task 5 spawn case 4; Task 6 `activePresetIssuesFollowAKVFormatPinnedInExtraArgs` and `judgedBindingFollowsAKVFormatPinnedInExtraArgs`.
3. **A Qwen 4 profile on a Mac where NVFP4 does not fit** (32 GiB) → the resolution never falls to INT8 for Qwen 4 (NVFP4 is its trained and smallest format), `.exceedsVRAMCeiling` fires with the same number the sheet shows, Start stays open, and the engine serves a smaller window. → Task 4 `qwen4ResolvesNvfp4AndNeverEmitsItForQwen38` and `sheetAndCeilingWarningShareOneFitBasis`.
4. **Splash down when the settings are applied** → the writer uses the active preset's window (262,144 for Qwen 3.8, bare `local`), never 1M; a custom active profile keeps the 1,000,000 default. → Task 7 `localWindowFallsBackToTheActivePresetWhenSplashIsDown`.
5. **A context the engine clamps below the preset window** → `/v1/models` reports the smaller window and the writer's live rung still wins over the preset rung, so Claude Code gets the served window; the KV estimate keeps the preset window (the worst case). → Task 7 `theServedWindowStillWinsOverThePreset`; Task 10 live check reads `context_length` and `context_bounds.bound`.

---

### Task 1: Eight-bit gate removed (advisor + catalog)

**Goal:** Make `UD-Q8_K_XL` auto-recommended on every chip by deleting the M1/M2 gate, its warning and the `isEightBit` field, and strip the fork wording and RAM tiers from the quant summaries.

**Files:**
- Modify: `ModelProxy/Services/SplashVRAMAdvisor.swift:32-33, 40, 57-58, 114-115, 159-164, 181, 222-239, 241, 262-266`
- Modify: `ModelProxy/Models/SplashPreset.swift:139` (the field), the 14 `isEightBit:` arguments (318, 333, 348, 363, 378, 393, 408, 481, 494, 507, 520, 533, 546, 559) and the 14 summaries (317, 332, 347, 362, 377, 392, 407, 480, 493, 506, 519, 532, 545, 558)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:150-162, 196-229`, `ModelProxyTests/SplashSettingsTests.swift:35, 47`
- Depends on: nothing.

**Acceptance Criteria:**
- [ ] `SplashVRAMAdvisor.recommend(preset: .qwen38_27B, physicalRAMBytes: 96 * gib, wiredLimitMB: 0, chip: .forkM1M2).binding.quant == "UD-Q8_K_XL"`, same for `.qwen4_35B_A3B` with `engramMode == .auto`
- [ ] `grep -rn 'isEightBit\|forkEightBitWarning' ModelProxy ModelProxyTests` prints nothing
- [ ] No quant summary contains "fork", "GB" or a RAM range; the four 8-bit rows read "Uniform 8-bit, all tensors", "Maximum-precision dynamic 8-bit", "Uniform 8-bit, all tensors + Q8_0 Engram", "Maximum-precision dynamic 8-bit + Q8_0 Engram"
- [ ] `SplashSettings.defaultSeeded(physicalRAMBytes: 96 GiB, wiredLimitMB: 0, chip: .forkM1M2)` seeds `UD-Q8_K_XL`
- [ ] The Qwen 4 `>= 1.7.6` gate test still passes unchanged in its version assertions

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashSettingsTests 2>&1 | tail -15` → `recommendsEightBitOnEveryChip`, `compatibilityGatesQwen4OnOlderFork`, `seededProfileUsesRecommendedPresetWithoutHardcodedPaths` and every other test in both suites pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** In `ModelProxyTests/SplashPresetAndVRAMTests.swift` replace lines 150-162 (through the `// 96 GB M3 Max (official): 8-bit unlocked → UD-Q8_K_XL!` comment) with:

```swift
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
```

  In the same file replace line 196 (`// MARK: - Compatibility gates (Qwen4 Splash >= 1.7.6, M1/M2 8-bit warning)`) with `// MARK: - Compatibility gates (Qwen4 Splash >= 1.7.6)`, rename line 198 to `@Test func compatibilityGatesQwen4OnOlderFork() {`, delete lines 215-218 (the `#expect(oldForkIssues.contains { if case .forkEightBitWarning("UD-Q8_K_XL") … })` block) and change the comment on line 220 to `// Once fork updates to 1.7.6-m1 and the quant fits, zero issues on 96 GB.`

  In `ModelProxyTests/SplashSettingsTests.swift` change line 35 to `#expect(active.preset?.quant == "UD-Q8_K_XL")` and line 47 to `"--model-dir", "/Volumes/ssd/ai/llm-models/Qwen3.8-27B/Qwen3.8-27B-UD-Q8_K_XL.gguf",`.

- [ ] **Step 2: Run to verify the rename fails.** Run the Verify command. Expected: build failure (`forkEightBitWarning` still exists, so the build passes; the test `recommendsEightBitOnEveryChip` fails with `Expectation failed: (m2Max96_q38.binding.quant → "UD-Q6_K_XL") == "UD-Q8_K_XL"` and `seededProfileUsesRecommendedPresetWithoutHardcodedPaths` fails the same way).

- [ ] **Step 3: Edit the advisor.** `ModelProxy/Services/SplashVRAMAdvisor.swift`, verbatim:

  Delete lines 32-33:
  ```swift
          /// Advisory warning on M1/M2 fork when an 8-bit quant is chosen.
          case forkEightBitWarning(quant: String)
  ```
  Delete line 40: `case .forkEightBitWarning(let q): return "fork8-\(q)"`. Delete lines 57-58 (the `case .forkEightBitWarning(let quant):` message). Replace lines 114-115 with:
  ```swift
      /// Picks the highest-quality Unsloth Dynamic (`UD-*`) configuration that fits
      /// within the Mac's effective GPU VRAM ceiling; 8-bit tiers are allowed on every chip.
  ```
  Replace lines 159-164 with:
  ```swift
          // UD-* tiers only, best first; Q8_0 stays out because UD-Q8_K_XL /
          // UD-Q6_K_XL allocate better. 8-bit is allowed on every chip (spec 2026-12-15 §4.1).
          let orderedQuants = preset.quants
              .filter { $0.id.hasPrefix("UD-") }
              .reversed()
  ```
  Line 181: `let reason = describeChoice(preset: preset, binding: b, chip: chip)` becomes `let reason = describeChoice(preset: preset, binding: b)`. Replace lines 222-239 with:
  ```swift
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
          return parts.joined(separator: " · ")
      }
  ```
  Line 241 becomes `/// Evaluates version and memory diagnostics for a preset configuration.`. Delete lines 262-266 (the `if chip != .officialM3Plus, … q.isEightBit { issues.append(.forkEightBitWarning(quant: q.id)) }` block). `recommend`'s and `compatibilityIssues`'s `chip:` parameters stay (callers pass them; Task 4 still needs `chip` for the version gate's `isFork`).

- [ ] **Step 4: Edit the catalog with one script.** Run from the repo root (asserts every count before writing):

```bash
python3 -I - <<'PY'
import re, pathlib
p = pathlib.Path("ModelProxy/Models/SplashPreset.swift")
s = p.read_text()
old = "    let summary: String\n    let isEightBit: Bool\n"
assert s.count(old) == 1
s = s.replace(old, "    let summary: String\n")
s, n = re.subn(r"\n[ ]+isEightBit: (?:true|false),", "", s)
assert n == 14, n
summaries = [
 ("Compact dynamic 3-bit for 24–32 GB Macs", "Compact dynamic 3-bit"),
 ("Fast, compact 4-bit dynamic quant for 32 GB+ Macs", "Fast, compact 4-bit dynamic quant"),
 ("Calibrated 4-bit XL sweet spot for 36–48 GB Macs", "Calibrated 4-bit XL sweet spot"),
 ("High-accuracy 5-bit dynamic quant for 48–64 GB Macs", "High-accuracy 5-bit dynamic quant"),
 ("Near-lossless coding/agentic quality; top fork-safe tier for 64 GB+ Macs", "Near-lossless coding and agentic quality"),
 ("Uniform 8-bit quant (check splash-m1 fork compatibility on M1/M2)", "Uniform 8-bit, all tensors"),
 ("Maximum-precision dynamic 8-bit for 64–96 GB+ M3+ Macs", "Maximum-precision dynamic 8-bit"),
 ("Compact dynamic 3-bit + IQ4_NL Engram (best with SSD offload on 24–36 GB Macs)", "Compact dynamic 3-bit + IQ4_NL Engram (best with SSD offload)"),
 ("Balanced dynamic 4-bit + IQ4_NL Engram for 36–48 GB+ Macs", "Balanced dynamic 4-bit + IQ4_NL Engram"),
 ("Calibrated 4-bit XL + IQ4_NL Engram (fits 36–48 GB w/ SSD offload, 64 GB+ full RAM)", "Calibrated 4-bit XL + IQ4_NL Engram"),
 ("High-accuracy 5-bit XL + Q5_1 Engram for 64 GB+ Macs", "High-accuracy 5-bit XL + Q5_1 Engram"),
 ("Near-lossless 6-bit XL + Q8_0 Engram; top fork-safe tier (64 GB w/ offload, 96 GB+ full RAM)", "Near-lossless coding and agentic quality + Q8_0 Engram"),
 ("Uniform 8-bit + Q8_0 Engram (check splash-m1 fork compatibility on M1/M2)", "Uniform 8-bit, all tensors + Q8_0 Engram"),
 ("Maximum-precision dynamic 8-bit + Q8_0 Engram for 96–128 GB+ M3+ Macs", "Maximum-precision dynamic 8-bit + Q8_0 Engram"),
]
for old, new in summaries:
    assert s.count(old) == 1, old
    s = s.replace(old, new)
p.write_text(s)
print("ok: isEightBit gone, 14 summaries rewritten")
PY
grep -rn 'isEightBit\|forkEightBitWarning' ModelProxy ModelProxyTests; echo "grep exit $? (1 = nothing left)"
```

  Expected: `ok: isEightBit gone, 14 summaries rewritten`, then `grep exit 1 (nothing left)`.

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: `recommendsEightBitOnEveryChip`, `compatibilityGatesQwen4OnOlderFork`, `seededProfileUsesRecommendedPresetWithoutHardcodedPaths`, `roundTripIsLossless`, `makeDefaultSeedsSplash` and the rest of both suites pass; `** TEST SUCCEEDED **`.

- [ ] **Step 6: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxy/Models/SplashPreset.swift ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/SplashSettingsTests.swift
git commit -m "feat(splash): recommend 8-bit tiers on every chip"
```

```json:metadata
{"files": ["ModelProxy/Services/SplashVRAMAdvisor.swift", "ModelProxy/Models/SplashPreset.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "ModelProxyTests/SplashSettingsTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashSettingsTests 2>&1 | tail -15", "acceptanceCriteria": ["96 GiB fork recommends UD-Q8_K_XL for both presets (engram .auto for Qwen 4)", "grep isEightBit / forkEightBitWarning over ModelProxy and ModelProxyTests prints nothing", "no summary carries fork wording or a RAM tier; the four 8-bit rows use the new texts", "defaultSeeded on 96 GiB fork seeds UD-Q8_K_XL", "Qwen 4 >= 1.7.6 version gate test still passes"], "modelTier": "standard"}
```

---

### Task 2: KV catalog and binding

**Goal:** Add `SplashKVFormat` / `SplashKVChoice`, the binding field `kvCache` with tolerant decoding, per-preset `kvFormats` and `kvBytesPerToken`, the Qwen 4 window of 1,000,000, and the context label helper.

**Files:**
- Modify: `ModelProxy/Models/SplashPreset.swift:68-105` (binding), `:166-195` (fields and helpers), `:309-312` (Qwen 3.8 catalog), `:470-474` (Qwen 4 catalog; line numbers after Task 1 removed seven lines above them — anchor on the text)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:10-37` (catalog test), `ModelProxyTests/SplashSettingsTests.swift` (two new tests)
- Depends on: Task 1 (same file).

**Acceptance Criteria:**
- [ ] `SplashPreset.qwen38_27B.kvFormats == [.bf16, .int8]`, `kvBytes(for: .bf16) == 17_179_869_184`, `kvBytes(for: .int8) == 8_589_934_592`, `kvBytes(for: .nvfp4) == nil`
- [ ] `SplashPreset.qwen4_35B_A3B.contextLength == 1_000_000`, `kvFormats == [.nvfp4, .bf16, .int8]`, `kvBytes(for: .nvfp4) == 6_400_000_000`, `.bf16` 21_120_000_000, `.int8` 11_040_000_000
- [ ] A binding JSON with exactly the five stored keys decodes with `kvCache == .auto`; `"kvCache":"fp8"` decodes as `.auto` too
- [ ] A binding with `kvCache: .nvfp4` round-trips through `AppConfig` and the encoded config carries `"kvCache":"nvfp4"`
- [ ] `SplashKVChoice(overrideIn:)` parses `--kv-format X` and `--kv-format=X`, last one wins, `auto` / unknown / absent → nil
- [ ] `SplashPreset.contextLabel(262_144) == "262K ctx"`, `(1_000_000) == "1M ctx"`, `(131_072) == "131K ctx"`

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashSettingsTests 2>&1 | tail -15` → `catalogIncludesQwen38AndQwen4WithVerifiedDigests`, `extraArgsKVOverrideIsParsedInBothForms`, `menuLabelDerivesFromThePresetWindow`, `bindingWithoutKVCacheKeyDecodesAsAuto`, `kvChoiceRoundTripsThroughTheConfig`, `roundTripIsLossless` and the rest pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** In `ModelProxyTests/SplashPresetAndVRAMTests.swift`, inside `catalogIncludesQwen38AndQwen4WithVerifiedDigests` replace line 14 (`#expect(q38.contextLength == 262_144)`) with:

```swift
        #expect(q38.contextLength == 262_144)
        #expect(q38.kvFormats == [.bf16, .int8])
        #expect(q38.kvBytes(for: .bf16) == 17_179_869_184)        // 16 GiB at 262,144
        #expect(q38.kvBytes(for: .int8) == 8_589_934_592)         // 8 GiB
        #expect(q38.kvBytes(for: .nvfp4) == nil)                  // Qwen 3.8 has no NVFP4
        #expect(q38.contextLabel == "262K ctx")
```

  Replace line 20 (`#expect(q4.contextLength == 1_048_576)`) with:

```swift
        #expect(q4.contextLength == 1_000_000)                    // what Splash's 1M means (spec §4.6)
        #expect(q4.kvFormats == [.nvfp4, .bf16, .int8])
        #expect(q4.kvBytes(for: .nvfp4) == 6_400_000_000)
        #expect(q4.kvBytes(for: .bf16) == 21_120_000_000)
        #expect(q4.kvBytes(for: .int8) == 11_040_000_000)
        #expect(q4.contextLabel == "1M ctx")
```

  After the `for preset in SplashPreset.catalog { … }` loop (line 36) and before the closing brace add:

```swift
        for preset in SplashPreset.catalog {
            for format in preset.kvFormats {
                #expect((preset.kvBytesPerToken[format] ?? 0) > 0, "\(preset.id) \(format.rawValue)")
            }
        }
        #expect(SplashPreset.contextLabel(131_072) == "131K ctx")
```

  Add two tests to the same suite (after `extraArgsOverridePleMemoryWithoutDuplicatingFlag`, line 107):

```swift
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
```

  In `ModelProxyTests/SplashSettingsTests.swift` add after `decodeToleratesPartialSplashObject` (line 90):

```swift
    @Test func bindingWithoutKVCacheKeyDecodesAsAuto() throws {
        // The owner's stored bindings carry exactly these five keys (spec 2026-12-15 §5).
        let stored = #"{"presetID":"qwen3.8-27b","quant":"UD-Q8_K_XL","visionEnabled":true,"dflash2Enabled":true,"engramMode":"auto"}"#
        #expect(try JSONDecoder().decode(SplashPresetBinding.self, from: Data(stored.utf8)).kvCache == .auto)
        // A value this build does not know (a future format) is tolerated too.
        let future = #"{"presetID":"qwen3.8-27b","quant":"UD-Q8_K_XL","kvCache":"fp8"}"#
        #expect(try JSONDecoder().decode(SplashPresetBinding.self, from: Data(future.utf8)).kvCache == .auto)
    }

    @Test func kvChoiceRoundTripsThroughTheConfig() throws {
        var config = AppConfig()
        var profile = SplashProfile(name: "Q4", model: "local/qwen4-35b-a3b")
        profile.preset = SplashPresetBinding(
            presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL", engramMode: .auto, kvCache: .nvfp4)
        config.splash = SplashSettings(keepRunning: false, activeProfileID: profile.id, profiles: [profile])
        let data = try JSONEncoder.prettyForTest.encode(config)
        let back = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(back.splash == config.splash)
        #expect(back.splash?.profiles.first?.preset?.kvCache == .nvfp4)
        #expect(String(decoding: data, as: UTF8.self).contains("\"kvCache\":\"nvfp4\""))
    }
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `error: cannot find 'SplashKVFormat' in scope`, `value of type 'SplashPreset' has no member 'kvFormats'`, `extra argument 'kvCache' in call`.

- [ ] **Step 3: Add the two enums.** In `ModelProxy/Models/SplashPreset.swift` insert after line 66 (the closing brace of `SplashEngramMode`), before `// MARK: - Persisted preset binding on SplashProfile`:

```swift
// MARK: - KV cache format

/// Splash's `--kv-format` (spec 2026-12-15 §4.2); raw values are the flag's.
nonisolated enum SplashKVFormat: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case bf16
    case int8
    case nvfp4

    var id: String { rawValue }

    /// Upper-case form for labels and notices ("BF16").
    var label: String { rawValue.uppercased() }
}

/// The KV cache choice stored on a preset binding. `auto` lets the advisor
/// serve the best format that fits; a binding saved before the field existed
/// decodes as `auto`.
nonisolated enum SplashKVChoice: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case auto
    case bf16
    case int8
    case nvfp4

    var id: String { rawValue }

    init(_ format: SplashKVFormat) {
        self = SplashKVChoice(rawValue: format.rawValue) ?? .auto
    }

    /// The format this choice names; nil for `auto`.
    var format: SplashKVFormat? {
        SplashKVFormat(rawValue: rawValue)
    }

    /// The format `extraArgs` pins, in the `--flag X` or `--flag=X` form
    /// (the last one wins, as at the engine); nil when `extraArgs` name none.
    init?(overrideIn extraArgs: [String]) {
        var raw: String?
        for (i, arg) in extraArgs.enumerated() {
            if arg == "--kv-format", i + 1 < extraArgs.count { raw = extraArgs[i + 1] }
            if arg.hasPrefix("--kv-format=") { raw = String(arg.dropFirst("--kv-format=".count)) }
        }
        guard let value = raw?.trimmingCharacters(in: .whitespaces),
              value.lowercased() != "auto",
              let choice = SplashKVChoice(rawValue: value) else { return nil }
        self = choice
    }
}
```

- [ ] **Step 4: Add `kvCache` to the binding.** Replace lines 70-105 with:

```swift
/// Binds a `SplashProfile` to a built-in preset so quant, Vision, DFlash2,
/// Engram settings and the KV cache format resolve dynamically against
/// `SplashStorage.modelsDirectory`.
nonisolated struct SplashPresetBinding: Codable, Equatable, Sendable {
    var presetID: String
    var quant: String
    var visionEnabled: Bool
    var dflash2Enabled: Bool
    var engramMode: SplashEngramMode
    /// KV cache format; `auto` follows the advisor (spec 2026-12-15 §4.2).
    var kvCache: SplashKVChoice

    init(
        presetID: String,
        quant: String,
        visionEnabled: Bool = true,
        dflash2Enabled: Bool = true,
        engramMode: SplashEngramMode = .auto,
        kvCache: SplashKVChoice = .auto
    ) {
        self.presetID = presetID
        self.quant = quant
        self.visionEnabled = visionEnabled
        self.dflash2Enabled = dflash2Enabled
        self.engramMode = engramMode
        self.kvCache = kvCache
    }

    enum CodingKeys: String, CodingKey {
        case presetID, quant, visionEnabled, dflash2Enabled, engramMode, kvCache
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        presetID = try c.decode(String.self, forKey: .presetID)
        quant = try c.decode(String.self, forKey: .quant)
        visionEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .visionEnabled)) ?? true
        dflash2Enabled = (try? c.decodeIfPresent(Bool.self, forKey: .dflash2Enabled)) ?? true
        engramMode = (try? c.decodeIfPresent(SplashEngramMode.self, forKey: .engramMode)) ?? .auto
        kvCache = (try? c.decodeIfPresent(SplashKVChoice.self, forKey: .kvCache)) ?? .auto
    }
}
```

- [ ] **Step 5: Add the preset fields and helpers.** After `let contextLength: Int` (line 173 before this task's edits) add:

```swift
    /// KV cache formats in fidelity order; the first is the model's best
    /// (BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B — spec 2026-12-15 §4.2).
    let kvFormats: [SplashKVFormat]
    /// KV cache bytes per token per format, from GGUF geometry and calibrated
    /// against `/status` (spec §4.7).
    let kvBytesPerToken: [SplashKVFormat: Double]
```

  After `func quantOption(id quantID: String) -> SplashQuantOption? { … }` add:

```swift
    /// KV cache bytes one format needs at `contextTokens` (the preset's window
    /// by default): `ceil(bytesPerToken × tokens)`; nil for a format this
    /// model does not offer.
    func kvBytes(for format: SplashKVFormat, contextTokens: Int? = nil) -> Int64? {
        guard let perToken = kvBytesPerToken[format] else { return nil }
        return Int64((perToken * Double(contextTokens ?? contextLength)).rounded(.up))
    }

    /// "262K ctx" / "1M ctx": thousands and millions of tokens, as the menu
    /// has always shown them (262,144 prints 262K, not 256K).
    var contextLabel: String { Self.contextLabel(contextLength) }

    static func contextLabel(_ tokens: Int) -> String {
        if tokens >= 1_000_000 { return "\(tokens / 1_000_000)M ctx" }
        return "\(tokens / 1_000)K ctx"
    }
```

- [ ] **Step 6: Fill the catalog.** In the Qwen 3.8 definition replace `        contextLength: 262_144,` with:

```swift
        contextLength: 262_144,
        kvFormats: [.bf16, .int8],
        kvBytesPerToken: [.bf16: 65_536, .int8: 32_768],
```

  In the Qwen 4 definition replace `        contextLength: 1_048_576,` with:

```swift
        contextLength: 1_000_000,
        kvFormats: [.nvfp4, .bf16, .int8],
        kvBytesPerToken: [.nvfp4: 6_400, .bf16: 21_120, .int8: 11_040],
```

  (The memberwise initializer takes arguments in declaration order, so the two new arguments sit right after `contextLength:`.)

- [ ] **Step 7: Run to verify it passes.** Run the Verify command. Expected: the tests named under Verify pass; `** TEST SUCCEEDED **`.

- [ ] **Step 8: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Models/SplashPreset.swift ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/SplashSettingsTests.swift
git commit -m "feat(splash): KV cache formats and per-preset context in the catalog"
```

```json:metadata
{"files": ["ModelProxy/Models/SplashPreset.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "ModelProxyTests/SplashSettingsTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashSettingsTests 2>&1 | tail -15", "acceptanceCriteria": ["Qwen 3.8: kvFormats [bf16, int8], kvBytes 17_179_869_184 / 8_589_934_592, nvfp4 nil", "Qwen 4: contextLength 1_000_000, kvFormats [nvfp4, bf16, int8], kvBytes 6_400_000_000 / 21_120_000_000 / 11_040_000_000", "five-key stored binding and an unknown kvCache value decode as auto", "kvCache .nvfp4 round-trips through AppConfig with the key written", "SplashKVChoice(overrideIn:) parses both flag forms, last wins, auto/unknown/absent nil", "contextLabel 262K ctx / 1M ctx / 131K ctx"], "modelTier": "standard"}
```

---

### Task 3: Serve arguments — `--kv-format` and `--max-context`

**Goal:** Let `serveArguments` and `launchArguments` emit `--kv-format <f>` and `--max-context <n>` when asked, in the spec's position, de-duplicated against `extraArgs`, with plain profiles byte-identical.

**Files:**
- Modify: `ModelProxy/Models/SplashSettings.swift:3-7` (type doc), `:53-72` (`launchArguments`), `:74-122` (`serveArguments`)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:55-66, 80-88` (exact argv), new test after line 107; `ModelProxyTests/ConfigMigrationTests.swift` (new test after line 363)
- Depends on: Task 2.

**Acceptance Criteria:**
- [ ] For a Qwen 4 binding the argv reads `… --ple-memory 4G --kv-format nvfp4 --max-context 1000000 --persistent-cache … --port 8123`
- [ ] For a Qwen 3.8 binding without Engram the flags follow `--language-only` and precede the storage flags and `extraArgs`
- [ ] `extraArgs` with `--kv-format=int8` or `--kv-format int8` suppress the generated `--kv-format`; `--max-context 131072` or `--max-context=131072` suppress the generated `--max-context`; the pinned value is the only one in the argv
- [ ] A plain profile launched with both parameters yields `["serve", "--model", "m", "--kv-format", "bf16", "--max-context", "262144", "--port", "8123"]`, and `serveArguments(port:) == launchArguments()` still holds for plain profiles with and without the new parameters

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/ConfigMigrationTests -only-testing:ZGateTests/SplashStorageTests 2>&1 | tail -15` → `qwen4PresetComposesShardedModelDirAndEngramFlags`, `disablingVisionEmitsLanguageOnlyAndOmitsMmproj`, `extraArgsOverrideKVFormatAndMaxContextWithoutDuplicatingFlags`, `serveArgumentsAppendPortUnlessProfilePinsOne`, `kvAndContextFlagsKeepServeAndLaunchArgumentsEqualForPlainProfiles`, `serveArgumentsOrder` pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** `ModelProxyTests/SplashPresetAndVRAMTests.swift`: in `qwen4PresetComposesShardedModelDirAndEngramFlags` replace lines 55-66 with:

```swift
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
```

  In `disablingVisionEmitsLanguageOnlyAndOmitsMmproj` replace lines 80-88 with:

```swift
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
```

  Add after `extraArgsOverridePleMemoryWithoutDuplicatingFlag`:

```swift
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
```

  `ModelProxyTests/ConfigMigrationTests.swift`, after the closing brace of `serveArgumentsAppendPortUnlessProfilePinsOne` (line 363):

```swift
    /// The KV-cache and context flags ride both argument builders alike, and
    /// only when asked for (spec 2026-12-15 §4.2).
    @Test func kvAndContextFlagsKeepServeAndLaunchArgumentsEqualForPlainProfiles() {
        let plain = SplashProfile(name: "p", model: "m")
        #expect(plain.serveArguments(port: 8123, kvFormat: .bf16, maxContext: 262_144)
            == ["serve", "--model", "m", "--kv-format", "bf16", "--max-context", "262144", "--port", "8123"])
        #expect(plain.serveArguments(port: 8123, kvFormat: .bf16, maxContext: 262_144).dropLast(2)
            == plain.launchArguments(kvFormat: .bf16, maxContext: 262_144))
        #expect(plain.serveArguments(port: 8123) == plain.launchArguments())
    }
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `error: extra argument 'kvFormat' in call` (twice in the test target).

- [ ] **Step 3: Implement.** `ModelProxy/Models/SplashSettings.swift`: replace lines 3-7 (the type doc) with:

```swift
/// One named splash serve configuration (spec §4). Fields map 1:1 onto
/// `splash serve` flags; an optional `preset` binding dynamically resolves
/// `--model-dir`, `--draft-model`, `--mmproj`, `--language-only`, and
/// `--ple-memory` against `SplashStorage.modelsDirectory`; `--kv-format` and
/// `--max-context` are emitted only when a caller passes them (spec 2026-12-15
/// §4.2); `extraArgs` carries everything else verbatim and keeps the final
/// override word.
```

  Replace lines 53-72 with:

```swift
    /// Argv after the binary path (without machine storage or port flags).
    /// `kvFormat` / `maxContext` add `--kv-format` / `--max-context`.
    func launchArguments(kvFormat: SplashKVFormat? = nil, maxContext: Int? = nil) -> [String] {
        var args = ["serve", "--model", model]
        if let modelDir { args += ["--model-dir", modelDir] }
        if let draftModel { args += ["--draft-model", draftModel] }
        if let mmproj { args += ["--mmproj", mmproj] }
        if let binding = preset, let def = SplashPreset.find(id: binding.presetID) {
            if !binding.visionEnabled && mmproj == nil && !extraArgs.contains("--language-only") {
                args.append("--language-only")
            }
            if def.supportsEngram,
               let ple = binding.engramMode.pleMemoryFlag,
               !extraArgs.contains("--ple-memory"),
               !extraArgs.contains(where: { $0.hasPrefix("--ple-memory=") }) {
                args += ["--ple-memory", ple]
            }
        }
        args += kvContextFlags(kvFormat: kvFormat, maxContext: maxContext)
        args += extraArgs
        return args
    }
```

  In `serveArguments` change the signature (lines 77-81) to:

```swift
    func serveArguments(
        port: Int,
        storage: SplashStorage? = nil,
        kvFormat: SplashKVFormat? = nil,
        maxContext: Int? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String] {
```

  and insert, between the closing brace of `if let binding = preset { … }` (line 114) and `args += storage?.launchFlags ?? []` (line 116):

```swift
        args += kvContextFlags(kvFormat: kvFormat, maxContext: maxContext)
```

  Update the `serveArguments` doc comment (lines 74-76) to: `/// Serve argv at a configured port: profile/preset flags → `--kv-format` / `--max-context` (when passed) → storage flags → `extraArgs` (per-profile extraArgs keep the last word), plus `--port <port>` when not already present.` — as three lines like today. Add the helper right after `serveArguments` (before `// Tolerant decode`, line 124):

```swift
    /// `--kv-format` and `--max-context` (spec 2026-12-15 §4.2): emitted only
    /// when asked for, each skipped when `extraArgs` already carries it in the
    /// `--flag X` or `--flag=X` form — the `--ple-memory` pattern.
    private func kvContextFlags(kvFormat: SplashKVFormat?, maxContext: Int?) -> [String] {
        var args: [String] = []
        if let kvFormat,
           !extraArgs.contains("--kv-format"),
           !extraArgs.contains(where: { $0.hasPrefix("--kv-format=") }) {
            args += ["--kv-format", kvFormat.rawValue]
        }
        if let maxContext,
           !extraArgs.contains("--max-context"),
           !extraArgs.contains(where: { $0.hasPrefix("--max-context=") }) {
            args += ["--max-context", String(maxContext)]
        }
        return args
    }
```

- [ ] **Step 4: Run to verify it passes.** Run the Verify command. Expected: the tests named under Verify pass; `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Models/SplashSettings.swift ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/ConfigMigrationTests.swift
git commit -m "feat(splash): pass --kv-format and --max-context for preset profiles"
```

```json:metadata
{"files": ["ModelProxy/Models/SplashSettings.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "ModelProxyTests/ConfigMigrationTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/ConfigMigrationTests -only-testing:ZGateTests/SplashStorageTests 2>&1 | tail -15", "acceptanceCriteria": ["Qwen 4 argv carries --kv-format nvfp4 --max-context 1000000 after --ple-memory and before the storage flags", "Qwen 3.8 argv carries the flags after --language-only", "extraArgs --kv-format (either form) and --max-context (either form) are not duplicated", "plain profile with both parameters: serve and launch arguments equal; without them byte-identical to 2.13"], "modelTier": "standard"}
```

---

### Task 4: Advisor — KV term, resolver, ordered list

**Goal:** Replace the flat KV headroom with `kvBytes = ceil(bytesPerToken × contextLength)`, resolve the binding's format, run the spec's ordered candidate list, emit `kvCacheBelowBest`, judge the sheet and the ceiling warning on one estimate, extend the wired-limit hint, and expose the per-tier fit.

**Files:**
- Modify (whole file, via Write): `ModelProxy/Services/SplashVRAMAdvisor.swift`
- Modify: `ModelProxy/Views/SplashPresetSheet.swift:98-100` (`estimate`), `:452-453` (`breakdownLine` becomes internal), `:466`
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (seven new tests)
- Depends on: Task 2.

**Acceptance Criteria:**
- [ ] `estimate(preset:binding:kvFormat:)` returns `kvBytes`, `kvFormat`, `contextTokens`; Qwen 3.8 Q8 + BF16 totals 54_543_440_896 bytes and `kvLine == "KV cache BF16 16.0 GB at 262K ctx"`
- [ ] 48 GiB, Qwen 3.8: `recommend` gives `UD-Q5_K_XL`, Vision and DFlash2 on, `kvCache == .auto`, `kvFormat == .int8`, and `compatibilityIssues` carries `.kvCacheBelowBest(format: .int8, best: .bf16)` and no ceiling issue
- [ ] 64 GiB, Q8 forced: `.int8` + notice; 96 GiB: `.bf16`, no issue; a user's `.int8` on 96 GiB is honoured with the notice
- [ ] Qwen 4 resolves `.nvfp4` on 96 GiB and keeps `.nvfp4` on 32 GiB with `.exceedsVRAMCeiling`; `.nvfp4` stored on a Qwen 3.8 binding resolves `.bf16`; `estimate(…, kvFormat: .nvfp4)` is nil for Qwen 3.8
- [ ] `.exceedsVRAMCeiling.requiredBytes` equals the BF16 estimate's `totalBytes` (54_543_440_896 at 32 GiB), the number the sheet shows
- [ ] 64 GiB Qwen 3.8: `wiredLimitUpgradeHint == "Raising macOS Wired VRAM to 56 GB restores BF16 KV cache."`
- [ ] `tierFit` labels: "Fits", "Fits with INT8 KV", "Does not fit"
- [ ] Floor: 36 GiB Qwen 4 → `UD-Q3_K_XL` + `.off` + Vision on ("Compact fit for tight Unified Memory"); 26_000 MB wired → Vision off ("Vision disabled (--language-only) to fit within Unified Memory"); 24 GiB Qwen 3.8 → minimum footprint with INT8, 26_031_295_392 bytes. *As written at planning time. Task 8's calibration moved both Qwen 4 outcomes and the literal (note under Task 8, Step 3): 36 GiB → Vision off, 26_000 MB wired → the minimum footprint, `26_165_513_120` bytes.*
- [ ] The existing recommender test keeps every expectation (96 GiB Q8, 64 GiB Qwen 4 `UD-Q6_K_XL` + `.ssdCache8G`, 48 GiB `UD-Q4_K_XL`, 24 GiB `UD-Q3_K_XL`)

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashSettingsTests 2>&1 | tail -15` → `kvFormatDropsBeforeTheWeightTier`, `resolveKVFormatHoldsTheUsersQuant`, `qwen4ResolvesNvfp4AndNeverEmitsItForQwen38`, `sheetAndCeilingWarningShareOneFitBasis`, `wiredLimitHintAlsoReportsABetterKVFormat`, `tierFitMarksEachQuantRow`, `floorTriesEngramOffThenVisionOffAtTheSmallestQuant`, `recommendsEightBitOnEveryChip`, `seededProfileUsesRecommendedPresetWithoutHardcodedPaths` pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** Add to `ModelProxyTests/SplashPresetAndVRAMTests.swift` before `// MARK: - Manager missing-files startup guard`:

```swift
    // MARK: - KV format and context window (spec 2026-12-15 §4.3-4.5)

    @Test func kvFormatDropsBeforeTheWeightTier() {
        // 48 GiB Mac (36 GiB ceiling), Qwen 3.8: Q8 and Q6 fit at no KV format;
        // Q5 + INT8 + Vision + DFlash2 does (decision D2).
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(rec.binding.quant == "UD-Q5_K_XL")
        #expect(rec.binding.visionEnabled && rec.binding.dflash2Enabled)
        #expect(rec.binding.kvCache == .auto)
        #expect(rec.kvFormat == .int8)
        #expect(rec.estimate.kvBytes == 8_589_934_592)
        let issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: rec.binding,
            physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(issues.contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
        #expect(!issues.contains { if case .exceedsVRAMCeiling = $0 { return true }; return false })
        #expect(!issues.contains { $0.blocksStart })   // the notice never blocks Start
    }

    @Test func resolveKVFormatHoldsTheUsersQuant() {
        let forcedQ8 = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        // 64 GiB (48 GiB ceiling): BF16 needs 54.5 GB, so INT8 it is — with the notice.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 64 * gib, wiredLimitMB: 0) == .int8)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8,
            physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: nil
        ).contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
        // 96 GiB (72 GiB ceiling): BF16, nothing to report.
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
        // 32 GiB (24 GiB ceiling), Qwen 3.8 Q8 forced: BF16 is the best format,
        // so the estimate judged is BF16's — not a 3 GiB headroom.
        let forcedQ8 = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        let est = SplashVRAMAdvisor.estimate(preset: .qwen38_27B, binding: forcedQ8, kvFormat: .bf16)
        #expect(est?.kvBytes == 17_179_869_184)
        #expect(est?.contextTokens == 262_144)
        #expect(est?.kvLine == "KV cache BF16 16.0 GB at 262K ctx")
        #expect(est?.totalBytes == 54_543_440_896)
        let issues = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(issues.contains { $0 == .exceedsVRAMCeiling(
            requiredBytes: 54_543_440_896, ceilingBytes: 25_769_803_776, fitsIfWiredLimitRaised: false) })
        let notice = SplashVRAMAdvisor.CompatibilityIssue.kvCacheBelowBest(format: .int8, best: .bf16)
        #expect(notice.message == "KV cache runs at INT8 instead of BF16 — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores BF16.")
        #expect(!notice.blocksStart)
    }

    @Test func wiredLimitHintAlsoReportsABetterKVFormat() {
        // 64 GiB (48 GiB ceiling): Q8 fits with INT8 only; 56 GB wired brings BF16.
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(rec.binding.quant == "UD-Q8_K_XL" && rec.kvFormat == .int8)
        #expect(rec.wiredLimitUpgradeHint == "Raising macOS Wired VRAM to 56 GB restores BF16 KV cache.")
    }

    @Test func tierFitMarksEachQuantRow() {
        let best = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q8_K_XL", physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(best == .fitsBestKV(.bf16) && best.label == "Fits")
        let lower = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q8_K_XL", physicalRAMBytes: 64 * gib, wiredLimitMB: 0)
        #expect(lower == .fitsLowerKV(.int8) && lower.label == "Fits with INT8 KV")
        let none = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q6_K_XL", physicalRAMBytes: 24 * gib, wiredLimitMB: 0)
        #expect(none == .doesNotFit && none.label == "Does not fit")
        let q4 = SplashVRAMAdvisor.tierFit(
            preset: .qwen4_35B_A3B, quant: "UD-Q8_K_XL", physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(q4 == .fitsBestKV(.nvfp4) && q4.label == "Fits")
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen4_35B_A3B, quant: "Q8_0", physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .fitsBestKV(.nvfp4))
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen4_35B_A3B, quant: "UD-Q8_K_XL", physicalRAMBytes: 24 * gib, wiredLimitMB: 0) == .doesNotFit)
    }

    @Test func floorTriesEngramOffThenVisionOffAtTheSmallestQuant() {
        // Qwen 4 on 36 GiB (27 GiB ceiling): no list candidate fits with Vision on;
        // the smallest quant with Engram off and Vision off does.
        let compact = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        #expect(compact.binding.quant == "UD-Q3_K_XL" && compact.binding.engramMode == .off)
        #expect(!compact.binding.visionEnabled && compact.binding.dflash2Enabled)
        #expect(compact.kvFormat == .nvfp4)
        #expect(compact.reason == "Vision disabled (--language-only) to fit within Unified Memory")

        // A 26,000 MiB wired ceiling: nothing fits, Vision off included; the minimum is
        // returned instead.
        let noVision = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, chip: nil)
        #expect(noVision.binding.quant == "UD-Q3_K_XL" && noVision.binding.engramMode == .off)
        #expect(!noVision.binding.visionEnabled && noVision.binding.dflash2Enabled)
        #expect(noVision.reason == "Minimum footprint preset (exceeds current GPU memory budget)")

        // 24 GiB Qwen 3.8 (18 GiB ceiling): nothing fits; the minimum is returned anyway.
        let minimum = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(minimum.binding.quant == "UD-Q3_K_XL" && !minimum.binding.visionEnabled)
        #expect(minimum.kvFormat == .int8)
        #expect(minimum.estimate.totalBytes == 26_165_513_120)
        #expect(minimum.reason == "Minimum footprint preset (exceeds current GPU memory budget)")
    }
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `error: extra argument 'kvFormat' in call` on `estimate`, `value of type 'SplashVRAMAdvisor.Recommendation' has no member 'kvFormat'`, `type 'SplashVRAMAdvisor.CompatibilityIssue' has no member 'kvCacheBelowBest'`.

- [ ] **Step 3: Rewrite the advisor.** Write `ModelProxy/Services/SplashVRAMAdvisor.swift` with exactly this content:

  *Ruled 2026-12-16 (final review, commit 8d9f5eb): when nothing fits, the KV format is the fewest-bytes one (`SplashPreset.smallestKVFormat`), the same in the floor and at the spawn.*

```swift
import Foundation

/// Hardware-aware Unified Memory / Metal VRAM calculator, preset recommender,
/// and version compatibility checker. Pure & `nonisolated` so both UI views
/// and unit tests evaluate configurations deterministically.
nonisolated enum SplashVRAMAdvisor {
    static let gib: Int64 = 1_073_741_824
    static let mib: Int64 = 1_048_576

    struct VRAMEstimate: Equatable, Sendable {
        let backboneBytes: Int64
        let engramRAMBytes: Int64
        let engramDiskBytes: Int64
        let visionBytes: Int64
        let dflash2Bytes: Int64
        /// The KV cache format this estimate is for.
        let kvFormat: SplashKVFormat
        /// `ceil(bytesPerToken × contextTokens)` (spec 2026-12-15 §4.3).
        let kvBytes: Int64
        /// The window the KV cache is sized for: the preset's `contextLength`.
        let contextTokens: Int

        var totalBytes: Int64 {
            backboneBytes + engramRAMBytes + visionBytes + dflash2Bytes + kvBytes
        }

        var engramSavedBytes: Int64 {
            max(0, engramDiskBytes - engramRAMBytes)
        }

        /// "KV cache BF16 16.0 GB at 262K ctx" (spec §4.3); GB are binary, as
        /// the sheet's other figures.
        var kvLine: String {
            let size = String(format: "%.1f GB", Double(kvBytes) / Double(SplashVRAMAdvisor.gib))
            return "KV cache \(kvFormat.label) \(size) at \(SplashPreset.contextLabel(contextTokens))"
        }
    }

    enum CompatibilityIssue: Equatable, Sendable, Identifiable {
        /// Hard gate on Start (pre-downloading to disk remains allowed).
        case splashVersionTooOld(required: String, installed: String, isFork: Bool)
        /// Selected configuration exceeds current Metal wired memory ceiling.
        case exceedsVRAMCeiling(requiredBytes: Int64, ceilingBytes: Int64, fitsIfWiredLimitRaised: Bool)
        /// The KV cache runs below the model's best format (spec 2026-12-15 §4.5). Advisory.
        case kvCacheBelowBest(format: SplashKVFormat, best: SplashKVFormat)

        var id: String {
            switch self {
            case .splashVersionTooOld(let req, let inst, _): return "ver-\(req)-\(inst)"
            case .exceedsVRAMCeiling(let r, let c, _): return "vram-\(r)-\(c)"
            case .kvCacheBelowBest(let f, let b): return "kv-\(f.rawValue)-\(b.rawValue)"
            }
        }

        var blocksStart: Bool {
            if case .splashVersionTooOld = self { return true }
            return false
        }

        var message: String {
            switch self {
            case .splashVersionTooOld(let required, let installed, let isFork):
                if isFork {
                    return "Requires Splash \(required)+ (installed fork: \(installed)). You can download files to your SSD now; serving unlocks automatically once paperniuk/splash updates to \(required)+."
                }
                return "Requires Splash \(required)+ (installed: \(installed)). Click Update in the Binary section above before starting."
            case .exceedsVRAMCeiling(let req, let ceil, let fitsRaised):
                let reqStr = ByteCountFormatter.string(fromByteCount: req, countStyle: .memory)
                let ceilStr = ByteCountFormatter.string(fromByteCount: ceil, countStyle: .memory)
                if fitsRaised {
                    return "Estimated \(reqStr) exceeds macOS's current \(ceilStr) GPU wired limit — raise the macOS Wired VRAM limit below (or pick a smaller quant / Engram SSD offload)."
                }
                return "Estimated \(reqStr) exceeds available \(ceilStr) GPU memory — pick a smaller quant, enable Engram SSD offload, or turn off Vision."
            case .kvCacheBelowBest(let format, let best):
                return "KV cache runs at \(format.label) instead of \(best.label) — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores \(best.label)."
            }
        }
    }

    /// Whether one quant tier fits this Mac, and with which KV format (spec §4.5).
    enum TierFit: Equatable, Sendable {
        case fitsBestKV(SplashKVFormat)
        case fitsLowerKV(SplashKVFormat)
        case doesNotFit

        var label: String {
            switch self {
            case .fitsBestKV: return "Fits"
            case .fitsLowerKV(let format): return "Fits with \(format.label) KV"
            case .doesNotFit: return "Does not fit"
            }
        }
    }

    struct Recommendation: Equatable, Sendable {
        /// `kvCache` is `.auto`: the choice follows the Mac's memory at spawn.
        let binding: SplashPresetBinding
        /// The format `binding` resolves to on this Mac.
        let kvFormat: SplashKVFormat
        let estimate: VRAMEstimate
        let ceilingBytes: Int64
        let reason: String
        /// Non-nil when `wiredLimitMB == 0` and raising `iogpu.wired_limit_mb`
        /// unlocks a better tier, keeps the Engram table in RAM, or restores a
        /// better KV format.
        let wiredLimitUpgradeHint: String?
    }

    static func systemMemoryBytes() -> UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    /// Effective Metal wired allocation ceiling: explicit `iogpu.wired_limit_mb`
    /// when `> 0`, else macOS's default ~75% of physical Unified Memory.
    static func effectiveVRAMCeilingBytes(physicalRAMBytes: UInt64, wiredLimitMB: Int) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return min(physical, Int64(wiredLimitMB) * mib)
        }
        return Int64(Double(physical) * 0.75)
    }

    /// Memory footprint of `binding` with the KV cache in `kvFormat` (spec
    /// 2026-12-15 §4.3): `backbone + engramRAM + vision + dflash2 + kvBytes`,
    /// `kvBytes` being the cache at the preset's window. nil for an unknown
    /// quant or a format the model does not offer.
    static func estimate(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        kvFormat: SplashKVFormat
    ) -> VRAMEstimate? {
        guard let q = preset.quantOption(id: binding.quant),
              let kvBytes = preset.kvBytes(for: kvFormat) else { return nil }
        let engramDisk = preset.supportsEngram ? q.engramBytes : 0
        let engramRAM = preset.supportsEngram
            ? binding.engramMode.ramFootprintBytes(fullTableBytes: q.engramBytes)
            : 0
        let vision = binding.visionEnabled ? preset.visionRuntimeBytes : 0
        let dflash = binding.dflash2Enabled ? preset.dflash2RuntimeBytes : 0
        return VRAMEstimate(
            backboneBytes: q.backboneBytes,
            engramRAMBytes: engramRAM,
            engramDiskBytes: engramDisk,
            visionBytes: vision,
            dflash2Bytes: dflash,
            kvFormat: kvFormat,
            kvBytes: kvBytes,
            contextTokens: preset.contextLength)
    }

    /// The format a binding serves with (spec §4.3): the user's choice when the
    /// model offers it; otherwise the first of `kvFormats` whose estimate fits
    /// the ceiling, holding the user's quant and Engram mode; the best format
    /// when none fits (`.exceedsVRAMCeiling` then says so).
    static func resolveKVFormat(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        ceilingBytes: Int64
    ) -> SplashKVFormat {
        if let chosen = binding.kvCache.format, preset.kvFormats.contains(chosen) {
            return chosen
        }
        for format in preset.kvFormats {
            if let est = estimate(preset: preset, binding: binding, kvFormat: format),
               est.totalBytes <= ceilingBytes {
                return format
            }
        }
        return preset.kvFormats.first ?? .int8
    }

    static func resolveKVFormat(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> SplashKVFormat {
        resolveKVFormat(
            preset: preset, binding: binding,
            ceilingBytes: effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB))
    }

    /// Picks the highest-quality Unsloth Dynamic (`UD-*`) configuration that
    /// fits the Mac's effective GPU VRAM ceiling (spec 2026-12-15 §4.4).
    /// `chip` is kept for callers; it no longer changes the pick.
    static func recommend(
        preset: SplashPreset,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current
    ) -> Recommendation {
        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let primary = pickBest(preset: preset, ceilingBytes: ceiling)

        var hint: String?
        if wiredLimitMB <= 0 {
            let boostedMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let boostedCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: boostedMB)
            if boostedCeiling > ceiling {
                let boosted = pickBest(preset: preset, ceilingBytes: boostedCeiling)
                if boosted.binding.quant != primary.binding.quant {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB unlocks \(boosted.binding.quant)."
                } else if preset.supportsEngram,
                          primary.binding.engramMode != .auto,
                          boosted.binding.engramMode == .auto {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB keeps the full Engram table in RAM without SSD streaming."
                } else if boosted.kvFormat != primary.kvFormat {
                    hint = "Raising macOS Wired VRAM to \(boostedMB / 1024) GB restores \(boosted.kvFormat.label) KV cache."
                }
            }
        }

        return Recommendation(
            binding: primary.binding,
            kvFormat: primary.kvFormat,
            estimate: primary.estimate,
            ceilingBytes: ceiling,
            reason: primary.reason,
            wiredLimitUpgradeHint: hint)
    }

    /// Engram modes the ordered list tries (spec §4.4): a RAM row cache of at
    /// least 2 GiB, so a higher quant never forces uncached SSD streaming;
    /// `.off` is reserved for the floor.
    private static func engramCandidates(_ preset: SplashPreset) -> [SplashEngramMode] {
        preset.supportsEngram ? [.auto, .ssdCache8G, .ssdCache4G, .ssdCache2G] : [.auto]
    }

    /// The first candidate of the ordered list for one quant tier that fits:
    /// Vision on, DFlash2 on, each Engram mode with the KV formats in fidelity
    /// order (spec §4.4).
    private static func firstFit(
        preset: SplashPreset,
        quant: SplashQuantOption,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate)? {
        for mode in engramCandidates(preset) {
            let b = SplashPresetBinding(
                presetID: preset.id, quant: quant.id,
                visionEnabled: true, dflash2Enabled: true, engramMode: mode)
            for kv in preset.kvFormats {
                if let est = estimate(preset: preset, binding: b, kvFormat: kv),
                   est.totalBytes <= ceilingBytes {
                    return (b, kv, est)
                }
            }
        }
        return nil
    }

    private static func pickBest(
        preset: SplashPreset,
        ceilingBytes: Int64
    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate, reason: String) {
        // UD-* tiers only, best first; Q8_0 stays out because UD-Q8_K_XL /
        // UD-Q6_K_XL allocate better. 8-bit is allowed on every chip (spec 2026-12-15 §4.1).
        let orderedQuants = preset.quants
            .filter { $0.id.hasPrefix("UD-") }
            .reversed()

        // One ordered list (spec §4.4): weight precision gives way last.
        for q in orderedQuants {
            if let fit = firstFit(preset: preset, quant: q, ceilingBytes: ceilingBytes) {
                return (fit.binding, fit.kvFormat, fit.estimate,
                        describeChoice(preset: preset, binding: fit.binding))
            }
        }

        // Floor (spec §4.4, "as today"): the smallest quant with Engram off,
        // Vision on then off, the best KV format that fits. When nothing fits
        // the fewest-bytes format goes out anyway: the engine then serves a
        // smaller window (spec §4.6).
        let smallest = preset.quants.first?.id ?? "UD-Q3_K_XL"
        let floorEngram: SplashEngramMode = preset.supportsEngram ? .off : .auto
        for vision in [true, false] {
            let b = SplashPresetBinding(
                presetID: preset.id, quant: smallest,
                visionEnabled: vision, dflash2Enabled: true, engramMode: floorEngram)
            let kv = resolveKVFormat(preset: preset, binding: b, ceilingBytes: ceilingBytes)
            if let est = estimate(preset: preset, binding: b, kvFormat: kv),
               est.totalBytes <= ceilingBytes {
                let reason = vision
                    ? "Compact fit for tight Unified Memory"
                    : "Vision disabled (--language-only) to fit within Unified Memory"
                return (b, kv, est, reason)
            }
        }
        let floorBinding = SplashPresetBinding(
            presetID: preset.id, quant: smallest,
            visionEnabled: false, dflash2Enabled: true, engramMode: floorEngram)
        let floorKV = preset.kvFormats.min {
            (preset.kvBytes(for: $0) ?? Int64.max) < (preset.kvBytes(for: $1) ?? Int64.max)
        } ?? .int8
        // The smallest catalog quant with a catalog format always estimates.
        let floorEst = estimate(preset: preset, binding: floorBinding, kvFormat: floorKV)!
        return (floorBinding, floorKV, floorEst,
                "Minimum footprint preset (exceeds current GPU memory budget)")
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
        return parts.joined(separator: " · ")
    }

    /// Whether one quant tier fits this Mac with Vision and DFlash2 on, and
    /// with which KV format (spec §4.5): the first candidate of the ordered
    /// list for that tier, else `.doesNotFit`.
    static func tierFit(
        preset: SplashPreset,
        quant: String,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> TierFit {
        guard let q = preset.quantOption(id: quant),
              let best = preset.kvFormats.first else { return .doesNotFit }
        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        guard let fit = firstFit(preset: preset, quant: q, ceilingBytes: ceiling) else {
            return .doesNotFit
        }
        return fit.kvFormat == best ? .fitsBestKV(fit.kvFormat) : .fitsLowerKV(fit.kvFormat)
    }

    /// Evaluates version and memory diagnostics for a preset configuration.
    static func compatibilityIssues(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current,
        installedSplashVersion: String? = nil
    ) -> [CompatibilityIssue] {
        var issues: [CompatibilityIssue] = []

        if let minVer = preset.minimumSplashVersion,
           let installedRaw = installedSplashVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !installedRaw.isEmpty,
           let parsed = SplashVersion.parseTag(installedRaw) ?? SplashVersion.parse(installedRaw),
           SplashVersion.isOlder(parsed, than: minVer) {
            let reqStr = minVer.map(String.init).joined(separator: ".")
            issues.append(.splashVersionTooOld(
                required: reqStr, installed: installedRaw, isFork: chip != .officialM3Plus))
        }

        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let kvFormat = resolveKVFormat(preset: preset, binding: binding, ceilingBytes: ceiling)
        if let best = preset.kvFormats.first, kvFormat != best {
            // Whenever the served format is not the model's best, whether the
            // advisor chose it or the user did (spec §4.5).
            issues.append(.kvCacheBelowBest(format: kvFormat, best: best))
        }

        // One fit basis (spec §4.3): the same computed estimate the sheet shows.
        if let est = estimate(preset: preset, binding: binding, kvFormat: kvFormat),
           est.totalBytes > ceiling {
            let maxWiredMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let maxCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: maxWiredMB)
            issues.append(.exceedsVRAMCeiling(
                requiredBytes: est.totalBytes,
                ceilingBytes: ceiling,
                fitsIfWiredLimitRaised: wiredLimitMB <= 0 && est.totalBytes <= maxCeiling))
        }

        return issues
    }
}
```

- [ ] **Step 4: Keep the sheet compiling on the new API.** `ModelProxy/Views/SplashPresetSheet.swift`: replace lines 98-100 with:

```swift
    private var estimate: SplashVRAMAdvisor.VRAMEstimate? {
        SplashVRAMAdvisor.estimate(
            preset: currentPreset, binding: currentBinding, kvFormat: resolvedKVFormat)
    }

    /// The format `currentBinding` serves with on this Mac (spec 2026-12-15 §4.3).
    private var resolvedKVFormat: SplashKVFormat {
        SplashVRAMAdvisor.resolveKVFormat(
            preset: currentPreset, binding: currentBinding, ceilingBytes: ceilingBytes)
    }
```

  Line 452 `nonisolated private static func breakdownLine(` becomes `nonisolated static func breakdownLine(` (Task 6 tests it). Line 466 `parts.append("KV headroom \(memString(estimate.kvHeadroomBytes))")` becomes `parts.append(estimate.kvLine)`.

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: the tests named under Verify pass; `** TEST SUCCEEDED **`.

- [ ] **Step 6: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxy/Views/SplashPresetSheet.swift ModelProxyTests/SplashPresetAndVRAMTests.swift
git commit -m "feat(splash): computed KV term, per-model KV format and recommender order"
```

```json:metadata
{"files": ["ModelProxy/Services/SplashVRAMAdvisor.swift", "ModelProxy/Views/SplashPresetSheet.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashSettingsTests 2>&1 | tail -15", "acceptanceCriteria": ["estimate carries kvFormat, kvBytes, contextTokens; kvLine prints KV cache BF16 16.0 GB at 262K ctx", "48 GiB Qwen 3.8 recommends UD-Q5_K_XL + INT8 with the kvCacheBelowBest notice and no ceiling issue", "resolveKVFormat holds the user's quant and explicit choice; Qwen 4 resolves nvfp4 and never int8 as a fallback", "exceedsVRAMCeiling.requiredBytes equals the resolved-format estimate (54_543_440_896 at 32 GiB)", "wired-limit hint restores BF16 KV cache at 64 GiB", "tierFit labels Fits / Fits with INT8 KV / Does not fit", "floor: compact fit, vision disabled, minimum footprint with the fewest-bytes format", "existing recommender expectations hold (96/64/48/24 GiB)"], "modelTier": "standard"}
```

---

### Task 5: Spawn — the resolved format and the preset window

**Goal:** Make `SplashManager.beginStart` pass the binding's resolved KV format and the preset's context window to `serveArguments`, reading the live ceiling through an injectable provider.

**Files:**
- Modify: `ModelProxy/Services/SplashManager.swift:118-123` (stored dependency), `:132-141` (init), `:326-329` (spawn), new `launchContext(_:)` before `effectiveBinaryPath()` (`:351`)
- Modify: `ModelProxy/Services/WiredLimitService.swift` — `liveWiredLimitMB()` next to `recommendedLimitMB` (`:81-85`)
- Test: `ModelProxyTests/SplashManagerTests.swift` (two new tests after `launchInjectsHFCacheEnv`, line 415)
- Depends on: Task 3, Task 4.

**Acceptance Criteria:**
- [ ] Qwen 3.8 `UD-Q8_K_XL` spawned under a 72 GiB ceiling gets `--kv-format bf16 --max-context 262144`; under 48 GiB, `--kv-format int8` and the same window
- [ ] Qwen 4 `UD-Q8_K_XL` gets `--kv-format nvfp4 --max-context 1000000`
- [ ] `--kv-format=int8` in `extraArgs` is not duplicated and the window is still passed
- [ ] A custom profile is spawned with exactly `["serve", "--model", …, "--model-dir", …, "--port", "8123"]` — no new flag
- [ ] `WiredLimitService.liveWiredLimitMB()` equals what `sysctl -n iogpu.wired_limit_mb` prints on the test machine

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashManagerTests 2>&1 | tail -15` → `launchPassesPresetKVFormatAndContext`, `liveWiredLimitMBReadsWhatSysctlPrints`, `launchInjectsHFCacheEnv`, `managerRefusesToSpawnPresetWithMissingFiles` (that one lives in `SplashPresetAndVRAMTests`, see its suite) and the rest of `SplashManagerTests` pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** Add to `ModelProxyTests/SplashManagerTests.swift` after `launchInjectsHFCacheEnv`:

```swift
    /// Spec 2026-12-15 §4.2: a preset-backed profile spawns with its resolved
    /// KV format and its preset's window; a custom profile with neither.
    @Test func launchPassesPresetKVFormatAndContext() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-kv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dump = dir.appendingPathComponent("args.txt").path
        let stub = dir.appendingPathComponent("stub.sh")
        try #"""
        #!/bin/sh
        printf '%s\n' "$@" > 'DUMP'
        while :; do sleep 0.05; done
        """#
        .replacingOccurrences(of: "DUMP", with: dump)
        .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let gib: Int64 = 1_073_741_824

        // `modelDir` set keeps the missing-files guard quiet; the binding stays preset-backed.
        func presetProfile(_ presetID: String, extraArgs: [String] = []) -> SplashProfile {
            var p = SplashProfile.fromPreset(SplashPresetBinding(presetID: presetID, quant: "UD-Q8_K_XL"))!
            p.modelDir = "/tmp/any.gguf"
            p.extraArgs = extraArgs
            return p
        }
        func spawn(_ profile: SplashProfile, ceiling: Int64) async throws -> [String] {
            try? "".write(toFile: dump, atomically: true, encoding: .utf8)
            let m = SplashManager(
                binaryPathProvider: { stub }, clock: ManualClock(), probe: { _ in true },
                launchCeilingBytes: { ceiling })
            m.applySettings(SplashSettings(keepRunning: true, activeProfileID: profile.id, profiles: [profile]))
            try await m.start(profile: profile)
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let text = try? String(contentsOfFile: dump, encoding: .utf8), text.contains("--port") {
                    let argv = text.split(separator: "\n").map(String.init)
                    try await m.stop()
                    return argv
                }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            try await m.stop()
            return []
        }
        func value(_ argv: [String], _ flag: String) throws -> String {
            let i = try #require(argv.firstIndex(of: flag), "no \(flag) in \(argv)")
            return argv[i + 1]
        }

        // 72 GiB ceiling (96 GiB Mac): BF16 at the Qwen 3.8 window.
        let roomy = try await spawn(presetProfile("qwen3.8-27b"), ceiling: 72 * gib)
        #expect(try value(roomy, "--kv-format") == "bf16")
        #expect(try value(roomy, "--max-context") == "262144")
        // 48 GiB ceiling (64 GiB Mac): INT8, window unchanged.
        let tight = try await spawn(presetProfile("qwen3.8-27b"), ceiling: 48 * gib)
        #expect(try value(tight, "--kv-format") == "int8")
        #expect(try value(tight, "--max-context") == "262144")
        // Qwen 4: NVFP4 at 1,000,000.
        let q4 = try await spawn(presetProfile("qwen4-35b-a3b"), ceiling: 72 * gib)
        #expect(try value(q4, "--kv-format") == "nvfp4")
        #expect(try value(q4, "--max-context") == "1000000")
        // A format pinned in extraArgs is not duplicated; the window still goes.
        let pinned = try await spawn(presetProfile("qwen3.8-27b", extraArgs: ["--kv-format=int8"]), ceiling: 72 * gib)
        #expect(!pinned.contains("--kv-format") && pinned.contains("--kv-format=int8"))
        #expect(try value(pinned, "--max-context") == "262144")
        // A custom profile gets neither flag, exactly as in 2.13.
        let plain = try await spawn(
            SplashProfile(name: "custom", model: "local/x", modelDir: "/tmp/x.gguf"), ceiling: 72 * gib)
        #expect(plain == ["serve", "--model", "local/x", "--model-dir", "/tmp/x.gguf", "--port", "8123"])
    }

    @Test func liveWiredLimitMBReadsWhatSysctlPrints() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
        p.arguments = ["-n", "iogpu.wired_limit_mb"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let printed = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(printed != nil)
        #expect(String(WiredLimitService.liveWiredLimitMB()) == printed)
    }
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `error: extra argument 'launchCeilingBytes' in call` and `type 'WiredLimitService' has no member 'liveWiredLimitMB'`.

- [ ] **Step 3: Add the synchronous sysctl read.** `ModelProxy/Services/WiredLimitService.swift` (`nonisolated struct WiredLimitService`), right after `recommendedLimitMB` (lines 81-85):

```swift
    /// Live `iogpu.wired_limit_mb` read on the calling thread (`0` = macOS's
    /// default), for callers that cannot await `readSysctlWiredLimitMB()`.
    /// The kernel stores an int; an 8-byte zeroed buffer reads it on this
    /// little-endian platform whether the OID is 32 or 64 bits wide.
    static func liveWiredLimitMB() -> Int {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname("iogpu.wired_limit_mb", &value, &size, nil, 0) == 0 else { return 0 }
        return max(0, Int(value))
    }
```

- [ ] **Step 4: Thread the ceiling into the manager.** `ModelProxy/Services/SplashManager.swift`: after line 120 (`private let probe: @Sendable (Int) async -> Bool`) add:

```swift
    /// GPU memory ceiling a spawn resolves a preset's KV format against
    /// (spec 2026-12-15 §4.2). Injectable; the default reads the Mac.
    private let launchCeilingBytes: @Sendable () -> Int64
```

  Replace lines 132-141 (the `init` header and its three assignments) with:

```swift
    init(
        binaryPathProvider: @escaping @Sendable () throws -> URL = {
            URL(fileURLWithPath: SplashManager.resolvedBinaryPath())
        },
        clock: any SplashClock = SystemSplashClock(),
        probe: @escaping @Sendable (Int) async -> Bool = { await SplashPortProbe.answers(on: $0) },
        launchCeilingBytes: @escaping @Sendable () -> Int64 = {
            SplashVRAMAdvisor.effectiveVRAMCeilingBytes(
                physicalRAMBytes: SplashVRAMAdvisor.systemMemoryBytes(),
                wiredLimitMB: WiredLimitService.liveWiredLimitMB())
        }
    ) {
        self.binaryPathProvider = binaryPathProvider
        self.clock = clock
        self.probe = probe
        self.launchCeilingBytes = launchCeilingBytes
```

  (lines 142-148 — the `let box = WeakSplashManager(self)` observer — stay as they are). In `beginStart` replace lines 326-329:

```swift
            let p = Process()
            p.executableURL = try effectiveBinaryPath()
            p.arguments = profile.serveArguments(
                port: settings?.port ?? 8123, storage: settings?.storage)
```

  with:

```swift
            let p = Process()
            p.executableURL = try effectiveBinaryPath()
            let launch = launchContext(profile)
            p.arguments = profile.serveArguments(
                port: settings?.port ?? 8123, storage: settings?.storage,
                kvFormat: launch.kvFormat, maxContext: launch.maxContext)
```

  Add before `private func effectiveBinaryPath()` (line 351):

```swift
    /// Spec 2026-12-15 §4.2: a preset-backed profile serves its preset's window
    /// and KV format — the binding's choice, else the best that fits the current
    /// ceiling. A `--kv-format` pinned in `extraArgs` wins at the engine, so it
    /// is resolved against. Custom profiles get neither flag: their geometry is
    /// unknown, so their fit cannot be judged.
    private func launchContext(_ profile: SplashProfile) -> (kvFormat: SplashKVFormat?, maxContext: Int?) {
        guard let stored = profile.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return (nil, nil) }
        var binding = stored
        if let pinned = SplashKVChoice(overrideIn: profile.extraArgs) { binding.kvCache = pinned }
        return (SplashVRAMAdvisor.resolveKVFormat(
                    preset: preset, binding: binding, ceilingBytes: launchCeilingBytes()),
                preset.contextLength)
    }
```

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: the tests named under Verify pass; `** TEST SUCCEEDED **`.

- [ ] **Step 6: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Services/SplashManager.swift ModelProxy/Services/WiredLimitService.swift ModelProxyTests/SplashManagerTests.swift
git commit -m "feat(splash): spawn presets with their KV format and context window"
```

```json:metadata
{"files": ["ModelProxy/Services/SplashManager.swift", "ModelProxy/Services/WiredLimitService.swift", "ModelProxyTests/SplashManagerTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/SplashManagerTests 2>&1 | tail -15", "acceptanceCriteria": ["Qwen 3.8 Q8 spawns with --kv-format bf16 --max-context 262144 under a 72 GiB ceiling and --kv-format int8 under 48 GiB", "Qwen 4 Q8 spawns with --kv-format nvfp4 --max-context 1000000", "an extraArgs --kv-format is not duplicated and the window is still passed", "a custom profile spawns with no KV or context flag", "WiredLimitService.liveWiredLimitMB() equals sysctl -n iogpu.wired_limit_mb"], "modelTier": "standard"}
```

---

### Task 6: UI — KV picker, fit markers, labels

**Goal:** Show the KV cache in the preset sheet (picker with per-option size and ★, per-tier fit markers, the KV term in the breakdown), honor a `--kv-format` pinned in extra args in the sheet and the tab, derive the menu label from `contextLength`, and print the custom-profile hint on the Splash tab.

**Files:**
- Modify: `ModelProxy/Views/SplashPresetSheet.swift:21` (state), `:47-53`, `:66-69`, `:81-88`, `:162-171`, `:197-204` (the five copy sites), `:215-219` (quant rows), `:277` (after the Engram block), `:452` (formatters)
- Modify: `ModelProxy/Views/SplashTabView.swift:102-118` (`activePresetIssues`), `:512` (menu label), `:528-531` (`activePresetStatusRows`), new static in `SplashTabModel`
- Create: `ModelProxyTests/SplashPresetSheetTests.swift`
- Test: `ModelProxyTests/SplashTabModelTests.swift` (two new tests)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (two assertions from Task 4's review)
- Depends on: Task 4 (and Task 2's `SplashKVChoice(overrideIn:)`).

**Acceptance Criteria:**
- [ ] `SplashPresetSheet.kvOptions(preset:resolved:)` returns `["Auto (resolves to BF16)", "BF16 · 16.0 GB at 262K ctx ★", "INT8 · 8.0 GB at 262K ctx"]` for Qwen 3.8 at 96 GiB, the ★ on INT8 when INT8 resolves, and four rows for Qwen 4
- [ ] `breakdownLine` ends with "KV cache BF16 16.0 GB at 262K ctx" and no longer contains "KV headroom"
- [ ] The sheet's five binding copy sites carry `kvCache`; `currentBinding` applies a `--kv-format` pinned in the Extra args field
- [ ] Each quant row shows "Fits", "Fits with INT8 KV" or "Does not fit" after its size
- [ ] `SplashTabModel.activePresetIssues` returns `[.kvCacheBelowBest(format: .int8, best: .bf16)]` for a Qwen 3.8 Q8 profile with `extraArgs == ["--kv-format=int8"]` on 96 GiB, and `[]` without it
- [ ] `SplashTabModel.customProfileKVLine` returns "KV cache: engine default (INT8) — add --kv-format bf16 to extra arguments to change it" for a custom profile whose Extra args pin no `--kv-format`, nil for a preset-backed profile and nil once Extra args carry a pinned `--kv-format`; the tab renders it
- [ ] The "Add from Preset…" menu reads "Qwen 3.8 27B — 262K ctx" and "Qwen 4 35B-A3B — 1M ctx"

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashPresetSheetTests -only-testing:ZGateTests/SplashTabModelTests -only-testing:ZGateTests/SplashPresetAndVRAMTests 2>&1 | tail -15` → `kvOptionsShowSizesAndStarTheResolvedFormat`, `breakdownLinePrintsTheKVCacheTerm`, `judgedBindingFollowsAKVFormatPinnedInExtraArgs`, `activePresetIssuesFollowAKVFormatPinnedInExtraArgs`, `customProfileKVLineOnlyForProfilesWithoutAPreset`, and every existing `SplashTabModelTests` test pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** Create `ModelProxyTests/SplashPresetSheetTests.swift` (synchronized group `ModelProxyTests`, so it joins the `ZGateTests` target without a project edit):

```swift
import Foundation
import Testing
@testable import ZGate

/// Pure rows and lines behind the preset sheet's KV cache controls (spec 2026-12-15 §4.5).
@Suite struct SplashPresetSheetTests {
    private let gib: UInt64 = 1_073_741_824

    @Test func kvOptionsShowSizesAndStarTheResolvedFormat() {
        let q38 = SplashPreset.qwen38_27B
        let q38Q8 = SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL")
        let bf16 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(bf16 == .bf16)
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: bf16).map { $0.label } == [
            "Auto (resolves to BF16)", "BF16 · 16.0 GB at 262K ctx ★", "INT8 · 8.0 GB at 262K ctx"])
        let int8 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 64 * gib, wiredLimitMB: 0)
        #expect(int8 == .int8)
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: int8).map { $0.label } == [
            "Auto (resolves to INT8)", "BF16 · 16.0 GB at 262K ctx", "INT8 · 8.0 GB at 262K ctx ★"])
        #expect(SplashPresetSheet.kvOptions(preset: q38, resolved: int8).map { $0.choice } == [.auto, .bf16, .int8])

        let q4 = SplashPreset.qwen4_35B_A3B
        let nvfp4 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q4, binding: SplashPresetBinding(presetID: q4.id, quant: "UD-Q8_K_XL"),
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0)
        #expect(nvfp4 == .nvfp4)
        #expect(SplashPresetSheet.kvOptions(preset: q4, resolved: nvfp4).map { $0.label } == [
            "Auto (resolves to NVFP4)", "NVFP4 · 6.0 GB at 1M ctx ★",
            "BF16 · 19.7 GB at 1M ctx", "INT8 · 10.3 GB at 1M ctx"])
    }

    @Test func breakdownLinePrintsTheKVCacheTerm() {
        let q38 = SplashPreset.qwen38_27B
        let est = SplashVRAMAdvisor.estimate(
            preset: q38, binding: SplashPresetBinding(presetID: q38.id, quant: "UD-Q8_K_XL"), kvFormat: .bf16)
        let line = est.map { SplashPresetSheet.breakdownLine(estimate: $0, supportsEngram: q38.supportsEngram) }
        #expect(line?.hasPrefix("Backbone ") == true)
        #expect(line?.hasSuffix("Vision 1.5 GB + DFlash2 4 GB + KV cache BF16 16.0 GB at 262K ctx") == true)
        #expect(line?.contains("KV headroom") == false)
    }

    @Test func judgedBindingFollowsAKVFormatPinnedInExtraArgs() {
        let base = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        #expect(SplashPresetSheet.judgedBinding(base: base, extraArgs: ["--kv-format=int8"]).kvCache == .int8)
        #expect(SplashPresetSheet.judgedBinding(base: base, extraArgs: []).kvCache == .auto)
    }
}
```

  Add to `ModelProxyTests/SplashTabModelTests.swift` after `extraArgsSplitOnWhitespace` (line 77):

```swift
    /// A `--kv-format` pinned in extra args wins at the engine, so the tab's
    /// notice follows it (spec 2026-12-15 §5).
    @Test func activePresetIssuesFollowAKVFormatPinnedInExtraArgs() {
        let manager = SplashManager(
            binaryPathProvider: { URL(fileURLWithPath: "/nonexistent") },
            clock: ManualSplashClock(), probe: { _ in false })
        var profile = SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))!
        let roomy: UInt64 = 96 * 1_073_741_824

        var settings = SplashSettings(keepRunning: false, activeProfileID: profile.id, profiles: [profile])
        let auto = SplashTabModel(manager: manager, settings: settings, persist: { _ in })
        #expect(auto.activePresetIssues(installedVersion: nil, chip: nil, wiredLimitMB: 0, physicalRAMBytes: roomy).isEmpty)

        profile.extraArgs = ["--kv-format=int8"]
        settings.profiles = [profile]
        let pinned = SplashTabModel(manager: manager, settings: settings, persist: { _ in })
        #expect(pinned.activePresetIssues(installedVersion: nil, chip: nil, wiredLimitMB: 0, physicalRAMBytes: roomy)
            == [.kvCacheBelowBest(format: .int8, best: .bf16)])
    }

    @Test func customProfileKVLineOnlyForProfilesWithoutAPreset() {
        let custom = SplashProfile(name: "c", model: "local/x")
        #expect(SplashTabModel.customProfileKVLine(custom)
            == "KV cache: engine default (INT8) — add --kv-format bf16 to extra arguments to change it")
        let preset = SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))!
        #expect(SplashTabModel.customProfileKVLine(preset) == nil)
        // Quiet once the advised flag is there.
        let pinned = SplashProfile(name: "c", model: "local/x", extraArgs: ["--kv-format", "bf16"])
        #expect(SplashTabModel.customProfileKVLine(pinned) == nil)
    }
```

  Add two assertions Task 4's review asked for to `ModelProxyTests/SplashPresetAndVRAMTests.swift`. After line 338 (the last statement of `resolveKVFormatHoldsTheUsersQuant`, before its closing brace):

```swift
        // A user's lower format that still exceeds the ceiling lists both, notice first.
        let both = SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B,
            binding: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", kvCache: .int8),
            physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(both.first == .kvCacheBelowBest(format: .int8, best: .bf16))
        #expect(both.dropFirst().allSatisfy { if case .exceedsVRAMCeiling = $0 { return true }; return false })
        #expect(both.count == 2)
```

  and after line 397 (the `none` assertion of `tierFitMarksEachQuantRow`):

```swift
        // A quant the preset does not offer has no row to mark.
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "no-such-quant", physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == .doesNotFit)
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `type 'SplashPresetSheet' has no member 'kvOptions'`, `type 'SplashTabModel' has no member 'customProfileKVLine'`.

- [ ] **Step 3: Sheet state and copy sites.** `ModelProxy/Views/SplashPresetSheet.swift`: after line 21 add `@State private var kvCache: SplashKVChoice`. In `init`, after line 53 (`_engramMode = State(initialValue: binding.engramMode)`) add `_kvCache = State(initialValue: binding.kvCache)`; after line 69 (`_engramMode = State(initialValue: rec.binding.engramMode)`) add `_kvCache = State(initialValue: rec.binding.kvCache)`. Replace `currentBinding` (lines 81-88) with:

```swift
    private var currentBinding: SplashPresetBinding {
        // The picker's choice; a `--kv-format` typed under Extra args wins at
        // the engine, so that format is judged instead.
        Self.judgedBinding(
            base: SplashPresetBinding(
                presetID: currentPreset.id,
                quant: quant,
                visionEnabled: visionEnabled,
                dflash2Enabled: dflash2Enabled,
                engramMode: currentPreset.supportsEngram ? engramMode : .auto,
                kvCache: kvCache),
            extraArgs: SplashProfile.parseExtraArgs(extraArgsRaw))
    }
```

  The ★ stays on the option Auto resolves to, whatever the picker says (spec §4.5), so after `resolvedKVFormat` (the computed property at lines 104-107, from Task 4) add:

```swift
    /// The option Auto resolves to on this Mac, whatever the picker says
    /// (spec 2026-12-15 §4.5): the row that carries the ★.
    private var autoKVFormat: SplashKVFormat {
        var auto = currentBinding
        auto.kvCache = .auto
        return SplashVRAMAdvisor.resolveKVFormat(
            preset: currentPreset, binding: auto, ceilingBytes: ceilingBytes)
    }
```

  In the family Picker's setter after line 170 (`engramMode = rec.binding.engramMode`) add `kvCache = rec.binding.kvCache`; in "Use Recommended" after line 202, where `rec` is `recommendation.binding`, add `kvCache = rec.kvCache`.

- [ ] **Step 4: Fit markers, KV picker, formatters.** Replace the quant rows (lines 215-219) with:

```swift
                ForEach(currentPreset.quants) { q in
                    let sizeStr = Self.byteString(q.totalDiskBytes)
                    let star = (q.id == recommendation.binding.quant) ? " ★" : ""
                    let fit = SplashVRAMAdvisor.tierFit(
                        preset: currentPreset, quant: q.id,
                        physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
                    Text("\(q.label) (\(sizeStr)) — \(fit.label)\(star)").tag(q.id)
                }
```

  After the Engram block in `featuresSection` (its closing brace, line 277) add:

```swift
            Picker("KV cache", selection: $kvCache) {
                ForEach(Self.kvOptions(preset: currentPreset, resolved: autoKVFormat)) { option in
                    Text(option.label).tag(option.choice)
                }
            }
            Text("KV cache fidelity on long contexts. Auto serves the best format that fits this Mac's GPU memory; a --kv-format in Extra args wins over this picker.")
                .font(.caption)
                .foregroundStyle(.secondary)
```

  After `nonisolated static func memString` (line 451) add:

```swift
    /// One row of the KV cache picker (spec 2026-12-15 §4.5).
    nonisolated struct KVOption: Equatable, Identifiable, Sendable {
        let choice: SplashKVChoice
        let label: String
        var id: String { choice.rawValue }
    }

    /// Picker rows: Auto names the format it resolves to, each format shows
    /// its size at the model's native context, and the format Auto resolves to
    /// carries the ★.
    nonisolated static func kvOptions(preset: SplashPreset, resolved: SplashKVFormat) -> [KVOption] {
        var rows = [KVOption(choice: .auto, label: "Auto (resolves to \(resolved.label))")]
        for format in preset.kvFormats {
            let size = String(format: "%.1f GB", Double(preset.kvBytes(for: format) ?? 0) / Double(SplashVRAMAdvisor.gib))
            let star = (format == resolved) ? " ★" : ""
            rows.append(KVOption(
                choice: SplashKVChoice(format),
                label: "\(format.label) · \(size) at \(preset.contextLabel)\(star)"))
        }
        return rows
    }

    /// The binding the sheet judges: the one on screen, with a `--kv-format`
    /// pinned in Extra args applied, since the engine serves that format
    /// whatever the picker says.
    nonisolated static func judgedBinding(
        base: SplashPresetBinding, extraArgs: [String]
    ) -> SplashPresetBinding {
        var b = base
        if let pinned = SplashKVChoice(overrideIn: extraArgs) { b.kvCache = pinned }
        return b
    }
```

- [ ] **Step 5: Tab.** `ModelProxy/Views/SplashTabView.swift`: replace `activePresetIssues`'s guard and call (lines 108-117) with:

```swift
        guard let active = settings().activeProfile,
              let stored = active.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return [] }
        // A `--kv-format` pinned in extra args wins at the engine; judge that format.
        var binding = stored
        if let pinned = SplashKVChoice(overrideIn: active.extraArgs) { binding.kvCache = pinned }
        return SplashVRAMAdvisor.compatibilityIssues(
```

  (the argument list that follows, `preset: preset, binding: binding, …`, stays). Add to `SplashTabModel` right after `activePresetIssues`:

```swift
    /// Spec 2026-12-15 §4.2: custom profiles get no KV flag (their geometry is
    /// unknown), so the tab says how to change the engine default.
    static func customProfileKVLine(_ profile: SplashProfile) -> String? {
        // Quiet once a `--kv-format` is pinned in Extra args: the line would then be false.
        guard profile.preset == nil, SplashKVChoice(overrideIn: profile.extraArgs) == nil else { return nil }
        return "KV cache: engine default (INT8) — add --kv-format bf16 to extra arguments to change it"
    }
```

  Line 512 becomes `Button("\(preset.name) — \(preset.contextLabel)") {`. In `activePresetStatusRows`, between line 528 (`private func activePresetStatusRows(_ m: SplashTabModel) -> some View {`) and line 529 (`if let active = m.settings().activeProfile,`) insert:

```swift
        if let active = m.settings().activeProfile,
           let line = SplashTabModel.customProfileKVLine(active) {
            Text(line)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
```

- [ ] **Step 6: Run to verify it passes.** Run the Verify command. Expected: the tests named under Verify pass; `** TEST SUCCEEDED **`. Then once, by hand on a build of the app (not a test): open Settings → Splash → Add from Preset…, confirm the picker rows read as in the test and the quant rows carry a marker. (Controller ruling: a task agent does not build or launch the app; the owner makes this check after the plan.)

- [ ] **Step 7: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Views/SplashPresetSheet.swift ModelProxy/Views/SplashTabView.swift ModelProxyTests/SplashPresetSheetTests.swift ModelProxyTests/SplashTabModelTests.swift ModelProxyTests/SplashPresetAndVRAMTests.swift
git commit -m "feat(splash): KV cache picker, per-tier fit markers and context label"
```

```json:metadata
{"files": ["ModelProxy/Views/SplashPresetSheet.swift", "ModelProxy/Views/SplashTabView.swift", "ModelProxyTests/SplashPresetSheetTests.swift", "ModelProxyTests/SplashTabModelTests.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/SplashPresetSheetTests -only-testing:ZGateTests/SplashTabModelTests -only-testing:ZGateTests/SplashPresetAndVRAMTests 2>&1 | tail -15", "acceptanceCriteria": ["kvOptions rows: Auto names the resolved format, sizes at the native context, star on the resolved format", "breakdown line ends with the KV cache term and no longer says KV headroom", "sheet copy sites carry kvCache and a --kv-format in Extra args is judged", "quant rows show Fits / Fits with INT8 KV / Does not fit", "tab issues follow a pinned --kv-format; custom profile hint line renders", "menu label derives from contextLength (262K ctx / 1M ctx)"], "modelTier": "standard"}
```

---

### Task 7: Claude settings writer — preset window rung

**Goal:** When Splash is down or does not list the routed model, write the active Splash preset's `contextLength` as the local window instead of the 1,000,000 default.

**Files:**
- Modify: `ModelProxy/Services/ClaudeSetup.swift:31-39` (`Window.Source`), `:110-116` (`make` doc and rungs), `:97-103` (signature)
- Modify: `ModelProxy/Views/ClaudeSetupSection.swift:156-162` (`sourceName(_:)`, the only switch over `Window.Source`; it has no `default`, so the app target stops compiling without the new case)
- Modify: `ModelProxy/Services/ClaudeSetupModel.swift:11-17` (`Context`), `:24-28` (`from(config:)`), `:81-83` (`refresh`)
- Test: `ModelProxyTests/ClaudeSetupRecommendationTests.swift:15-21` (helper), three new tests after line 67
- Depends on: Task 2.

**Acceptance Criteria:**
- [ ] Splash down (`splashModels == []`), Qwen 3.8 preset active: `windows["local"] == .init(tokens: 262_144, source: .preset)`, no `local[1m]`, `contextCap == 262_144`
- [ ] Splash down, Qwen 4 preset active: `windows["local[1m]"] == .init(tokens: 1_000_000, source: .preset)`
- [ ] Splash down, no active preset (custom profile): `.defaultWindow` 1,000,000 as before
- [ ] Splash up and reporting 131,072 for the model: the served window wins (`.splash`), preset 262,144 ignored
- [ ] `ClaudeSetupModel.Context.from(config:)` fills `splashPresetContextLength` from `config.splash?.activeProfile?.preset`
- [ ] `ClaudeSetupRecommendationTests`, `ClaudeSetupMigrationTests`, `ClaudeSetupPlannerTests`, `ClaudeSetupReviewerTests` pass (no test still pins the old fallback)

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/ClaudeSetupRecommendationTests -only-testing:ZGateTests/ClaudeSetupMigrationTests -only-testing:ZGateTests/ClaudeSetupPlannerTests -only-testing:ZGateTests/ClaudeSetupReviewerTests 2>&1 | tail -15` → `localWindowFallsBackToTheActivePresetWhenSplashIsDown`, `theServedWindowStillWinsOverThePreset`, `contextTakesThePresetWindowFromTheActiveProfile`, `aSplashModelWithoutAKnownLengthFallsBackToTheDefault` and the rest of the four suites pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** `ModelProxyTests/ClaudeSetupRecommendationTests.swift`: replace the helper (lines 15-21) with:

```swift
    private func make(_ settings: ClaudeSetupSettings = ClaudeSetupSettings(),
                      targets: [String: ClaudeSetupTarget] = [:],
                      splash: [SplashModelInfo]? = nil,
                      boundPort: Int? = 8787,
                      preset: Int? = nil) -> ClaudeSetupRecommendation {
        ClaudeSetupRecommendation.make(settings: settings, boundPort: boundPort, configuredPort: 8787,
                                       target: { targets[$0] }, splashModels: splash ?? [qwen],
                                       presetContextLength: preset)
    }
```

  Add after `aSplashModelWithoutAKnownLengthFallsBackToTheDefault` (line 67):

```swift
    @Test func localWindowFallsBackToTheActivePresetWhenSplashIsDown() {
        // Splash down: `/v1/models` lists nothing. The active preset's window
        // is the rung above the default (spec 2026-12-15 §4.6).
        let q38 = make(ClaudeSetupSettings(localIDEnabled: true),
                      targets: ["local": splashTarget("local/qwen3.8-27b")],
                      splash: [], preset: 262_144)
        #expect(q38.windows["local"] == .init(tokens: 262_144, source: .preset))
        #expect(q38.windows["local[1m]"] == nil)     // under a million the id stays bare
        #expect(q38.contextCap == 262_144)

        let q4 = make(ClaudeSetupSettings(localIDEnabled: true),
                      targets: ["local": splashTarget("local/qwen4-35b-a3b")],
                      splash: [], preset: 1_000_000)
        #expect(q4.windows["local[1m]"] == .init(tokens: 1_000_000, source: .preset))
        #expect(q4.windows["local"] == nil)
        #expect(q4.contextCap == nil)     // local[1m] ignores the cap: nothing for it to protect

        // No active preset (a custom profile): the default rung, as before.
        let custom = make(ClaudeSetupSettings(localIDEnabled: true),
                          targets: ["local": splashTarget("local/qwen3.8-27b-q8")],
                          splash: [], preset: nil)
        #expect(custom.windows["local[1m]"] == .init(tokens: 1_000_000, source: .defaultWindow))
    }

    @Test func theServedWindowStillWinsOverThePreset() {
        // Splash up but its budget clamped the window to 131,072: what it
        // reports wins, so Claude Code compacts at the served window.
        let clamped = SplashModelInfo(id: "local/qwen3.8-27b", contextLength: 131_072, vision: true, reasoningEfforts: [])
        let rec = make(ClaudeSetupSettings(localIDEnabled: true),
                       targets: ["local": splashTarget("local/qwen3.8-27b")],
                       splash: [clamped], preset: 262_144)
        #expect(rec.windows["local"] == .init(tokens: 131_072, source: .splash))
    }

    @Test func contextTakesThePresetWindowFromTheActiveProfile() {
        // The rung is fed from the live config: a preset-backed active
        // profile carries its window; a custom profile, or none, carries none.
        let q38 = SplashProfile(name: "q38", model: "local/qwen3.8-27b",
                                preset: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))
        let custom = SplashProfile(name: "custom", model: "local/x")
        var config = AppConfig()
        func length() -> Int? {
            ClaudeSetupModel.Context.from(config: config, boundPorts: [:]).splashPresetContextLength
        }
        #expect(length() == nil)

        config.splash = SplashSettings(activeProfileID: q38.id, profiles: [q38, custom])
        #expect(length() == 262_144)

        config.splash?.activeProfileID = custom.id
        #expect(length() == nil)

        let q4 = SplashProfile(name: "q4", model: "local/qwen4-35b-a3b",
                               preset: SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL"))
        config.splash = SplashSettings(activeProfileID: q4.id, profiles: [q4])
        #expect(length() == 1_000_000)
    }
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `error: extra argument 'presetContextLength' in call`, `type 'ClaudeSetupRecommendation.Window.Source' has no member 'preset'`, `value of type 'ClaudeSetupModel.Context' has no member 'splashPresetContextLength'`. Swift may cancel the remaining compile units behind the first failing file, so one of the three errors printing is enough.

- [ ] **Step 3: Implement the rung.** `ModelProxy/Services/ClaudeSetup.swift`: in `enum Source` add after `case splash` (line 36):

```swift
            /// The active Splash preset's own window, when splash cannot be asked.
            case preset
```

  Replace the `make` signature (lines 97-103) with:

```swift
    /// An id's window: a window set in ZGate wins, then the context length
    /// splash reports for the routed model, then the active preset's window
    /// (`presetContextLength`, spec 2026-12-15 §4.6), then the default.
    static func make(
        settings: ClaudeSetupSettings,
        boundPort: Int?,
        configuredPort: Int,
        target: (String) -> ClaudeSetupTarget?,
        splashModels: [SplashModelInfo],
        presetContextLength: Int? = nil
    ) -> ClaudeSetupRecommendation {
```

  (the doc comment on lines 95-96 is replaced by the first two lines above). Insert between the `splashModels` rung's closing brace (the `} else {` on line 116, which becomes the new rung's opening line) and the default rung's body (line 117):

```swift
            } else if let route = target(base), route.isSplash, let length = presetContextLength {
                // Splash down or not listing the model: the active preset's window.
                window = Window(tokens: max(length, minimumWindow), source: .preset)
```

  so the chain reads `if let set = … { … } else if let route = target(base), route.isSplash, let model = route.model, let length = splashModels.first(…)?.contextLength { … } else if let route = target(base), route.isSplash, let length = presetContextLength { … } else { … }`.

- [ ] **Step 3b: Name the new rung.** `ModelProxy/Views/ClaudeSetupSection.swift`: `sourceName(_:)` (lines 156-162) is the only switch over `Window.Source` and it has no `default`, so the app target stops compiling once the case exists. Between `case .splash: return "window from splash"` and `case .defaultWindow: return "default window"` add one line:

```swift
        case .preset: return "window from active preset"
```

- [ ] **Step 4: Feed it from the live config.** `ModelProxy/Services/ClaudeSetupModel.swift`: in `Context` (lines 11-17) add after `var splashPort = 8123`:

```swift
        /// The active Splash preset's window, nil for a custom or absent profile.
        var splashPresetContextLength: Int? = nil
```

  In `from(config:)` (lines 24-28) add the argument to `Context(…)`:

```swift
                splashPort: config.splash?.port ?? 8123,
                splashPresetContextLength: config.splash?.activeProfile?.preset
                    .flatMap { SplashPreset.find(id: $0.presetID)?.contextLength })
```

  In `refresh` (lines 81-83) the call becomes:

```swift
        let recommendation = ClaudeSetupRecommendation.make(
            settings: context.settings, boundPort: context.boundPort, configuredPort: context.configuredPort,
            target: { context.targets[$0] }, splashModels: splashModels,
            presetContextLength: context.splashPresetContextLength)
```

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: the tests named under Verify pass; `** TEST SUCCEEDED **`. If `ClaudeSetupMigrationTests`, `ClaudeSetupPlannerTests` or `ClaudeSetupReviewerTests` has a test that pinned a Splash-routed local id at `.defaultWindow` while a preset is active, change that expectation to `.preset` with the preset's tokens — none existed at `c9f0a73` (their fixtures build `ClaudeSetupRecommendation` by hand with `"local": .init(tokens: 262_144, source: .splash)`), so a failure there means an unplanned edit: stop and report it.

- [ ] **Step 6: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Services/ClaudeSetup.swift ModelProxy/Services/ClaudeSetupModel.swift ModelProxy/Views/ClaudeSetupSection.swift ModelProxyTests/ClaudeSetupRecommendationTests.swift
git commit -m "feat(claude-setup): active preset window as the local fallback rung"
```

```json:metadata
{"files": ["ModelProxy/Services/ClaudeSetup.swift", "ModelProxy/Services/ClaudeSetupModel.swift", "ModelProxy/Views/ClaudeSetupSection.swift", "ModelProxyTests/ClaudeSetupRecommendationTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination \"platform=macOS\" -only-testing:ZGateTests/ClaudeSetupRecommendationTests -only-testing:ZGateTests/ClaudeSetupMigrationTests -only-testing:ZGateTests/ClaudeSetupPlannerTests -only-testing:ZGateTests/ClaudeSetupReviewerTests 2>&1 | tail -15", "acceptanceCriteria": ["Splash down + Qwen 3.8 preset: local window 262_144, source .preset, bare id, cap 262_144", "Splash down + Qwen 4 preset: local[1m] at 1_000_000, source .preset", "Splash down + custom active profile: default 1_000_000 as before", "served context_length still wins over the preset window", "ClaudeSetupModel.Context.from(config:) fills splashPresetContextLength"], "modelTier": "standard"}
```

---

### Task 8: Calibration against the engine (spec §4.7)

**Goal:** Compare the catalog's bytes-per-token constants with what Splash's `/status` reports in the benchmark arms, change any constant off by more than 5 percent in the catalog and the spec, and record the verdicts.

**Files:**
- Read-only: `/Volumes/ssd/ai/bench/results/<arm>/ready.json`, `<arm>/end.json`, `<arm>.json` for the arms `q38-gguf-q8-int8`, `q38-gguf-q8-bf16`, `q4-gguf-q8-nvfp4`, `q4-gguf-q8-bf16`, `q4-gguf-q8-int8`
- Modify (only if a constant moves): `ModelProxy/Models/SplashPreset.swift` (`kvBytesPerToken:` of the Qwen 3.8 and Qwen 4 definitions), `docs/specs/2026-12-15-splash-kv-cache-context-design.md:41-42` (the two table rows), the byte literals named in Step 3
- Modify (Step 3b, always): `ModelProxy/Models/SplashPreset.swift` (`init?(overrideIn:)`, `kvBytes(for:contextTokens:)`), `ModelProxy/Services/SplashVRAMAdvisor.swift` (`pickBest`'s floor), `ModelProxyTests/SplashPresetAndVRAMTests.swift`
- Depends on: Task 2.

**Acceptance Criteria:**
- [ ] The comparison table prints one line per arm with the measured bytes per token, the constant, the ratio and a verdict
- [ ] Every measured arm's ratio is within 0.95–1.05, or its constant is changed in the catalog and the spec and the affected tests re-pinned
- [ ] An arm missing from the results, one whose `<arm>.json` has `status` other than `ok`, or one whose `/status` reports another KV format than the arm's, keeps its derived constant and is recorded as "not measured"
- [ ] `SplashPresetAndVRAMTests` and `SplashPresetSheetTests` pass after any change

**Verify:** `python3 -I /tmp/zgate-kv-calibrate.py` (written in Step 1) prints the five verdict lines; then, always (Step 3 or Step 3b changes files), `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination "platform=macOS" -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashPresetSheetTests -only-testing:ZGateTests/SplashTabModelTests -only-testing:ZGateTests/SplashSettingsTests -only-testing:ZGateTests/SplashManagerTests -only-testing:ZGateTests/ConfigMigrationTests -only-testing:ZGateTests/SplashStorageTests 2>&1 | tail -15` → `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the comparison script.** Save as `/tmp/zgate-kv-calibrate.py` (outside the repo; read-only on the results):

```python
import json, os
R = "/Volumes/ssd/ai/bench/results"
# arm, model, format, constant bytes/token from ModelProxy/Models/SplashPreset.swift
ARMS = [("q38-gguf-q8-int8", "qwen3.8-27b", "int8", 32768),
        ("q38-gguf-q8-bf16", "qwen3.8-27b", "bf16", 65536),
        ("q4-gguf-q8-nvfp4", "qwen4-35b-a3b", "nvfp4", 6400),
        ("q4-gguf-q8-bf16", "qwen4-35b-a3b", "bf16", 21120),
        ("q4-gguf-q8-int8", "qwen4-35b-a3b", "int8", 11040)]

def g(d, *ks):
    for k in ks:
        if isinstance(d, list):
            d = d[k] if isinstance(k, int) and k < len(d) else None
        elif isinstance(d, dict):
            d = d.get(k)
        else:
            return None
        if d is None:
            return None
    return d

for arm, model, fmt, const in ARMS:
    ready, meta = os.path.join(R, arm, "ready.json"), os.path.join(R, arm + ".json")
    if not (os.path.exists(ready) and os.path.exists(meta)):
        print(f"{arm:18s} {model:13s} {fmt:5s} MISSING ARM -> keep {const}")
        continue
    m, s = json.load(open(meta)), json.load(open(ready))
    st = g(s, "status")
    served = g(st, "identity", "kv", "format")
    page_b = g(st, "memory_plan", "model", "kv_page_bytes")
    page_t = g(st, "memory_plan", "model", "kv_page_tokens")
    idx_b = g(st, "memory_plan", "budget", "kv_index_page_bytes") or 0
    ctx = g(st, "maximum_context_tokens")
    win = g(st, "memory_plan", "budget", "context_bounds", "window")
    bound = g(st, "memory_plan", "budget", "context_bounds", "bound")
    deficit = g(st, "memory_plan", "budget", "deficit_bytes")
    models_ctx = g(s, "models", "data", 0, "context_length")
    flag = (m.get("config") or {}).get("max_context")
    if m.get("status") != "ok" or not page_b or not page_t or served is None:
        print(f"{arm:18s} {model:13s} {fmt:5s} NOT MEASURED (status={m.get('status')}, kv.format={served}) -> keep {const}")
        continue
    if served != fmt:
        print(f"{arm:18s} {model:13s} {fmt:5s} FORMAT MISMATCH served={served} -> keep {const}")
        continue
    measured = (page_b + idx_b) / page_t
    ratio = measured / const
    verdict = "ok" if 0.95 <= ratio <= 1.05 else f"CHANGE constant to {round(measured)}"
    print(f"{arm:18s} {model:13s} {fmt:5s} served={served} page={page_b}/{page_t} index={idx_b} "
          f"measured={measured:.1f} const={const} ratio={ratio:.4f} {verdict} | "
          f"ctx={ctx} window={win} bound={bound} deficit={deficit} models.ctx={models_ctx} flag={flag}")
```

  The JSON paths, all under the `/status` snapshot `ready.json` → `.status`: `identity.kv.format` (the served format: `int8`, `bf16`, `nvfp4`); `memory_plan.model.kv_page_bytes` and `memory_plan.model.kv_page_tokens` (one KV page: 2,097,152 bytes per 32 tokens = 65,536 bytes/token in BF16); `memory_plan.budget.kv_index_page_bytes` (block-index keys, 0 for Qwen 3.8 — added to the page when non-zero); `maximum_context_tokens`, `memory_plan.budget.context_bounds.window` and `.bound` (`model` = the model's limit binds, not memory), `memory_plan.budget.deficit_bytes`; and the `/v1/models` snapshot `ready.json` → `.models.data[0].context_length`. The per-arm file `<arm>.json` carries `.config.kv_format`, `.config.max_context`, `.status` and `.command`.

- [ ] **Step 2: Run it and read the verdicts.** Expected on the 2026-12-15 smoke results (two arms measured, three not yet run):

```
q38-gguf-q8-int8   qwen3.8-27b   int8  served=int8 page=1064960/32 index=0 measured=33280.0 const=32768 ratio=1.0156 ok | ctx=262144 window=262144 bound=model deficit=0 models.ctx=262144 flag=262144
q38-gguf-q8-bf16   qwen3.8-27b   bf16  served=bf16 page=2097152/32 index=0 measured=65536.0 const=65536 ratio=1.0000 ok | ctx=262144 window=262144 bound=model deficit=0 models.ctx=262144 flag=262144
q4-gguf-q8-nvfp4   qwen4-35b-a3b nvfp4 MISSING ARM -> keep 6400
q4-gguf-q8-bf16    qwen4-35b-a3b bf16  MISSING ARM -> keep 21120
q4-gguf-q8-int8    qwen4-35b-a3b int8  NOT MEASURED ... or MISSING ARM -> keep 11040
```

  If `q38-gguf-q8-bf16.json` is still absent when this runs, the BF16 line reads `q38-gguf-q8-bf16   qwen3.8-27b   bf16  MISSING ARM -> keep 65536`; that line, not the block above, is what Task 9 carries. The measured Qwen 3.8 figures sit within 5 percent (INT8 carries the per-token scales: 1,064,960 bytes per 32-token page = 33,280 bytes/token, ratio 1.0156), so the 5 percent rule changes no constant; the ruling recorded under Step 3 adopts the exact INT8 value anyway. A line ending `MISSING ARM`, `NOT MEASURED` or `FORMAT MISMATCH` means: keep the derived constant, do not block, and carry the line verbatim into the feature page's calibration table (Task 9) and into the task report. If the benchmark has produced the Qwen 4 arms by the time this runs, their lines decide the same way.

- [ ] **Step 3: If a line says CHANGE, and for the Qwen 3.8 INT8 constant in every case.** Ruling of 2026-12-16: adopt the measured 33,280 although its ratio is within 5 percent, because the value is exact (32,768 one-byte values plus 512 bytes of fp32 scales per token), and by the same ruling adopt every other measured value, Qwen 4 BF16 21,760 included (ratio 1.0303: the page plus the block-index page per 32 tokens, as for its two sibling formats); the literals to re-pin for that change are listed after the fit-expectation paragraph below. Edit `ModelProxy/Models/SplashPreset.swift`: Qwen 3.8 `kvBytesPerToken: [.bf16: 65_536, .int8: 32_768],` or Qwen 4 `kvBytesPerToken: [.nvfp4: 6_400, .bf16: 21_120, .int8: 11_040],` with the printed rounded value; edit the matching row of the spec table `docs/specs/2026-12-15-splash-kv-cache-context-design.md:41-42` (the `INT8` / `BF16` / `NVFP4` GiB cells, recomputed as `bytes × context / 2^30` to one decimal). Then re-pin the tests that embed the old figure, each a plain literal swap computed from the new constant (`bytes × 262_144` for Qwen 3.8, `bytes × 1_000_000` for Qwen 4):

  - `ModelProxyTests/SplashPresetAndVRAMTests.swift`: in `catalogIncludesQwen38AndQwen4WithVerifiedDigests` the five `kvBytes(for:)` literals (`17_179_869_184`, `8_589_934_592`, `6_400_000_000`, `21_120_000_000`, `11_040_000_000`); in `kvFormatDropsBeforeTheWeightTier` `rec.estimate.kvBytes == 8_589_934_592`; in `sheetAndCeilingWarningShareOneFitBasis` `kvBytes == 17_179_869_184`, `totalBytes == 54_543_440_896` (= 31_457_991_680 + 1_610_612_736 + 4_294_967_296 + BF16 KV) and the ceiling expectation `requiredBytes: 54_543_440_896`; in `floorTriesEngramOffThenVisionOffAtTheSmallestQuant` `26_031_295_392` (= 13_146_393_504 + 4_294_967_296 + INT8 KV); the `kvLine` literal `"KV cache BF16 16.0 GB at 262K ctx"`.
  - `ModelProxyTests/SplashPresetSheetTests.swift`: the `"16.0 GB"`, `"8.0 GB"`, `"6.0 GB"`, `"19.7 GB"`, `"10.3 GB"` cells (`bytes × context / 1_073_741_824`, one decimal).
  - Fit expectations that can flip when a constant moves — the 64 GiB Qwen 4 line `UD-Q8_K_XL` + 2G + NVFP4 misses the ceiling by 222,400,608 bytes in `recommendsEightBitOnEveryChip` (`UD-Q6_K_XL` + `.ssdCache8G`), and the 36 GiB / 26_000 MB floor margins in `floorTriesEngramOffThenVisionOffAtTheSmallestQuant` — are re-pinned from the failing expectation's printed actual value, never by loosening the assertion.

  For the 2026-12-16 ruling (Qwen 3.8 INT8 32,768 → 33,280, so INT8 KV at 262,144 is `8_724_152_320` bytes, `134_217_728` more than before), the literals re-pin as: `8_589_934_592` → `8_724_152_320` (every place); `45_953_506_304` → `46_087_724_032`; `35_472_477_088` → `35_606_694_816`; `39_794_576_288` → `39_928_794_016`; `26_031_295_392` → `26_165_513_120`; the `"8.0 GB"` cell → `"8.1 GB"` (8.125 GiB). In the spec: line 66 reads `65,536 / 33,280 bytes` and the table's Qwen 3.8 INT8 cell reads `8.1 GiB`. Every fit verdict keeps its outcome: the narrowest margin touched is the 26,000 MiB floor, which keeps `1_097_462_880` bytes to spare.

  *Controller note, 2026-12-16, after Task 8 (corrected 2026-12-16: Engram off keeps a 256 MiB workspace, which the first figures left out): the last sentence above was written for the Qwen 3.8 INT8 move alone and is out of date for Qwen 4. With NVFP4 at the measured 7,040 bytes per token (+640,000,000 bytes at 1M tokens) `floorTriesEngramOffThenVisionOffAtTheSmallestQuant` flips, and Task 8 re-pinned it from the printed values: at 36 GiB (27 GiB ceiling) the pick is Vision off, "Vision disabled (--language-only) to fit within Unified Memory" (Vision on is 362,504,288 bytes over the ceiling of 28,991,029,248; Vision off leaves 1,248,108,448); at 26,000 MiB wired nothing fits (479,944,800 bytes over) and the minimum goes out as "Minimum footprint preset (exceeds current GPU memory budget)". The code follows the measured constant. The "Compact fit for tight Unified Memory" branch stays live for a ceiling between the Vision-on total (29,353,533,536) and the lightest list candidate's total.*

- [ ] **Step 3b: Three robustness fixes carried from earlier reviews (always).**

  a. `ModelProxy/Models/SplashPreset.swift`, in `init?(overrideIn:)`: the format names match as case-insensitively as `auto` does (Task 2's review). Replace

```swift
              let choice = SplashKVChoice(rawValue: value) else { return nil }
```

  with

```swift
              let choice = SplashKVChoice(rawValue: value.lowercased()) else { return nil }
```

  b. Same file, in `kvBytes(for:contextTokens:)`: a window that does not fit an Int64 returns nil instead of trapping (Task 2's review). Replace

```swift
        guard let perToken = kvBytesPerToken[format] else { return nil }
        return Int64((perToken * Double(contextTokens ?? contextLength)).rounded(.up))
```

  with

```swift
        let tokens = contextTokens ?? contextLength
        guard let perToken = kvBytesPerToken[format], tokens >= 0,
              perToken * Double(tokens) < Double(Int64.max) else { return nil }
        return Int64((perToken * Double(tokens)).rounded(.up))
```

  c. `ModelProxy/Services/SplashVRAMAdvisor.swift`, at the end of `pickBest`: the floor no longer force-unwraps its estimate (Task 4's review). Replace

```swift
        // The smallest catalog quant with a catalog format always estimates.
        let floorEst = estimate(preset: preset, binding: floorBinding, kvFormat: floorKV)!
        return (floorBinding, floorKV, floorEst,
                "Minimum footprint preset (exceeds current GPU memory budget)")
```

  with

```swift
        // Every catalog format has its bytes-per-token row
        // (everyCatalogKVFormatHasItsBytesPerToken). If one ever does not, the
        // floor goes out without a KV term rather than trapping the proxy.
        guard let floorEst = estimate(preset: preset, binding: floorBinding, kvFormat: floorKV) else {
            return (floorBinding, floorKV,
                    VRAMEstimate(backboneBytes: preset.quantOption(id: smallest)?.backboneBytes ?? 0,
                                 engramRAMBytes: 0, engramDiskBytes: 0, visionBytes: 0,
                                 dflash2Bytes: preset.dflash2RuntimeBytes, kvFormat: floorKV,
                                 kvBytes: 0, contextTokens: preset.contextLength),
                    "Minimum footprint preset (exceeds current GPU memory budget)")
        }
        return (floorBinding, floorKV, floorEst,
                "Minimum footprint preset (exceeds current GPU memory budget)")
```

  d. `ModelProxyTests/SplashPresetAndVRAMTests.swift`, three additions. After the line `#expect(SplashKVChoice(overrideIn: []) == nil)`:

```swift
        // Format names match as case-insensitively as `auto` does.
        #expect(SplashKVChoice(overrideIn: ["--kv-format=BF16"]) == .bf16)
        #expect(SplashKVChoice(overrideIn: ["--kv-format", "Int8"]) == .int8)
```

  After the `kvBytes(for:)` lines of `catalogIncludesQwen38AndQwen4WithVerifiedDigests` (the line that asserts `q38.kvBytes(for: .nvfp4) == nil`):

```swift
        // A window that overflows an Int64 gives nil, never a trap.
        #expect(q38.kvBytes(for: .bf16, contextTokens: .max) == nil)
        #expect(q38.kvBytes(for: .bf16, contextTokens: 0) == 0)
```

  Before `// MARK: - Manager missing-files startup guard`:

```swift
    /// The invariant `pickBest`'s floor and the catalog tests stand on: every
    /// format a preset lists has its bytes-per-token row, and no row is orphaned.
    @Test func everyCatalogKVFormatHasItsBytesPerToken() {
        for preset in SplashPreset.catalog {
            #expect(Set(preset.kvBytesPerToken.keys) == Set(preset.kvFormats), "\(preset.id)")
        }
    }
```

- [ ] **Step 4: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Models/SplashPreset.swift ModelProxy/Services/SplashVRAMAdvisor.swift docs/specs/2026-12-15-splash-kv-cache-context-design.md ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/SplashPresetSheetTests.swift
git commit -m "fix(splash): calibrate KV bytes per token against /status"
```

```json:metadata
{"files": ["ModelProxy/Models/SplashPreset.swift", "docs/specs/2026-12-15-splash-kv-cache-context-design.md", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "ModelProxyTests/SplashPresetSheetTests.swift", "ModelProxy/Services/SplashVRAMAdvisor.swift"], "verifyCommand": "python3 -I /tmp/zgate-kv-calibrate.py", "acceptanceCriteria": ["the comparison prints measured bytes/token, constant, ratio and verdict for each of the five arms", "every measured arm is within 5 percent or its constant is changed in catalog and spec with tests re-pinned", "a missing, failed or format-mismatched arm keeps its derived constant and is reported as not measured"], "modelTier": "standard"}
```

---

### Task 9: Docs

**Goal:** Bring README, the AI context page, the 2026-12-04 feature page, the two older specs and a new feature page in line with the shipped behavior.

**Files:**
- Modify: `README.md:327-328`, `docs/00-AI-CONTEXT.md:135-136, 138-140`
- Modify: `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md:12-13, 25, 41` (rows updated, history kept)
- Modify: `docs/specs/2026-11-16-splash-lifecycle-design.md:76-79`, `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md:147-148` (dated superseded notes)
- Create (on the owner's answer only, Step 5a): `docs/05-features/2026-12-15-splash-kv-cache-context.md`
- Depends on: Tasks 1–8.

**Acceptance Criteria:**
- [ ] `grep -n 'below 8-bit\|capping M1/M2' README.md docs/00-AI-CONTEXT.md` prints nothing
- [ ] The 2026-12-04 page keeps its Change History row and gains a 2026-12-15 row; its rows 12, 13 and 25 describe the current behavior with the date
- [ ] Both older specs carry a "Superseded 2026-12-15" note at the lines the spec names, with the new spec's path
- [ ] The new page has the four sections of the 2026-12-04 page (Expected Behavior, Key Files, Boundary Conditions, Change History) plus the calibration table carrying Task 8's verdict lines (when the owner approved the page)
- [ ] `CHANGELOG.md` is untouched

**Verify:** `grep -c '2026-12-15' README.md docs/00-AI-CONTEXT.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/specs/2026-11-16-splash-lifecycle-design.md docs/specs/2026-12-04-splash-presets-downloads-vram-design.md` → one count per file, each ≥ 1; `git diff --stat CHANGELOG.md` → empty.

**Steps:**

- [ ] **Step 1: README.** Replace lines 327-328 of `README.md`:

```
Mac's Unified Memory and chip variant (capping M1/M2 fork auto-recommendations
below 8-bit).
```

  with:

```
Mac's Unified Memory, 8-bit tiers included. Each preset serves its own KV cache
format (BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B) and context window
(262,144 / 1,000,000 tokens); a lower KV format is used only when memory is
short, with a visible notice (2026-12-15).
```

- [ ] **Step 2: AI context.** Replace lines 135-136 of `docs/00-AI-CONTEXT.md`:

```
Memory and fork constraints (capping auto-recommendations below 8-bit on M1/M2
`paperniuk/splash` and gating Qwen 4 on Splash `>= 1.7.6`). `WiredLimitService`
```

  with:

```
Memory, 8-bit tiers allowed on every chip and the KV cache term computed per
model, format and window; it gates Qwen 4 on Splash `>= 1.7.6` (2026-12-15). `WiredLimitService`
```

  Replace line 140 (`and format analysis: \`docs/specs/2026-12-04-splash-presets-downloads-vram-design.md\`.`) with:

```
and format analysis: `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md`; KV cache
format, context window and 8-bit recommendations: `docs/05-features/2026-12-15-splash-kv-cache-context.md`.
```

- [ ] **Step 3: The 2026-12-04 feature page (rows updated, not rewritten history).** Replace row 12's tail `Recommends the highest-precision quant + Engram mode that fits with Vision, DFlash2, and 6 GB KV headroom |` with `Recommends the highest-precision quant + Engram mode that fits with Vision, DFlash2, and a KV cache term computed per model, format and window (2026-12-15; until then a flat 6 GB KV headroom) |`. Replace the whole of row 13 with:

```
| Fork & version compatibility gates | Splash < 1.7.6 | **Qwen 4 35B-A3B** checks installed Splash `>= 1.7.6`: if older (e.g. `1.7.3-m1`), pre-downloading to SSD works immediately while Start blocks/explains until Splash updates to `1.7.6+`. The M1/M2 8-bit cap and warning were removed on 2026-12-15 (fork `1.8.2-m1` runs 8-bit kernels); a non-blocking notice now reports a KV cache running below the model's best format |
```

  Replace row 25 with:

```
| `ModelProxy/Services/SplashVRAMAdvisor.swift` | Unified Memory / wired-limit VRAM budget math (KV term per format), quant, Engram and KV-format recommender, KV-below-best notice & Splash `>= 1.7.6` version gating |
```

  Append to the Change History table (after the 2026-12-04 row, line 41):

```
| 2026-12-15 | Eight-bit cap and warning removed; the flat KV headroom became a computed KV cache term with a per-model format; the preset window is served and written. See `2026-12-15-splash-kv-cache-context.md` |
```

- [ ] **Step 4: Dated notes in the two older specs.** In `docs/specs/2026-11-16-splash-lifecycle-design.md`, after line 79 (`  forwards profile args.`) add:

```
  *Superseded 2026-12-15 by `docs/specs/2026-12-15-splash-kv-cache-context-design.md`:
  the manager now passes `--kv-format` and `--max-context` for preset profiles;
  BF16 (Qwen 3.8 27B) and NVFP4 (Qwen 4 35B-A3B) are the defaults, INT8 a
  disclosed fallback. `--prefill-mode` is unchanged.*
```

  In `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md`, after line 148 (the `Compatibility diagnostics: …` bullet) add:

```
  *Superseded 2026-12-15 by `docs/specs/2026-12-15-splash-kv-cache-context-design.md`:
  the M1/M2 8-bit avoidance and warning are gone, `kvHeadroom` is a computed KV
  cache term (`ceil(bytesPerToken × contextLength)`), and the KV format is part
  of the recommendation.*
```

- [ ] **Step 5a (owner gate):** ask the owner before creating `docs/05-features/2026-12-15-splash-kv-cache-context.md` (spec section 8, repo rule). Without an answer skip Step 5, drop the page reference from the AI-CONTEXT line 140 replacement and from the 2026-12-15 history row, drop the page's path from the Verify command (both copies) and from Step 7's `git add`, and record the pending ask in the task report.

  *Controller note, 2026-12-16: the owner answered yes — Step 5 runs as written; the page is created, referenced and committed as the brief says.*

- [ ] **Step 5: The new feature page.** Create `docs/05-features/2026-12-15-splash-kv-cache-context.md` with this content (the calibration rows carry Task 8's verdict lines verbatim — replace the three Qwen 4 rows and the two Qwen 3.8 rows with what that task printed if a line differs; a `MISSING ARM` / `NOT MEASURED` / `FORMAT MISMATCH` BF16 line makes its row `| Qwen 3.8 27B | BF16 | not measured — arm incomplete on 2026-12-15 | 65,536 | — | derived from GGUF geometry |` and the sentence below the table names the INT8 arm only):

```markdown
# Splash KV Cache Fidelity, Per-Model Context & 8-Bit Recommendations

Implements `docs/specs/2026-12-15-splash-kv-cache-context-design.md` (2026-12-15).

## Expected Behavior

| Behavior | When | What happens |
|---|---|---|
| 8-bit tiers on every chip | Preset sheet / Splash tab / fresh-install seed | `UD-Q8_K_XL` is auto-recommended whenever it fits, on M1/M2 (`paperniuk/splash` `1.8.2-m1` runs the 8-bit kernels) as on M3+. The M1/M2 cap and the 8-bit warning are gone; summaries carry no RAM tiers — the quant picker shows a per-tier fit marker instead ("Fits" / "Fits with INT8 KV" / "Does not fit") |
| KV cache format per model | Spawning a preset-backed profile | ZGate passes `--kv-format <f>`: BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B (the format it was trained with). The binding stores the choice (`kvCache`: Auto / BF16 / INT8 / NVFP4 for Qwen 4); Auto serves the first format of the model's list whose estimate fits the GPU ceiling, holding the user's quant and Engram mode |
| Computed KV term | Every estimate (sheet, advisor, ceiling warning) | `kvBytes = ceil(bytesPerToken × contextLength)` replaces the flat 6 GiB / 3 GiB headroom: 65,536 / 33,280 bytes per token for Qwen 3.8 (BF16 / INT8), 7,040 / 21,760 / 11,680 for Qwen 4 (NVFP4 / BF16 / INT8) — the values measured from the engine on 2026-12-16; Qwen 4's include its block-index page. The breakdown line reads "KV cache BF16 16.0 GB at 262K ctx"; sheet and `.exceedsVRAMCeiling` judge the same number |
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
| 2026-12-16 | Model budget without a wired limit: memory − 8 GB instead of 75%, retried at 6 GB with a tight-memory warning when nothing fits there; a wired limit set by the owner stays the budget. Qwen 4 keeps Vision on a 36 GiB Mac; the wired-limit hint names the limit the plan needs |
| 2026-12-16 | Qwen 4's draft is Inco's (`incoai/Qwen4-35B-A3B-DFlash2`, Splash's default since 1.8.0-m1) in place of RadixArk's; the seven Qwen 4 shard-1 digests re-pinned from the Hub's LFS metadata at revision 3260a77d (Unsloth's MTP re-release of 2026-12-07, sizes unchanged) |
| 2026-12-16 | Final verification at `d7723d5`: 13 suites, 168 tests; the live check printed the expected lines for Qwen 3.8 BF16 (262,144) and Qwen 4 NVFP4 with Inco's draft (1,000,000). Corrected the Context row: with an explicit `--max-context` the engine refuses to start when its budget cannot hold the window, instead of serving a smaller window. Measured in the same run: the engine's hard budget is its recommended working set less max(1 GiB, 2%) (80 GiB less 1.72 GB on a 96 GiB Mac), and the advisor's ceilings sit above it by that margin — a follow-up for the owner |
| 2026-12-16 | The engine's margin (owner 2026-12-16): a wired limit set is judged as the engine's budget — the working set less max(1 GiB, 2%) — wherever a ceiling is computed (sheet, tab, tier markers, spawn), and the wired-limit hint names the smallest whole-GB limit whose budget holds the plan: 56 GB for the 54.8 GB Qwen 4 plan, where it said 55. Without a limit the hint fires where that budget ends on the 75% wiring (47 GiB on a 64 GB Mac). Closes the follow-up of the row above |
```

- [ ] **Step 6: Verify.** Run the Verify command. Expected: each file's count is ≥ 1 and `git diff --stat CHANGELOG.md` prints nothing.

- [ ] **Step 7: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add README.md docs/00-AI-CONTEXT.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/specs/2026-11-16-splash-lifecycle-design.md docs/specs/2026-12-04-splash-presets-downloads-vram-design.md
git commit -m "docs(splash): KV cache format, per-model context and 8-bit recommendations"
```

```json:metadata
{"files": ["README.md", "docs/00-AI-CONTEXT.md", "docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md", "docs/05-features/2026-12-15-splash-kv-cache-context.md", "docs/specs/2026-11-16-splash-lifecycle-design.md", "docs/specs/2026-12-04-splash-presets-downloads-vram-design.md"], "verifyCommand": "grep -c '2026-12-15' README.md docs/00-AI-CONTEXT.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/specs/2026-11-16-splash-lifecycle-design.md docs/specs/2026-12-04-splash-presets-downloads-vram-design.md && git diff --stat CHANGELOG.md", "acceptanceCriteria": ["no 'below 8-bit' or 'capping M1/M2' wording left in README.md and docs/00-AI-CONTEXT.md", "2026-12-04 page: rows 12, 13, 25 updated with the date, history kept, 2026-12-15 row added", "both older specs carry a dated superseded note naming the new spec", "new feature page has Expected Behavior, Key Files, Boundary Conditions, calibration table and Change History (when the owner approved the page; without an answer the pending ask is recorded in the task report)", "CHANGELOG.md untouched"], "modelTier": "mechanical"}
```

---

### Task 11: Model budget without a wired limit — memory − 8 GB, then 6 GB

**Goal:** With `iogpu.wired_limit_mb` unset, size the model budget at memory − 8 GB instead of 75% of memory; when nothing fits there, retry at memory − 6 GB and keep the later level only when its pick fits, with a non-blocking tight-memory warning — a plan that fits with 8 GB left is never pushed. A wired limit set by the owner stays the budget exactly. The wired-limit hint names the limit the recommended plan needs. One helper gives the sheet, the tab and the spawn the same judging level. (Owner 2026-12-16 15:44; spec §4.8, added here. Runs after Task 9, which created the feature page, and before Task 10.)

**The owner's rule:** without a wired limit the budget is memory − 8 GB, retried at 6 GB only when nothing fits there, with a warning; 6 GB is the lowest level: there is no 4 GB level. Controller's ruling of 2026-12-16: a plan that fits with 8 GB left is never pushed.

**Files:** (every line opened at `8d9f5eb`)
- Modify: `ModelProxy/Services/SplashVRAMAdvisor.swift:39-45` (`CompatibilityIssue` cases), `:51` (`id`), `:75` (`message`), `:95-107` (`Recommendation`), `:113-121` (ceiling), `:178-182` (the four-argument `resolveKVFormat`), `:187-224` (`recommend`), `:258, 268-269, 289, 301-308` (`pickBest`), `:337-343` (`tierFit`), `:366-385` (`compatibilityIssues`)
- Modify: `ModelProxy/Views/SplashPresetSheet.swift:122-123` (`autoKVFormat`), `:126-129` (`ceilingBytes`)
- Modify: `ModelProxy/Services/SplashManager.swift:121-123` and `:141-145` (`launchCeilingBytes`), `:362-374` (`launchContext`)
- No edit: `ModelProxy/Views/SplashTabView.swift` (`activePresetIssues` :102-120 calls `compatibilityIssues`; `activePresetStatusRows` renders every issue's `message` at :554-562, as the sheet does at `SplashPresetSheet.swift:332-340` — the new advisory needs no view); `ModelProxy/Models/SplashPreset.swift` (`SplashPresetBinding.applyingKVOverride(from:)` :120 and `SplashPreset.smallestKVFormat` :279-284 stay as they are); `ModelProxy/Services/WiredLimitService.swift` (`defaultOSReserveGB` :16 and `minimumOSReserveGB` :15 are read, not changed)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:266-269, 306-310, 325-331, 403-409, 415-417, 434-441`; `ModelProxyTests/SplashPresetSheetTests.swift:17-18`; `ModelProxyTests/SplashManagerTests.swift:447`
- Docs: `docs/specs/2026-12-15-splash-kv-cache-context-design.md:75, 77, 92, 99, 112, 156`; `docs/05-features/2026-12-15-splash-kv-cache-context.md:12, 14, 16, 24, 33, 37, 58`; `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md:11, 12, 25`; `README.md:53, 56-58`; `docs/00-AI-CONTEXT.md:135-136`
- Depends on: Tasks 1–9. Runs before Task 10.

**What the rule changes, from the catalog's constants** (the run confirms each line; a line that differs is re-pinned from the printed actual value, never by loosening, and every changed recommendation is listed in the report):

| Mac | Preset | Today (75%) | After this task |
|---|---|---|---|
| 16, 24 GiB | both | minimum footprint | unchanged, reserve 8 (a minimum-footprint result at 6 GB changes nothing) |
| 32 GiB | Qwen 3.8 | minimum footprint | list fit: `UD-Q3_K_XL` + INT8 + Vision + DFlash2, 27,776,125,856 B, reserve 6 |
| 32 GiB | Qwen 4 | minimum footprint | floor: `UD-Q3_K_XL`, Engram off, Vision off, NVFP4, 27,742,920,800 B, reserve 6 |
| 36 GiB | Qwen 4 | floor, Vision off | floor: `UD-Q3_K_XL`, Engram off, Vision on, NVFP4, 29,353,533,536 B, reserve 8 (it fits at 28 GiB, so 6 GB is not tried) |
| 48 GiB | Qwen 3.8 | `UD-Q5_K_XL` + INT8 | `UD-Q6_K_XL` + INT8 + Vision, 39,928,794,016 B |
| 48 GiB | Qwen 4 | `UD-Q4_K_XL` + 2G | `UD-Q6_K_XL` + 2G + Vision, 42,322,837,600 B |
| 64 GiB | Qwen 3.8 | `UD-Q8_K_XL` + INT8 | `UD-Q8_K_XL` + BF16, 54,543,440,896 B |
| 64 GiB | Qwen 4 | `UD-Q6_K_XL` + 8G | `UD-Q8_K_XL` + 8G + Vision, 58,844,459,104 B |
| 96 GiB, and 36 GiB Qwen 3.8 | both | — | unchanged |

Two figures differ from the design note `task-11-design.md`, which counted Engram off as 0 bytes; the code keeps a 256 MiB streaming workspace for it (`SplashPreset.swift:63`): the floor with Vision on is 29,353,533,536 B (not 29,085,098,080) and with Vision off 27,742,920,800 B (not 27,474,485,344). The controller's ruling of 2026-12-16 on the retry: it runs only when nothing fits with 8 GB left, and a plan that fits at level 0 — list or floor — is never pushed to 6 GB. So on a 36 GiB Mac Qwen 4 is the compact fit at reserve 8 without the warning, although 30 GiB would fit a list candidate.

**Acceptance Criteria:**
- [ ] No wired limit: the ceiling is memory − 8 GB; a wired limit set stays `min(physical, limit)` whatever `reserveGB` says
- [ ] `recommend` retries at 6 GB only when nothing fits with 8 GB left, and keeps the later level only when its pick fits; a plan that fits at level 0 — list or floor — is never pushed; a minimum-footprint result again keeps level 0; `Recommendation.reserveGB` is 8 whenever a limit is set
- [ ] A binding whose plan fits only with 6 GB left carries the non-blocking `tightMemoryReserve` row "6 GB left for macOS: close most other applications while the model runs." in the sheet and the tab; one that fits nowhere keeps `.exceedsVRAMCeiling` at level 0's ceiling; Start is never blocked by either
- [ ] The sheet, `activePresetIssues`, the tier markers and the spawn judge one binding at the first level at which its plan fits (one helper, `judgingCeiling`)
- [ ] With no limit set, a plan that fits and needs more than 75% of memory gets the hint "This plan needs X GB; raise the macOS Wired VRAM limit to N GB." (N the need rounded up); no hint with a limit set or for a plan that fits nowhere
- [ ] Spec §4.8 states the rule; §4.3, §4.4 and §4.5 carry dated notes at the sentences below; the feature page, the 2026-12-04 page, README and the AI context page say the same; `CHANGELOG.md` is untouched

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashPresetSheetTests -only-testing:ZGateTests/SplashManagerTests -only-testing:ZGateTests/SplashTabModelTests 2>&1 | tee /tmp/zgate-task-11.log | grep -E 'Test run with|error:|✘|failed|TEST SUCCEEDED|TEST FAILED'; echo "xcodebuild exit $pipestatus[1]"` → `Test run with 66 tests in 4 suites passed` (23 + 3 + 23 + 17: the 20 tests of `SplashPresetAndVRAMTests` at `8d9f5eb` minus one replaced plus four new, then `SplashPresetSheetTests`, `SplashManagerTests`, `SplashTabModelTests` counted with `grep -c '@Test'`), then `** TEST SUCCEEDED **` and `xcodebuild exit 0`, and no `error:` or `✘` line. (The Global Constraints' `| tail -15` form prints test-host noise on this machine; this is the same xcodebuild invocation with the summary line grepped. A different test count is recorded as printed with its per-suite count; it is not a failure by itself.)

**Steps:**

- [ ] **Step 1: Write the failing tests.** `ModelProxyTests/SplashPresetAndVRAMTests.swift`.

  Replace `wiredLimitHintAlsoReportsABetterKVFormat` (lines 403-409, from `    @Test func wiredLimitHintAlsoReportsABetterKVFormat() {` to its closing `    }`) with four tests:

```swift
    @Test func budgetWithoutAWiredLimitIsMemoryMinusEightThenSixGigabytes() {
        // Owner 2026-12-16: 8 GB for macOS first; 6 GB is the lowest level.
        #expect(SplashVRAMAdvisor.reserveLadderGB == [8, 6])
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0, reserveGB: 8) == 28 * 1_073_741_824)
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0, reserveGB: 6) == 30 * 1_073_741_824)
        // A wired limit set by the owner is the budget exactly: no band above it.
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, reserveGB: 6) == 26_000 * 1_048_576)
        // Level 0 of the ladder.
        #expect(SplashVRAMAdvisor.effectiveVRAMCeilingBytes(
            physicalRAMBytes: 96 * gib, wiredLimitMB: 0) == 88 * 1_073_741_824)
        // What macOS wires by default in ZGate's model.
        #expect(SplashVRAMAdvisor.defaultWiredBytes(physicalRAMBytes: 36 * gib) == 27 * 1_073_741_824)
    }

    @Test func recommendRetriesTheSixGigabyteLevelOnlyWhenNothingFits() {
        // 36 GiB, Qwen 4: the floor fits at 28 GiB (Vision on, Engram off), so it
        // stays: a plan that fits with 8 GB left is never pushed to 6 GB, though
        // 30 GiB would fit a list candidate (a 2G Engram cache).
        let compact = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        #expect(compact.reserveGB == 8 && compact.ceilingBytes == 28 * 1_073_741_824)
        #expect(compact.reason == "Compact fit for tight Unified Memory")

        // 32 GiB, Qwen 3.8: nothing fits at 24 GiB; at 26 GiB the list does.
        let visionOn = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(visionOn.binding.quant == "UD-Q3_K_XL" && visionOn.binding.visionEnabled)
        #expect(visionOn.kvFormat == .int8 && visionOn.reason == "Best fit for local VRAM")
        #expect(visionOn.estimate.totalBytes == 27_776_125_856 && visionOn.reserveGB == 6)
        // Fitting only at 6 GB is what the warning reports, after the below-best notice.
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: visionOn.binding,
            physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
            == [.kvCacheBelowBest(format: .int8, best: .bf16), .tightMemoryReserve(reserveGB: 6)])
        let warning = SplashVRAMAdvisor.CompatibilityIssue.tightMemoryReserve(reserveGB: 6)
        #expect(warning.message == "6 GB left for macOS: close most other applications while the model runs.")
        #expect(!warning.blocksStart && warning.id == "reserve-6")

        // A minimum-footprint result again changes nothing: level 0 stays.
        let minimum = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 24 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(minimum.reason == "Minimum footprint preset (exceeds current GPU memory budget)")
        #expect(minimum.reserveGB == 8 && minimum.ceilingBytes == 16 * 1_073_741_824)

        // A wired limit set is the budget: one level, no retry above it.
        let limited = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, chip: nil)
        #expect(limited.reason == "Minimum footprint preset (exceeds current GPU memory budget)")
        #expect(limited.reserveGB == 8 && limited.ceilingBytes == 26_000 * 1_048_576)
    }

    @Test func wiredLimitHintNamesTheLimitThePlanNeeds() {
        // 64 GiB, Qwen 4: Q8 with an 8G Engram cache fits the 56 GiB budget but
        // needs more than the 48 GiB macOS wires by default in ZGate's model.
        let q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(q4.binding.quant == "UD-Q8_K_XL")
        #expect(q4.wiredLimitUpgradeHint == "This plan needs 54.8 GB; raise the macOS Wired VRAM limit to 55 GB.")
        // 36 GiB, Qwen 3.8: 25.9 GiB, under the 27 GiB default: nothing to say.
        let q38 = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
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

    @Test func judgedBindingTakesTheFirstLevelItsPlanFits() {
        let q4 = SplashPreset.qwen4_35B_A3B
        let floor = SplashPresetBinding(
            presetID: q4.id, quant: "UD-Q3_K_XL", visionEnabled: false, dflash2Enabled: true, engramMode: .off)
        // The floor with Vision off fits nowhere at 24 GiB and fits at 26 GiB.
        #expect(SplashVRAMAdvisor.judgingCeiling(
            preset: q4, binding: floor, physicalRAMBytes: 32 * gib, wiredLimitMB: 0)
            == (ceilingBytes: 26 * 1_073_741_824, reserveGB: 6))
        // Q8 with the full Engram table fits nowhere: level 0 judges it.
        let q8 = SplashPresetBinding(presetID: q4.id, quant: "UD-Q8_K_XL")
        #expect(SplashVRAMAdvisor.judgingCeiling(
            preset: q4, binding: q8, physicalRAMBytes: 32 * gib, wiredLimitMB: 0)
            == (ceilingBytes: 24 * 1_073_741_824, reserveGB: 8))
        // A wired limit is one level, whatever the reserve.
        #expect(SplashVRAMAdvisor.judgingCeiling(
            preset: q4, binding: floor, physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000)
            == (ceilingBytes: 26_000 * 1_048_576, reserveGB: 8))
        // The issue list follows: the warning, not the ceiling advisory.
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: q4, binding: floor, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
            == [.tightMemoryReserve(reserveGB: 6)])
        // A tier marker is judged the same way: this tier fits only at 6 GB.
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q3_K_XL", physicalRAMBytes: 32 * gib, wiredLimitMB: 0)
            == .fitsLowerKV(.int8))
    }
```

  Re-pin the five tests whose ceilings move. Each old string occurs once in the file.

  `recommendsEightBitOnEveryChip`, lines 247-264. Old:

```text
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
```

  New:

```text
        // 64 GB M2 Max (fork, 56 GiB budget): Qwen4 picks UD-Q8_K_XL with an 8G Engram cache.
        let m2Max64_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(m2Max64_q4.binding.quant == "UD-Q8_K_XL")
        #expect(m2Max64_q4.binding.engramMode == .ssdCache8G)

        // 64 GB M3 Max (official, 56 GiB budget): the same UD-Q8_K_XL; the hint names the
        // wired limit the plan needs (54.8 GiB is over the 48 GiB macOS wires by default).
        let m3Max64_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(m3Max64_q4.binding.quant == "UD-Q8_K_XL")
        #expect(m3Max64_q4.wiredLimitUpgradeHint == "This plan needs 54.8 GB; raise the macOS Wired VRAM limit to 55 GB.")

        // 48 GB Mac: Qwen4 fits UD-Q6_K_XL with a 2G Engram cache.
        let mac48_q4 = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .officialM3Plus)
        #expect(mac48_q4.binding.quant == "UD-Q6_K_XL")
        #expect(mac48_q4.binding.engramMode == .ssdCache2G)
```

  In the same test, old `        // 24 GB Mac: Qwen3.8 picks compact UD-Q3_K_XL.` → new `        // 24 GB Mac: nothing fits Qwen3.8; the minimum footprint is UD-Q3_K_XL.`

  `kvFormatDropsBeforeTheWeightTier`, lines 306-310. Old:

```text
        // 48 GiB Mac (36 GiB ceiling), Qwen 3.8: Q8 and Q6 fit at no KV format;
        // Q5 + INT8 + Vision + DFlash2 does (decision D2).
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(rec.binding.quant == "UD-Q5_K_XL")
```

  New:

```text
        // 48 GiB Mac (40 GiB budget), Qwen 3.8: Q8 fits at no KV format;
        // Q6 + INT8 + Vision + DFlash2 does (decision D2).
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B, physicalRAMBytes: 48 * gib, wiredLimitMB: 0, chip: .forkM1M2)
        #expect(rec.binding.quant == "UD-Q6_K_XL")
```

  `resolveKVFormatHoldsTheUsersQuant`, lines 325-331. Old:

```text
        // 64 GiB (48 GiB ceiling): BF16 needs 54.5 GB, so INT8 it is — with the notice.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 64 * gib, wiredLimitMB: 0) == .int8)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8,
            physicalRAMBytes: 64 * gib, wiredLimitMB: 0, chip: nil
        ).contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
```

  New (with no limit the 56 GiB budget takes BF16 on 64 GiB, so the INT8 case gets a wired limit):

```text
        // 64 GiB with a 47,000 MiB wired limit: BF16 needs 54.5 GB, so INT8 it is — with the notice.
        #expect(SplashVRAMAdvisor.resolveKVFormat(
            preset: .qwen38_27B, binding: forcedQ8, physicalRAMBytes: 64 * gib, wiredLimitMB: 47_000) == .int8)
        #expect(SplashVRAMAdvisor.compatibilityIssues(
            preset: .qwen38_27B, binding: forcedQ8,
            physicalRAMBytes: 64 * gib, wiredLimitMB: 47_000, chip: nil
        ).contains { $0 == .kvCacheBelowBest(format: .int8, best: .bf16) })
```

  `tierFitMarksEachQuantRow`, lines 415-417. Old:

```text
        let lower = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q8_K_XL", physicalRAMBytes: 64 * gib, wiredLimitMB: 0)
        #expect(lower == .fitsLowerKV(.int8) && lower.label == "Fits with INT8 KV")
```

  New:

```text
        // 48 GiB (40 GiB budget): Q6 fits with INT8 only; Q8 at 64 GiB now fits with BF16.
        let lower = SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q6_K_XL", physicalRAMBytes: 48 * gib, wiredLimitMB: 0)
        #expect(lower == .fitsLowerKV(.int8) && lower.label == "Fits with INT8 KV")
        #expect(SplashVRAMAdvisor.tierFit(
            preset: .qwen38_27B, quant: "UD-Q8_K_XL", physicalRAMBytes: 64 * gib, wiredLimitMB: 0) == .fitsBestKV(.bf16))
```

  `floorTriesEngramOffThenVisionOffAtTheSmallestQuant`, lines 434-441. Old:

```text
        // Qwen 4 on 36 GiB (27 GiB ceiling): no list candidate fits with Vision on;
        // the smallest quant with Engram off and Vision off does.
        let compact = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        #expect(compact.binding.quant == "UD-Q3_K_XL" && compact.binding.engramMode == .off)
        #expect(!compact.binding.visionEnabled && compact.binding.dflash2Enabled)
        #expect(compact.kvFormat == .nvfp4)
        #expect(compact.reason == "Vision disabled (--language-only) to fit within Unified Memory")
```

  New:

```text
        // Qwen 4 on 36 GiB (28 GiB budget): no list candidate fits; the smallest
        // quant with Engram off and Vision on does, so nothing is retried (owner
        // 2026-12-16). On 32 GiB nothing fits at 24 GiB; at 26 GiB the floor with
        // Vision off does.
        let compact = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 36 * gib, wiredLimitMB: 0, chip: nil)
        #expect(compact.binding.quant == "UD-Q3_K_XL" && compact.binding.engramMode == .off)
        #expect(compact.binding.visionEnabled && compact.binding.dflash2Enabled)
        #expect(compact.kvFormat == .nvfp4 && compact.reserveGB == 8)
        #expect(compact.estimate.totalBytes == 29_353_533_536)
        #expect(compact.reason == "Compact fit for tight Unified Memory")
        let visionOff = SplashVRAMAdvisor.recommend(
            preset: .qwen4_35B_A3B, physicalRAMBytes: 32 * gib, wiredLimitMB: 0, chip: nil)
        #expect(visionOff.binding.quant == "UD-Q3_K_XL" && visionOff.binding.engramMode == .off)
        #expect(!visionOff.binding.visionEnabled && visionOff.binding.dflash2Enabled)
        #expect(visionOff.kvFormat == .nvfp4 && visionOff.reserveGB == 6)
        #expect(visionOff.reason == "Vision disabled (--language-only) to fit within Unified Memory")
```

  `ModelProxyTests/SplashPresetSheetTests.swift:17-18`. Old:

```text
        let int8 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 64 * gib, wiredLimitMB: 0)
```

  New:

```text
        // A 47,000 MiB wired limit on 64 GiB: BF16 does not fit, INT8 does (with no
        // limit the 56 GiB budget takes BF16 since 2026-12-16).
        let int8 = SplashVRAMAdvisor.resolveKVFormat(
            preset: q38, binding: q38Q8, physicalRAMBytes: 64 * gib, wiredLimitMB: 47_000)
```

  `ModelProxyTests/SplashManagerTests.swift:447`. Old `                launchCeilingBytes: { ceiling })` → new `                launchCeilingBytes: { _, _ in ceiling })`

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: build failure — `value of type 'SplashVRAMAdvisor.Recommendation' has no member 'reserveGB'`, `type 'SplashVRAMAdvisor' has no member 'reserveLadderGB'` (the same for `ceilingBytes`, `defaultWiredBytes`, `judgingCeiling`), `cannot infer contextual base in reference to member 'tightMemoryReserve'`, and for the manager test `contextual closure type '@Sendable () -> Int64' expects 0 arguments, but 2 were used in closure body`. One of these printing is enough; `xcodebuild exit` is non-zero.

- [ ] **Step 3: Implement — the advisor.** `ModelProxy/Services/SplashVRAMAdvisor.swift`. Each old string occurs once in the file.

  3a. The advisory. After line 45 (`        case kvCacheBelowBest(format: SplashKVFormat, best: SplashKVFormat)`) add:

```swift
        /// The binding's plan fits only with less than 8 GB left for macOS
        /// (owner 2026-12-16). Advisory; the ladder stops at 6 GB.
        case tightMemoryReserve(reserveGB: Int)
```

  After line 51 (`            case .kvCacheBelowBest(let f, let b): return "kv-\(f.rawValue)-\(b.rawValue)"`) add:

```swift
            case .tightMemoryReserve(let reserve): return "reserve-\(reserve)"
```

  After line 75 (`                return "KV cache runs at \(format.label) instead of \(best.label) — lower fidelity on long contexts. A lower quant tier or a higher wired limit restores \(best.label)."`) add, before the closing brace of `message`:

```swift
            case .tightMemoryReserve(let reserve):
                return "\(reserve) GB left for macOS: close most other applications while the model runs."
```

  `blocksStart` (lines 55-58) is not touched: only `.splashVersionTooOld` blocks.

  3b. `Recommendation` and the pick marker. Old (lines 102-107):

```swift
        let reason: String
        /// Non-nil when `wiredLimitMB == 0` and raising `iogpu.wired_limit_mb`
        /// unlocks a better tier, keeps the Engram table in RAM, or restores a
        /// better KV format.
        let wiredLimitUpgradeHint: String?
    }
```

  New:

```swift
        let reason: String
        /// GB left for macOS by the budget that judged the pick (owner
        /// 2026-12-16): 8 whenever a wired limit is set, else the first level
        /// of `reserveLadderGB` at which a pick that fit nowhere with 8 GB comes to fit.
        let reserveGB: Int
        /// Non-nil when `wiredLimitMB == 0` and a plan that fits needs more than
        /// the 75% of memory ZGate models as macOS's default wiring: names the
        /// wired limit to set.
        let wiredLimitUpgradeHint: String?
    }

    /// How a `pickBest` result was reached (spec §4.4). The reason strings say
    /// it in words; code compares this.
    enum PickOutcome: Equatable, Sendable {
        /// A candidate of the ordered list fits the ceiling.
        case list
        /// The smallest quant with Engram off fits, Vision on or off.
        case floor
        /// Nothing fits: the minimum footprint goes out anyway (spec §4.6).
        case minimumFootprint

        var fits: Bool { self != .minimumFootprint }
    }
```

  3c. The ceiling and the ladder. Old (lines 113-121):

```swift
    /// Effective Metal wired allocation ceiling: explicit `iogpu.wired_limit_mb`
    /// when `> 0`, else macOS's default ~75% of physical Unified Memory.
    static func effectiveVRAMCeilingBytes(physicalRAMBytes: UInt64, wiredLimitMB: Int) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return min(physical, Int64(wiredLimitMB) * mib)
        }
        return Int64(Double(physical) * 0.75)
    }
```

  New:

```swift
    /// GB left for macOS when no wired limit is set (owner 2026-12-16): 8
    /// first, then 6 — the lowest level; there is no 4 GB level.
    static let reserveLadderGB: [Int] = [WiredLimitService.defaultOSReserveGB,
                                         WiredLimitService.minimumOSReserveGB]

    /// Effective Metal wired allocation ceiling: an explicit `iogpu.wired_limit_mb`
    /// when `> 0` (the owner's budget, exact), else physical memory minus
    /// `reserveGB` for macOS.
    static func ceilingBytes(
        physicalRAMBytes: UInt64, wiredLimitMB: Int, reserveGB: Int
    ) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return min(physical, Int64(wiredLimitMB) * mib)
        }
        return max(0, physical - Int64(reserveGB) * gib)
    }

    /// Level 0 of the ladder: a wired limit when set, else memory − 8 GB.
    static func effectiveVRAMCeilingBytes(physicalRAMBytes: UInt64, wiredLimitMB: Int) -> Int64 {
        ceilingBytes(physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
                     reserveGB: reserveLadderGB[0])
    }

    /// What macOS wires by default in ZGate's model: ~75% of physical memory.
    static func defaultWiredBytes(physicalRAMBytes: UInt64) -> Int64 {
        Int64(Double(Int64(min(physicalRAMBytes, UInt64(Int64.max)))) * 0.75)
    }

    /// The level that judges a plan (owner 2026-12-16): with a wired limit set
    /// there is one, the limit; without one, the first level of `reserveLadderGB`
    /// at which `fits(ceiling)` holds — 8 GB left, then 6 GB. When no level
    /// holds it, level 0 is returned, so a warning carries the full gap.
    static func judgingLevel(
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int,
        fits: (Int64) -> Bool
    ) -> (ceilingBytes: Int64, reserveGB: Int) {
        let first = reserveLadderGB[0]
        for level in wiredLimitMB > 0 ? [first] : reserveLadderGB {
            let ceiling = ceilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: level)
            if fits(ceiling) {
                return (ceiling, level)
            }
        }
        return (ceilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: first), first)
    }

    /// The level that judges one binding: the first at which its plan fits —
    /// the format it names, else any format the model offers. `reserveGB` 6
    /// means the plan fits only with 6 GB left for macOS.
    static func judgingCeiling(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int
    ) -> (ceilingBytes: Int64, reserveGB: Int) {
        judgingLevel(physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB) { ceiling in
            let named = binding.kvCache.format.flatMap { preset.kvFormats.contains($0) ? $0 : nil }
            return (named.map { [$0] } ?? preset.kvFormats).contains { format in
                guard let est = estimate(preset: preset, binding: binding, kvFormat: format) else { return false }
                return est.totalBytes <= ceiling
            }
        }
    }
```

  3d. The four-argument `resolveKVFormat` (lines 178-181) judges at the binding's level too. Old:

```swift
        resolveKVFormat(
            preset: preset, binding: binding,
            ceilingBytes: effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB))
    }
```

  New:

```swift
        resolveKVFormat(
            preset: preset, binding: binding,
            ceilingBytes: judgingCeiling(
                preset: preset, binding: binding,
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB).ceilingBytes)
    }
```

  3e. `recommend`: replace its body from `    static func recommend(` (line 187) to the closing `    }` of the function (line 224); the doc comment above it (lines 184-186) stays. New:

```swift
    static func recommend(
        preset: SplashPreset,
        physicalRAMBytes: UInt64 = systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current
    ) -> Recommendation {
        var pick = pickBest(preset: preset, ceilingBytes: ceilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
            reserveGB: reserveLadderGB[0]))
        var reserveGB = reserveLadderGB[0]
        // No wired limit and nothing fits with 8 GB left (owner 2026-12-16):
        // try the lower levels and keep the first pick that fits. A plan that
        // fits at level 0 — list or floor — is never pushed; a minimum-footprint
        // result again changes nothing: level 0's stays.
        if wiredLimitMB <= 0, pick.outcome == .minimumFootprint {
            for level in reserveLadderGB.dropFirst() {
                let retry = pickBest(preset: preset, ceilingBytes: ceilingBytes(
                    physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: level))
                if retry.outcome.fits {
                    (pick, reserveGB) = (retry, level)
                    break
                }
            }
        }

        // A plan that fits but needs more than macOS wires by default in
        // ZGate's model: the owner has to raise the wired limit for it.
        var hint: String?
        if wiredLimitMB <= 0, pick.outcome.fits,
           pick.estimate.totalBytes > defaultWiredBytes(physicalRAMBytes: physicalRAMBytes) {
            let need = Double(pick.estimate.totalBytes) / Double(gib)
            hint = "This plan needs \(String(format: "%.1f GB", need)); raise the macOS Wired VRAM limit to \(Int(need.rounded(.up))) GB."
        }

        return Recommendation(
            binding: pick.binding,
            kvFormat: pick.kvFormat,
            estimate: pick.estimate,
            ceilingBytes: ceilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB, reserveGB: reserveGB),
            reason: pick.reason,
            reserveGB: reserveGB,
            wiredLimitUpgradeHint: hint)
    }
```

  3f. `pickBest` returns the marker. Five replacements. Old `    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate, reason: String) {` → new `    ) -> (binding: SplashPresetBinding, kvFormat: SplashKVFormat, estimate: VRAMEstimate, reason: String, outcome: PickOutcome) {`. Old `                        describeChoice(preset: preset, binding: fit.binding))` → new `                        describeChoice(preset: preset, binding: fit.binding), outcome: .list)`. Old `                return (b, kv, est, reason)` → new `                return (b, kv, est, reason, outcome: .floor)`. Old `                    minimumReason)` → new `                    minimumReason, outcome: .minimumFootprint)`. Old `        return (floorBinding, floorKV, floorEst, minimumReason)` → new `        return (floorBinding, floorKV, floorEst, minimumReason, outcome: .minimumFootprint)`.

  3g. `tierFit` (lines 337-343). Old:

```swift
        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        guard let fit = firstFit(preset: preset, quant: q, ceilingBytes: ceiling) else {
            return .doesNotFit
        }
        return fit.kvFormat == best ? .fitsBestKV(fit.kvFormat) : .fitsLowerKV(fit.kvFormat)
    }
```

  New:

```swift
        // The marker is judged like the recommendation (owner 2026-12-16): at
        // the first level at which the tier's plan fits.
        let judged = judgingLevel(physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB) { ceiling in
            firstFit(preset: preset, quant: q, ceilingBytes: ceiling) != nil
        }
        guard let fit = firstFit(preset: preset, quant: q, ceilingBytes: judged.ceilingBytes) else {
            return .doesNotFit
        }
        return fit.kvFormat == best ? .fitsBestKV(fit.kvFormat) : .fitsLowerKV(fit.kvFormat)
    }
```

  3h. `compatibilityIssues` (lines 366-385). Old:

```swift
        let ceiling = effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let kvFormat = resolveKVFormat(preset: preset, binding: binding, ceilingBytes: ceiling)
        if let best = preset.kvFormats.first, kvFormat != best {
            // Whenever the served format is not the model's best, whether the
            // advisor chose it or the user did (spec §4.5).
            issues.append(.kvCacheBelowBest(format: kvFormat, best: best))
        }

        // One fit basis (spec §4.3): the same computed estimate the sheet shows.
        if let est = estimate(preset: preset, binding: binding, kvFormat: kvFormat),
           est.totalBytes > ceiling {
            let maxWiredMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let maxCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: maxWiredMB)
            issues.append(.exceedsVRAMCeiling(
                requiredBytes: est.totalBytes,
                ceilingBytes: ceiling,
                fitsIfWiredLimitRaised: wiredLimitMB <= 0 && est.totalBytes <= maxCeiling))
        }
```

  New:

```swift
        // One fit basis (spec §4.3) and one judging level (owner 2026-12-16):
        // the first reserve level at which the binding's plan fits — the one
        // the sheet and the spawn use.
        let judged = judgingCeiling(
            preset: preset, binding: binding,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
        let kvFormat = resolveKVFormat(preset: preset, binding: binding, ceilingBytes: judged.ceilingBytes)
        if let best = preset.kvFormats.first, kvFormat != best {
            // Whenever the served format is not the model's best, whether the
            // advisor chose it or the user did (spec §4.5).
            issues.append(.kvCacheBelowBest(format: kvFormat, best: best))
        }
        if wiredLimitMB <= 0, judged.reserveGB != reserveLadderGB[0] {
            // The plan fits only with less than 8 GB left for macOS.
            issues.append(.tightMemoryReserve(reserveGB: judged.reserveGB))
        }

        if let est = estimate(preset: preset, binding: binding, kvFormat: kvFormat),
           est.totalBytes > judged.ceilingBytes {
            let maxWiredMB = WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: physicalRAMBytes, osReserveGB: 8)
            let maxCeiling = effectiveVRAMCeilingBytes(
                physicalRAMBytes: physicalRAMBytes, wiredLimitMB: maxWiredMB)
            issues.append(.exceedsVRAMCeiling(
                requiredBytes: est.totalBytes,
                ceilingBytes: judged.ceilingBytes,
                fitsIfWiredLimitRaised: wiredLimitMB <= 0 && est.totalBytes <= maxCeiling))
        }
```

- [ ] **Step 3b: The sheet.** `ModelProxy/Views/SplashPresetSheet.swift`. Old (lines 122-123):

```swift
        return SplashVRAMAdvisor.resolveKVFormat(
            preset: currentPreset, binding: auto, ceilingBytes: ceilingBytes)
```

  New (Auto is judged at the level of the binding Auto would launch):

```swift
        return SplashVRAMAdvisor.resolveKVFormat(
            preset: currentPreset, binding: auto,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
```

  Old (lines 126-129):

```swift
    private var ceilingBytes: Int64 {
        SplashVRAMAdvisor.effectiveVRAMCeilingBytes(
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
    }
```

  New:

```swift
    /// The ceiling that judges the binding on screen (owner 2026-12-16): a
    /// wired limit when one is set, else the first reserve level its plan fits —
    /// the one the tab and the spawn use.
    private var ceilingBytes: Int64 {
        SplashVRAMAdvisor.judgingCeiling(
            preset: currentPreset, binding: currentBinding,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB).ceilingBytes
    }
```

- [ ] **Step 3c: The spawn.** `ModelProxy/Services/SplashManager.swift`. Old (lines 121-123):

```swift
    /// GPU memory ceiling a spawn resolves a preset's KV format against
    /// (spec 2026-12-15 §4.2). Injectable; the default reads the Mac.
    private let launchCeilingBytes: @Sendable () -> Int64
```

  New:

```swift
    /// GPU memory ceiling a spawn resolves a preset's KV format against
    /// (spec 2026-12-15 §4.2): the level that judges the binding being launched
    /// (owner 2026-12-16). Injectable; the default reads the Mac.
    private let launchCeilingBytes: @Sendable (SplashPreset, SplashPresetBinding) -> Int64
```

  Old (lines 141-145):

```swift
        launchCeilingBytes: @escaping @Sendable () -> Int64 = {
            SplashVRAMAdvisor.effectiveVRAMCeilingBytes(
                physicalRAMBytes: SplashVRAMAdvisor.systemMemoryBytes(),
                wiredLimitMB: WiredLimitService.liveWiredLimitMB())
        }
```

  New:

```swift
        launchCeilingBytes: @escaping @Sendable (SplashPreset, SplashPresetBinding) -> Int64 = {
            SplashVRAMAdvisor.judgingCeiling(
                preset: $0, binding: $1,
                physicalRAMBytes: SplashVRAMAdvisor.systemMemoryBytes(),
                wiredLimitMB: WiredLimitService.liveWiredLimitMB()).ceilingBytes
        }
```

  Old (lines 362-374):

```swift
    /// Spec 2026-12-15 §4.2: a preset-backed profile serves its preset's window
    /// and KV format — the binding's choice, else the best that fits the current
    /// ceiling. A `--kv-format` pinned in `extraArgs` wins at the engine, so it
    /// is resolved against. Custom profiles get neither flag: their geometry is
    /// unknown, so their fit cannot be judged.
    private func launchContext(_ profile: SplashProfile) -> (kvFormat: SplashKVFormat?, maxContext: Int?) {
        guard let stored = profile.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return (nil, nil) }
        let binding = stored.applyingKVOverride(from: profile.extraArgs)
        return (SplashVRAMAdvisor.resolveKVFormat(
                    preset: preset, binding: binding, ceilingBytes: launchCeilingBytes()),
                preset.contextLength)
    }
```

  New:

```swift
    /// Spec 2026-12-15 §4.2: a preset-backed profile serves its preset's window
    /// and KV format — the binding's choice, else the best that fits the ceiling
    /// that judges this binding: the first reserve level its plan fits (owner
    /// 2026-12-16), the same one the sheet and the tab use. A `--kv-format`
    /// pinned in `extraArgs` wins at the engine, so it is resolved against.
    /// Custom profiles get neither flag: their geometry is unknown, so their fit
    /// cannot be judged.
    private func launchContext(_ profile: SplashProfile) -> (kvFormat: SplashKVFormat?, maxContext: Int?) {
        guard let stored = profile.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return (nil, nil) }
        let binding = stored.applyingKVOverride(from: profile.extraArgs)
        return (SplashVRAMAdvisor.resolveKVFormat(
                    preset: preset, binding: binding, ceilingBytes: launchCeilingBytes(preset, binding)),
                preset.contextLength)
    }
```

- [ ] **Step 4: Run to verify it passes.** Run the Verify command. Expected: `Test run with 66 tests in 4 suites passed`, `** TEST SUCCEEDED **`, `xcodebuild exit 0`. A `✘` line names the test whose expectation moved: compare with the table above, re-pin from the printed actual value, never by loosening, and list the change in the report.

- [ ] **Step 5: Docs.** Edits are exact string replacements through one script that asserts each old string occurs exactly once in its file before writing (a moved anchor stops the task). The plan file's own copy of the feature page (under Task 9, Step 5) gets the seven page edits below too; the controller applies them there, the task does not touch the plan file.

  5a. Spec `docs/specs/2026-12-15-splash-kv-cache-context-design.md` — the sentences of §4.3 to §4.5 that get a dated note are line 75 (the resolver's ceiling), line 77 (the old hint condition), line 92 (the worked example's 36 GiB ceiling and its Q5 pick) and line 99 (the fit marker); the code block at lines 87-89 is covered by the note placed above line 92. Old strings first, new strings after:

  - Old `the floor of §4.4 and the spawn follow this one rule).` → new `the floor of §4.4 and the spawn follow this one rule). *Dated 2026-12-16 (§4.8): "the ceiling" is the first level of the reserve ladder at which the binding's plan fits — 8 GB left, then 6 GB with the §4.5 tight-memory notice.*`
  - Old `- The wired-limit hint also fires when the recommended wired limit would let a better KV format fit.` → new `- The wired-limit hint also fires when the recommended wired limit would let a better KV format fit. *Superseded 2026-12-16 (§4.8): with no wired limit set the hint fires when a plan that fits needs more than the 75% of memory ZGate models as macOS's default, and names the limit to set.*`
  - Old `Worked on a 48 GiB Mac (36 GiB ceiling), Qwen 3.8 27B: Q8 and Q6 do not fit at any KV format; **Q5 + INT8 + Vision + DFlash2 fits** and is recommended, with the notice of §4.5.` → new:

```text
*Dated 2026-12-16 (§4.8): "the ceiling" of the list and the floor above is memory − 8 GB when no wired limit is set, and a pick that fits nowhere is retried at 6 GB.*

Worked on a 48 GiB Mac (36 GiB ceiling), Qwen 3.8 27B: Q8 and Q6 do not fit at any KV format; **Q5 + INT8 + Vision + DFlash2 fits** and is recommended, with the notice of §4.5. *Superseded 2026-12-16: at 40 GiB (48 − 8) Q6 + INT8 + Vision + DFlash2 fits and is recommended.*
```

  - Old `in place of the RAM tiers removed from the summaries.` → new `in place of the RAM tiers removed from the summaries. *Since 2026-12-16 (§4.8) a tier is judged at the first reserve level at which its plan fits.*`
  - Old `## 5. Boundary Conditions` → new:

```text
### 4.8 Model Budget Without a Wired Limit (owner, 2026-12-16)

1. No wired limit set (`iogpu.wired_limit_mb` = 0): the model budget is memory − 8 GB (until 2026-12-16: 75% of memory). 28 GB on a 36 GB Mac, so Qwen 4 at 1M context keeps Vision.
2. If nothing fits with 8 GB left, the pick is retried with 6 GB left and the later level is kept only when its pick fits, with the non-blocking notice `tightMemoryReserve`: "6 GB left for macOS: close most other applications while the model runs." A plan that fits with 8 GB left — a list fit or the floor — is never pushed. 6 GB is the lowest level: there is no 4 GB level.
3. A wired limit set by the owner stays the budget, exactly as before: no band above it.
4. The wired-limit hint stays, on a new condition: no limit set, a plan that fits, and an estimate over the 75% of memory ZGate models as macOS's default wiring. "This plan needs X GB; raise the macOS Wired VRAM limit to N GB.", N the need rounded up to whole GB. The 75% figure is not printed: it is ZGate's model of macOS's default wiring (unverified above 36 GB; owner follow-up).
5. One level judges a binding everywhere — the sheet, the tab, the tier markers and the spawn: the first level at which its plan fits. A binding that fits nowhere keeps the `.exceedsVRAMCeiling` advisory at level 0's ceiling.

Budget in GiB with no wired limit, first level then second: 16 GB → 8 then 10; 24 → 16 then 18; 32 → 24 then 26; 36 → 28 then 30; 48 → 40 then 42; 64 → 56 then 58; 96 → 88 then 90.

## 5. Boundary Conditions
```

  - Old `The spec follows the example shown when decision D2 was made; say if Q6 without Vision is preferred.` (line 156, the last line of the file) → new:

```text
The spec follows the example shown when decision D2 was made; say if Q6 without Vision is preferred.

## Change History

| Date | Change |
|---|---|
| 2026-12-15 | Spec written and approved |
| 2026-12-16 | §4.8 added: without a wired limit the model budget is memory − 8 GB, retried at 6 GB with a notice; dated notes in §4.3, §4.4 and §4.5 |
```

  5b. Feature page `docs/05-features/2026-12-15-splash-kv-cache-context.md`, seven edits. Old strings are single lines or line tails; "append" means: the new text follows on the next line.

  - Row 12 (recommender): old `` On a 48 GiB Mac Qwen 3.8 recommends `UD-Q5_K_XL` + INT8 + Vision on | `` → new `` The budget is memory − 8 GB when no wired limit is set, retried at 6 GB only when nothing fits there (2026-12-16). On a 48 GiB Mac Qwen 3.8 recommends `UD-Q6_K_XL` + INT8 + Vision on | ``, then append the row `` | Tight-memory warning | A binding whose plan fits only with 6 GB left for macOS | Non-blocking `tightMemoryReserve` row in the sheet and the tab: "6 GB left for macOS: close most other applications while the model runs." A wired limit set by the owner is the budget exactly, with no retry above it; 6 GB is the lowest level (2026-12-16) | ``
  - Row 14 (hint): old `` | Wired-limit hint | `iogpu.wired_limit_mb` unset | Also fires when the recommended wired limit would let a better KV format fit: "Raising macOS Wired VRAM to 56 GB restores BF16 KV cache." | `` → new `` | Wired-limit hint | `iogpu.wired_limit_mb` unset | Fires when a plan that fits needs more than the 75% of memory ZGate models as macOS's default wiring: "This plan needs 54.8 GB; raise the macOS Wired VRAM limit to 55 GB." (2026-12-16; until then it compared the 75% pick with the memory − 8 GB pick) | ``
  - Row 16: old `| Custom profiles | Custom profile active or edited | No KV or context flag` → new `| Custom profiles | Custom profile active | No KV or context flag`
  - Row 24 (Key Files): old `` `tierFit`, `kvCacheBelowBest`, the wired-limit hint | `` → new `` `ceilingBytes(physicalRAMBytes:wiredLimitMB:reserveGB:)` and `reserveLadderGB` (memory − 8 GB, then 6 GB, without a wired limit), `judgingCeiling`, `tierFit`, `kvCacheBelowBest`, `tightMemoryReserve`, the wired-limit hint | ``
  - Row 33: after `` while the sheet's estimate shows ZGate's own pick. `` append `` - A `--max-context` pinned in Extra args changes the window the engine serves, not the window ZGate sizes the KV cache for. ``
  - Row 37: old `` - The advisor holds the ceiling strictly (total ≤ ceiling). With the measured Qwen 4 KV sizes a 36 GiB Mac (27 GiB ceiling) is advised Vision off for Qwen 4 (`UD-Q3_K_XL`, Engram off, NVFP4): Vision on is 94,068,832 bytes over the ceiling, Vision off leaves 1,516,543,904. At a 26,000 MiB wired limit nothing fits and the minimum footprint is returned with its "exceeds current GPU memory budget" reason. `` → new `` - The advisor holds the ceiling strictly (total ≤ ceiling). Without a wired limit the ceiling is memory − 8 GB, and when nothing fits there the pick is retried at memory − 6 GB, kept only when it fits, with the tight-memory warning (2026-12-16; until then 75% of memory, which advised Vision off for Qwen 4 on a 36 GiB Mac). At a 26,000 MiB wired limit nothing fits and the minimum footprint is returned with its "exceeds current GPU memory budget" reason. ``
  - Row 58 (history): after `where the derived figures said Vision on |` append `| 2026-12-16 | Model budget without a wired limit: memory − 8 GB instead of 75%, retried at 6 GB with a tight-memory warning when nothing fits there; a wired limit set by the owner stays the budget. Qwen 4 keeps Vision on a 36 GiB Mac; the wired-limit hint names the limit the plan needs |`

  5c. `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`. Old `` (`--ple-memory 2G|4G|8G`) `` → new `` (`--ple-memory 2G\|4G\|8G`) ``. Old `` (`sysctl iogpu.wired_limit_mb`, or 75% default) `` → new `` (`sysctl iogpu.wired_limit_mb`, or memory − 8 GB without one, retried at 6 GB with a warning — 2026-12-16; 75% until then) ``. Old `` quant, Engram and KV-format recommender, KV-below-best notice & Splash `>= 1.7.6` version gating | `` → new `` quant, Engram and KV-format recommender, the memory − 8 GB budget and its 6 GB retry (2026-12-16), KV-below-best and tight-memory notices & Splash `>= 1.7.6` version gating (2026-12-15) | ``

  5d. `README.md`. Old `` offload (`--ple-memory`) for your Mac's Unified Memory and chip variant, and `` → new `` offload (`--ple-memory`) for your Mac's Unified Memory, and ``. Old (lines 56-58):

```text
[`docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`](docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md)
and
[`docs/specs/2026-12-04-splash-presets-downloads-vram-design.md`](docs/specs/2026-12-04-splash-presets-downloads-vram-design.md).
```

  New:

```text
[`docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`](docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md),
[`docs/05-features/2026-12-15-splash-kv-cache-context.md`](docs/05-features/2026-12-15-splash-kv-cache-context.md)
and
[`docs/specs/2026-12-04-splash-presets-downloads-vram-design.md`](docs/specs/2026-12-04-splash-presets-downloads-vram-design.md).
```

  5e. `docs/00-AI-CONTEXT.md`, lines 135-136. Old:

```text
Memory, 8-bit tiers allowed on every chip and the KV cache term computed per
model, format and window; it gates Qwen 4 on Splash `>= 1.7.6` (2026-12-15). `WiredLimitService`
```

  New:

```text
Memory against a budget of memory − 8 GB without a wired limit, retried at 6 GB
with a warning (2026-12-16), 8-bit tiers allowed on every chip and the KV cache
term computed per model, format and window; it gates Qwen 4 on Splash `>= 1.7.6`
(2026-12-15). `WiredLimitService`
```

- [ ] **Step 6: Verify the docs.** `grep -c '2026-12-16' docs/specs/2026-12-15-splash-kv-cache-context-design.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md README.md docs/00-AI-CONTEXT.md` → one count per file, each ≥ 1. `grep -n 'chip variant' README.md`, `grep -n 'Raising macOS Wired VRAM to' ModelProxy/Services/SplashVRAMAdvisor.swift docs/05-features/2026-12-15-splash-kv-cache-context.md` and `git diff --stat CHANGELOG.md` → all empty.

- [ ] **Step 7: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxy/Views/SplashPresetSheet.swift ModelProxy/Services/SplashManager.swift ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/SplashPresetSheetTests.swift ModelProxyTests/SplashManagerTests.swift docs/specs/2026-12-15-splash-kv-cache-context-design.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md README.md docs/00-AI-CONTEXT.md
git commit -m "feat(splash): model budget is memory minus 8 GB without a wired limit, retried at 6 GB"
```

```json:metadata
{"files": ["ModelProxy/Services/SplashVRAMAdvisor.swift", "ModelProxy/Views/SplashPresetSheet.swift", "ModelProxy/Services/SplashManager.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "ModelProxyTests/SplashPresetSheetTests.swift", "ModelProxyTests/SplashManagerTests.swift", "docs/specs/2026-12-15-splash-kv-cache-context-design.md", "docs/05-features/2026-12-15-splash-kv-cache-context.md", "docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md", "README.md", "docs/00-AI-CONTEXT.md"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashPresetSheetTests -only-testing:ZGateTests/SplashManagerTests -only-testing:ZGateTests/SplashTabModelTests 2>&1 | tee /tmp/zgate-task-11.log | grep -E 'Test run with|error:|✘|failed|TEST SUCCEEDED|TEST FAILED'; echo \"xcodebuild exit $pipestatus[1]\"", "acceptanceCriteria": ["no wired limit: ceiling is memory minus 8 GB; a wired limit set stays the exact budget", "recommend retries at 6 GB only when nothing fits with 8 GB left and keeps the retry only when it fits; Recommendation.reserveGB is 8 whenever a limit is set", "a binding that fits only with 6 GB left carries the non-blocking tightMemoryReserve warning in sheet and tab; nothing new blocks Start", "sheet, tab, tier markers and spawn judge one binding at the first level its plan fits", "hint: 'This plan needs X GB; raise the macOS Wired VRAM limit to N GB.' only without a limit and for a plan that fits", "spec section 4.8 plus dated notes at lines 75, 77, 92 and 99; feature pages, README and AI context say the same; CHANGELOG.md untouched"], "modelTier": "standard"}
```

*Controller's note after execution (2026-12-16):* Task 11 shipped as `87d2203` and fix round `fd3c3e1`. The fix round made the wired-limit hint an advisory of the binding on screen (`CompatibilityIssue.wiredLimitBelowPlan`), shown in the Splash tab and in the preset sheet; README carries the dated clause; `fitsIfWiredLimitRaised`, its message variant and `maxCeiling` are gone, so Step 3's `compatibilityIssues` block reads without them; the five byte totals of the table above that no test asserted are pinned, and all equalled the table. Feature page and spec as committed are the authority over this text.

---

### Task 12: Qwen 4's draft is Inco's; the seven shard-1 digests re-pinned

**Goal:** Pin Inco's DFlash2 draft (`incoai/Qwen4-35B-A3B-DFlash2`, Splash's default for Qwen 4 since 1.8.0-m1) in place of RadixArk's, and take the Hub's current sha256 for shard 1 of the seven Qwen 4 quants (Unsloth's MTP re-release of 2026-12-07, sizes unchanged). The Qwen 4 `>= 1.7.6` gate stays: Inco's `config.json` is byte-identical to RadixArk's. (Owner's word 2026-12-16 16:05. Runs after Task 11 and before Task 10.)

**Files:** (every line opened at `8d9f5eb`; Task 11 edits none of them but the test file, and only below its line 226)
- Modify: `ModelProxy/Models/SplashPreset.swift:541` (`qwen4DFlashRepo`), `:570-571` (comment above the quant table), `:581, 593, 605, 617, 629, 641, 653` (the seven `shard1SHA` values), `:676-677` (the draft's `model.safetensors`), `:680-681` (runtime comment, `mtpSummary`)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:37` and the rest of `catalogIncludesQwen38AndQwen4WithVerifiedDigests` (lines 10-57)
- Docs: `README.md:322`; `docs/00-AI-CONTEXT.md:130`; `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md:9`; `docs/05-features/2026-12-15-splash-kv-cache-context.md:15` (a new row after it) and its Change History; `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md:54`
- Not touched: `CHANGELOG.md:16` (left to the release); the Qwen 3.8 draft (`incoai/Qwen3.8-27B-DFlash2`); every size
- Depends on: Tasks 1–9 and Task 11. Runs before Task 10.

**Facts the edits rest on** (Hub, engine and code, 2026-12-16): Splash speculates with DFlash2 drafts and never uses Qwen's MTP layer. Inco's `model.safetensors` is 790,326,328 B, sha256 `9b707b7f542bedc150929ccaa303f1d9a86214d9ea8dabdb24f09189373881a1`, Hub revision `c5a9152602aa9af9165e518f1df3aa09688217fe`; its `config.json` is 2,072 B, byte-identical to RadixArk's. Shard 2 of every quant, `mmproj-BF16.gguf`, every Qwen 3.8 file and both drafts other than this one are unchanged. Files on disk are judged by size only (`SplashPreset.missingFiles`, `SplashPreset.swift:352-387`), and `SplashModelDownloader` verifies each download against the size and sha256 it refreshes from the Hub.

**Effect on a Mac that already has Qwen 4:** the installed RadixArk `DFlash2/model.safetensors` (790,326,352 B) no longer matches the pinned size, so ZGate lists it as missing (0.79 GB) and the files-only guard refuses to start Qwen 4 until the downloader has replaced the file in place. Nothing else is re-downloaded.

**Acceptance Criteria:**
- [ ] `SplashPreset.qwen4_35B_A3B.dflash2Files` names `incoai/Qwen4-35B-A3B-DFlash2` for both files; the safetensors entry is 790,326,328 B with the sha256 above; `dflash2RuntimeBytes`, the `config.json` entry and `minimumSplashVersion` are unchanged
- [ ] The seven Qwen 4 shard-1 entries carry the Hub's sha256 at revision `3260a77d6f04ad2a5b227b1915b6a1d148140fad`, with their sizes unchanged; the comment above the quant table says where and when they were re-pinned
- [ ] `catalogIncludesQwen38AndQwen4WithVerifiedDigests` pins the draft and all seven digests and sizes
- [ ] `grep -rn 'RadixArk/Qwen4-35B-A3B-Dflash2' ModelProxy ModelProxyTests README.md docs/00-AI-CONTEXT.md` prints nothing; the 2026-12-04 page keeps one dated "was" mention
- [ ] `CHANGELOG.md` is untouched

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashStorageTests -only-testing:ZGateTests/SplashManagerTests -only-testing:ZGateTests/SplashPresetSheetTests 2>&1 | tee /tmp/zgate-task-12.log | grep -E 'Test run with|error:|✘|failed|TEST SUCCEEDED|TEST FAILED'; echo "xcodebuild exit $pipestatus[1]"` → `Test run with 55 tests in 4 suites passed` (23 + 6 + 23 + 3 after Task 11, counted with `grep -c '@Test'`), then `** TEST SUCCEEDED **` and `xcodebuild exit 0`, and no `error:` or `✘` line. (The Global Constraints' `| tail -15` form prints test-host noise on this machine; a different test count is recorded as printed with its per-suite count.)

**Steps:**

- [ ] **Step 1: Write the failing test.** `ModelProxyTests/SplashPresetAndVRAMTests.swift`. Old (line 37):

```swift
        #expect(q4.dflash2Files.first?.repo == "RadixArk/Qwen4-35B-A3B-Dflash2")
```

  New (line 37 and the pins that follow it):

```swift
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
            #expect(shard1?.sha256 == shard1SHA[quant], quant)
            #expect(shard1?.sizeBytes == shard1Bytes[quant], quant)
        }
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: the build succeeds, the test fails — `✘ Test "catalogIncludesQwen38AndQwen4WithVerifiedDigests()"` and `Expectation failed: … == "incoai/Qwen4-35B-A3B-DFlash2"` (the first expectation to fail ends the test); `Test run with … failed`, `** TEST FAILED **`, `xcodebuild exit` non-zero.

- [ ] **Step 3: Implement.** `ModelProxy/Models/SplashPreset.swift`. Each old string occurs once in the file.

  3a. Old `    private static let qwen4DFlashRepo = "RadixArk/Qwen4-35B-A3B-Dflash2"` → new `    private static let qwen4DFlashRepo = "incoai/Qwen4-35B-A3B-DFlash2"`

  3b. The draft file (lines 676-677). Old:

```swift
                sizeBytes: 790_326_352,
                sha256: "50dd263ecee4e8e8ec26c1a7c3d3b9630450305483c35cad2f4b60cb7ad3dc9d"),
```

  New:

```swift
                sizeBytes: 790_326_328,
                sha256: "9b707b7f542bedc150929ccaa303f1d9a86214d9ea8dabdb24f09189373881a1"),
```

  3c. Lines 680-681. Old:

```swift
        dflash2RuntimeBytes: 1_073_741_824, // ~1.0 GiB (395M BF16 RadixArk drafter + buffers)
        mtpSummary: "RadixArk's 395M DFlash 2 drafter verifies 8 tokens per step in parallel inside Splash, superseding Qwen 4's sequential 2B MTP head."
```

  New:

```swift
        dflash2RuntimeBytes: 1_073_741_824, // ~1.0 GiB (395M BF16 Inco drafter + buffers)
        mtpSummary: "Inco's 395M DFlash 2 drafter — fine-tuned from RadixArk's on long contexts and Splash's default for Qwen 4 since 1.8.0 — verifies 8 tokens per step in parallel inside Splash, superseding Qwen 4's sequential 2B MTP head."
```

  3d. The comment above the quant table. Old:

```swift
        minimumSplashVersion: [1, 7, 6],
        quants: [
```

  New:

```swift
        minimumSplashVersion: [1, 7, 6],
        // shard 1 digests re-pinned 2026-12-16 from the Hub's LFS metadata at revision 3260a77d
        // (Qwen's MTP update of 2026-12-07; sizes unchanged); not re-hashed locally
        quants: [
```

  3e. The seven digests, each replacing the 64-hex value on its line (the line's `shard1SHA: "` prefix and closing `",` stay):

| Line | Quant | Old sha256 | New sha256 (from `/tmp/zgate-work/research/qwen4-hub-digests.json`) |
|---|---|---|---|
| 581 | `UD-Q3_K_XL` | `3ecae346a732f093669d01389afa4f2c3a2cf5cc0642a4fc58e4cc2733050967` | `8f74f0d5a9dda914c5dc2046249002d529cdbb84155559514921779d68b61810` |
| 593 | `UD-Q4_K_M` | `e726deb276e49404c7f4c9f9b095755f658504fc7a2debd81c23f50be45f7d76` | `d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433` |
| 605 | `UD-Q4_K_XL` | `c70ce391c1a6bb464837e52c5c5648292cb48b7ab38fb01b2238ed0676b97cb8` | `df7f699db92f4950ec820c89925eb40d912ea6a4c3f0388610b37ffe8a9421e6` |
| 617 | `UD-Q5_K_XL` | `763bd7a23d043d632ed6b98554fd29d9dfd9d2e89634c6bb805ddf1a3a4c954a` | `22db74d363c3e30d1c5d6aee2a73cecbf845cb4d072119bafe2b942cd26639a3` |
| 629 | `UD-Q6_K_XL` | `078773c03d4bbedf5461189204de507bb064c3b6e4cfab6b5b3a24a6d53e7b8d` | `106ea147064cf7844dd3c078c294542cdf71280bb71cd9fed33a3cfebbf41f33` |
| 641 | `Q8_0` | `f39d36937454185d1b29cd90efba3a00ab83ff99e21dccd63df153948a8909f8` | `6c05843b3969dfe5cddd363859390cbd3c945442feee71928c03a15ac539ba04` |
| 653 | `UD-Q8_K_XL` | `fd55f4db710a8b485d1cbc9fdf251e3e66291c23b97c7215cd97f327687fa9c7` | `30782cc438e6bf541166a1794252426276413fcb038ad1acd742ebc543011ee8` |

  The sizes on lines 580, 592, 604, 616, 628, 640, 652 are the Hub's current ones and do not change. Then `grep -rn -E '3ecae346|e726deb2|c70ce391|763bd7a2|078773c0|f39d3693|fd55f4db|50dd263e' ModelProxy ModelProxyTests` prints nothing: no replaced digest survives anywhere in Swift sources.

- [ ] **Step 4: Run to verify it passes.** Run the Verify command. Expected: `Test run with 55 tests in 4 suites passed`, `** TEST SUCCEEDED **`, `xcodebuild exit 0`.

- [ ] **Step 5: Docs.** Exact string replacements through one script that asserts each old string occurs exactly once in its file. The plan file's own copy of the feature page (under Task 9, Step 5) gets the two page edits too; the controller applies them there.

  5a. `README.md:322`. Old `` `RadixArk/Qwen4-35B-A3B-Dflash2`). Downloads stream directly into a custom `` → new (two lines):

```text
`incoai/Qwen4-35B-A3B-DFlash2`, Splash's default for Qwen 4, in place of
RadixArk's since 2026-12-16). Downloads stream directly into a custom
```

  5b. `docs/00-AI-CONTEXT.md:130`. Old `` and `RadixArk/Qwen4-35B-A3B-Dflash2`; supersedes sequential MTP heads in Splash). `` → new (two lines):

```text
and `incoai/Qwen4-35B-A3B-DFlash2`, Splash's default for Qwen 4 in place of RadixArk's since
2026-12-16; supersedes sequential MTP heads in Splash).
```

  5c. `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md:9`. Old `` + `RadixArk/Qwen4-35B-A3B-Dflash2`, 1M ctx, 20.5B Engram/PLE) `` → new `` + `incoai/Qwen4-35B-A3B-DFlash2` since 2026-12-16 (Splash's default draft; was `RadixArk/Qwen4-35B-A3B-Dflash2`), 1M ctx, 20.5B Engram/PLE) ``

  5d. `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md:54`. Old `` = 0.79 GB, ~1.0 GB runtime VRAM). `` → new `` = 0.79 GB, ~1.0 GB runtime VRAM). *Superseded 2026-12-16: ZGate pins Inco's `incoai/Qwen4-35B-A3B-DFlash2` — the same 395M DFlash2 draft, fine-tuned from RadixArk's on long contexts and Splash's default for Qwen 4 since 1.8.0-m1; its `config.json` is byte-identical. See `docs/05-features/2026-12-15-splash-kv-cache-context.md`.* ``

  5e. `docs/05-features/2026-12-15-splash-kv-cache-context.md`, two edits. After `` is written as a 262,144 bare id instead of `local[1m]` | `` (line 15) append the row:

```text
| Draft model | Downloading or spawning the Qwen 4 preset | `--draft-model` is Inco's DFlash2 draft, `incoai/Qwen4-35B-A3B-DFlash2` (790,326,328 B `model.safetensors` and a `config.json` byte-identical to RadixArk's, so the `>= 1.7.6` gate stays): Splash's default for Qwen 4 since 1.8.0-m1, fine-tuned from RadixArk's on long contexts. A Mac still holding RadixArk's file lists `DFlash2/model.safetensors` as missing (0.79 GB) until the downloader replaces it in place; the files-only guard refuses Start meanwhile (2026-12-16) |
```

  After `` the wired-limit hint names the limit the plan needs | `` (Task 11's history row) append `| 2026-12-16 | Qwen 4's draft is Inco's (`incoai/Qwen4-35B-A3B-DFlash2`, Splash's default since 1.8.0-m1) in place of RadixArk's; the seven Qwen 4 shard-1 digests re-pinned from the Hub's LFS metadata at revision 3260a77d (Unsloth's MTP re-release of 2026-12-07, sizes unchanged) |`

- [ ] **Step 6: Verify the docs.** `grep -rn 'RadixArk/Qwen4-35B-A3B-Dflash2' ModelProxy ModelProxyTests README.md docs/00-AI-CONTEXT.md` → empty; `grep -c 'RadixArk/Qwen4-35B-A3B-Dflash2' docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/specs/2026-12-04-splash-presets-downloads-vram-design.md` → `1` and `2` (the page's "was" mention; the spec's note and its §3.2 heading); `grep -c 'incoai/Qwen4-35B-A3B-DFlash2' README.md docs/00-AI-CONTEXT.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/specs/2026-12-04-splash-presets-downloads-vram-design.md` → `1` per file; `git diff --stat CHANGELOG.md` → empty.

- [ ] **Step 7: Commit** (execution branch, only if the owner chose commits at handoff):

```bash
git add ModelProxy/Models/SplashPreset.swift ModelProxyTests/SplashPresetAndVRAMTests.swift README.md docs/00-AI-CONTEXT.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md docs/05-features/2026-12-15-splash-kv-cache-context.md docs/specs/2026-12-04-splash-presets-downloads-vram-design.md
git commit -m "fix(splash): Qwen 4 runs Inco's DFlash2 draft; the seven shard-1 digests re-pinned"
```

```json:metadata
{"files": ["ModelProxy/Models/SplashPreset.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "README.md", "docs/00-AI-CONTEXT.md", "docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md", "docs/05-features/2026-12-15-splash-kv-cache-context.md", "docs/specs/2026-12-04-splash-presets-downloads-vram-design.md"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashStorageTests -only-testing:ZGateTests/SplashManagerTests -only-testing:ZGateTests/SplashPresetSheetTests 2>&1 | tee /tmp/zgate-task-12.log | grep -E 'Test run with|error:|✘|failed|TEST SUCCEEDED|TEST FAILED'; echo \"xcodebuild exit $pipestatus[1]\"", "acceptanceCriteria": ["Qwen 4's two draft files name incoai/Qwen4-35B-A3B-DFlash2; safetensors is 790,326,328 B with the pinned sha256; runtime bytes, config.json entry and the >= 1.7.6 gate unchanged", "the seven Qwen 4 shard-1 entries carry the Hub's digests at revision 3260a77d, sizes unchanged, comment above the quant table", "the catalog test pins the draft and the seven digests and sizes", "no RadixArk repo id left in Swift sources, README or the AI context page; the 2026-12-04 page keeps one dated 'was' mention", "CHANGELOG.md untouched"], "modelTier": "mechanical"}
```

*Controller's note after execution (2026-12-16):* Task 12 shipped as `b32c960`, followed by the controller's `d7723d5` (two documentation lines: the catalog's comment names Unsloth's MTP re-release, and the download table of the 2026-12-04 design names Inco's draft). Four slips in the text above, each an error of this brief and not of the code: the verify line and Step 4 print `56 tests in 4 suites`, not 55 (the four files hold 24, 6, 23 and 3 tests; the task added none); Step 3b's two `#expect(…, quant)` lines do not compile, because Swift Testing's comment parameter takes a literal, and read `"\(quant)"` in the test; Step 6's counts are `1` and `4` for the old repo id (the 2026-12-04 design carries it on four dated lines) and `1, 1, 1, 2, 1` for the new one (the KV-cache feature page names it in its Draft model row and its history row); Step 3d's comment said "Qwen's MTP update". Checked by the controller after the review: the Hub's live metadata still has Inco's revision at `c5a9152…` with `model.safetensors` at 790,326,328 B and sha256 `9b707b7f…`, and one `config.json` blob (`b2daeb1f…`, 2,072 B) in both repos; RadixArk's file is 790,326,352 B, so a Mac that holds it lists Inco's as missing. Feature page and spec as committed are the authority over this text.

---

### Task 10: Final verification — one script, then the live check

**Goal:** Run the plan's one verification script over the thirteen suites it touches, then spawn the §4.2 argv on an isolated Splash instance and read the context window and KV format back from `/v1/models` and `/status`.

**Files:**
- Create (outside the repo): `/tmp/zgate-verify-splash-kv.sh`
- Create (outside the repo, by the live check): `/tmp/zgate-splash-kv-check/`
- Depends on: Tasks 1–9.

**Acceptance Criteria:**
- [ ] The script prints one `TALLY <Suite>: PASS (Test run with N tests in 1 suite passed; …; xcodebuild exit 0)` line per suite, no `FAIL` line, then `TALLY TOTAL: 13 suites, 0 failed`, and exits 0
- [ ] The live Qwen 3.8 run reports `context_length 262144` and `kv.format bf16`, `kv_page_bytes 2097152`, `kv_page_tokens 32`, `maximum_context_tokens 262144`, `bound model`
- [ ] The live Qwen 4 run reports `context_length 1000000` and `kv.format nvfp4`
- [ ] Both spawned processes are stopped by PID and their ports answer nothing afterwards; the owner's Splash instance (port 8123), config and model files are untouched

**Verify:** `zsh /tmp/zgate-verify-splash-kv.sh` → thirteen `TALLY … PASS` lines, then `TALLY TOTAL: 13 suites, 0 failed` and exit status 0 (`echo $status` in zsh); then the live-check block under Step 3 → the two expected lines per model, then `stopped` and `port closed` for each.

**Steps:**

- [ ] **Step 1: Write the one script.** Save as `/tmp/zgate-verify-splash-kv.sh`:

```zsh
#!/bin/zsh
# One tally line per suite (ZGateTests/<Suite>; never ModelProxyTests/<Suite>).
# Usage: zsh /tmp/zgate-verify-splash-kv.sh [Suite ...]
# A suite whose filter matches no test has an empty run: reported FAIL, never PASS.
cd /Volumes/ssd/github/zgate || exit 1
typeset -a SUITES
SUITES=("$@")
if (( ${#SUITES} == 0 )); then
  SUITES=(SplashPresetAndVRAMTests SplashPresetSheetTests SplashSettingsTests SplashStorageTests
          SplashStorageSectionTests SplashTabModelTests SplashManagerTests SplashModelsClientTests
          ConfigMigrationTests ClaudeSetupRecommendationTests ClaudeSetupMigrationTests
          ClaudeSetupPlannerTests ClaudeSetupReviewerTests)
fi
typeset -i failed=0
for s in $SUITES; do
  out=$(xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' \
        -only-testing:ZGateTests/$s 2>&1)
  st=$?
  run=$(grep -oE 'Test run with [0-9]+ tests?( in [0-9]+ suites?)? (passed|failed)' <<<"$out" | head -1)
  p=$(grep -c '✔ Test "' <<<"$out")
  f=$(grep -c '✘ Test "' <<<"$out")
  if (( st == 0 )) && [[ "$run" == *passed ]] && (( f == 0 )); then
    echo "TALLY $s: PASS ($run; $p passed test lines, $f failed test lines; xcodebuild exit $st)"
  else
    (( failed += 1 ))
    echo "TALLY $s: FAIL ($run; $p passed test lines, $f failed test lines; xcodebuild exit $st)"
    grep -E 'error:|✘|failed' <<<"$out" | head -12
  fi
done
echo "TALLY TOTAL: ${#SUITES[@]} suites, $failed failed"
(( failed == 0 ))
```

- [ ] **Step 2: Run it.** `zsh /tmp/zgate-verify-splash-kv.sh 2>&1 | tee /tmp/zgate-verify-splash-kv.log`. Expected: thirteen lines, all `TALLY <Suite>: PASS (Test run with N tests in 1 suite passed; P passed test lines, 0 failed test lines; xcodebuild exit 0)`, none `FAIL`, then `TALLY TOTAL: 13 suites, 0 failed` and `echo $status` printing 0. A suite whose filter matches no test prints an empty run and counts as FAIL. A `FAIL` line means a regression one of the per-task suites did not see: fix it in the owning task's file and re-run the script once, never suite by suite.

- [ ] **Step 3: Live check of spec §6.** Run as one block, in a Bash call with `timeout` 600000 (the two readiness waits run to 180 s each, past the Bash tool's default 120 s timeout, and a timeout would orphan an engine holding 55 to 71 GB wired). It never touches the owner's Splash data: its own `SPLASH_DATA_DIR` under `/tmp` (the variable the launcher honors, `paths.py`; the lock and serve records it never moves stay where Splash keeps them), ports from 19400, stop by PID, `--offline` so nothing is fetched, no `--persistent-cache` so no prefix cache is written.

```bash
set -u
W=/tmp/zgate-splash-kv-check; mkdir -p $W/data $W/hf; find $W -maxdepth 1 \( -name '*.log' -o -name 'pid.*' \) -delete 2>/dev/null
trap 'for f in $(find $W -maxdepth 1 -name "pid.*"); do kill -9 "$(cat $f)" 2>/dev/null; done' EXIT
if curl -sf -m 2 127.0.0.1:8123/v1/models >/dev/null; then echo "owner Splash is up on 8123 - live check skipped"; exit 1; fi
B=/opt/homebrew/bin/splash-m1
M38=/Volumes/ssd/llm-models/Qwen3.8-27B
M4=/Volumes/ssd/llm-models/Qwen4-35B-A3B
# The models the benchmark ran (q38-gguf-q8-*); a missing file shows in serve.log.
q4_model_dir() { ls -d $M4/UD-Q8_K_XL/Qwen4-35B-A3B-UD-Q8_K_XL-00001-of-00002.gguf; }

run() {  # name port model model-dir draft mmproj kv ctx
  SPLASH_DATA_DIR=$W/data HF_HOME=$W/hf HF_HUB_OFFLINE=1 $B serve \
    --model "$3" --model-dir "$4" --draft-model "$5" --mmproj "$6" \
    --kv-format "$7" --max-context "$8" --offline --no-webui --host 127.0.0.1 --port "$2" \
    > $W/$1.log 2>&1 &
  echo $! > $W/pid.$1
  for i in $(seq 1 90); do curl -sf 127.0.0.1:$2/v1/models >/dev/null && break; sleep 2; done
  echo "== $1"
  curl -s 127.0.0.1:$2/v1/models | python3 -I -c 'import json,sys; d=json.load(sys.stdin)["data"][0]; print("context_length", d["context_length"], "id", d["id"])'
  curl -s 127.0.0.1:$2/status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); m=s["memory_plan"]["model"]; b=s["memory_plan"]["budget"]; print("kv.format", s["identity"]["kv"]["format"], "kv_page_bytes", m["kv_page_bytes"], "kv_page_tokens", m["kv_page_tokens"], "maximum_context_tokens", s["maximum_context_tokens"], "bound", b["context_bounds"]["bound"], "deficit_bytes", b["deficit_bytes"])'
  kill "$(cat $W/pid.$1)"; for i in $(seq 1 20); do kill -0 "$(cat $W/pid.$1)" 2>/dev/null || break; sleep 1; done; if kill -0 "$(cat $W/pid.$1)" 2>/dev/null; then kill -9 "$(cat $W/pid.$1)"; echo killed; else echo stopped; fi; curl -sf -m 2 127.0.0.1:$2/v1/models >/dev/null && echo "PORT STILL ANSWERS" || echo "port closed"
}
run q38-bf16 19400 local/qwen3.8-27b $M38/Qwen3.8-27B-UD-Q8_K_XL.gguf $M38/DFlash2 $M38/mmproj-BF16.gguf bf16 262144
run q4-nvfp4 19401 local/qwen4-35b-a3b "$(q4_model_dir)" $M4/DFlash2 $M4/mmproj-BF16.gguf nvfp4 1000000
```

  Expected output:

```
== q38-bf16
context_length 262144 id local/qwen3.8-27b
kv.format bf16 kv_page_bytes 2097152 kv_page_tokens 32 maximum_context_tokens 262144 bound model deficit_bytes 0
stopped
port closed
== q4-nvfp4
context_length 1000000 id local/qwen4-35b-a3b
kv.format nvfp4 kv_page_tokens 32 maximum_context_tokens 1000000 bound model deficit_bytes 0
stopped
port closed
```

  (the Qwen 4 line prints its own `kv_page_bytes`; the number is the NVFP4 page and is pasted into Task 8's table as `page=…/32` if that arm is still missing). If `context_length` comes back below the window asked for, `context_bounds.bound` says why (`memory`): the engine served what fits — that is the §4.6 behavior, not a failure; record both numbers. A first line `owner Splash is up on 8123 - live check skipped` means the owner's own engine is running: nothing was loaded and nothing of theirs is touched; record the line and ask the owner whether to stop that instance for the check. `PORT STILL ANSWERS` after a run means the engine outlived the process that launched it: stop it (the PID `lsof -nP -iTCP:<port> -sTCP:LISTEN` prints) before moving on.

- [ ] **Step 4: Commit** — nothing to commit in the repo for this task (both files live under `/tmp`); record the thirteen tally lines, the TOTAL line, the script's exit status and the two live-check outputs in the task report.

```json:metadata
{"files": [], "verifyCommand": "zsh /tmp/zgate-verify-splash-kv.sh", "acceptanceCriteria": ["thirteen TALLY lines, all PASS with xcodebuild exit 0, none FAIL, then TALLY TOTAL: 13 suites, 0 failed and exit status 0", "live Qwen 3.8: context_length 262144, kv.format bf16, kv_page_bytes 2097152 over 32 tokens, bound model", "live Qwen 4: context_length 1000000, kv.format nvfp4", "both instances stopped by PID; owner's Splash instance, config and model files untouched"], "modelTier": "standard"}
```

*Controller's note after execution (2026-12-16):* Task 10 ran at `d7723d5` and committed nothing. The script printed thirteen `TALLY … PASS` lines (168 tests: 24, 3, 9, 6, 3, 17, 23, 4, 32, 15, 10, 14, 8) and `TALLY TOTAL: 13 suites, 0 failed`, exit 0; each line's "0 passed test lines" is this machine's xcodebuild output (no per-test lines), the non-zero count is the evidence against an empty filter. The live check printed both expected blocks: Qwen 3.8 BF16 `context_length 262144`, `kv_page_bytes 2097152` over 32, `bound model`, `deficit_bytes 0`; Qwen 4 NVFP4 with Inco's draft `context_length 1000000`, `kv_page_bytes 204800` over 32; both stopped, ports closed. The third launch (ruling 7: the Qwen 3.8 BF16 argv with `--max-memory` equal to the fixed runtime plus a quarter of the KV) was refused: the engine planned 69,681 tokens and exited with `--max-context 262144 exceeds the 69681 tokens the model and --max-memory allow; omit it or pass at most 69681`. So the §4.6 sentence this plan relied on is wrong for an explicit window; commit `46d2813` corrects the spec, the feature page and the advisor's comment. Measured in the same run: the engine's hard budget is its recommended working set less max(1 GiB, 2%) — 80 GiB less 1.72 GB on the 96 GiB Mac — a margin the advisor's ceilings do not carry (a follow-up for the owner, not closed here).

---

### Task 13: The model budget is the engine's own — a wired limit less its margin, and a hint that names a limit that works

**Goal:** Splash keeps `max(1 GiB, 2%)` of its working set for itself, so ZGate's ceilings are above what the engine will allocate. Judge a set wired limit by the engine's budget, and make the "raise the Wired VRAM limit" line name the smallest whole-GB limit whose budget holds the plan.

**Files:**
- Modify: `ModelProxy/Services/SplashVRAMAdvisor.swift` (the message of `.wiredLimitBelowPlan`, lines 83-85; two doc comments, lines 117-121 and 181-184; `ceilingBytes`, lines 146-157; `wiredLimitHint`, lines 170-179)
- Modify: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (two new tests; re-pins listed under Step 3)
- Modify: `ModelProxyTests/SplashPresetSheetTests.swift` (one re-pin, only if its pinned ceiling is a wired limit's)
- Modify: `docs/specs/2026-12-15-splash-kv-cache-context-design.md`, `docs/05-features/2026-12-15-splash-kv-cache-context.md`, `README.md`, `docs/00-AI-CONTEXT.md` (one clause each, Step 4)
- Depends on: Tasks 11 and 12.

**Facts the edits rest on** (Splash 1.8.2-m1, 2026-12-16): the engine's log prints `recommended working set: 85899345920 bytes (81920.00 MiB)` — the machine's `iogpu.wired_limit_mb`, 81920, exactly — then `working-set margin (max of 1 GiB or 2%): 1717986918 bytes (1638.40 MiB)` and `hard budget: 84181359002 bytes`; `/status` carries the same three as `recommended_working_set_bytes`, `working_set_margin_bytes` and `hard_budget_bytes`. So with a wired limit L the engine allocates up to `L − max(1 GiB, 0.02 × L)`, and ZGate judged plans against L. The same run showed what happens when the budget is short: with the window passed explicitly the engine refuses to start (`--max-context 262144 exceeds the 69681 tokens the model and --max-memory allow; omit it or pass at most 69681`). The owner approved this fix on 2026-12-16 ("agreed with your recommendation").

**Acceptance Criteria:**
- [ ] `engineBudgetBytes(workingSetBytes:)` is `max(0, W − max(gib, Int64(Double(W) * 0.02)))`; at 80 GiB it prints the engine's own hard budget, 84,181,359,002
- [ ] `ceilingBytes` with `wiredLimitMB > 0` returns `engineBudgetBytes` of the limit (capped at physical memory); with no limit it is unchanged (memory − `reserveGB`)
- [ ] `wiredLimitHint` with no limit set fires when the plan needs more than the engine's budget on ZGate's model of the default wiring (75% of memory); `defaultWiredBytes` itself is unchanged
- [ ] `wiredLimitGB(for:)` returns 29 for 29,353,533,536 B, 27 for 27,776,125,856 B and 56 for 58,844,459,104 B; the message names that number
- [ ] Every expectation that changes is explained by the margin (listed in the report with its arithmetic); none is loosened
- [ ] The four docs each carry the clause of Step 4, and the feature page a history row dated 2026-12-16
- [ ] The verification script prints thirteen `TALLY … PASS` lines and `TALLY TOTAL: 13 suites, 0 failed`

**Verify:** `zsh /tmp/zgate-verify-splash-kv.sh 2>&1 | tee /tmp/zgate-verify-splash-kv.log | grep -E '^TALLY'; echo "script exit $pipestatus[1]"` (about seven minutes: one `xcodebuild test` per suite; run it in a Bash call with `timeout` 600000) → thirteen `TALLY <Suite>: PASS (Test run with N tests in 1 suite passed; …; xcodebuild exit 0)` lines, none `FAIL`, then `TALLY TOTAL: 13 suites, 0 failed` and `script exit 0`. The script's "0 passed test lines" is this machine's output; the non-zero N is the evidence. The log is `/tmp/zgate-verify-splash-kv.log`.

**Steps:**

- [ ] **Step 1: Write the two failing tests** in `ModelProxyTests/SplashPresetAndVRAMTests.swift`, after `wiredLimitHintIsAnAdvisoryOfTheBindingOnScreen`:

```swift
    @Test func engineBudgetIsTheWorkingSetLessItsMargin() {
        // Measured on 1.8.2-m1 with the limit at 80 GiB (2026-12-16):
        // 85,899,345,920 less 1,717,986,918.
        #expect(SplashVRAMAdvisor.engineBudgetBytes(workingSetBytes: 80 * gib) == 84_181_359_002)
        // Below a 50 GiB working set the margin is its 1 GiB floor.
        #expect(SplashVRAMAdvisor.engineBudgetBytes(workingSetBytes: 26 * gib) == 25 * gib)
        #expect(SplashVRAMAdvisor.engineBudgetBytes(workingSetBytes: gib) == 0)
        // 26,000 MiB on a 36 GiB Mac: 27,262,976,000 less 1,073,741,824.
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 26_000, reserveGB: 6) == 26_189_234_176)
        // No wired limit: the owner's budget, unchanged.
        #expect(SplashVRAMAdvisor.ceilingBytes(
            physicalRAMBytes: 36 * gib, wiredLimitMB: 0, reserveGB: 8) == 28 * gib)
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
            estimateBytes: 47 * gib + 1, physicalRAMBytes: 64 * gib, wiredLimitMB: 0) != nil)
        #expect(SplashVRAMAdvisor.wiredLimitHint(
            estimateBytes: 47 * gib, physicalRAMBytes: 64 * gib, wiredLimitMB: 0) == nil)
    }
```

- [ ] **Step 2: Run one suite to see red.** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashPresetAndVRAMTests 2>&1 | grep -E 'error:|Test run with|TEST SUCCEEDED|TEST FAILED' | head -8` → `error:` lines naming `engineBudgetBytes` and `wiredLimitGB` (value type `SplashVRAMAdvisor` has no member …), a build failure. That is the red.

- [ ] **Step 3: Implement.** In `ModelProxy/Services/SplashVRAMAdvisor.swift`, four exact replacements (old text → new text; each old text occurs once):

  3a. The message, lines 83-85. Old:

```swift
            case .wiredLimitBelowPlan(let need):
                let gb = Double(need) / Double(SplashVRAMAdvisor.gib)
                return "This plan needs \(String(format: "%.1f GB", gb)); raise the macOS Wired VRAM limit to \(Int(gb.rounded(.up))) GB."
```

  New (the third line only changes):

```swift
            case .wiredLimitBelowPlan(let need):
                let gb = Double(need) / Double(SplashVRAMAdvisor.gib)
                return "This plan needs \(String(format: "%.1f GB", gb)); raise the macOS Wired VRAM limit to \(wiredLimitGB(for: need)) GB."
```

  3b. `ceilingBytes` and the two new functions, lines 146-157. Old:

```swift
    /// Effective Metal wired allocation ceiling: an explicit `iogpu.wired_limit_mb`
    /// when `> 0` (the owner's budget, exact), else physical memory minus
    /// `reserveGB` for macOS.
    static func ceilingBytes(
        physicalRAMBytes: UInt64, wiredLimitMB: Int, reserveGB: Int
    ) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return min(physical, Int64(wiredLimitMB) * mib)
        }
        return max(0, physical - Int64(reserveGB) * gib)
    }
```

  New:

```swift
    /// The budget Splash gives itself: its working set less a margin of
    /// `max(1 GiB, 2%)` (the engine's own log line, "working-set margin (max of
    /// 1 GiB or 2%)"; measured 2026-12-16 on 1.8.2-m1: 80 GiB less
    /// 1,717,986,918 B). The working set is the wired limit when one is set.
    static func engineBudgetBytes(workingSetBytes: Int64) -> Int64 {
        max(0, workingSetBytes - max(gib, Int64(Double(workingSetBytes) * 0.02)))
    }

    /// The smallest whole-GB wired limit whose engine budget holds `estimateBytes`.
    static func wiredLimitGB(for estimateBytes: Int64) -> Int {
        var gb = max(1, Int((Double(estimateBytes) / Double(gib)).rounded(.up)))
        while gb < 4096 && engineBudgetBytes(workingSetBytes: Int64(gb) * gib) < estimateBytes {
            gb += 1
        }
        return gb
    }

    /// Effective Metal wired allocation ceiling: an explicit `iogpu.wired_limit_mb`
    /// when `> 0`, less the engine's margin (owner 2026-12-16), else physical
    /// memory minus `reserveGB` for macOS.
    static func ceilingBytes(
        physicalRAMBytes: UInt64, wiredLimitMB: Int, reserveGB: Int
    ) -> Int64 {
        let physical = Int64(min(physicalRAMBytes, UInt64(Int64.max)))
        if wiredLimitMB > 0 {
            return engineBudgetBytes(workingSetBytes: min(physical, Int64(wiredLimitMB) * mib))
        }
        return max(0, physical - Int64(reserveGB) * gib)
    }
```

  3c. `wiredLimitHint`, lines 170-179. Old:

```swift
    /// The advisory that names the wired limit a fitting plan needs: nil when a
    /// limit is set or the plan needs no more than macOS wires by default in
    /// ZGate's model. The caller judges whether the plan fits (§4.8, item 4).
    static func wiredLimitHint(
        estimateBytes: Int64, physicalRAMBytes: UInt64, wiredLimitMB: Int
    ) -> CompatibilityIssue? {
        guard wiredLimitMB <= 0,
              estimateBytes > defaultWiredBytes(physicalRAMBytes: physicalRAMBytes) else { return nil }
        return .wiredLimitBelowPlan(needBytes: estimateBytes)
    }
```

  New:

```swift
    /// The advisory that names the wired limit a fitting plan needs: nil when a
    /// limit is set, or the plan fits the budget Splash gives itself on macOS's
    /// default wiring in ZGate's model (75% of memory, less the engine's margin).
    /// The caller judges whether the plan fits (§4.8, item 4).
    static func wiredLimitHint(
        estimateBytes: Int64, physicalRAMBytes: UInt64, wiredLimitMB: Int
    ) -> CompatibilityIssue? {
        guard wiredLimitMB <= 0 else { return nil }
        let defaultBudget = engineBudgetBytes(
            workingSetBytes: defaultWiredBytes(physicalRAMBytes: physicalRAMBytes))
        guard estimateBytes > defaultBudget else { return nil }
        return .wiredLimitBelowPlan(needBytes: estimateBytes)
    }
```

  3d. Two doc comments. Old `/// Non-nil when \`wiredLimitMB == 0\` and a plan that fits needs more than` / `/// the 75% of memory ZGate models as macOS's default wiring: names the wired` / `/// limit to set.` → New `/// Non-nil when \`wiredLimitMB == 0\` and a plan that fits needs more than` / `/// the budget Splash gives itself on macOS's default wiring (75% of memory less` / `/// its margin): names the smallest wired limit to set whose budget holds the plan.` Old `/// there is one, the limit; without one, the first level of \`reserveLadderGB\`` → New `/// there is one, the limit less the engine's margin; without one, the first level of \`reserveLadderGB\``.

- [ ] **Step 4: Re-pin what the margin changes, and document.** Run the suite of Step 2: the two new tests pass; tests that pinned the old numbers fail. For each failing expectation compute the new value from the catalog constants before re-pinning, and never loosen one. Expected (verify each by arithmetic; a different result is reported, not re-pinned):
  - `SplashPresetAndVRAMTests.swift` lines 287 and 505: `… raise the macOS Wired VRAM limit to 55 GB.` → `… to 56 GB.` (58,844,459,104 B is 54.78 GiB; 55 GB leaves the engine 53.9 GiB)
  - line 451: `== 26_000 * 1_048_576` → `== 26_189_234_176`
  - line 474: `… to 26 GB.` → `… to 27 GB.`; line 532: `… to 28 GB.` → `… to 29 GB.`
  - lines 453-455, 494, 513-517, 538, 564-580 and 634, and `SplashPresetSheetTests.swift` line 20: each pins a result under a set wired limit; where the pinned value is a ceiling in bytes it is lower by the margin; where it is a recommendation, it changes only if a plan sat within the margin of the limit.
  - Any test that fails for another reason is a regression: fix it in its own file and say so.

  Then the docs, each one clause inserted by an exact replacement through one script that asserts the old string occurs once. The clause: *Splash keeps a margin for itself — its budget is the working set less max(1 GiB, 2%); the engine's own log line, measured 2026-12-16 (80 GiB less 1.72 GB on a 96 GiB Mac). ZGate judges a wired limit you set by that budget, and its "raise the Wired VRAM limit" line names the smallest whole-GB limit whose budget holds the plan.*
  - `docs/specs/2026-12-15-splash-kv-cache-context-design.md`: §4.8 ("Model budget without a wired limit", its numbered list) gains a dated item for the margin; the Change History table gains a row dated 2026-12-16.
  - `docs/05-features/2026-12-15-splash-kv-cache-context.md`: the "Wired-limit hint" row of the behaviour table says the number named is the smallest limit whose budget holds the plan; the Change History gains a row dated 2026-12-16 (after the "Final verification" row).
  - `README.md`: the dated clause at lines 53-55 ("against a budget of memory − 8 GB when no wired limit is set (2026-12-16)") gains "; a wired limit you set is judged less the engine's own margin (2026-12-16)".
  - `docs/00-AI-CONTEXT.md`: the sentence that states the budget rule (search it for `memory − 8 GB`) gains the same clause in its own wording.
  - `CHANGELOG.md` is not touched (the release writes it).

- [ ] **Step 5: Verify.** The command under **Verify**, once: thirteen `PASS` lines, `TALLY TOTAL: 13 suites, 0 failed`, `script exit 0`. A `FAIL` line is fixed in the owning file and the script re-run once.

- [ ] **Step 6: Commit.**

```bash
git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/SplashPresetSheetTests.swift docs/specs/2026-12-15-splash-kv-cache-context-design.md docs/05-features/2026-12-15-splash-kv-cache-context.md README.md docs/00-AI-CONTEXT.md
git commit -m "fix(splash): a wired limit is judged less the engine's margin; the hint names a limit that holds the plan"
```

  (`SplashPresetSheetTests.swift` is staged only if Step 4 changed it.) Never push.

```json:metadata
{"files": ["ModelProxy/Services/SplashVRAMAdvisor.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "docs/specs/2026-12-15-splash-kv-cache-context-design.md", "docs/05-features/2026-12-15-splash-kv-cache-context.md", "README.md", "docs/00-AI-CONTEXT.md"], "verifyCommand": "zsh /tmp/zgate-verify-splash-kv.sh", "acceptanceCriteria": ["engineBudgetBytes(80 GiB) == 84,181,359,002; a set wired limit is judged less the engine's margin; memory − reserveGB unchanged without one", "wiredLimitGB: 29 / 27 / 56 for 29,353,533,536 / 27,776,125,856 / 58,844,459,104 B; the message names it", "every changed expectation is explained by the margin and listed with its arithmetic", "four docs carry the clause; the feature page and the spec have a 2026-12-16 history row", "thirteen TALLY PASS lines, TALLY TOTAL: 13 suites, 0 failed, script exit 0"], "modelTier": "standard"}
```

*Controller's note after execution (2026-12-16):* Task 13 shipped as `891869d`, on the owner's word of 20:05 ("agreed with your recommendation"); three comments were reworded after it (`666b98c`). The review found nothing to fix: its two open items are slips of the text above — the suite's `gib` is `UInt64`, so the two new tests wrap five arguments in `Int64(…)`, and Step 3d's first old comment is wrapped differently in the file — plus one line the brief had not named, the feature page's Tight-memory row, which said a set wired limit is the budget exactly and now says the limit less the engine's margin. Nine expectations were re-pinned, each by the margin: the hint names 56, 27 and 29 GB where it named 55, 26 and 28; a 26,000 MiB limit judges at 26,189,234,176 B; with a 28 GiB limit Qwen 4's 27.3 GB plan is over its 27 GiB of budget (`exceedsVRAMCeiling`) and 29,696 MiB fits. The verification script printed thirteen `PASS` lines (170 tests) at `891869d`; `SplashPresetSheetTests.swift` needed no change.

---

## Plan self-review

**Spec coverage:** §4.1 → Task 1; §4.2 (catalog, binding, flags, spawn, custom-profile line) → Tasks 2, 3, 5, 6; §4.3 (KV term, resolver, one fit basis, wired hint) → Task 4; §4.4 (ordered list, floor) → Task 4; §4.5 (notice, picker, fit markers) → Tasks 4, 6; §4.6 (context, writer rung, menu label) → Tasks 2, 3, 5, 6, 7; §4.7 → Task 8; §5 boundary conditions → the Review Focus tests and Global Constraints; §6 tests table → every row has a home (`recommendsEightBitOnEveryChip` Task 1; `kvFormatDropsBeforeTheWeightTier`, `resolveKVFormatHoldsTheUsersQuant`, `qwen4ResolvesNvfp4AndNeverEmitsItForQwen38`, argv tests, `compatibilityGatesQwen4OnOlderFork` Task 4 / 1; seed and decode tests Task 1 / 2; catalog `contextLength` Task 2; `localWindowFallsBackToTheActivePresetWhenSplashIsDown` Task 7); §8 docs → Task 9 (CHANGELOG left to the release, as the spec says).

**Numbers used in expected values** (all from the catalog at `c9f0a73` and the spec's constants): ceilings 72 / 48 / 36 / 24 / 18 GiB for 96 / 64 / 48 / 32 / 24 GiB; Qwen 3.8 KV 17_179_869_184 (BF16) and 8_589_934_592 (INT8); Qwen 4 KV 6_400_000_000 / 21_120_000_000 / 11_040_000_000; Qwen 3.8 Q8 + BF16 = 54_543_440_896, + INT8 = 45_953_506_304; Q5 + INT8 = 35_472_477_088 (fits 36 GiB); Q6 + INT8 = 39_794_576_288 (does not); Qwen 4 Q8 + 2G + NVFP4 = 51_762_008_160 against a 51_539_607_552 ceiling (misses by 222,400,608); Q6 + 8G + NVFP4 = 48_125_288_544; Q4_K_XL + 4G + NVFP4 = 38_098_428_000 under 38_654_705_664; Q8 + full Engram + NVFP4 = 71_375_012_128 (the spec's ≈ 66 GiB); Q3 + Engram off + Vision on + NVFP4 = 28_713_533_536; Vision off = 27_102_920_800 against 26_000 MiB = 27_262_976_000; Qwen 3.8 minimum = 26_031_295_392.
