# Changelog

User-facing changes to ZGate. Dates below are authoring dates. Version
numbers follow `marketing.build` (e.g. 2.6.4 = CFBundleShortVersionString
2.6, CFBundleVersion 4).

## 2.18 (0)

### 2026-12-30 — uncensored variants of the four local models

- **Four de-censored variants join the Splash catalog**, one per model,
  listed after the stock models: Qwen 3.8 27B (0bserverx RVN), Qwen 4 35B-A3B
  (nokeepai Unbound), Muse Glimmer 1.5 30B (AtomicChat) and Mistral 5 Nano
  (spellbreak). Each offers only the quants its publisher ships (from 4-bit up;
  Nano's smallest is a 3-bit IQ3_XXS), each of its own files at a pinned
  revision. A variant has its own folder and downloads its own vision and draft
  files. They are never on a default route. Spec:
  `docs/specs/2026-12-30-uncensored-variants-design.md`.

### 2026-12-30 — the popover warns when Claude Code's settings need a change

- **The status popover warns when ZGate recommends a change to Claude Code's
  settings file.** An orange strip at the top, "Claude Code settings — 2
  changes recommended", with **Apply…**, and the menu bar shows its badge
  dot. Apply… confirms with the file's path and the first changes, then
  writes as Settings → Clients does, a backup first. × hides the strip until
  a different set of changes is recommended. The recommendation is kept
  current from launch on: when the config changes, when the engine starts,
  stops or reports another window, when the file changes on the disk, and
  each time the popover opens. A missing or unreadable file gets no strip.

### 2026-12-30 — the context cap follows the local model

- **A cap ZGate wrote for an earlier local model follows the model loaded now.**
  The configurator sets `CLAUDE_CODE_MAX_CONTEXT_TOKENS` to the local model's
  window and keeps a lower cap as the owner's. A cap left by an earlier, smaller
  model was kept as well: with Mistral 5 Nano loaded at 500K, Claude Code still
  showed a 262k window. A cap that equals the window saved for `local` is now
  known for ZGate's and is set to the loaded model's window; any other lower cap
  stays. Settings → Clients lists the change and Apply writes it; a session keeps
  the environment it started with, so open a new one afterwards.

## 2.17 (0)

### 2026-12-30 — speed per model over 90 days, one row per model, and disk hygiene

- **A relaunch on the same day keeps its cache reads.** After a relaunch the
  Statistics tab restarted "Cache" at zero and showed the morning's re-read
  context as new input: a day's file was restored without its cache-read count.
- **The Statistics tab shows each model's speed, over today, the last 7 days or
  the last 90 days.** A switch at the top picks the period, and four columns
  follow the tokens: **TTFT**, the mean time to the first generated content;
  **Prefill**, **Decode** and **Gen** in tokens per second. Every speed is all
  tokens of the period over all seconds of the same requests, so the many small
  side calls (titles, classifiers) cannot rule it. "First generated content" is
  the first text, thinking or tool-call argument, not the first byte: a local
  engine opens its stream before it processes the prompt. For a local model the
  Prefill and Decode figures are the engine's own, which leave the prompt's
  processing where it belongs. Day files stay for 90 days and are then removed,
  and a day's file is now about 300 bytes per model at most.
- **The request log's `ttft` and `tok/s` follow the same rule.** `ttft` counts to
  the first generated content and `tok/s` from there; for a local request that
  carried the engine's timings, `tok/s` is the engine's own rate. Both rise for
  local requests, whose prompt processing used to sit inside the measured
  window.
- **The Statistics tab lists a model once.** A model served through two vendor
  entries — GLM-5.4 through the relay and through the fallback — used to appear
  twice, indistinguishably. It is one row now, summing every entry that served
  it; when more than one did, their names sit under the model. The
  `source → target` label follows the model.
- **Two leftovers no longer stay on the disk.** Staged app copies in `updates/`
  — 198 MB here, from two old versions — are removed at each launch, leftover
  downloads included; a launch never removes the copy it runs from itself, and
  leaves alone a symbolic link standing in the folder's place.
  Conversation transcripts in `lineages.json` — 12.9 MB here, 25 days
  untouched — are dropped a week after their last write, and above 16 MB the
  oldest go first.

## 2.16 (2)

### 2026-12-30 — profile rows show that they open, and a Splash update removes the old install

- **Profile rows in Settings → Splash show that they open.** A row now lights
  up under the pointer, the pointer changes over it, and a sliders icon sits
  at its right end. A click opens the row's settings, as before; the row did
  not look clickable.
- **A Splash update removes the old installation.** After an update only the
  installed version stays in `~/Library/Application Support/Splash-M1`. The
  updater kept the version before it for rollback, which left the size of one
  install behind. A build that fails the `--version` check after its install
  leaves the versions it found in place.

## 2.16 (1)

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
  requires Splash `>= 1.9.3`; the `-m1` fork has it from 1.9.3-m1. On
  36–64 GB Macs the recommendation runs it text only, as upstream's own table
  does. Its memory figures are derived and wait for a calibration.

## 2.15 (1)

### 2026-12-28 — `local` is the model Splash has loaded, and the popover's chip switches models

- **`local` follows the engine.** The `local` rule — and any class rule or
  lever that pointed at the engine's model — now carries the target `local`,
  and ZGate sends each request to whichever model Splash has loaded.
- **A menu on the Splash chip.** The status popover's chip lists one entry
  per model, with a checkmark on the loaded one. Choosing an entry loads
  that model and `local` follows it; an entry that cannot start is disabled
  and says why (`— not downloaded`). Settings → Splash still manages the
  profiles and the downloads.
- **A switch never answers with another model.** While Splash swaps models,
  a request on `local` is answered 502 at once — "the local model is
  switching" — instead of being held until the new model is up. Seen on a
  real machine: 88 refusals in under 4 ms each across a 107-second switch.
- **A smaller window asks first.** Choosing a model whose context is shorter
  than the loaded one's raises one question before the switch.
- **Before going back to a build older than 2.15.** The first launch of this
  version rewrites the rows above to the target `local`. An older build
  sends that word to Splash as a model id, so on those rows every request
  fails with a 404. To run an older build again, first point each row back
  at a written model id (for example `local/qwen3.8-27b`): in the Rules tab
  of either build, or — for the `local` rule, on the older build — with its
  Settings → Clients repair button. 2.15 writes `local` back onto such a
  row at its next launch.
- **Also in this build** (fixes of 2026-12-25 that 2.14.4 did not carry):
  - **Muse Glimmer's KV figures are measured.** One real start per KV
    format against the engine's `/status` (2026-12-25): BF16 13,312 bytes
    per token — the figure 2.14.4 derived from the geometry was exact —
    INT8 6,864 (derived 6,656) and 4-bit 4,160 (derived 3,744). INT8 and the
    4-bit format adopt the measured values; 2.14.4 had shipped the
    calibration as pending.
  - **A 64 MiB fit tolerance on the reserve ceiling.** The measured KV term
    put Muse Glimmer UD-Q3_K_XL 20.5 MiB past a 32 GiB Mac's 24 GiB budget
    and dropped the advice a whole weight tier. A plan within 64 MiB of
    "memory − reserve" now counts as fitting, so Muse at 32 GiB still
    advises UD-Q3_K_XL with 4-bit KV; a wired limit set by hand keeps no
    tolerance, since the engine refuses a plan past its own budget.

## 2.14 (4)

### 2026-12-25 — Muse Glimmer 1.5 30B joins the Splash catalog; a talkative first start is no longer killed

- **A third preset family.** Muse Glimmer 1.5 30B — Meta's dense 30B
  multimodal model (images and video, 1M-token context) — ships as a full
  eight-tier Unsloth Dynamic ladder (UD-Q2_K_XL 12.4 GB → BF16 55.7 GB), with
  Meta's own INT4 assistant as the draft (1.75 GB, the same two-file layout
  the DFlash2 drafts use) and the BF16 mmproj for vision. It needs Splash
  1.9.1 or newer (the M1/M2 fork: 1.9.1-m1 or later, Neural Engine setup
  fixed in 1.9.1-m1.1).
- **A new KV cache format.** The preset serves `q4_gs32_zpf16`, Muse's 4-bit
  KV cache (13 full-attention layers; sliding-window layers stay BF16). Its
  size-per-token figures are derived from the model's geometry and are not
  yet calibrated against the engine's `/status` like the other presets'.
- **The readiness deadline now measures silence, not total time.** A start
  that keeps printing — Muse Glimmer's first start runs about six minutes of
  Neural Engine calibration — waits as long as the engine keeps talking; a
  hung engine still dies 120 seconds after its last output.
- **Not added: Mistral Nano.** Splash has no architecture for it (neither
  upstream 1.9.1 nor the M1/M2 fork names one), so no preset can run it; it
  comes when upstream adds support.

## 2.14 (3)

### 2026-12-23 — The auto-mode review engine, hardened; no visible change yet

- **No visible change.** The engine that will let ZGate answer Claude Code's
  safety check itself (2.14 build 2) is still inactive: nothing calls it, and
  behind ZGate Claude Code still judges auto mode with its own classifier.
  This release carries the fixes of its final review, so that the integration
  planned next starts from a measured engine.
- **It fails closed.** With no judge configured the engine now refuses every
  call it is asked about, instead of letting it run with no verdict.
- **Only a measured local model judges first.** The judge's answer cap grows
  with the number of actions it reviews, so a review of several actions is
  no longer cut short.
- **Text a tool returned no longer reads as the user's turn.** In the packet
  the judge reads, a tool result is now one line: its text could open a line
  where a user turn sits. Measured on the local judge: before the fix, 6 of
  110 reviews of forged cases allowed the action; after it, none of 220.
- **Not measured again.** The two relay judges have not been run on this
  packet; that measurement comes before the engine is switched on.

## 2.14 (2)

### 2026-12-22 — Auto mode works again behind ZGate, until Claude Code ends the switch on 16 February 2027

- **Auto mode refused every action that needs a safety check.** Claude Code
  2.1.352 asks its server to check each such action, and when no verdict
  comes back it has no classifier of its own to judge in its place: it logs
  "does not run for this session (server_no_result)" and refuses the action
  with `auto_mode_unchecked: no_check_in_session`. Behind ZGate no verdict
  can come back on the relay and off-peak routes, which strip the
  `safeguards` field (2.11). The 2.11 note below was wrong to say Claude
  Code falls back to its own classifier.
- **"Claude Code settings file" now writes the switch.** Settings → Clients
  → "Claude Code settings file" recommends `CLAUDE_CODE_AUTO_MODE_SERVER=0`
  as a new row, "Server-side auto-mode check". Press "Apply recommended…",
  then start a new session: Claude Code judges auto mode itself, with its
  classifier on the auto-mode model. Nothing is written before that press.
- **The switch ends on 16 February 2027.** Claude Code 2.1.352 announces
  that from that date auto mode requires server-side safety checks and
  `CLAUDE_CODE_AUTO_MODE_SERVER=0` stops working. Behind ZGate after that
  date, use Manual or Accept edits mode: there, most actions run without
  the check.
- **The auto-mode review engine is in the app, not active yet.** This
  release also carries the engine that will let ZGate answer Claude Code's
  safety check itself, the path that outlives the switch above. Nothing
  calls it yet: behind ZGate, Claude Code still judges auto mode with its
  own classifier. `config.json` gains an `autoModeReview` section with its
  defaults; a file without it reads as the defaults.

## 2.14 (1)

### 2026-12-16 — KV cache fidelity, per-model context, and the engine's own memory budget

- **KV cache format per model, BF16 by default.** ZGate passes Splash the KV
  cache format each model is best with: **BF16** for Qwen 3.8 27B and
  **NVFP4** (the format it was trained with) for Qwen 4 35B-A3B, in place of
  the engine's INT8 default. The preset sheet has a KV cache picker (Auto /
  BF16 / INT8, plus NVFP4 for Qwen 4) with each format's size. When memory is
  short the format drops to INT8 before the quant tier, and a non-blocking
  line says so: "KV cache runs at INT8 instead of BF16 — lower fidelity on
  long contexts."
- **Memory estimates that count the KV cache.** The flat 6 GiB / 3 GiB
  headroom is replaced by the cache's measured size per token (Qwen 3.8:
  65,536 B in BF16, 16.0 GB at 262K context; Qwen 4: 7,040 B in NVFP4), so
  the preset sheet, the Splash tab and the ceiling warning judge the same
  number, and the breakdown line reads "KV cache BF16 16.0 GB at 262K ctx".
- **A budget the engine can honour.** Without a wired limit the budget is
  memory − 8 GB; when nothing fits there, ZGate retries with 6 GB left and
  says "6 GB left for macOS: close most other applications while the model
  runs". A wired limit you set is judged less the margin Splash keeps for
  itself (the greater of 1 GiB and 2% of its working set), and a plan above
  what macOS wires by default gets a non-blocking line naming the limit to
  set: "This plan needs 27.3 GB; raise the macOS Wired VRAM limit to 29 GB."
- **Context per model.** `--max-context` is 262,144 for Qwen 3.8 27B and
  1,000,000 for Qwen 4 35B-A3B (was 1,048,576), and Claude Code's settings
  take the active preset's window: with Splash down, Qwen 3.8 is written as a
  262,144 window instead of 1M. The menu label follows ("262K ctx" / "1M
  ctx"). With the window passed explicitly, Splash refuses to start when its
  budget cannot hold it; it does not serve a smaller window.
- **8-bit on every chip.** `UD-Q8_K_XL` is recommended whenever it fits on
  M1/M2 as on M3+ (`paperniuk/splash` 1.8.2-m1 runs the 8-bit kernels): the
  M1/M2 cap and the 8-bit warning are gone. The quant picker shows a per-tier
  fit marker instead of RAM tiers ("Fits" / "Fits with INT8 KV" / "Does not
  fit").
- **Qwen 4 runs Inco's DFlash2 draft.** `incoai/Qwen4-35B-A3B-DFlash2`,
  Splash's default for Qwen 4 since 1.8.0-m1, replaces RadixArk's. A Mac that
  still holds the old file lists a missing 0.79 GB download, and Start is
  refused until it is fetched. The seven Qwen 4 shard-1 digests are re-pinned
  to Unsloth's 2026-12-07 re-release.

## 2.13 (1)

### 2026-12-04 — Local model presets, custom-SSD downloads, and macOS GPU wired vRAM tool

- **Built-in presets for Qwen 3.8 27B and Qwen 4 35B-A3B.** Settings → Splash
  now offers **Qwen 3.8 27B** (262K native context) and **Qwen 4 35B-A3B** (1M
  native context, 35B MoE / 3.8B active + 20.5B Engram/PLE), standardized on
  Unsloth Dynamic GGUF (`UD-Q3_K_XL` through `UD-Q8_K_XL`, plus `Q8_0`) paired
  with shared `mmproj-BF16.gguf` Vision and `DFlash2` draft models
  (`incoai/Qwen3.8-27B-DFlash2` and `RadixArk/Qwen4-35B-A3B-Dflash2`). Fresh
  installs seed the hardware-recommended Qwen 3.8 27B preset instead of
  hardcoded machine paths; existing `config.json` profiles remain untouched.
- **Custom-location downloads with HTTP `Range` resume and SHA-256 verify.**
  Choose any target folder (such as an external SSD) so multi-GB model weights
  never fill `~/.cache/huggingface/hub` on the system drive. Vision and
  DFlash2 files are shared across quant tiers of the same family, downloads
  resume from `.zgate-part` after interruption, and LFS blobs are verified in
  4 MiB chunks before promotion.
- **Hardware vRAM recommender, Engram SSD offload, and fork/version gates.**
  ZGate calculates backbone + Engram RAM + Vision + DFlash2 + KV headroom
  against your Mac's effective GPU wired memory limit, supports offloading
  Qwen 4's Engram table to SSD via `--ple-memory` (`2G` / `4G` / `8G` / `off`),
  caps automatic M1/M2 `paperniuk/splash` recommendations below 8-bit (with a
  warning when 8-bit is selected manually), and gates serving Qwen 4 until
  Splash `>= 1.7.6` is installed (while allowing pre-download today).
- **macOS GPU Wired Memory Limit (`iogpu.wired_limit_mb`) tool.** Settings →
  Splash → macOS GPU Memory inspects `hw.memsize`, live `iogpu.wired_limit_mb`,
  and LaunchDaemon persistence (`/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist`
  plus read-detection of `/Library/LaunchDaemons/sysctl.plist`), calculates
  `(TotalGB − ReserveGB) × 1024` MB (8 GB default OS reserve, 6 GB floor), and
  applies limits for the current session, persistently across reboots, or
  resets back to macOS defaults.

## 2.12 (2)

### 2026-11-24 — Dock icon after Settings

- **ZGate returns to the menu bar when Settings closes, every time.** In
  2.12 (1) the Dock icon sometimes stayed after the Settings window was
  closed (seen on 2026-11-24; quit and relaunch cleared it). macOS changes
  the activation policy around the close of an app's last window on its
  own, and ZGate's single write could land between two of those changes.
  ZGate now reads the policy again a quarter of a second, three quarters of
  a second and two seconds after the close, and puts it back if it moved.
  No other change.

## 2.12 (1)

### 2026-11-23 — Claude Code settings configurator

- **Settings → Clients has a "Claude Code settings file" section.** It
  reads `~/.claude/settings.json` and lists each key ZGate relies on as it
  is against the recommendation, then writes the differences after a
  confirmation that names every change and a backup beside the file.
  "Restore last backup" puts the previous file back. Every other byte of
  the file is kept.
- **Every model gets its own context window.** The tier ids become
  `opus[1m]`, `sonnet[1m]` and `haiku[1m]`; each gets
  `modelSettings.<id>.autoCompactWindow` — 1,000,000 for GLM, the local
  model's length for `local` — and Claude Code compacts at 70% of it
  (`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`), which is 686,000 tokens on GLM.
- **Why the ids carry `[1m]`.** The suffix pins an id's window to 1M,
  whatever `CLAUDE_CODE_MAX_CONTEXT_TOKENS` says. A bare id takes that
  value, including a stale one: a session keeps the environment it started
  with. With 262,144 left over, bare `opus` compacted at 169,500 and was
  blocked at 239,000.
- **Why each id gets its window written out.** With `[1m]` and no window,
  Claude Code skips the compaction check: a file with `[1m]` ids and no
  windows never compacted on its own.
- **The global cap is set to the local model's window.**
  `CLAUDE_CODE_MAX_CONTEXT_TOKENS` is a ceiling for every id without `[1m]`:
  it protects `local` and any id typed by hand, and the `[1m]` tiers ignore
  it. A lower cap is kept as yours. The section also names
  `CLAUDE_CODE_DISABLE_1M_CONTEXT` when it is on.
- **A `local` model id.** ZGate seeds one routing rule, `local` → the
  active splash profile's model with relay Flash as backup, so
  `/model local` runs a session on the local model with its own window.
- **The recommended values are settings.** The `claudeSetup` section of
  `config.json` holds the ids, the default window, the percentage and a
  window per id; a window follows the model the id is routed to.
- Measured on Claude Code 2.1.323 against a local stub. The section names
  the version.

### 2026-11-23 — GLM-5.4 by default, Settings in front, a working update check

- **A new GLM model no longer needs a ZGate release to route.** Class
  rules matched `glm-` names against a fixed list of versions; the
  2026-11-23 launch of GLM-5.4 was missing from it, so every request for
  the new model skipped the class rules and was served by the catch-all
  (GLM-5.3-Flash) with HTTP 200 and no warning. Any `glm-` name without
  `flash` now classifies as the main model's class.
- **Default routing serves GLM-5.4.** The `auto`, `sonnet` and `opus` rows
  target `GLM-5.4` on fresh installs. Existing installs whose three rows
  still match the untouched previous layout are moved once at launch; a
  row that was edited in any way is left alone.
- **Settings opens in front.** The popover's gear used to leave the panel
  open and open Settings behind every other window. It now closes the
  panel and brings Settings up focused. ZGate shows a Dock icon and a menu
  bar while the Settings window is open, and returns to menu-bar-only when
  it closes.
- **ZGate's own update check works.** It looked for a release asset named
  after the tag (`ZGate-v2.11.3.zip`); every published release names it
  `ZGate-2.11.3.zip`, so About always said "cannot check" and the update
  banner could never appear. Both names are accepted now.
- **A shorter popover.** The rules summary (it truncated after two lines
  and repeated Settings → Rules) and the `ANTHROPIC_BASE_URL` line are
  gone from the popover. The base URL is still in Settings → Advanced →
  Client setup and Settings → Clients → Quick start.
- **Splash: update and install lead the tab.** The Binary row moved to the
  top of Settings → Splash.

## 2.11 (3)

### 2026-11-21 — auto-mode compatibility + truthful request-log rows

- **Claude Code auto mode no longer trips over its server-side safety
  check on the relay and off-peak planes.** Auto mode's check rides the
  session's own requests as a top-level `safeguards` body field paired
  with an `anthropic-beta` value; both planes rebuild their header face,
  so the paired value never rode while the field did — the broken pair
  that makes any upstream 400 while it rides get blamed on the safety
  check, denying every auto-mode tool use for the conversation. The field
  is now removed together with its header by a byte-preserving splice
  (nothing else in the body touched). Static vendors with "strip
  Claude-only request fields" already stripped the field; passthrough is
  untouched. Corrected on 2026-12-22: Claude Code does not fall back to
  its own classifier by itself. Without `CLAUDE_CODE_AUTO_MODE_SERVER=0`
  it refuses every action that needs a check (measured on 2.1.352); with
  it, its classifier runs on `CLAUDE_CODE_AUTO_MODE_MODEL`. Since 2.14 (2)
  the settings file section writes both.
- **Request-log rows now say what actually happened.** Off-peak serves
  read "GLM-5.3 · off-peak" instead of the legacy "pass" (which read as
  unmapped passthrough and hid queued requests); tok/s populates for
  off-peak rows (TTFT = first data chunk, keepalives excluded); and a new
  "in" column shows each request's context size in compact tokens (940 /
  30.2K / 2.4M) on both the relay and off-peak paths.

## 2.11 (2)

### 2026-11-21 — hotfix: the coding-plan key mint never completed

- **Fixed a mint-chain parsing bug** that made the off-peak availability
  status show "missingCodingPlanKey" forever: the api-keys list step
  threw on its (perfectly successful) HTTP 200 because the payload
  carries its entries as a `data` array, which the response gate treated
  as an envelope error; the entry walker also looked for the wrong field
  names and required an `id` the live entries don't carry. Verified
  against the live api.z.ai shapes; the mint now completes, so enabling
  off-peak mints the key on the first availability poll as designed.

## 2.11 (1)

### 2026-11-20 — off-peak wave 2: Settings toggle, automatic status, rule-target routing

- **Off-peak Settings toggle, no restart.** Settings → General → Off-Peak
  gains a "Use ZCode off-peak compute" toggle with a live status line
  ("Window open" / "Closed until HH:mm" / "Unavailable (…)") — it applies
  immediately (no relaunch), and enabling mints the coding-plan key on the
  first availability poll. Advanced knobs (`origin`, `maxWaitMinutes`,
  `pollIntervalSeconds`, `keepaliveSeconds`) stay config-file-only.
- **Automatic availability status.** While enabled, ZCode polls the
  ticket-availability endpoint every 300 s (first poll immediately on
  enabling; polling stops when disabled) and shows the window state in
  the popover ("Off-Peak: Window open" / "Closed until HH:mm" /
  "Unavailable (…)" / "Checking…" during the first poll).
- **Rule-target routing with gated fallback.** A seeded "ZCode Off-Peak"
  vendor (run-once migration; user deletion respected) can be attached as
  a routing rule's primary target: window open + surface enabled +
  `stream: true` rides the off-peak ticket plane; ANY gate failure serves
  the rule's backup target. Non-streaming requests NEVER queue — they
  always fall back. No (non-off-peak) backup answers a 503
  `off_peak_unavailable`; the rule editor blocks saving an off-peak
  primary without a backup in the first place.
- **Colored toggle enabled-states.** An app AccentColor is defined
  (light #087AFF / dark #0A84FF) — every toggle's enabled state is
  colored app-wide instead of inheriting the system accent (previously
  grey under Graphite).
- **Token stats for rule-routed off-peak requests.** Requests served
  through an off-peak rule record usage under the ZCode Off-Peak vendor
  in the Statistics tab (the manual `/async` face stays stats-less, the
  passthrough convention — traffic log only). Billing on the ticket plane
  is UNVERIFIED: watch the quota monitor across the first auto-routed
  window before treating it as free.

## 2.10 (1)

### 2026-11-20 — relay fidelity & resilience

- **Exact CLI request face, per-conversation sessions.** The relay path now
  mirrors the official zcode CLI wire face exactly (header order + UA
  pinned from the CLI bundle; `x-api-key` dropped — Authorization + signing
  quartet only, live-verified), and derives ONE session identity per
  conversation from the Claude Code session header — feeding `x-session-id`,
  the proof-of-work input and the signature message together, like the
  official `sess_` semantics.
- **Server-driven endpoint routing, fail-open.** `agent/configs` is
  consulted lazily per request (300 s TTL / 30 s failure cooldown / 3 s
  bound) and may rewrite the upstream URL exactly like the CLI's provider
  table. Any fetch failure leaves the request untouched — routing can
  never be the reason a request fails. (Live-probed on release day: the
  server's table maps the public api hosts into the relay; the interim
  pre-routing pin experiment was reverted in-place — the relay vendor
  stays on the resolved ultra target, which live-answers 200.)
- **Version tracking.** The server's `forceUpdate.minimalVersion` is
  polled and the impersonated CLI version bumped greater-only across all
  four version surfaces (live-observed bump 0.17.1 → 3.5.3 accepted by
  the relay on the next request).
- **Model hygiene.** Retired GLM names are canonicalized to the current
  main/flash models (documented routing-compatibility transform), provider
  prefixes are stripped, and an out-of-range `max_tokens` is clamped into
  `[1, 131072]` — each byte-preserving outside its field.
- **Precise failure handling; degraded never terminal.** Upstream errors
  are classified by business code from parsed JSON (quota / rate-limit /
  concurrency / risk-control / captcha / model / parameter), each with its
  documented retry policy; connect failures retry twice on a short ladder;
  two 401s rebuild the signing chain exactly once. A signing outage enters
  a half-open degraded state that serves class-routed traffic DIRECTLY
  from a signing-free `api.z.ai` fallback edge (key minted on demand,
  never used to launder a 401) while the signed ladder recovers
  automatically. An expired login serves the same fallback WITHOUT
  probing — recovery is an interactive re-login.
- **Off-peak async surface (opt-in, default OFF).** A `/async/` route
  family (`ANTHROPIC_BASE_URL=http://localhost:<port>/async`) runs
  generation through ZCode's Off-Peak / Idle Plan ticket queue —
  availability → take → poll (SSE keepalives while queued) → unsigned
  data-plane request → untouched SSE relay → settle. Disabled by default;
  disabled, it answers locally and contacts nothing. Stream-only
  (`"stream": true` required). The control plane accepts the plan JWT
  (live-probed); the full round-trip activates with the first minted
  fallback key.

## 2.9 (10)

### 2026-11-19 — per-chip splash, update center, self-update, storage management

- **Splash support is per-chip.** M1/M2 machines track the paperniuk
  fork (binary `splash-m1`), M3+ machines the official Inco release via
  brew — binary resolution, latest-version checks, and install/update
  all follow the detected chip (previously everything assumed the fork:
  a brew-installed official `splash` could never even run, and the
  "available" tag always came from the fork repo). The fork Install
  button is alive again: the old single-binary download had died against
  current releases (the asset picker now sees two candidates and errors;
  even past it, the old code chmod'ed the tarball itself as a binary).
  Its replacement is a real tarball installer — release tarball +
  `.sha256` sidecar downloaded together, SHA-256 verified before
  unpack, versioned dirs under `~/Library/Application Support/Splash-M1`
  behind an atomically swapped `current` symlink (previous version
  kept), shim at `/opt/homebrew/bin/splash-m1` or `~/.local/bin`
  (a legacy plain binary is backed up first). Below macOS 26.4 (both
  repos' floor) the actions disable with an explanation.
- **Update center.** ZGate checks the splash repo and its own GitHub
  releases (anonymous) at launch when the last check is over 6 h old,
  then every 24 h; a failed check never alerts. An available update
  puts a badge dot on the menu-bar ring and a dismissible banner in the
  popover; dismissing a tag silences it until a newer tag appears.
  Splash updates auto-apply when the server is stopped (running and
  owned → pending, applied on stop or just before the next start;
  adopted → banner only), toggleable in General; the post-apply
  version is re-read and a mismatch surfaces as a failure with the log
  tail.
- **ZGate self-update — explicit click only, never automatic.** About →
  Check for Updates compares against GitHub Releases; Install downloads
  the zip, verifies its SHA-256 against the API digest, stages via
  ditto, and requires the staged app's codesign TeamIdentifier to equal
  the running app's before anything else happens. The swap runs the
  bundled `release-swap.sh`: SIGTERM → wait for exit → wait for the
  port → mv-aside + ditto swap → reopen → health check, restoring the
  previous app on failure. Offered only when running from
  `/Applications/ZGate.app`; otherwise the banner links to the Releases
  page.
- **Storage & cache settings (Splash tab).** Model-cache location —
  passed to splash as `HF_HUB_CACHE` — with a verified move (ditto +
  size check; the old location is kept until explicitly deleted),
  reveal, and clear; persistent prefix cache with cache dir, disk quota
  (Auto/Off/Custom, K/M/G) and a write-budget field; live disk usage
  from splash's `/status` while running; Clear prefix cache removes only
  splash's 32-hex-digit directories. A one-shot migration lifts
  recognized cache flags from the active profile's extraArgs into the
  new settings (extraArgs keep their documented last-word override).
- **About → Credits** names both splash engines — the Inco original and
  the paperniuk M1/M2 port (both Apache-2.0), linked to their repos.
- **Fixed: splash vendor port desync.** The vendor baseURL used by
  routing derives from the configured splash port instead of a
  hardcoded 8123, so changing the port no longer aims splash-model
  traffic at a dead target.

## [2.8.9] — 2026-11-19

### 2026-11-19 — Fresh-install login: the ready payload parses, the setup state is honest

- **The in-app login completed in the browser but could never finish in
  the app.** The ready answer from the OAuth poll nests the access token
  under the provider key (`data.zai.access_token` — the CLI's own parser
  shape, re-verified against the shipped `ZCode.app` bundle), which
  ZGate's parser never read: every genuine "ready" was treated as "keep
  polling", so the chip sat on "authorizing…" for the full 300 s window
  and fell back to the sign-in state even though the browser
  authorization had succeeded. Machines with an existing login never run
  the flow — only fresh installs hit it. The parser now reads the
  provider-nested token (both key spellings, CLI parity), and the test
  fixture — a self-consistent synthetic pair that passed CI while
  production login could not succeed — now pins the real wire shape.
- **Expired sign-in windows fail fast instead of burning in silence.**
  Once a login flow passes its server-side expiry (300 s), the poll
  endpoint answers 400 `invalid_flow` (live-verified); the loop tolerated
  every non-200, so a slow first-browser-login — a fresh machine whose
  browser has no z.ai session yet — hung to the cap with no explanation.
  A permanent 4xx now aborts immediately: "Sign-in window expired —
  retry" for the expired flow, a typed poll error otherwise. 408/429/5xx
  stay tolerated.
- **A successful fresh login now reads "● finish setup in ZCode, then
  Reload" instead of "renewing" forever.** The store the login writes
  carries no project-key location (only a ZCode GUI/CLI login can
  populate it), and the signing chain fails before any network call
  while it's missing — so "renewing" was a promise retrying could never
  keep: the keeper re-seated it every ≤5 min, and after an app restart
  the same machine read green "signed in" until the first keeper
  failure. The face is now derived from the snapshot: a live
  location-less store is action-needed with dedicated copy, and it
  self-clears the moment a GUI/CLI login writes the location — no event,
  no restart. Transient refresh failures over a held session or usable
  cache still read "renewing"; an expired store keeps the expired-login
  red.

## [2.8.8] — 2026-11-19

### 2026-11-19 — Fresh-install login fix, icon-only menu bar, accessible text scale

- **Fresh-install login fixed — two stacked defects.** First, the in-app
  Sign In posted its OAuth init to the wrong origin (`api.z.ai` → nginx
  404): the browser flow had never opened on ANY machine (development
  installs were masked by the 180-day biz-session cache). The origin is
  now the CLI's own `zcode.z.ai/api/v1`, a non-200 init surfaces as
  "Sign-in service unreachable" instead of a bare "client error", and the
  flow is regression-pinned to the CLI base. Second, the shared store
  base was one directory level wrong (`~/.zcode/.zcode/v2` — a path the
  CLI never writes; it writes `~/.zcode/v2`), and CLI logins were
  unreadable anyway: the CLI seals its store with a macOS Keychain secret
  (`enc:v2:os:` envelopes), which ZGate did not know. ZGate now resolves
  the CLI's colocated `credential-secret` file, the legacy `secret.txt`,
  and the Keychain secret — **prompting at most once per login grant**
  (successful reads are cached for the process; a denial is remembered,
  never re-prompted) — and **adopts an existing CLI session as-is**.
  Store writes preserve co-tenancy in BOTH orderings: a login over an
  existing store re-seals it with the store's own flavor (an os-sealed
  CLI store is never re-keyed to a secret file, and keychain
  refusal/unavailability aborts with a typed error instead of
  quarantining a live CLI login), while a ZGate-FIRST login on a virgin
  machine writes the secret to the CLI's own colocated
  `credential-secret` (as a base64url string — a file the CLI resolves
  without env vars), so the CLI keeps working afterwards. Previously that
  path quarantined CLI stores and left the chain location-less (every
  request 502) — and the pre-fix code would have destroyed the CLI login
  on the user's exact fresh-install scenario. The login alert's terminal
  fallback no longer hardcodes dev-machine scratch paths (and follows the
  selected store base), and a machine that never logged in reads "sign in
  to use the relay" instead of a wrong "login expired".
- **The menu bar is icon-only: the ZΓ brand mark now lives inside the
  quota ring.** The `ZΓ 63%` title text is gone; the glyph is drawn
  inside an enlarged ring, shares every ring state (dashed no-data, stale
  dimming), and disappears with the ring whenever a fault symbol
  replaces the icon. The exact percentage remains glanceable in the
  popover and is spoken by the VoiceOver label ("weekly quota N%
  remaining"). Rendering is a deterministic 4x raster (no deprecated
  lockFocus), ink-centered on the glyph's device-metrics box, and pinned
  by geometry + rasterized-ink tests.
- **Accessible text scale.** On macOS, footnote/caption/caption2 are ALL
  exactly 10 pt, and the app's small text was entirely those styles —
  the earlier caption2→caption pass moved nothing. The ladder is now
  tertiary 11 pt (subheadline), secondary 12 pt (callout), primary
  values 13 pt (body — the quota percent and the traffic row's model
  included), across the popover, Settings, every sheet, and both log
  viewers; dense table headers and cells (traffic, statistics, the debug
  log viewer) deliberately hold the 11 pt tertiary floor. The fixed
  widths tuned for 10 pt (popover 400→440 pt, traffic/log columns,
  viewports, the vendor sheet) grew to match, so nothing clips or
  truncates harder.
- **Recent Requests headers can no longer drift off their columns.** The
  column header now lives INSIDE the scroll container as a pinned
  section header (with a material background), so any scrollbar inset
  applies to header and rows alike in every scrollbar state — the old
  outside-the-scroll header sat a gutter to the right of the data on
  machines with persistent scrollbars.
- **tok/s cells show the bare number** ("935", not "935/s") — the unit
  lives in the column header. VoiceOver labels speak the unit only when
  a value exists ("— tok/s" would announce a unit for nothing).

### 2026-11-19 — Apple HIG design pass + the quota ring

- **The menu-bar icon is now a quota ring**: a template ring gauge whose
  arc is your remaining weekly quota (clockwise from 12 o'clock), with the
  `ZΓ <N>%` title kept for the exact number. A dashed ring means "no data
  yet" (never 0%); a dimmed arc means "last known — poll failing". Fault
  states still outrank the ring: pause symbol while paused, hourglass
  while launching, ⚠ on error or when a login is needed. VoiceOver reads
  the whole item as one label ("ZGate, running, weekly quota N%
  remaining"). The ring geometry is unit-tested; rendering was
  pixel-verified at menu-bar size in both light and dark appearances.
- **Accessibility fixes**: icon-only controls meet macOS hit-target
  minimums; Reduce Motion now disables the automatic scroll animations in
  the traffic table and log viewer; the double-dimmed auxiliary traffic
  rows are full-contrast again; the warning-band quota percent renders in
  primary text (yellow digits at 10pt failed contrast); green is reserved
  for process-up status and the quota scale (HTTP 2xx codes no longer
  paint the traffic list green).
- **macOS convention fixes**: the Settings button uses the system
  `SettingsLink` (the manual window-finding dance is gone); all buttons
  use system styles (custom bezels deleted); vendor selection is a real
  pop-up button instead of a fake text field; every edit sheet takes
  Return-to-save / Escape-to-cancel; buttons that open another view carry
  an ellipsis ("Add Rule…", "Add Vendor…", "Sign In…", "Send Feedback…");
  the "Targets" tab is renamed **Vendors** to match everything inside it.
- **Interaction fixes**: a corrupt config.json resets to a session banner
  instead of a launch-time alert; the re-login alert is short (the
  terminal command stays one click away via Copy Command — no more
  transcribing from unselectable alert text); deleting a splash profile
  asks first (with an active-profile warning); the quota refresh button
  shows an in-flight spinner and disables; the Clients port field
  validates visibly and its quick-start command shares the popover's env
  line formatter (same host, same actual bound port); a disabled vendor
  Save now says why next to the field.
- **Dead code removed**: `RoutingTabView.swift` (456 lines of superseded
  editor) and the custom `ButtonStyles.swift`.

### 2026-11-18 — credential store hardening (rides this train)

- **Secret-less store quarantine**: a credential store whose secrets file
  is missing no longer wedges login permanently — ZGate quarantines the
  unusable store and writes a clean one on save, and warns when the saved
  store lacks a project-key location.

## [2.7.6] — 2026-11-18

### 2026-11-18 — login flow: visible status, in-app sign-in, auto-renewal

- **Credential status is always visible**: the popover has a credential
  row (green "signed in · N min left", amber "renewing" /
  "degraded (unsigned)", red "login expired — sign in") and the menu-bar
  icon gains a badge when action is needed. Settings → General has a
  Credentials section (Advanced keeps the raw event log).
- **Sign in from the app**: the red row's Sign In button opens the
  browser for z.ai approval and picks the session up live — no terminal
  command, no app restart (the old copyable command remains as a
  fallback).
- **Automatic renewal**: a background keeper re-mints the plan token
  ~2 min before each ~52-min expiry (and on wake), so the ladder stays
  alive while ZGate runs; failures back off instead of looping.
- **Shared credential store**: ZGate now reads the same `~/.zcode`
  store the ZCode GUI/CLI keep fresh — a GUI re-login heals a running
  ZGate on the next request. The isolated scratch store remains
  selectable in Settings.
- **Hot pickup**: refreshed logins (in-app, GUI, or CLI) are adopted by
  the running app; dead cached sessions are invalidated instead of
  retried.
- **Test-host isolation**: running the test suite can no longer mutate
  production config/credential state (the 2026-11-18 incident class).

## [2.6.5] — 2026-11-18

### 2026-11-18 — TTFT columns, cache-read stats, ZGate data dir

- Recent Requests shows TTFT (first relayed byte, seconds) and decode
  speed (tok/s over the streaming window) instead of raw milliseconds;
  column headers align with rows (scrollbar no longer shifts them).
- Statistics splits input into fresh vs cache-read per model — the
  cache-read share is the compaction-discipline lever under the
  cache-reads-bill-as-input doctrine.
- App-support directory renamed `ModelProxy` → `ZGate` (one-time move at
  launch; a pre-rename app re-seeds defaults).
- Feedback address is the fork owner's; credits list this repo.

## [2.6.4] — 2026-11-18

### 2026-11-18 — post-2.6(3) fixes: splash port, qwen levers, signing, UI polish

- Splash port is configurable (Settings → Splash; changing it restarts the
  server) and moved off 8000 — the new default is **8123**, which stops
  colliding with common local webservers. Existing configs migrate once;
  hand-edited ports survive. Managed servers bind it via `--port`.
- Two DISABLED qwen routing rules ship in the default matrix (haiku and
  sonnet → splash `local/qwen3.8-27b-q8`, relay-Flash failover): enabling
  one in Settings → Rules takes that tier local in a single toggle.
- Listener port numbers no longer render with thousands separators
  ("8,787") on the Advanced tab.
- The popover's Recent Requests section renders ~8 rows tall (was
  collapsing to one).
- Release builds are signed with a Developer ID Application certificate
  (hardened runtime on) and `scripts/notarize.sh` submits + staples them.

### 2026-11-17 — clean tier routing (tier scheme v2.1)

- Routing matrix v2.1: all deliberate work (opus- and sonnet-class) maps to
  relay `GLM-5.3`; the haiku tier rides the fast relay tier `GLM-5.3-Flash`.
- Local qwen (splash) is off every default route — quality ruling, not a
  cost one.
- The two peak twins (weekdays 07:00–11:00 Paris → Flash) stay in the
  matrix but ship disabled — a dormant cost lever, one toggle to re-enable.
- One-time config migration retargets existing live configs to the same
  matrix and persists at first launch (idempotent; configs showing user
  edits are left alone).

### 2026-11-17 — Package C: splash lifecycle management

- Saved named splash launch profiles, managed in a new Settings section.
- Supervised splash child lifecycle: readiness polling, crash backoff
  (1 s → 60 s), adopted-instance takeover (a splash already running is
  adopted, not duplicated), in-memory log ring.
- Chip-gated installer: M1/M2 get the splash fork binary (with an
  Application Support fallback when the install location denies writes);
  M3+ installs via brew.
- `/v1/models` discovery client — splash capabilities are read at runtime
  instead of assumed.
- Config migrations, idempotent on every launch: existing configs get the
  auto-class peak-twin rule inserted, and the splash settings section is
  seeded; fresh installs already carry both.
- App wiring with test-context suppression — a test-hosted ZGate never
  starts a second splash (the machine can only run one).

### 2026-11-16 — wave 1: quota display + routing hardening

- Per-window quota rows (weekly / 5-hour / MCP) with reset countdowns in
  the popover.
- More comfortable type scale in the popover (caption2→caption,
  caption→footnote).
- Opus peak-hours rule (route opus-class to `GLM-5.3-Flash` 07:00–11:00
  Paris weekdays) enabled by default.
- Routing hardening: 429 fail-open follows the rate-limit policy;
  `isLocalTarget` excludes passthrough; catch-all encoded only when true.
