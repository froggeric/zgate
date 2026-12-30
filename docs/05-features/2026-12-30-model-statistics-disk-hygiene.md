# Statistics: each model's speed over 90 days, and disk hygiene

Released in 2.17 (0) on 2026-12-30. Design: `docs/specs/2026-12-30-model-statistics-disk-hygiene-design.md`.

## Expected Behavior

### The Statistics tab

- A model is **one row**, whatever vendor entries served it. The files stay
  per vendor entry, so nothing is lost; when more than one entry fed a row,
  their names sit under the model. The `source → target` label follows the
  model.
- A switch at the top picks the period: **Today**, the last **7 days** or the
  last **90 days**. Every figure of the table covers that period.
- Four columns follow the tokens: **TTFT**, the mean time to the first
  generated content, and **Prefill**, **Decode** and **Gen** in tokens per
  second. Prefill is filled for a local row only; the other rows show `—`.
- Every speed is all the tokens of the period over all the seconds of the
  same requests. The many small side calls (titles, classifiers) weigh what
  they consumed, not one request each.
- Time starts at the **first generated content** — the first text, thinking
  or tool-call argument — not at the first byte: a local engine opens its
  stream before it processes the prompt, and its first bytes say nothing
  about the prompt's cost.
- **Decode** runs from the first generated content to the end of the stream;
  **Gen** is the output over the request's whole duration, so the prompt's
  processing sits in Gen and not in Decode.
- **A local row's Prefill and Decode are the engine's own figures**, read
  from the `timings` object of its last `message_delta`. TTFT and Gen stay
  the proxy's.
- A day recorded before this release shows `—` for speed; its tokens are as
  they were.
- After a relaunch on the same day, **Cache** continues where it was. A day's
  file used to be restored without its cache-read count, so "Cache" restarted
  at zero and "In new" showed the morning's re-read context as new.

### The request log in the popover

`ttft` counts to the first generated content and `tok/s` counts from there.
For a local request that carried the engine's timings, `tok/s` is the
engine's own rate. Both rise for local requests, whose prompt processing
used to sit inside the measured window.

### What is written, and for how long

| What | Rule |
|------|------|
| Timed requests | `/v1/messages` only, answered 200 with usage |
| Counters | Ten per line, under `timing`: `timedRequests`, `ttftSeconds`, `decodeSeconds`, `timedOutputTokens`, `genSeconds`, `genOutputTokens`, `enginePrefillTokens`, `enginePrefillMs`, `engineDecodeTokenMs`, `engineDecodeMs`. An absent one decodes as 0 |
| Day files | The same `token-stats-<yyyy-MM-dd>.json`, one per day. A request rewrites today's through one writer that keeps the order. About 300 bytes per model a day; the size follows how many distinct models were used, never how many requests |
| Retention | 90 days, today included. At launch and at each day rollover, day files older than that are deleted |
| Never written | A prompt, content, a request id, or a time finer than the day |

### Disk hygiene

- **`updates/`** — where the updater stages a download — is emptied at each
  launch, a leftover download included. Not when the running app itself sits
  in that folder, and not through a symbolic link in its place: a link is a
  place someone chose. On this machine the folder held 198 MB of staged
  copies of old versions that nothing removed.
- **`lineages.json`**: a lineage last written more than 7 days ago is
  dropped, at load and at save. At save, above 16 MB the oldest go first and
  the one being saved stays. A load that drops any rewrites the file at once.
  On this machine the file held 12.9 MB untouched for 25 days.
- Left as they were, measured and controlled: `quota-history` (30 days), the
  debug log (off by default; compressed at 3 days, deleted at 7), and the
  request, engine and debug rings (memory only, fixed capacities).

## Key Files

| File | Responsibility |
|------|---------------|
| `ModelProxy/Models/TokenStats.swift` | `GenerationTimingTotals`: the ten counters, `add(…engine:)` (a pair of engine figures counts only when whole), and a model's sum over the vendor entries that served it |
| `ModelProxy/Services/TokenStatsStore.swift` | Loads the last 90 days, keeps the one ordered writer, prunes old day files, restores a day's cache reads |
| `ModelProxy/Services/TokenStatsDayFiles.swift` | Day-file names, their dates, `retentionDays` |
| `ModelProxy/Views/StatisticsTabView.swift` | The period switch, one row per model, the four columns |
| `ModelProxy/Views/CompactTokenFormat.swift` | `Double.roundedCount`: a rate or a duration becomes an integer without trapping |
| `ModelProxy/Proxy/ResponseEventScanner.swift` | Finds the first generated content in a stream; reads the engine's `timings` (`parseTimings`) |
| `ModelProxy/Proxy/ProxyForwarder.swift` | Times a request answered 200 with usage; hands the engine's timings on only when the target that served is local |
| `ModelProxy/Proxy/LocalTarget.swift` | Reads `timings` from the engine's last `message_delta` |
| `ModelProxy/Proxy/OffPeakTarget.swift` | An off-peak request is timed by the proxy; the engine's figures are never read there |
| `ModelProxy/Models/TrafficLog.swift` | The request log's `ttft` and `tok/s` |
| `ModelProxy/Services/AppUpdateService.swift` | `emptyStagingFolder`, called by `ModelProxyApp` at each launch |
| `ModelProxy/Services/SessionLineageBroker.swift`, `LineageStore.swift` | The 7-day and 16 MB rules for lineages |

Tests: `GenerationTimingTests`, `ResponseEventScannerTests`, `TokenStatsStoreTests`,
`LocalTargetTests`, `OffPeakTargetTests`, `TrafficLogDisplayTests`,
`AppUpdateServiceTests`, `SessionLineageBrokerTests` (all under `ModelProxyTests/`,
run as `ZGateTests/<Suite>`).

## Boundary Conditions

- An engine figure is read on its own, within its bound: a billion tokens, a
  million tokens a second, a billion milliseconds. A missing, null, boolean,
  negative or absurd figure costs its own pair only — a `null` decode rate
  leaves the prompt's figures in the row — and none can crash the tab.
- The engine's figures reach a row only when the target that served is local:
  not a passthrough, not a relay vendor, a loopback base URL. A rule's remote
  backup that answered through the local relay is not local, and an off-peak
  request never carries them.
- A request adds to TTFT and Decode only when its stream showed generated
  content and usage reports output; it adds its duration and its output to
  Gen whenever usage reports output.
- Decode is the engine's own figure for a period as soon as one request in
  it carried `timings`, and the proxy's otherwise. The days before the engine
  sent `timings` do not dilute a local row.
- A request whose output all came in the engine's first emission adds no
  engine decode time: its rate would be diluted by seconds that measured
  nothing.
- A row with nothing timed in the period shows `—` for speed.
- A vendor entry's figures are never merged into the file: one row per model
  is a sum made for the table.
- `updates/` is never emptied while the running app is in it, nor when it is
  a symbolic link.
- A lineage being saved stays whatever the file weighs.

## Change History

| Date | Change |
|------|--------|
| 2026-12-30 | Initial implementation, 2.17 (0): the review of the built branch made each engine figure count on its own, kept them to local rows, and bounded every one |
