# ZGate — The Loaded Local Model and the Popover Switcher — Design

- **Date:** 2026-12-26
- **Status:** approved by the owner on 2026-12-27, as written and with the three §9 defaults kept
- **Canonical:** this file, in the `zgate` repo
- **Context docs:**
  - `docs/specs/2026-11-16-splash-lifecycle-design.md` (engine lifecycle, §4 "switching = restart")
  - `docs/specs/2026-11-23-claude-settings-configurator-design.md` (the Claude Code settings writer, the `local` rule)
  - `docs/specs/2026-12-15-splash-kv-cache-context-design.md` (per-model context window)
  - `docs/specs/2026-12-16-auto-mode-review-design.md` (D4: which local model may judge)


> **Superseded in part (2026-12-27).** Three controller rulings — rulings 1 to 3 of `.superpowers/sdd/2026-12-27-local-model-binding-plan/final-review-brief.md` — supersede the text below. The feature page `docs/05-features/2026-12-26-local-model-binding.md` states what ships.
>
> 1. With "keep running" off, only a save that follows a selection restarts an engine ZGate started; any other save restarts nothing (§4.4's first sentence, read literally, says otherwise).
> 2. The swap window covers a restart that keeps the model (§4.7: a deliberate restart).
> 3. A choice never moves the record onto a profile that cannot start while an engine ZGate started is running or loading; a profile added from the catalog is then added without becoming active.

---

## 1. Context & Problem

ZGate now lists several local models (three preset families, seven to eight quants each, plus custom profiles) and loads one of them. The owner asked for three things on 2026-12-26: a simple way to choose which model `local` serves, short names to switch by, and a quick switcher — a command in Claude Code or a selector in the popover.

What stands in the way today:

1. **Only the row labelled `local` follows the model.** `ClaudeSetupLocalRule.sync` retargets that one row when the Splash tab saves. Any other row that points at the engine — the owner's `auto` row, the two disabled Qwen levers — carries a model id written by hand, and the engine answers `404` to an id that is not loaded.
2. **A selection need not reach a running engine.** With "keep running" off and the engine running, picking another profile in Settings → Splash records the choice and leaves the old model loaded, while the `local` row has already moved.
3. **Switching lives two levels deep.** It takes the Settings window and the Splash tab. The popover shows only a chip.
4. **The window can shrink under a running session.** Qwen 3.8 holds 262,144 tokens; Qwen 4 and Muse hold 1,000,000. A session that grew on a large model fails on Qwen 3.8 once it is loaded, and nothing says so before the switch.

## 2. Grounding Facts

Verified on this machine (M2 Max, 96 GiB, `splash-m1` 1.9.1-m1.1) unless marked. `main` is at `04e39f3`.

| Fact | Source |
|---|---|
| ZGate runs one engine, which serves one model: `start` stops any child first ("never two children"); `serve` takes one `--model` | `ModelProxy/Services/SplashManager.swift:262`; `splash-m1 serve --help` |
| The engine refuses every other name: with Muse loaded, `local/qwen4-35b-a3b` and `local` both answered `404 not_found_error` | live probe on 8123, 2026-12-26 |
| `/v1/models` reports the resident id and its `context_length` (`local/muse-glimmer-1.5-30b`, 1,000,000); a preset profile's `model` is the preset's `servedModelID`, and with `--model-dir` the engine reports the `--model` value | live probe; `ModelProxy/Models/SplashSettings.swift:36`; `serve --help` |
| The row labelled `local` is retargeted to the active profile's model, with relay `GLM-5.3-Flash` as backup: at load while `localRuleSeeded` is false, and on every save of the Splash tab. No other row is | `ModelProxy/Services/ClaudeSetupModel.swift:151-209`; `ModelProxy/Services/ConfigStore.swift:332-346`; `ModelProxy/Views/SplashTabView.swift:299-307` |
| ZGate's record of the loaded model is the active profile: it starts and relaunches by it, and an external instance found on the port is adopted as that profile | `ModelProxy/Models/SplashSettings.swift:225-227`; `ModelProxy/Services/SplashManager.swift:287, 438-442, 486-491` |
| `saveAndApply` restarts onto the active profile only when `keepRunning` is on; otherwise it records the choice | `ModelProxy/Views/SplashTabView.swift:63-73` |
| The popover's Splash section is one chip: off, starting, `splash · <profile>`, crashed with a retry count, stopping | `ModelProxy/Views/StatusPopover.swift:435-457`; `ModelProxy/Views/StatusPopoverModels.swift:199-221` |
| Start, Stop and Restart are enabled by `buttonStates`; a profile can start when its files are present and the advisor raises no blocking issue | `ModelProxy/Views/SplashTabView.swift:130-142, 180-188` |
| While the engine is down, a `local` request walks to its backup: a transport failure or a 5xx moves to the next target, a 2xx–4xx does not. The ladder always begins with the engine, so it is served first again once it answers | `ModelProxy/Proxy/LocalTarget.swift:157-203`; `ModelProxy/Proxy/ProxyForwarder.swift:1351-1393`; `ModelProxy/Proxy/RoutingSnapshot.swift:307-313` |
| An unknown model name reaches the catch-all rule, which is relay `GLM-5.3-Flash` here | `ModelProxy/Proxy/RouterExtensions.swift:21-34`; `ModelProxy/Proxy/RoutingSnapshot.swift:258-263` |
| The writer gives `local` the window of the model its route names, read from `/v1/models`, else the active preset's; an id with a window of a million is written with `[1m]` | `ModelProxy/Services/ClaudeSetup.swift:100-140` |
| Context: Qwen 3.8 262,144; Qwen 4 and Muse Glimmer 1,000,000 | `ModelProxy/Models/SplashPreset.swift:412, 570, 704` |
| The traffic ring keeps each request's folded input size (`inputTokens`) | `ModelProxy/Models/TrafficLog.swift:86, 253-258` |
| `--served-model-name NAME` is listed as "additional API model name (repeatable)". Read in the help text, never run | `splash-m1 serve --help` |
| Live config: the `local` and `auto` rows target `local/muse-glimmer-1.5-30b` with `GLM-5.3-Flash` as backup; `keepRunning` is off while the engine runs; the profile list holds two identical "Qwen 4 35B-A3B (UD-Q8_K_XL)" profiles and a legacy "Qwen3.8-27B Q8" profile | `config.json`, 2026-12-26 |

## 3. Decisions (owner, 2026-12-26)

| # | Decision |
|---|---|
| D1 | One engine, no dedicated judge: the auto-mode review judges with whatever local model is loaded. Plan 2 applies D4's bar to it. |
| D2 | No `zg` command-line helper. |
| D3 | Two local models at once are not designed for now. A comparison of Qwen 4 and Muse as judges is wanted on its own. |
| D4 | Release 1 is the loaded-model binding and the popover menu. A `/zmodel` mod on a loopback control endpoint follows as release 2. |

The owner's global `CLAUDE.md` is not touched by this spec.

## 4. Design

### 4.1 One meaning for `local` in the rules

The model `local`, written in the target model of a row that points at the local engine, means **the model loaded in it**. The row stops carrying an id. Any row may carry it: the exact row labelled `local`, a class row such as `auto`, a disabled lever.

Any other text on such a row is sent as written, as today.

### 4.2 The loaded model is substituted when the routing table is built

`RoutingSnapshot.init` (`ModelProxy/Proxy/RoutingSnapshot.swift:143-208`) reads `config.modelMappings` twice: for the exact-match table and for `ClassRuleTable`. It reads a resolved copy instead. A new pure function beside `isSplashVendor` (`ModelProxy/Models/AppConfig.swift:456-462`), `AppConfig.resolvingLoadedModel(in:vendors:loadedModel:)`, returns the mappings with `targetModel` replaced on every row whose target vendor is the splash vendor and whose `targetModel` is `local`.

The loaded model is `config.splash?.activeProfile?.model`: the profile the engine runs or will be started with (§2). Backup targets are not touched. With no profile saved the marker stays, and an engine that is up answers `404`.

Every caller gets the resolved routes with no change of signature: the proxy at start and on reload (`ModelProxy/Proxy/ProxyServer.swift:397, 617`) and the Clients section (`ModelProxy/Services/ClaudeSetupModel.swift:35`).

The wire splice is unchanged (`ModelProxy/Proxy/LocalTarget.swift:87-90`, called at `:121`): the target now names the loaded model.

### 4.3 The migration and the `local` rule helpers

- **Migration 14** (`ModelProxy/Services/ConfigStore.swift`, after migration 13): on every row whose target vendor is the splash vendor and whose `targetModel` begins with `local/`, write `local`. Enabled and disabled rows alike. It runs at each load, so a row written by hand reverts at the next launch. Rows that point at another loopback vendor keep their text.
- **`ClaudeSetupLocalRule`** (`ModelProxy/Services/ClaudeSetupModel.swift:151-209`): `sync` writes `local` as the target model instead of the profile's id; `isStale` is true when the rule exists and its target is not `local` on the splash vendor. `activeModel` stays for display.
- **The Clients section** (`ModelProxy/Views/ClaudeSetupSection.swift:254-280`): the line reads `local → the loaded model (<id>) @ <vendor>`; the stale text says the rule points at another id.

### 4.4 A running engine follows the selection

`SplashTabModel.saveAndApply` (`ModelProxy/Views/SplashTabView.swift:63-73`) restarts onto the active profile when `keepRunning` is on **or** the engine is running as ZGate's own child. An external instance is left alone, and the chip keeps `external`.

Until now, with "keep running" off, a running engine kept the old model while the `local` row moved to the new one.

### 4.5 The popover menu

The chip in `splashSection` (`ModelProxy/Views/StatusPopover.swift:435-440`) becomes the label of a `Menu`.

**Entries — one per model, not per profile.** Two profiles are the same model when their preset and quant match or, for custom profiles, when their model path matches. When a model has several profiles, its entry stands for the first of them. Label: the profile's name and quant (`Qwen 4 35B-A3B · UD-Q8_K_XL`). A macOS menu row is one title and one state: a label's stack is never drawn, so a row has no help text — its window is in §4.6's question and in Settings → Clients.

**Ready or disabled.** An entry is enabled when its profile could be started from the Splash tab: files present, no blocking issue from the advisor (`canStartActiveProfile`, `ModelProxy/Views/SplashTabView.swift:130-142`, made to take a profile). A disabled entry ends its title with the reason (`Qwen 4 35B-A3B · UD-Q8_K_XL — not downloaded`, or the advisor's) and is grey whole.

**The loaded model** carries the menu item's native checkmark while the engine is starting it or running it. Nothing does while the engine is off. Each row is a toggle whose state is that checkmark, and either of its turns is the choice: a click on the checked row goes through the same choice as any other row.

**Choosing an entry:**

| Engine state | What the choice does |
|---|---|
| starting, stopping | nothing: the menu is disabled |
| running, ZGate's child | records the choice, restarts onto the chosen profile |
| running, external | records the choice only |
| crashed, off | records the choice, starts the chosen profile |

"Records" is the Active picker's own step: `activeProfileID` changes and the settings are saved. "Restarts" is §4.4 applied to the new profile, and "starts" is the tab's own Start. The menu and the tab's picker share the recording and the restart, so the two never differ there; only the menu starts an engine that is off.

**The label** is the chip's text as it is today, with the profile's name during a load (`splash · starting · Muse Glimmer 1.5 30B`).

**Below the entries**, two lines that open Settings: `Manage models…`, and — only while the Clients setup has the `local` id on — `Claude Code's window for local is set in Settings → Clients`.

A pure type beside `SplashLifecycleChip`, `LocalModelMenu`, holds the derivations (entries, the checkmark, the action for a state, the disabled reasons), so the view stays thin.

### 4.6 The window guard

Before a choice is applied that shrinks the window — the loaded model's length is known and larger than the chosen model's — ZGate asks one question: "<Chosen> holds <W> tokens; <loaded> holds <L>. A session above <W> tokens fails on local until it is compacted or you switch back." When the traffic ring holds a request served by the engine, it adds: "Your largest recent local request was <N> tokens."

Buttons: **Switch anyway** and **Cancel**. A model whose length is unknown (a custom profile with the engine off) raises no question. A choice that keeps or grows the window raises none.

### 4.7 The swap window

A swap stops the old engine and loads the new one, a minute or more for the models in the catalog. During it (§2):

- A `local` request walks to its backup. In the owner's config that is relay `GLM-5.3-Flash`: the turn is answered on the metered relay at the session's full size, by another model, with no sign.
- Once the engine answers, it is first again. Nothing has to be reset.
- If a load fails, nothing is loaded. The chip shows the failure and the menu stays available. ZGate does not reload the previous model by itself.

This release makes a swap one click, so the first point is decided here: **while a swap that ZGate started is in progress, the request is not forwarded — to the engine no more than to the backups — and fails with the existing `502` `Local target unreachable`.** The new engine listens before its model is up and holds what it takes, so a forward would wait and be answered by whichever model is up when it is let through. Claude Code retries and succeeds once the engine is up; the user sees an error if the load outlasts the retries. No relay tokens are spent and no other model answers under `local`. A crash or a stop keeps today's behaviour: the backup serves.

`LocalTarget.executeWithFallback` (`ModelProxy/Proxy/LocalTarget.swift:157-203`) takes one more argument, `swapInProgress: @Sendable () -> Bool`, which the forwarder fills from the manager (`ModelProxy/Proxy/ProxyForwarder.swift:1364`). The manager holds the flag from the moment a deliberate restart stops a running child until the state leaves `.starting`.

§9, question 1 holds this for the owner's word.

### 4.8 What the user sees

1. The session runs on `local` with Qwen 4. The popover's chip reads `splash · Qwen 4 35B-A3B (UD-Q8_K_XL)`.
2. The owner clicks the chip. The menu lists the models on disk; Qwen 4 has the menu item's checkmark; a model that is not downloaded is greyed, its reason at the end of its title.
3. He chooses Muse Glimmer. The chip reads `splash · starting · Muse Glimmer 1.5 30B` while it loads. A request in that time gets an error and is retried.
4. The chip reads `splash · Muse Glimmer 1.5 30B`. The next request names `local` and is served by Muse. The rule keeps saying `local`, and Claude Code's settings file is not rewritten.
5. He chooses Qwen 3.8 instead. The window question appears; he confirms. The menu's last line reminds him that Settings → Clients writes the new window.

## 5. Boundary Conditions

| Case | Behaviour |
|---|---|
| No profile saved, an external engine up | The marker is sent as written; the engine answers `404`. With profiles saved and none selected, the first profile's model is sent. The menu lists no model until one is added in Settings → Splash |
| A row that points at another id on the engine vendor | sent as written; `404` when that model is not loaded. For the `local` rule the Clients section says it is stale and offers to fix it |
| A row on another loopback vendor (not named splash) | untouched by the migration and by the substitution |
| A marker row with a backup vendor and no backup model | the backup would receive `local`; the Clients section's sync writes the backup model, as today |
| An external engine that runs another model than the active profile | ZGate assumes the active profile (§2); requests get `404` until the two match. Not changed here |
| A choice while Settings → Splash shows unsaved edits | the picker in the tab shows the recorded value; the other unsaved fields are kept |
| The engine fails to load the chosen model | the chip shows the failure; the menu stays available; nothing is reloaded by itself |
| Custom profile, engine off | no window is known: no question on a shrink; the writer's default (1,000,000) applies until the engine lists the model |
| Two profiles of one model | one entry, standing for the first profile |
| A model name that no row knows, typed in Claude Code | unchanged: the catch-all rule answers. The roadmap item "a model name that falls through should be visible" stays open |

## 6. Tests

One suite per behaviour, each filtered as `ZGateTests/<Suite>`.

| Suite | Proves |
|---|---|
| `LoadedModelResolutionTests` (new) | the marker becomes the loaded model on an exact row, on a class row and on a disabled row; a backup is untouched; no active profile leaves the marker; a pinned id is untouched; another loopback vendor is untouched; through `RequestRouter.resolve` and `LocalTarget.wireBody` the body names the loaded model |
| `ConfigMigrationTests` (extended) | migration 14 rewrites `local/…` on engine rows, enabled or not; leaves other rows; is idempotent |
| `ClaudeSetupMigrationTests` (extended) | `sync` writes `local`; `isStale` for a pinned rule and for a synced one |
| `SplashTabModelTests` (extended) | a running own child restarts onto the new profile with `keepRunning` off; an external instance is left alone; with the engine off the choice is recorded only |
| `LocalModelMenuTests` (new) | entries deduplicated by model; enabled and disabled with reasons; the checkmark per state; the action per state; the window question and its token line |
| `LocalTargetTests` (extended) | backups are skipped while a swap is in progress and used when it is not |
| `ClaudeSetupRecommendationTests` (extended) | the `local` window follows the resolved route while the engine lists the model, and the active preset when it does not |

The live check, on the owner's word for the GPU: the walkthrough of §4.8 on the installed build, and a probe of `local` through the proxy that prints the loaded model's id after each switch.

## 7. Non-Goals

- The `/zmodel` mod, the loopback control endpoint and short names to type (`muse`, `q4`): release 2.
- One wire name per model with a swap on demand; a second engine; holding requests during a swap; a blue-green swap.
- Passing `--served-model-name local` to the engine. It would make an engine ZGate starts answer to `local` whatever it loads, but its behaviour is read from a help text and not run, and it would not reach an engine ZGate did not start. The substitution of §4.2 rests on behaviour that was probed.
- The auto-mode judge and its status line: Plan 2. The comparison of Qwen 4 and Muse as judges is a measurement of its own.
- Track B's library management (delete, clean up, hide) and the popover banner for a differing Claude Code file (roadmap).

## 8. Documentation to Touch

- New: `docs/05-features/2026-12-26-local-model-binding.md`.
- `README.md`: the "Claude Code tier aliases" section gains the meaning of `local` in a rule; `CHANGELOG.md` under the release.
- `docs/specs/2026-11-23-claude-settings-configurator-design.md`: the `local` rule's contract.
- `docs/specs/2026-11-16-splash-lifecycle-design.md` §4: a running own child follows the selection.
- `docs/00-AI-CONTEXT.md`: the pointer to the feature page.

## 9. Open Questions for Review

1. **During a swap: fail, or let the backup serve?** §4.7 makes the request fail while a swap ZGate started is in progress. Today the backup serves: a turn on the metered relay at full size, by another model, with no sign. The default is to fail. Say so if you prefer the backup.
2. **Choosing a model while the engine is off starts it**, even with "keep running" off. The default is to start: the click says "use this model now".
3. **Migration 14 turns a hand-written `local/…` id on every engine row into `local`**, the disabled levers included, at each load. The default is to convert: a written id cannot be served while another model is loaded.

## Change History

- 2026-12-26 — first draft.
- 2026-12-27 — approved by the owner, as written and with the three §9 defaults kept: a request fails during a swap ZGate started; choosing a model while the engine is off starts it; migration 14 converts hand-written `local/…` ids on engine rows.
