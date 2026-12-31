# ZGate - AI Context

> AI assistant entry document for this project. Fork of
> [model-proxy](https://github.com/n0rvyn/model-proxy) (upstream README kept
> at `README.upstream.md`); app renamed ModelProxy → ZGate on 2026-11-18
> (source dir `ModelProxy/` and test names kept).

## One-line Description

macOS menu bar app: transparent local API proxy routing Claude Code / Codex
requests to the **signed zcode relay** (z.ai GLM models — direct endpoint,
full V4 signing chain in Swift) or a local model server (Splash), by model ID.

## Core Features

### Local HTTP Proxy

Listens on localhost, intercepts Anthropic-format API requests, routes via
exact-match mappings then class rules in config order (conditions: time
window / quota / health), terminal catch-all last — no request is dropped.
Class rules classify the requested model: `haiku`/`flash` → haiku,
`opus`/`fable` → opus, `sonnet` → sonnet, any other `glm-` name → opus (by
family since 2026-11-23 — a new GLM version needs no code change), unset or
`auto*` → auto; an unrecognized name falls to the catch-all.

**Key Files:**
- `ModelProxy/Proxy/ProxyServer.swift` - NIO HTTP server
- `ModelProxy/Proxy/RouterExtensions.swift` - model classification, class-rule table, rule conditions
- `ModelProxy/Proxy/RequestRouter.swift` / `RoutingSnapshot.swift` - model matching, class rules, failover
- `ModelProxy/Proxy/ResponseRelay.swift` - response forwarding (streaming + non-streaming)

### Signed zcode relay (direct endpoint)

The sole GLM vendor POSTs straight to
`https://zcode.z.ai/api/v1/ultra-zai/anthropic/v1/messages` — never through
the local ZCode CLI/GUI (no local proxy port exists; the app is a credential
source only). Full ClientRequestSigningV4 chain in Swift; unsigned requests
are never sent (the relay 401s them). Decision record:
`docs/03-decisions/2026-11-15-direct-endpoint-relay-connection.md`.

**Key Files:**
- `ModelProxy/Proxy/RelayTarget.swift` - relay forward target, per-request signing, failure policy
- `ModelProxy/Signing/SigningClient.swift`, `CryptoCore.swift` - store decrypt → z/login → token mint → handshake → Ed25519
- `ModelProxy/Signing/ZaiLoginClient.swift`, `CredentialKeeper.swift`, `BizSessionCache.swift` - in-app OAuth, renewal
- `ModelProxy/Services/CredentialStore.swift` - shared zcode credential store access

### Relay fidelity & resilience (2026-11-20 wave)

The relay path mirrors the official CLI wire face with ONE per-conversation
session identity, resolves URLs through the server's `agent/configs` table
(fail-open), tracks the server's minimum CLI version, performs the five
documented routing-compatibility transforms (model canonicalization,
provider-prefix strip, max_tokens clamp, session derivation, endpoint
routing), classifies upstream failures by business code with per-class retry
policy, and serves degraded traffic from a signing-free api.z.ai fallback
edge instead of failing. An opt-in (default OFF) off-peak `/async/` surface
routes through ZCode's Off-Peak ticket queue. Feature doc:
`docs/05-features/2026-11-20-relay-fidelity-resilience.md`.

**Key Files:**
- `ModelProxy/Services/EndpointConfigService.swift` - lazy agent/configs routing (fail-open)
- `ModelProxy/Proxy/RelayErrorTaxonomy.swift` / `RelayHealth.swift` - failure classes, degraded machine + fallback edge
- `ModelProxy/Services/VersionPinService.swift` - server-driven CLI-version pin
- `ModelProxy/Proxy/OffPeakTarget.swift` / `ModelProxy/Services/OffPeakTicketClient.swift` - off-peak async surface

### Configuration

Manages vendors, model mappings, routing rules, and client-specific settings
(Claude Code / Codex). Default routing is v2.2 (2026-11-23): `auto`, `sonnet`
and `opus` → relay `GLM-5.4`, `haiku` → `GLM-5.3-Flash`, catch-all → flash
backed by the api.z.ai fallback edge. Launch migrations 1–14 live in
`ConfigStore.applyMigrations` (idempotent — running twice changes nothing):
1–13 apply once, each behind its own gate (a seeded flag or the config's
shape); 14 (2026-12-27) is value-gated and runs at each load, writing the
target `local` over a `local/…` id on every row that points at the local
engine.

**Key Files:**
- `ModelProxy/Models/AppConfig.swift` - top-level config model, default routing
- `ModelProxy/Services/ConfigStore.swift` - load/save, launch migrations
- `ModelProxy/Models/Vendor.swift` - vendor definition (endpoint, vendorKind, models)
- `ModelProxy/Models/ClientConfig.swift` - per-client settings (port, tier mappings)

### Menu Bar UI

Status, quota ring, traffic log, token stats, update banners. The popover
carries no rules summary and no base-URL line (removed 2026-11-23); both
live in Settings. The gear opens Settings in front through
`SettingsPresenter`: a menu-bar app holds the foreground only as a regular
app, so ZGate presents as regular (Dock icon, menu bar) while the Settings
window is open.

**Key Files:**
- `ModelProxy/App/ModelProxyApp.swift` - app entry, MenuBarExtra
- `ModelProxy/App/SettingsPresenter.swift` - Settings in front from the panel (policy switch, restore on close, checked again after it)
- `ModelProxy/Views/StatusPopover.swift` - main popover view
- `ModelProxy/Views/SettingsView.swift` - settings window
- `ModelProxy/Services/UpdateCenter.swift`, `AppUpdateService.swift` - update checks (splash, ZGate), explicit-click self-update

### Claude Code settings configurator (2026-11-23)

Settings → Clients → "Claude Code settings file". It reads Claude Code's own
`settings.json`, shows each managed key against the recommendation, and
writes only through `ClaudeSettingsFileStore`: fingerprint check against the
preview, a backup beside the file (ten kept), atomic replace with the file's
permissions. The recommended values are the `claudeSetup` config section:
the tier aliases, a window per id that follows the routed model (splash's
`context_length`, else the 1M default), and a compaction percentage
(`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, default 70). An id whose window is 1M or
more is written with `[1m]` (`opus[1m]`): the suffix pins the window to 1M
whatever `CLAUDE_CODE_MAX_CONTEXT_TOKENS` says, and the window written under
the key without the suffix (`modelSettings.opus`) keeps the compaction check
on — with `[1m]` and no window, Claude Code skips it (2.1.323). The global
cap `CLAUDE_CODE_MAX_CONTEXT_TOKENS` is recommended at the largest window
among the ids without `[1m]` (the local model's): `[1m]` ids ignore it. A
lower cap is the owner's and stays, unless it equals the window saved for
`local`: then ZGate wrote it for an earlier model, and it follows the model. While changes are recommended, the popover's first
banner says so, with an Apply… that confirms and writes, and the menu bar
shows its badge dot; one `ClaudeSetupModel`, kept current from launch on,
feeds both and the section.
Migration 13
seeds the `local` routing rule once — since 2.15 with the target `local`, the model
loaded in the engine (migration 14 writes that marker back at each load). Feature notes:
`docs/05-features/2026-11-24-claude-settings-configurator.md`.

**Key Files:**
- `ModelProxy/Services/OrderedJSON.swift` - JSON that keeps member order and every scalar's spelling
- `ModelProxy/Services/ClaudeSetup.swift` - recommendation, planner (which keys change), the settings-file store
- `ModelProxy/Services/ClaudeSetupReviewer.swift`, `ClaudeSetupModel.swift` - what the section shows; state and writes
- `ModelProxy/Views/ClaudeSetupSection.swift` - the section and its confirmation sheets
- `ModelProxy/Services/ClaudeSetupBanner.swift` - the popover's warning: when it shows, its text, the dismissal rule, the confirmation's text; the strip itself is in `ModelProxy/Views/StatusPopover.swift`
- `ModelProxy/Models/ClaudeSetupSettings.swift` - the `claudeSetup` config section
- `docs/specs/2026-11-23-claude-settings-configurator-design.md` - design and measurements

### Splash local model presets, custom-SSD downloader & macOS VRAM tool (2026-12-04)

Settings → Splash offers first-class presets for **Qwen 3.8 27B** (262K ctx) and
**Qwen 4 35B-A3B** (1M ctx, 20.5B Engram/PLE, Splash `>= 1.7.6`), standardized on
Unsloth Dynamic GGUF (`UD-Q3_K_XL` → `UD-Q8_K_XL` + `Q8_0`) paired with shared
`mmproj-BF16.gguf` Vision and `DFlash2` draft models (`incoai/Qwen3.8-27B-DFlash2`
and `incoai/Qwen4-35B-A3B-DFlash2`, Splash's default for Qwen 4 in place of RadixArk's since
2026-12-16; supersedes sequential MTP heads in Splash).
Downloads stream directly into a custom `SplashStorage.modelsDirectory` (e.g.
external SSD) with HTTP `Range` resume and 4 MiB chunked SHA-256 verification,
never filling `~/.cache/huggingface/hub`. `SplashVRAMAdvisor` recommends the
optimal quant + Engram SSD offload mode (`--ple-memory`) for the Mac's Unified
Memory against a budget of memory − 8 GB without a wired limit, retried at 6 GB
with a warning, and of the limit less the engine's own margin with one set, so
the wired-limit hint names the smallest whole-GB limit whose budget holds the
plan (2026-12-16); 8-bit tiers allowed on every chip and the KV cache
term computed per model, format and window; it gates Qwen 4 on Splash `>= 1.7.6`
(2026-12-15). `WiredLimitService`
adjusts macOS `iogpu.wired_limit_mb` for the current session or persistently via
`/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist`. Feature doc:
`docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`; benchmark
and format analysis: `docs/specs/2026-12-04-splash-presets-downloads-vram-design.md`; KV cache
format, context window and 8-bit recommendations: `docs/05-features/2026-12-15-splash-kv-cache-context.md`.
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

Four de-censored variants follow in `SplashPreset.catalog`, one per model
(`local/<id>-uncensored`, `ModelProxy/Models/SplashUncensoredPresets.swift`):
each with only the quants its publisher ships (from 4-bit up; Nano's smallest
is a 3-bit IQ3_XXS), each of its own files read at a pinned revision, the stock
vision and draft files — which follow `main` — serving three of them, each
downloaded into the variant's own folder. They
are never on a default route. A preset without `UD-*` tiers is advised on all
its own tiers. Spec: `docs/specs/2026-12-30-uncensored-variants-design.md`.

The local model behind `local`, the popover's model menu and the swap window: `docs/05-features/2026-12-26-local-model-binding.md`.

**Key Files:**
- `ModelProxy/Models/SplashPreset.swift` - preset catalog, HF file manifests, path & missing-file resolution
- `ModelProxy/Models/SplashUncensoredPresets.swift` - the four de-censored variants
- `ModelProxy/Services/SplashVRAMAdvisor.swift` - VRAM/Engram budget calculator, recommender, chip/version gates
- `ModelProxy/Services/SplashModelDownloader.swift` - resumable HF downloader with LFS SHA-256 verification
- `ModelProxy/Services/WiredLimitService.swift` - `iogpu.wired_limit_mb` sysctl + LaunchDaemon persistence
- `ModelProxy/Views/SplashPresetSheet.swift`, `SplashWiredLimitSection.swift` - preset configurator & VRAM UI

### The loaded local model and the popover switcher (2026-12-28)

A target model of `local` on a row that points at the local engine — the `local`
rule, a class rule or a lever — is **the model loaded in the engine**: migration 14
writes the marker over a `local/…` id at each load, and the routing snapshot gets
the active profile's model in its place. The popover's Splash chip is a menu with
one entry per model: choosing one records it, restarts an engine ZGate started onto
it, and asks first when its window is the shorter; during that swap a local request
is answered `502` and reaches neither the engine nor the rule's backups. Feature
doc: `docs/05-features/2026-12-26-local-model-binding.md`.

**Key Files:**
- `ModelProxy/Models/AppConfig.swift` - `loadedModelMarker`, `resolvingLoadedModel(in:vendors:loadedModel:)`
- `ModelProxy/Proxy/RoutingSnapshot.swift` - reads the resolved mappings, at start, on reload and for the Clients section
- `ModelProxy/Services/ConfigStore.swift` - migration 14; `ModelProxy/Services/ClaudeSetupModel.swift` - `ClaudeSetupLocalRule` (stale check, repair)
- `ModelProxy/Views/SplashTabView.swift` - `SplashTabModel.select`; `ModelProxy/Views/StatusPopoverModels.swift` - `LocalModelMenu`; `ModelProxy/Views/StatusPopover.swift` - the menu
- `ModelProxy/Services/SplashManager.swift` - `isSwapping`, the swap flag; `ModelProxy/Proxy/LocalTarget.swift`, `ProxyForwarder.swift`, `RouterExtensions.swift` - the swap window

### Statistics per model and disk hygiene (2026-12-30)

Settings → Statistics lists a model once, whatever vendor entries served it,
and shows for Today, the last 7 days or the last 90 days its TTFT and its
Prefill, Decode and Gen speeds — all tokens over all seconds, so the many
small side calls cannot rule it. Time starts at the first generated content,
not the first byte; a local row's Prefill and Decode are the engine's own
figures, read from the `timings` of its last `message_delta`, and they reach
a row only when the target that served is local. Day files stay 90 days. At
each launch ZGate empties `updates/` and drops lineages older than 7 days
(above 16 MB, the oldest first). Feature doc:
`docs/05-features/2026-12-30-model-statistics-disk-hygiene.md`.

**Key Files:**
- `ModelProxy/Views/StatisticsTabView.swift` - the period switch, one row per model, the four columns
- `ModelProxy/Models/TokenStats.swift` - `GenerationTimingTotals`: the ten counters and the speeds derived from them
- `ModelProxy/Services/TokenStatsStore.swift`, `TokenStatsDayFiles.swift` - the last 90 days, one ordered writer, the pruning of old day files
- `ModelProxy/Proxy/ResponseEventScanner.swift`, `ProxyForwarder.swift`, `LocalTarget.swift` - what one request adds
- `ModelProxy/Services/AppUpdateService.swift` (`emptyStagingFolder`), `SessionLineageBroker.swift` - the two disk rules

## Tech Stack

macOS 15.7+ (Sequoia) minimum, Swift 6, SwiftUI, SwiftNIO (proxy server),
AsyncHTTPClient (upstream), JSON file persistence in
`~/Library/Application Support/ZGate/` (API keys in config.json, not
Keychain; no SwiftData / Core Data).

## Key Paths

| Feature | Entry File |
|---------|-----------|
| App entry | `ModelProxy/App/ModelProxyApp.swift` |
| Proxy server | `ModelProxy/Proxy/ProxyServer.swift` |
| Relay target + signing | `ModelProxy/Proxy/RelayTarget.swift`, `ModelProxy/Signing/` |
| Config models | `ModelProxy/Models/` |
| Views | `ModelProxy/Views/` |
| Claude Code settings configurator | `ModelProxy/Services/ClaudeSetup.swift` |
| Statistics and their day files | `ModelProxy/Views/StatisticsTabView.swift`, `ModelProxy/Services/TokenStatsStore.swift` |

## Document Index

- Architecture: `docs/02-architecture/`
- Decisions (ADRs): `docs/03-decisions/` — start with `2026-11-15-direct-endpoint-relay-connection.md`
- Features: `docs/05-features/`; dev plans: `docs/06-plans/`; design specs: `docs/specs/`
- Changelog: `CHANGELOG.md` (repo root); roadmap: the Roadmap section of `README.md`. `docs/07-changelog/` keeps only the App Store release copy
- Lessons learned: `docs/09-lessons-learned/`
- Signing deep-dive: `docs/signing-notes.md`; build log: `docs/zgate-notes.md`
- E2E verification + metering doctrine: `docs/e2e-checklist.md` (AC4 addenda)
- App Store / compliance: `docs/10-app-store-connect/`; crystals: `docs/11-crystals/`
