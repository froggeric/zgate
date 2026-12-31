# ZGate

Native macOS menu-bar proxy for Claude Code: routes Anthropic-protocol traffic
to the **signed zcode relay** (GLM models) with **quota-aware routing rules**
and an optional **local-model server** (Splash). Menu-bar app — no dock icon,
no window unless you open Settings. Everything a fresh install needs is in
this README.

ZGate is a fork of [model-proxy](https://github.com/n0rvyn/model-proxy) (MIT).
The original project's README is preserved at [`README.upstream.md`](README.upstream.md).

## What ZGate is

ZGate listens on `127.0.0.1` and speaks the Anthropic protocol to Claude Code.
Every request is matched against an ordered rule table (editable in Settings)
and forwarded to its target: the **signed zcode relay** (z.ai GLM models, V4
request signing — nothing ever goes out unsigned to the relay) or a **local
model server** (Splash). Requests are logged for the popover's traffic view;
request/response bodies and credential values are never stored or logged.

### The default routing matrix

Applies to fresh installs (first launch with no config — see
[Configuration](#configuration)). First match wins; order and every field are
editable in Settings → Rules.

| Match | Primary target | Backup | Notes |
|---|---|---|---|
| `auto` (no/unset model) | zcode relay `GLM-5.4` | — | Claude Code auto mode |
| `haiku` class (incl. `glm-5.3-flash`) | zcode relay `GLM-5.3-Flash` | — | fast/background tier |
| `sonnet` class | zcode relay `GLM-5.4` | — | same serving as opus |
| `opus` class, weekdays 07:00–11:00 Europe/Paris | zcode relay `GLM-5.3-Flash` | — | peak twin — **disabled** by default (3× peak metering; dormant cost lever) |
| `opus` class | zcode relay `GLM-5.4` | — | |
| `haiku`/`sonnet` (local qwen levers) | splash, the loaded model (the rule says `local`) | relay `GLM-5.3-Flash` | **disabled** by default — one toggle in Settings → Rules takes that tier local (health-gated) |
| custom rule → `ZCode Off-Peak` (opt-in) | ZCode off-peak ticket plane | rule's backup | **no default rule targets it** — attach the seeded ZCode Off-Peak vendor to a rule (Settings → Rules); window open + surface enabled + `stream: true` → ticket plane, any gate closed → backup; non-streaming requests NEVER queue; no (non-off-peak) backup → 503 `off_peak_unavailable` |
| fallback (catch-all, incl. unknown/local qwen ids) | zcode relay `GLM-5.3-Flash` | api.z.ai edge | no request is ever dropped |

**v2.18.0 four de-censored variants of the local models, a warning for Claude
Code's settings, the context cap follows the local model (2026-12-30):**
The Splash model list shows an **Uncensored** variant after each of the four
stock models — Qwen 3.8 27B, Qwen 4 35B-A3B, Muse Glimmer 1.5 30B and Mistral 5
Nano — with only the quants its publisher ships (from 4-bit up; Nano's smallest
is a 3-bit IQ3_XXS), each file read at a pinned Hugging Face commit. A variant
has its own folder and downloads its own vision and draft files, and is never
on a default route. The status popover shows an orange strip while ZGate
recommends a change to Claude Code's settings file: **Apply…** confirms and
writes as Settings → Clients does, and × hides the strip until a different set
is recommended. A context cap ZGate wrote for an earlier, smaller local model
follows the model loaded now, so the window Claude Code shows is that model's.

**v2.17.0 each model's speed over 90 days, one row per model, and disk hygiene (2026-12-30):**
Settings → Statistics has a period switch — Today, 7 days, 90 days — and
four new columns: **TTFT**, the mean time to the first generated content, and
**Prefill**, **Decode** and **Gen** in tokens per second, each figured as all
tokens over all seconds; for a local model Prefill and Decode are the
engine's own figures. A model is one row however many vendor entries served
it. The tab showed today only; its day files now stay 90 days, about 300
bytes per model a day. Two leftovers stop piling up: staged app copies in
`updates/` are removed at each launch, and conversation transcripts in
`lineages.json` are dropped a week after their last write (above 16 MB, the
oldest first).

**v2.16.2 profile rows show that they open; a Splash update removes the old install (2026-12-30):**
In Settings → Splash a profile row lights up under the pointer, the pointer
changes over it, and a sliders icon sits at its right end; a click opens the
row's settings, as before. After a Splash update only the installed version
stays in `~/Library/Application Support/Splash-M1`: the updater kept the
version before it for rollback, which left the size of one install behind. A
build that fails the `--version` check after its install leaves the versions
it found in place.

**v2.16.1 the max context is a 100K step, and Mistral 5 Nano joins the presets (2026-12-29):**
Every preset's window is a ladder of 100K steps, from 100K to the model's
window, with a **Max context** menu in Settings → Splash. The recommendation
gives up window before weights — it starts at 500K or the model's window —
so a 32 GB Mac now gets Qwen 3.8 27B as `UD-Q3_K_XL` at 200K with 8 GB left
for macOS, where it had 6 GB. A step the chosen quant cannot hold is disabled
and names the quant that would; under 200K ZGate advises. Profiles saved
before keep their window until "Use Recommended" is clicked. **Mistral 5
Nano 95B A7B** joins the presets: six Unsloth tiers, text and images, Splash
`>= 1.9.3` (the `-m1` fork from 1.9.3-m1); its memory figures
are derived and wait for a calibration.

**v2.15.1 `local` is the model Splash has loaded; the popover's chip switches models (2026-12-28):**
A rule's target `local` — the `local` rule, a class rule or a lever that
pointed at the engine's model — now means **the model Splash has loaded**,
and the status popover's Splash chip is a menu: one entry per model, a
checkmark on the loaded one, an entry that cannot start disabled with its
reason. Choosing a model loads it and `local` follows; a model with a
shorter context asks one question first. During the switch a local request
is answered `502` at once, never by another model. The build also carries
the two Splash fixes of 2026-12-25 that 2.14.4 did not: Muse Glimmer's KV
figures, now measured against the engine, and a 64 MiB fit tolerance on the
reserve ceiling. Before going back to a build older than 2.15, read the
upgrade note in [`CHANGELOG.md`](CHANGELOG.md): this version rewrites the
engine's rows to the target `local`, which an older build sends to Splash
as a model id.

**v2.14.4 Muse Glimmer 1.5 30B, a third KV format & silence-based readiness (2026-12-25):**
Settings → Splash ships a third preset family: **Muse Glimmer 1.5 30B**
(Meta's dense 30B multimodal model — images and video, 1M ctx, requires
Splash `>= 1.9.1`) with an eight-tier Unsloth Dynamic ladder (`UD-Q2_K_XL`
12.4 GB → BF16 55.7 GB), shared `mmproj-BF16.gguf` Vision, and Meta's own
INT4 assistant as the draft. It adds Muse's 4-bit KV cache
(`q4_gs32_zpf16`; sliding-window layers stay BF16 — figures derived from
geometry, calibration pending). A first start that keeps printing — Muse's
~6-minute Neural Engine calibration — is no longer killed at 120 s: the
readiness deadline now measures silence, not total time. Mistral Nano has
no Splash architecture and ships no preset — until 2026-12-29: the preset ships now
(**Mistral 5 Nano 95B A7B** under Model presets & downloads below; the
2.16 (1) entry in [`CHANGELOG.md`](CHANGELOG.md)).

**v2.14 build 2 — auto mode works again behind ZGate (2026-12-22):**
Claude Code 2.1.352 refuses every auto-mode action that needs a safety
check when its server-side check gives no verdict, and behind ZGate's relay
routes it never does. Settings → Clients → "Claude Code settings file" now
writes `CLAUDE_CODE_AUTO_MODE_SERVER=0`, which has Claude Code judge auto
mode with its own classifier: press "Apply recommended…" and start a new
session. Claude Code says the switch stops working on **16 February 2027**;
behind ZGate, use Manual or Accept edits mode after that date.

**v2.14 KV cache fidelity, per-model context & the engine's own memory budget (2026-12-16):**
Each preset serves its own KV cache format and context window: **BF16 at
262K** for **Qwen 3.8 27B**, **NVFP4 at 1M** for **Qwen 4 35B-A3B** (the
engine's INT8 default before). The preset sheet has a KV cache picker; when
memory is short the format drops to INT8 first and a line says so. Memory
estimates count the cache's measured size, the budget is memory − 8 GB
without a wired limit (6 GB, with a warning, when nothing else fits), and a
wired limit you set is judged less the margin Splash keeps for itself.
Claude Code's settings take the active preset's window, 8-bit is recommended
on every chip, and Qwen 4 runs Inco's DFlash2 draft. With the window passed
explicitly, Splash refuses to start when its budget cannot hold it — it does
not serve a smaller window. See
[`docs/05-features/2026-12-15-splash-kv-cache-context.md`](docs/05-features/2026-12-15-splash-kv-cache-context.md).

**v2.13 Splash local model presets, custom-SSD downloads & macOS GPU vRAM tool (2026-12-04):**
Settings → Splash now ships built-in presets for **Qwen 3.8 27B** (262K ctx) and
**Qwen 4 35B-A3B** (1M ctx, 35B MoE / 3.8B active + 20.5B Engram/PLE), using
Unsloth Dynamic GGUF (`UD-Q3_K_XL` → `UD-Q8_K_XL`) paired with shared
`mmproj-BF16.gguf` Vision and `DFlash2` draft models. Missing files stream
directly into any custom folder (such as an external SSD) with HTTP `Range`
resume and 4 MiB chunked SHA-256 verification, never filling
`~/.cache/huggingface/hub`. ZGate recommends the optimal quant + Engram SSD
offload (`--ple-memory`) for your Mac's Unified Memory — against a budget of
memory − 8 GB when no wired limit is set, and of the wired limit less the
engine's own margin when one is set (2026-12-16) — and includes a built-in
`iogpu.wired_limit_mb` configurator (session or persistent
`/Library/LaunchDaemons` plist) — see
[`docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md`](docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md),
[`docs/05-features/2026-12-15-splash-kv-cache-context.md`](docs/05-features/2026-12-15-splash-kv-cache-context.md)
and
[`docs/specs/2026-12-04-splash-presets-downloads-vram-design.md`](docs/specs/2026-12-04-splash-presets-downloads-vram-design.md).

**v2.12 Claude Code settings configurator (2026-11-24):** Settings →
Clients → "Claude Code settings file" reads Claude Code's own
`settings.json`, lists each key ZGate relies on as it is against the
recommendation, and writes the differences after a confirmation and a
backup. The recommended setup gives every model its own context window: the
ids become `opus[1m]`, `sonnet[1m]` and `haiku[1m]` (1M on GLM), `local`
runs on the local model at its own length, and Claude Code compacts at 70%
of the window (686,000 tokens on GLM) instead of running until the context
is full. A `local` routing rule is seeded once, and the recommended values
are the `claudeSetup` section of `config.json` — see
[Claude Code tier aliases](#claude-code-tier-aliases) and
[`docs/05-features/2026-11-24-claude-settings-configurator.md`](docs/05-features/2026-11-24-claude-settings-configurator.md).

**v2.11 off-peak as a first-class citizen (2026-11-21):** the off-peak
surface (Settings → General → Off-Peak, default OFF) routes generation
through ZCode's off-peak ticket queue: enabling it polls window
availability automatically every 300 s (live status line + popover row,
and it mints the coding-plan key on the first poll), and any routing rule
can target the seeded **ZCode Off-Peak** vendor — window open + surface
enabled + streaming rides the ticket plane, anything else (closed,
disabled, non-streaming) serves the rule's backup, so interactive traffic
is never captured unattended (a non-streaming request can never queue or
see the stream-only error through a rule; no usable backup answers a
clear 503, and the rule editor requires a backup up front). Rule-routed
off-peak requests record token stats under the vendor, the request log
labels them "GLM-5.3 · off-peak" (every row now also carries tok/s and a
context-size column), and Claude Code auto mode works through ZGate (the
orphaned `safeguards` field is stripped together with its unsendable
header; since 2.14 (2) the settings section writes `CLAUDE_CODE_AUTO_MODE_SERVER=0`, which Claude Code honours until 16 February 2027). The manual
`/async/…` route family remains for batch harnesses, and every toggle in
the app now shows a colored enabled-state (an app accent is defined;
previously all switches rendered grey under the macOS Graphite accent) —
details in
[`docs/05-features/2026-11-20-offpeak-wave2.md`](docs/05-features/2026-11-20-offpeak-wave2.md).

**v2.10 relay fidelity & resilience (2026-11-20):** the relay path mirrors
the official zcode CLI wire face exactly (ordered headers, UA, per-
conversation session ids feeding the proof-of-work and signature inputs),
tracks the server's minimum client version, and canonicalizes retired
model names and out-of-range `max_tokens` before send (documented
routing-compatibility transforms). Upstream failures are classified by
business code with bounded retry policies, connect failures retry on a
short ladder, and a signing outage degrades to a signing-free `api.z.ai`
fallback edge with half-open recovery (an expired login recovers by
signing in again) — wave-1 details in
[`docs/05-features/2026-11-20-relay-fidelity-resilience.md`](docs/05-features/2026-11-20-relay-fidelity-resilience.md).
The class rules above carry no rule-level backup; when signing degrades,
their traffic is served directly by the fallback edge instead.

**Tier scheme v2.2 defaults (2026-11-23, GLM-5.4 launch):** the `auto`, `sonnet` and
`opus` rows serve `GLM-5.4` (`GLM-5.3` before). A new GLM model is a
rule-target edit in Settings → Rules, not a ZGate release: any `glm-` name
without `flash` classifies as the main model's class. Existing installs
whose three rows still match the untouched previous layout are moved once
at launch; a row that was edited in any way is left alone.

**Tier scheme v2.1 routing (2026-11-17):** all deliberate work — the opus and sonnet
tiers — goes to the main relay model (`GLM-5.4` since tier scheme v2.2, `GLM-5.3`
before); fast/background chatter (the haiku tier)
goes to `GLM-5.3-Flash`. The local qwen model is off all default routes
(quality ruling, 2026-11-17). The peak twins (auto and opus) ship disabled
by default — a dormant cost lever if relay peak metering is ever confirmed.

Splash — the local Anthropic-protocol server on `127.0.0.1` (port
configurable, default **8123** — moved off 8000 in 2026-11-18 to stop
colliding with local webservers) — is optional and managed from Settings →
Splash (see [Splash](#splash-local-server-optional)); no ENABLED default
rule targets it.

### Claude Code tier aliases

Claude Code sends the strings from its `ANTHROPIC_DEFAULT_OPUS_MODEL`,
`ANTHROPIC_DEFAULT_SONNET_MODEL`, and `ANTHROPIC_DEFAULT_HAIKU_MODEL` env
(or the `env` block of `~/.claude/settings.json`) as the model field — minus
a `[1m]` suffix, which it strips before sending. ZGate classifies those
strings: a `haiku` or `flash` substring → haiku class (the fast tier),
`opus`/`fable` → opus, `sonnet` → sonnet, any other `glm-` name → opus (by
family since 2026-11-23, so the next GLM version needs no ZGate change),
unset or `auto*` → auto; anything unrecognized (local qwen ids) falls
through to the terminal fallback rule.

Since 2026-12-27, a target model of `local` in a routing rule means the
model loaded in the local engine, whichever profile carries it.

Recommended: the aliases with `[1m]`, each with a window of 1,000,000.
They never change when z.ai or Anthropic ships a model, so a launch is a
rule-target edit in ZGate and nothing else. Claude Code strips `[1m]` before
sending, so ZGate receives `opus`, `sonnet` and `haiku` as before:

| CC pick | Settings value | On the wire | Serves (v2.2 defaults) |
|---|---|---|---|
| opus | `opus[1m]` | `opus` | relay GLM-5.4 |
| sonnet | `sonnet[1m]` | `sonnet` | relay GLM-5.4 |
| haiku | `haiku[1m]` | `haiku` | relay GLM-5.3-Flash |

The opus and sonnet picks deliberately serve the same model: all deliberate
work — main thread and subagents — runs GLM-5.4 on the relay, the haiku
alias carries fast/background chatter on GLM-5.3-Flash, and the local qwen
model is off all default routes (quality ruling, 2026-11-17).

Context window and compaction (measured on Claude Code 2.1.323):

- **`[1m]` pins an id's window to 1M**, whatever `CLAUDE_CODE_MAX_CONTEXT_TOKENS`
  says. A bare id takes that variable's value, including a stale one: a
  session keeps the environment it was started with. With a 262,144 cap left
  over, bare `opus` compacted at 169,500 and was blocked at 239,000.
- **A `[1m]` id needs its window written out:**
  `modelSettings.<id>.autoCompactWindow`, under the key without the suffix.
  With no window, Claude Code skips the compaction check for the id.
- **Each id gets the window of the model ZGate routes it to**: 1,000,000 for
  the GLM tiers (z.ai states a 1M context for GLM-5.4 and GLM-5.3-Flash),
  and the local model's own length for `local`, which stays bare. Below a
  million the suffix is left off: it would pin the window too high.
- **Claude Code holds back 20,000 tokens** of a window for the reply and
  compacts at `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` percent of the rest. `70`
  compacts at 686,000 on GLM and at 169,500 on a 262,144-token local model.
  Without the variable it waits for 96.7%.
- **Set `CLAUDE_CODE_MAX_CONTEXT_TOKENS` to the local model's window**
  (262144 here). It is a ceiling for every id without `[1m]`, so it protects
  `local` and any id typed by hand. The `[1m]` tiers ignore it.
- **Leave out `CLAUDE_CODE_DISABLE_1M_CONTEXT`.** Set to 1, it ignores `[1m]`
  and holds every model to 200K.

Other keys:

- `CLAUDE_CODE_AUTO_MODE_MODEL=haiku` keeps Claude Code's auto-mode
  classifier on the fast tier. Unset, it follows the sonnet alias — the main
  model.
- `CLAUDE_CODE_AUTO_MODE_SERVER=0` has Claude Code judge auto mode with its
  own classifier, on that model. Unset, it asks its server for the check,
  which gets no verdict behind ZGate, so Claude Code 2.1.352 refuses every
  auto-mode action that needs one. Claude Code says the switch stops
  working on 16 February 2027.
- Rename any `modelSettings.<id>` entry together with the alias: Claude Code
  matches those keys to the requested id, so a saved effort level is lost
  when the id changes.
- `CLAUDE_CODE_GATEWAY_HINT_HEADERS=1` lets the traffic list label main,
  subagent, compaction and auxiliary requests.

**Settings → Clients → "Claude Code settings file"** writes all of it. The
section lists each key as it is against the recommendation, shows where each
id is routed and when it compacts, writes after a confirmation and a backup,
and names anything in the file that would switch compaction off. A lower
context cap is kept as yours; one that equals the window saved for `local` was
written by ZGate for an earlier model, and follows the model. While changes are recommended, the popover's first
banner says so, with an **Apply…** that confirms and writes, and the menu
bar shows its badge dot. Its values
are the `claudeSetup` section of `config.json`. Design and measurements:
[`docs/specs/2026-11-23-claude-settings-configurator-design.md`](docs/specs/2026-11-23-claude-settings-configurator-design.md).

A request whose name equals a rule's label takes that row before any class
rule. The plain rows are labelled `opus`, `sonnet` and `haiku`, so a request
for `opus` always takes the plain row: the peak twins and the qwen levers,
which carry other labels, do not catch it. To move a tier, edit its plain
row.

### 1. Build & install (release)

```bash
xcodebuild -project ZGate.xcodeproj -scheme ZGate -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build build
cp -R build/Build/Products/Release/ZGate.app /Applications/
```

(Ad-hoc signed — fine for a personal machine. First build resolves SPM
packages: swift-nio, async-http-client.)

### 2. Sign in (in the app)

ZGate reads credentials from the zcode store — by default the **shared
store** the ZCode GUI and CLI use (`~/.zcode/v2/credentials.json`;
Settings → General → Credentials can switch to an isolated scratch store
instead). If you are already logged into the ZCode GUI or CLI, ZGate uses
that session as-is: the CLI seals its store with a macOS **Keychain**
secret, and ZGate reads it through the same Keychain — expect **one
access prompt on first use** (click Always Allow; denying it is a typed,
recoverable error, never a loop).

Otherwise sign in from the app: the credential row's **Sign In** button
(popover, or Settings → General → Credentials) opens the z.ai approval page
in your browser; ZGate picks the session up live — no terminal command, no
restart. The in-app login writes the shared store in the flavor it already
uses, so a CLI login on the same machine keeps working. The copyable
terminal command remains as a fallback in the login alert.

Interactive login is needed about **once per 180 days** (or on revocation):
while ZGate runs, a background keeper renews the short-lived tokens
automatically (see [Credentials & login status](#credentials--login-status)).

### 3. Launch ZGate

`open /Applications/ZGate.app` — the **ZΓ** status item appears in the menu
bar (no dock icon). It is icon-only: a **quota ring with the ZΓ mark
inside** — the arc is your remaining weekly quota, clockwise from 12
o'clock. The exact percentage lives in the popover (and the VoiceOver
label). Listeners start at launch.
Optional: Settings → General → **Launch at Login** (SMAppService
registers/unregisters the login item).

### The local model behind `local`

In a routing rule, a target model of `local` on the local engine means **the model loaded in the engine**, whichever row carries it (2026-12-27). Switch models from the menu-bar popover: the Splash chip is a menu of the models on disk. The loaded model follows the selection at the next request; the rule keeps saying `local`, and Claude Code's settings file is not rewritten. During a switch or a restart of an engine ZGate started, a local request fails (`502`) and is never answered on the relay; after a crash or a stop, the rule's backups serve again, as before. Details: [`docs/05-features/2026-12-26-local-model-binding.md`](docs/05-features/2026-12-26-local-model-binding.md).

### 4. Point Claude Code at ZGate

Set the base URL for every session in the `env` block of
`~/.claude/settings.json`, or export it per shell. Settings → Advanced →
Client setup and Settings → Clients → Quick start show it with the *actual
bound port*:

```bash
export ANTHROPIC_BASE_URL=http://127.0.0.1:8787
```

8787 is the default Claude Code port on fresh installs (Codex listens on
8789; 8788 is reserved by zbridge — this fork's retired Node.js predecessor —
on this machine). If the configured port
is taken, ZGate advances to the next free port — those two lines always
tell the truth. Set the tier aliases too — see
[Claude Code tier aliases](#claude-code-tier-aliases).

### 5. First request — two things to expect

- **A few seconds of latency on the very first relay request**: ZGate builds
  its V4 signing session (handshake + key derivation) once, on demand. Later
  requests are fast.
- **If no login is available yet**, the credential row shows red instead
  ("sign in to use the relay" on a fresh install, "login expired — sign
  in" once a stored login has lapsed): click Sign In, complete the browser
  approval, and the row flips to green without restarting ZGate. From then
  on the keeper keeps the ladder renewed.

## Credentials & login status

The popover's credential row (and Settings → General → Credentials) is
always current:

| Face | Meaning |
|---|---|
| ● signed in · N min left | plan token healthy; renewed before it lapses |
| ● renewing | a renewal is in flight or retrying (backoff) |
| ● authorizing… | an in-app login is waiting for browser approval |
| ● sign in to use the relay | no stored login yet (fresh install): click Sign In (red, persistent; the menu-bar icon badges too) |
| ● login expired — sign in | a stored login lapsed: click Sign In (red, persistent; the menu-bar icon badges too) |
| ● degraded (unsigned) | the last request was served by the unsigned fail-open path — working, but not healthy |

- **Auto-renewal**: while ZGate runs, a background keeper mints each new
  plan token ~2 min before its ~52-min expiry and re-evaluates after
  sleep/wake; failures back off instead of looping. Interactive login only
  matters when the ~180-day session itself dies.
- **Hot pickup**: a login made in the ZCode GUI or CLI (shared store) — or
  via Sign In — is adopted by the running app on the next request. Settings
  → General → Credentials → Reload forces it immediately. Restarting ZGate
  is never required for credential changes.

## Splash (local server, optional)

Settings → Splash manages the local server. Keep-running starts splash with
the active profile at ZGate launch (adopting an already-running external
instance instead of double-starting; when that instance dies, ZGate starts
its own). The server is a ZGate child process: quitting ZGate stops it.
Model profiles carry the full `splash serve` command line — switching the
active profile restarts the server onto it; a new model (qwen4, say) is a
new profile, no code change. The Binary row — first on the tab since
2026-11-23 — detects the chip (fork
`splash-m1` for M1/M2, Homebrew `incoai/tap/splash` for M3+), checks the
right repo for updates, and installs/updates accordingly — M1/M2 downloads
the release tarball plus its `.sha256` sidecar, verifies the checksum
before unpacking, and installs under
`~/Library/Application Support/Splash-M1/<version>` behind an atomically
swapped `current` symlink (previous version kept; the remote install
script is never executed). Both repos require macOS 26.4+ — below that
the actions disable with an explanation. The Log section tails the
server's last 500 output lines.

Since 2.15, `local` in a rule is **the model Splash has loaded**: the
popover's Splash chip is a menu of the models on disk — choosing one
loads it and `local` follows; during the switch a local request is
answered `502` at once, never by another model. Details: [The local model
behind `local`](#the-local-model-behind-local).

Available splash updates badge the menu-bar icon; with **Update splash
automatically when stopped** on (General tab) they apply whenever the
server isn't running — owned servers update on their next stop/start,
adopted external instances are never touched.

**Model presets & downloads** (same tab) include ready-made presets for
**Qwen 3.8 27B** (262K ctx), **Qwen 4 35B-A3B** (1M ctx, 20.5B Engram/PLE,
requires Splash `>= 1.7.6`) and **Muse Glimmer 1.5 30B** (1M ctx, images and
video, requires Splash `>= 1.9.1`; eight-tier ladder `UD-Q2_K_XL` → BF16,
Meta's INT4 assistant draft) and **Mistral 5 Nano 95B A7B** (1M ctx, text and
images, requires Splash `>= 1.9.3`; six-tier ladder `UD-IQ2_XXS` →
`UD-Q8_K_XL`), using Unsloth Dynamic GGUF (`UD-Q3_K_XL` →
`UD-Q8_K_XL`) paired with `mmproj-BF16.gguf` Vision and `DFlash2` parallel
speculative decoding (`incoai/Qwen3.8-27B-DFlash2` and
`incoai/Qwen4-35B-A3B-DFlash2`, Splash's default for Qwen 4, in place of
RadixArk's since 2026-12-16). Downloads stream directly into a custom
`modelsDirectory` (e.g. an external SSD) with HTTP `Range` resume and 4 MiB
chunked SHA-256 verification so `~/.cache/huggingface/hub` on the system drive
is never filled; Vision and DFlash2 files are shared across quant tiers. ZGate
recommends the optimal quant + Engram SSD offload (`--ple-memory`) for your
Mac's Unified Memory, 8-bit tiers included. Each preset serves its own KV cache
format (BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B, BF16 for Muse
Glimmer 1.5 30B, INT8 for Mistral 5 Nano 95B A7B) and context window
(262,144 / 1,000,000 tokens); a lower KV format is used only when memory is
short, with a visible notice (2026-12-15).

The window is a ladder of 100K steps (**Max context** in the preset sheet, from
100K to the model's window). The recommendation starts at 500K (or the model's
window) and gives up window before weights, so a 32 GB Mac runs Qwen 3.8 27B
as `UD-Q3_K_XL` at 200K; a step the chosen quant cannot hold is disabled and
says which quant it needs, and under 200K ZGate advises (Claude Code compacts
at 70% of the window).

**macOS GPU Memory (vRAM)** (same tab) reads and adjusts Apple Silicon's
`iogpu.wired_limit_mb` ceiling (`(TotalGB − ReserveGB) × 1024` MB, 8 GB default
OS reserve, 6 GB minimum safety floor) either until reboot (`sysctl -w`) or
persistently via `/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist`,
with one-click reset to macOS defaults.

**Storage** (same tab) manages the disk surfaces: the preset models directory,
the HF cache (`HF_HUB_CACHE` — relocate with Move, which
copies + verifies and leaves a deletable backup) and the prefix cache
(`--persistent-cache`, `--cache-dir`, quota, daily write budget, live
usage from `/status`). A one-time migration lifts cache flags from the
seeded profile's extraArgs into these settings; profile extraArgs still
override per-profile.

## Updates (ZGate itself)

ZGate checks its own GitHub releases (anonymously) at launch and daily. An
available update badges the menu-bar icon and offers **Install…** in the
popover and Settings → About — explicit click only, never silent (the
proxy serves the very session that might drive it). Installing downloads
the release zip, verifies its SHA-256 digest and the developer Team ID,
then runs the bundled swap script: the app quits, `/Applications/ZGate.app`
is replaced with a backup kept, the new version reopens and health-checks
(rolling back on failure). Automatic checks can be turned off in General.

The check reads the release asset `ZGate-<version>.zip` (`ZGate-2.11.3.zip`
for tag `v2.11.3`). Until 2026-11-23 it looked for the tag-verbatim name
(`ZGate-v2.11.3.zip`), which no published release has, and answered "cannot
check" for every one of them.

## Configuration

- **Config file:** `~/Library/Application Support/ZGate/config.json`
  (renamed from upstream's ModelProxy dir on 2026-11-18 — the app moves it
  once at launch; a pre-rename app re-seeds defaults). Token stats and quota
  history live alongside it. Hand-editing works, but the Settings editor is
  the supported path.
- **Defaults apply on first launch only.** The default matrix above is
  written when ZGate starts with no config.json. An existing install keeps
  its saved config forever — upgrading ZGate never rewrites your rules.
- **Reset to defaults:** quit ZGate (popover → Quit), delete
  `~/Library/Application Support/ZGate/config.json`, relaunch. This
  discards rule edits (not your login — credentials live in the zcode
  store, `~/.zcode` by default, outside ZGate's Application Support).
- **Settings editor:** Settings → Rules gives full CRUD on the rule table —
  add, delete, reorder (order = priority, first match wins), enable/disable,
  and edit every field (match class/model, conditions like time windows and
  quota thresholds, target vendor/model, backups). Changes apply to routing
  immediately.
- **Ports:** edit in Settings → Clients. Edits apply to routing immediately,
  but listeners keep their old ports until you **Pause and Resume** the
  proxy (or relaunch ZGate). If a port is busy at bind time, ZGate advances
  to the next free port and the popover shows the actual port.
- **Quota:** ZGate polls z.ai's official quota monitor
  (`api.z.ai/api/monitor/usage/quota/limit` — every 30 min and after every 25
  relayed requests; warning ≤ 25%, critical ≤ 10% remaining — thresholds
  fixed in this build) and feeds `quota below X%` rule conditions. The menu
  bar shows your **weekly** window's remaining % (the binding plan quota);
  the key it authenticates with is read from your Claude settings file
  (`~/.claude/settings.json`, `env.ANTHROPIC_AUTH_TOKEN`) at poll time —
  ZGate stores only the path, never the key, and never logs it. If the
  settings file is missing or has no token, the ring stays dashed and
  quota-gated rules are skipped; routing is unaffected. Last-known
  values are kept and dimmed when a poll fails while data exists.

## Quota & billing behavior

The menu bar's quota ring (ZΓ mark inside; exact percentages via the
popover and the VoiceOver label) and the popover's quota windows are the
**only user-visible billing surface** — the API quota windows (weekly + 5-hour)
polled from z.ai's monitor API. Those windows meter **everything z.ai
serves you**: direct API calls authenticated by the key in your
`~/.claude/settings.json` **and every request ZGate relays** — relayed
traffic consumes the same quota windows (confirmed 2026-11-17). Direct
usage bills at full price (cache reads bill at full uncached input price),
and `glm-5.3` bills **3× during Paris weekday peak** (07:00–11:00).

Relayed traffic draws the windows down with a **lazy sync lag**: the weekly
window updates in small steps that can lag hours behind, so a flat
menu-bar % right after heavy relay routing is a lag plateau, not exemption.
Splash (local, `127.0.0.1:<port>` — default 8123) never touches z.ai. There is no second
ledger to watch either: the z.ai web dashboard and the ZCode app show the
same quota windows the menu bar polls.

- **The 5-hour window slides:** its reset time is the oldest in-window
  usage + 5 h, not a fixed tumbling boundary. The weekly window syncs
  lazily in 1-pct steps; monitor hourly buckets are UTC+8 with a 15–45 min
  ingestion lag.
- **Counter semantics differ by source, by design:** ZGate's token stats
  count streams whose usage parsed successfully, while z.ai's monitor
  counters include all server attempts (background and failed ones too) —
  expect the totals to disagree. Full tables live in the usage audit
  (external, machine-local:
  `/Volumes/ssd/github/zcode/docs/usage-audit-2026-11-17.md`).

## Release process & signing

Release builds are signed with a **Developer ID Application** certificate
(team 46BZ85ALNS, hardened runtime on) and **notarized** with Apple — no
Gatekeeper prompts on any machine.

1. Bump `CURRENT_PROJECT_VERSION` in the ZGate target (Debug + Release).
2. `xcodebuild -configuration Release build` → BUILD SUCCEEDED.
3. `scripts/notarize.sh <Release>/ZGate.app` — submits (zips for the notary
   service), waits, staples the ticket onto the app, and runs a Gatekeeper
   assessment. One-time setup: `xcrun notarytool store-credentials
   zgate-notary` (app-specific password).
4. `scripts/release-swap.sh --dry-run <app>` then the real run (nohup,
   disowned): SIGTERM the verified prod pid → port free → backup-mv → ditto
   the new app in → relaunch → health check → automatic rollback on failure.
   Log: `/tmp/zgate-release-swap.log`.
5. Version the CHANGELOG (`marketing.build`, e.g. 2.6.4 = 2.6 / build 4),
   push `main`, tag `v<marketing.build>`,
   and publish a GitHub release with the stapled app zipped
   (`ditto -c -k --keepParent`) as the asset.

## Verify install

- [ ] `ZGate.app` runs from `/Applications`, **no dock icon** (one shows only
      while the Settings window is open), and the **ZΓ status item is in the
      menu bar** — quota ring while the proxy serves (arc = weekly
      remaining; dashed ring before the first successful poll), pause
      symbol while paused, hourglass while launching, ⚠ on error or when a
      login is needed
- [ ] The popover's gear closes the panel and opens Settings **in front and
      focused**; closing Settings removes the dock icon, and the next click
      on the status item opens the panel on the first try
- [ ] Settings → Advanced → Client setup shows `http://127.0.0.1:<port>` and
      its Copy button puts `ANTHROPIC_BASE_URL=http://127.0.0.1:<port>` on
      the clipboard
- [ ] One round-trip answers: `ANTHROPIC_BASE_URL=http://127.0.0.1:<port>
      claude -p "say OK"` replies `OK` through the signed relay
- [ ] Request log rows for that round-trip are visible in the popover's
      traffic view (full E2E proof: [`docs/e2e-checklist.md`](docs/e2e-checklist.md))
- [ ] Within a minute of launch the menu-bar ring arc fills to match your
      weekly quota remaining (the ZΓ mark sits inside the ring; the exact
      percentage is in the popover — polled from z.ai's monitor API, which
      needs the API key in your `~/.claude/settings.json`, where Claude
      Code itself put it)
- [ ] Quitting from the popover leaves no listeners behind
      (`lsof -nP -iTCP:<port>` is empty)

## Troubleshooting

- **Credential row red / "login expired":** click **Sign In** (popover row
  or Settings → General → Credentials) — the browser opens, approval
  completes the login in-app, and the running app picks it up. The alert's
  Copy Command button remains as the terminal fallback. Expect this at most
  ~once per 180 days (or after a revocation).
- **Relay 502 on the first request:** either the signing session is still
  building (give it a few seconds and retry), or no login is available — the
  credential row shows red; see above.
- **Port 8787 already in use:** ZGate auto-advances to the next free port —
  check Settings → Advanced → Client setup (or Clients → Quick start) for
  the actual port and use that. Port edits in Settings need Pause/Resume
  (or relaunch) to rebind.
- **A tier answers the wrong model after a launch:** ZGate classifies
  `glm-` names by family, so a new name routes as the main model — point the
  rule's target at the new model in Settings → Rules. To confirm which model
  actually answered, probe ZGate and read `"model"` in the response
  ([`docs/09-lessons-learned/2026-11-23-new-model-name-fell-to-catchall.md`](docs/09-lessons-learned/2026-11-23-new-model-name-fell-to-catchall.md)).
- **Splash down:** nothing in the default matrix routes to splash, so
  default routing is unaffected. Custom rules targeting splash are held
  back while its probe (`127.0.0.1:<splash port>`) fails and resume automatically when
  it answers again — start it from Settings → Splash; no ZGate restart
  needed.
- **Quota ring stays dashed:** the monitor poll couldn't
  authenticate — check that `~/.claude/settings.json` has
  `env.ANTHROPIC_AUTH_TOKEN` set (Claude Code writes it when configured for
  the z.ai API). The next poll (within 30 min, or popover → Refresh) picks
  it up with no restart; routing is never blocked by an empty bar.
- **Logs:** same Application Support directory as the config
  (`~/Library/Application Support/ZGate/`) when file logging is enabled
  (Settings → Debug). Logs never contain request/response bodies or
  credential values.

## Roadmap

What is planned, nearest first. Shipped work is in
[`CHANGELOG.md`](CHANGELOG.md).

- [ ] **Levers and peak twins for alias-named requests** — a request for
  `opus`, `sonnet` or `haiku` takes the plain row by its label before any
  class rule, so the qwen levers and the timed twins do not catch it. Class
  rules should be evaluated before the label match.
- [ ] **A model name that falls through should be visible** — today an
  unrecognized name lands on the catch-all rule with no sign; the traffic
  row should say so.
- [ ] **Backup target for the main tiers** — the opus and sonnet rules carry
  none; add `GLM-5.3` as backup and test the relay's `[1305]` overload path.
- [ ] **Verify routes** — one click probes each tier through ZGate and shows
  which model answered (deferred from the configurator).
- [ ] **Test stability under parallel execution** — three tests pass alone
  and serially but fail when the whole target runs in parallel.

## About / attribution

- **ZGate (this fork)** — github.com/froggeric/zgate.
- **model-proxy** by norvyn — MIT; this fork's `LICENSE` is upstream's.
  Original README: [`README.upstream.md`](README.upstream.md).
- **Splash** — local Anthropic-protocol inference server by Inco
  (github.com/incoai/splash, Apache-2.0); M1/M2 port by paperniuk &
  contributors (github.com/paperniuk/splash, Apache-2.0). Managed from
  Settings → Splash (default port 8123).
- End-to-end proof against the live signed relay:
  [`docs/e2e-checklist.md`](docs/e2e-checklist.md).
- Working notes for the fork: [`docs/zgate-notes.md`](docs/zgate-notes.md).
