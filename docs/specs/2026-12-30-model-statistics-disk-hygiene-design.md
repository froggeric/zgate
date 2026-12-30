# Statistics: each model's speed over 90 days, and disk hygiene — design

Status: proposed 2026-12-30 and approved by the owner the same day, §6 included. Branch `feat/model-statistics-disk-hygiene`, off `24dc790` (main after 2.16.1). Built there the same day and released in 2.17 (0), after 2.16.2. What shipped is described in `docs/05-features/2026-12-30-model-statistics-disk-hygiene.md`.
Supersedes nothing.

## 1. Goal

What the owner asked for, in his words: "add the decode/prefill and gen speed to each model in the statistics tab", "not be limited to 1 days, but longer time period", "we cannot let logs grow uncontrolled; make sure the data is aggregated", "the statistics tab can currently show the same model multiple times; this should not be possible (unless the provider is different)", and a check of "all the other logging we do" so that it "does not consume too much disk space".

His decisions (2026-12-30): a real prefill rate; 90 days of statistics; transcripts go when older than 7 days and above 16 MB; 2.16.2 ships first, this follows.

Measured today in ZGate's application-support folder, 211 MB in all: 198 MB are two staged copies of old ZGate versions that nothing removes, 12.9 MB are 24 conversation transcripts from Dec 5, and the statistics take 30 KB in 42 day files. The statistics were never the disk problem; the new ones must not become one.

## 2. What the tab shows

A switch at the top picks the period: Today, 7 days or 90 days. Below it, one row per model. The numbers here only show the format.

| Column | Reads as | Figure |
|---|---|---|
| Model | `opus → GLM-5.4` | one row per model name (§5) |
| In new · Cache · Out · Total · Cost | as today | summed over the period |
| TTFT | `1.4s` | mean time from the request to the first generated content |
| Prefill | `3,214` tok/s | the tokens the engine had to process, over the time to its first token. Local rows only; `—` elsewhere |
| Decode | `62` tok/s | output tokens over the time from the first generated content to the end; the engine's own rate for a local row |
| Gen | `48` tok/s | output tokens over the whole request, waiting included |

Every figure is totals over totals (all output tokens of the period over all seconds of the same requests), never an average of per-request speeds. Most requests are small side calls (titles, classifiers) whose own rates are noise, and a plain average would let them rule. Totals add up across days, so a period is the sum of its days and nothing is averaged twice.

A footnote gives the unit, and each speed header has a help text with its definition. The Settings window's minimum width rises from 600 (`SettingsView.swift:43`) to 760 so the ten columns fit without scrolling.

## 3. How it is measured

### 3.1 First generated content, not first byte

TTFT is the first body byte today (`TrafficEntry.ttft`, set where each relay meets its first body chunk: `ResponseRelay.swift:79`, `LocalTarget.swift:339`). That byte is not a token. The local engine opens its stream when a request is admitted and sends `ping` events while the prompt is processed (installed 1.9.3-m1, `server/dialects/anthropic.py:553-624`). For a local request the prompt's processing is therefore counted as decode time: the longer the fresh prompt, the more the decode speed is understated. A vendor that opens its stream before it generates has the same skew.

The rule becomes: the first stream event that carries non-empty text, thinking or tool-call arguments, in a block's opening or in a delta (Anthropic or OpenAI format). A response with none (not streamed, empty, cut before any content) has no TTFT and no Decode, and still counts for Gen.

### 3.2 The engine's own figures, for local rows

The engine already measures prefill. It appends a `timings` object to its last `message_delta` event, and to a body that is not streamed (installed 1.9.3-m1, `server/metrics.py:344-364`):

| Field | Meaning |
|---|---|
| `prompt_n` | the prompt's tokens minus the ones its cache served (`server/backend.py:1375`) |
| `prompt_ms` | from the start to the first token |
| `predicted_ms` | from the first emission to the end |
| `predicted_per_second` | the tokens of that interval over it; the first emission, a block generated before the interval starts, is left out |

ZGate reads the object from the events it already parses and changes nothing in the stream. It reads defensively: a response without `timings` (another engine version) gets the proxy's figures like any other row.

Each figure is read on its own — a `null` rate costs the engine's decode figure, not the prompt's — and only on a local row: a vendor that appends a `timings` object is read like any other vendor. A figure beyond what an engine can measure (a billion tokens, a million tokens a second, eleven days) is not read at all: it would fit neither the day's counters nor the tab.

- Prefill = Σ `prompt_n` ÷ Σ `prompt_ms`.
- Decode of a local row = Σ (`predicted_per_second` × `predicted_ms`) ÷ Σ `predicted_ms`: the engine's rate over all of its time.
- A row with both kinds of request shows the engine's figures, which then cover the requests that carried `timings`; a row with none shows the proxy's, and `—` for Prefill.

### 3.3 What one request adds

Only a generation request (`/v1/messages`) answered 200 with usage is timed. Its figures land when the stream ends, where the popover's entry is built today (`ProxyForwarder.swift:659-671`), and go to one line of today's file: the line of the vendor and the model that served.

| Counters | What they add up |
|---|---|
| `timedRequests`, `ttftSeconds`, `decodeSeconds`, `timedOutputTokens` | requests with a first generated content: their count, the time to it, the time after it, their output |
| `genSeconds`, `genOutputTokens` | requests with output: their whole duration and their output |
| `enginePrefillTokens`, `enginePrefillMs` | `prompt_n`, `prompt_ms` |
| `engineDecodeTokenMs`, `engineDecodeMs` | `predicted_per_second` × `predicted_ms`, and `predicted_ms` |

Nothing else is kept: no prompt, no content, no request id, no time finer than the day.

## 4. Storage and retention

| | Rule |
|---|---|
| Files | The same `token-stats-<date>.json`, one per day, same keys. `ModelTokenRecord` gains the ten counters; an absent one decodes as 0, so the 42 existing files load as they lie and their days show `—` for speed |
| Writes | A request rewrites today's file only, as today, through one writer that keeps the order |
| Retention | 90 days. At launch and at each day rollover, day files whose date (read from the name) is older are deleted: the rule `quota-history` already follows (`QuotaService.swift:478`) |
| Memory | The last 90 days, loaded once at launch; today's stays live |
| Bound | A line grows from about 90 to about 300 bytes. The size follows how many distinct models were used that day, never how many requests: under 10 KB a day on this machine's traffic, under 1 MB for the 90 days |

## 5. One row per model

Cause today: `tableRows` keys a row by vendor entry and model (`TokenStatsStore.swift:78`), and the tab has no vendor column. On Dec 29, GLM-5.4 was served through two entries, "zcode relay" and "z.ai API key (fallback)", so it was listed twice, indistinguishably.

Rule: one row per model name. The files stay per vendor entry, so nothing is lost. ZGate has no provider field: a vendor entry carries its wire shape (relay, anthropic, off-peak), not a company, and local models are already named `local/…`. One name is one provider. When more than one entry fed a row, the row names them in secondary text under the model.

The `source → target` label keeps its rule, by model: shown when exactly one enabled mapping targets the model. Cost and the savings line keep theirs, summed over the period, and their labels name the period.

## 6. What changes in the popover

Two columns of the request log change meaning, to the rule of §3:

1. `ttft` is the time to the first generated content. It rises for the local engine, where the first byte is the admission or a keep-alive, and for any vendor that opens its stream before generating.
2. `tok/s` counts from the first generated content; for a request that carried the engine's `timings` it is the engine's `predicted_per_second`. It rises for local requests, since the prompt's processing leaves the window.

Striking this section leaves the popover as it is; the tab then follows §3 alone, and the two disagree on local rows.

## 7. Disk hygiene

| What | Today | After |
|---|---|---|
| `updates/` | 198 MB. The updater stages a download into `updates/<tag>/` (`AppUpdateService.swift:85-119`) and never removes it: not after the install, not after a refused swap | Emptied at each launch, a leftover `dl-*.zip` included. Safe because the updater keeps no state about a staged copy (`UpdateCenter.swift:138-144`): it stages, then swaps at once. Not done when the running app itself sits in that folder, nor through a symbolic link in its place: a link is a place someone chose, not the staging folder |
| `lineages.json` | 24 lineages per client, by count only. Each holds a conversation's text, so one can weigh megabytes. The file is read at every proxy start | The same 24, and: a lineage whose `lastUpdatedAt` is older than 7 days is dropped at load and at save; at save the oldest go first above 16 MB, and the one being saved stays. When a load drops any, the file is rewritten at once: otherwise today's 12.9 MB would wait for a write that has not come in 25 days |

Left as they are, measured and controlled: `quota-history` (30 days, 190 KB), the debug log (off; compressed at 3 days and deleted at 7 when on), the request, engine and debug rings (memory, fixed capacities).

## 8. A bug fixed on the way

`TokenStatsStore.load` restores each line without its cache-read count (`TokenStatsStore.swift:124`). After a relaunch on the same day, "Cache" restarts at zero and "In new" shows the morning's re-read context as new. The cache reads and the new counters are restored from the file.

## 9. Not in this change

- A median TTFT: the day lines stay additive, so bucket counts can be added later without a migration.
- A total beyond 90 days.
- Removing today's two staged copies by hand: the first launch of the fixed build does it.
- The two `config.json.pre-*` backups from November (8 KB).

## 10. Order of work

Four commits on the branch, each test-first, each with its changelog line:

1. The reload fix (§8).
2. Measurement, the counters, the retention and the period switch (§2–4), the popover included (§6).
3. One row per model (§5).
4. Disk hygiene (§7).

Then the Release build, the owner's test gate, and a live check of the local row against a real request, on the owner's word and with the engine idle. It ships in a release after 2.16.2.

## 11. What proves it

- The event scan: recorded-shaped engine events (`message_start`, a `ping` with prompt progress, an empty then a real delta, the final `message_delta` with `usage` and `timings`) give the first generated content and the timings.
- The relays: a stream whose first byte precedes its first content gets its TTFT at the content and a decode window from there; a response with no content gets neither; a non-streamed local body yields its `timings`.
- The store: the sums for Today, 7 days and 90 days; a reload keeps the cache reads; an old file decodes with zero counters; files older than 90 days go by their name and today's stays.
- The rows: two vendor entries and one model give one row that names both; two names give two rows.
- The hygiene: a launch empties `updates/`; lineages older than 7 days go at load, the oldest go above 16 MB, and the saved one stays.
- The review of the built branch: a `null` rate keeps the prompt's figures; a figure beyond what an engine can measure is not read, and neither the tab nor the request log crashes on one; an off-peak stream that carries `timings` gets the proxy's figures; a launch leaves a linked `updates/` alone.
