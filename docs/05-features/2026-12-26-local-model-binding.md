# The Loaded Local Model and the Popover Switcher

Spec: `docs/specs/2026-12-26-local-model-binding-design.md` (approved 2026-12-27). Plan: `docs/06-plans/2026-12-27-local-model-binding-plan.md`.

## Behaviour

| Where | What it does |
|---|---|
| A rule that points at the local engine | A target model of `local` means **the model loaded in the engine**. Any row may carry it: the `local` rule, a class rule, a disabled lever. Any other text is sent as written. |
| Routing tables | `AppConfig.resolvingLoadedModel` substitutes the active profile's model when `RoutingSnapshot` is built: at start, on reload, and for the Clients section. Backups are never touched. With profiles saved and none selected, the first profile stands in — the one the engine starts on. With no profile at all the marker stays and the engine answers 404. |
| Migration 14 | At each load, a `local/…` target model on an engine row becomes `local`, enabled rows and disabled ones alike. A row written by hand reverts at the next launch. |
| The `local` rule | `ClaudeSetupLocalRule.sync` writes the marker. The Clients section shows `local → the loaded model (<id>) @ <vendor>` only for a rule that carries the marker; a rule with a written id is stated as written. It calls a rule stale when it carries another id or sits on another vendor, and names the cause by vendor first: another vendor, or a written id on the engine's. Its repair button is disabled while no profile names a model, since there is then nothing to point the rule at. |
| A saved selection | A profile save that moves the engine's model is a selection: an added profile becomes the active one, or the edited active profile changes its model. An engine ZGate started then restarts onto that profile, with "keep running" on or off — unless it cannot start (the row "A choice that cannot start"); an external instance is never signalled. A profile save that does not move it (a rename, a flag other than the active profile's model, any non-active profile) restarts nothing, with "keep running" on as well. Any other save (the toggle, a port edit, a deleted profile the engine does not serve) reloads nothing with "keep running" off, as before. Deleting the profile an own child serves is a selection too: the record falls to the first profile left and the engine restarts onto it, whatever the toggle; onto another profile of the same model nothing reloads, since the engine serves it already; with no profile left the engine stops. A save during a load does not strand the engine on `starting`: the manager stands its readiness watch down when "keep running" turns off, not on every save that carries it off. |
| Choosing a model | `SplashTabModel.select` is the one way: the tab's picker records and restarts; the popover's menu also starts an engine that is off or crashed. Choosing the model an own child serves, or is still loading — the profile the engine names, or any other profile of that model, as the menu's one entry stands for both — does nothing: no save, no reload. When the record names another model than the one served, choosing the record's profile restarts the engine onto it. |
| A choice that cannot start | While an engine ZGate started is running or loading — or a start is in flight over its child — the record never moves onto a profile that cannot start, with one exception. The popover's menu disables the entry with its reason, and the tab's picker saves nothing and says why under it. A profile added from the catalog is then added without becoming active; with the engine off, crashed or external it becomes active as before. Once its files are there, choosing it switches. The exception: an edit of the active profile's own model onto files that are missing still records, without a restart. |
| A start in flight | The engine manager holds a start that waits for a pending Splash update to apply. A later request — a choice, a moving save, Start, Restart, the crash relaunch — supersedes it: it replaces the profile that start will launch, and exactly one replacement is launched. The start stays in flight through the stop grace that precedes its launch, so a request that arrives there joins it instead of launching a second engine; with "keep running" off a choice made there is what the engine ends on. Stop and quit void it: a start parked in the update gate then launches nothing. The exit that its stop causes is no crash: the state stays `stopping` until the launch, and with "keep running" on no relaunch is counted or scheduled. |
| The popover's menu | The Splash chip is a menu: one item per model, keyed by model, so two profiles of one model give one entry (the first profile stands for it), disabled with its reason (`not downloaded`, or the advisor's); a checkmark on the model the engine is loading or running; `Manage models…`; and — while the `local` id is on — a line about the window in Settings → Clients. The menu is disabled while the engine starts or stops, and while a start is in flight. |
| The window question | Before a switch that shrinks a known window: "<Chosen> holds <W> tokens; <loaded> holds <L>. A session above <W> tokens fails on local until it is compacted or you switch back." plus the largest recent local request when the traffic ring holds one — a custom profile's requests count too. Buttons: Switch anyway, Cancel. |
| A swap | During any reload of an engine ZGate started — a start that displaces an own child: a switch to another model, or a restart that keeps it (the Restart button, a save that restarts with "keep running" on) — until the state leaves `starting`, a local request fails with `502 Local target unreachable` (`the local model is switching`): the rule's backups are skipped, an engine class rule stays eligible, and the failures do not count toward the ten-failure flip to the backup. A crash or a stop keeps the backup serving. |

The table states three of the spec's ten boundary cases; the other seven are in its §5, Boundary Conditions.

## Key code

- `ModelProxy/Models/AppConfig.swift`: `loadedModelMarker`, `resolvingLoadedModel(in:vendors:loadedModel:)`.
- `ModelProxy/Proxy/RoutingSnapshot.swift`: reads the resolved mappings. The snapshot is built at start and on reload (`ProxyServer`) and for the Clients section (`ClaudeSetupModel`).
- `ModelProxy/Models/SplashSettings.swift`: `activeProfile` — the selected profile, else the first.
- `ModelProxy/Services/ConfigStore.swift`: migration 14. `ModelProxy/Services/ClaudeSetupModel.swift`: `ClaudeSetupLocalRule` (`activeModel`, `isStale`, `sync`).
- `ModelProxy/Views/SplashTabView.swift`: `SplashTabModel.select`, `servedByOwnChild`, `deleteAndApply`, `saveProfile`, `shouldRestart`, `standardPersist`, `startBlocker`.
- `ModelProxy/Services/SplashManager.swift`: `isSwapping`, the swap flag — raised by a start that displaces an own child, dropped at eight sites — when the new model is up, when it dies loading, when the launch fails or the readiness watch kills it, when a file it needs is missing, at a deliberate stop or a quit, and when a stop or a quit voids the start before it launches.
- `ModelProxy/Proxy/LocalTarget.swift`, `ProxyForwarder.swift`, `RouterExtensions.swift`: the swap window.
- `ModelProxy/Views/StatusPopoverModels.swift`: `LocalModelMenu` (`entries`, `checkedModelKey`, `windowShrinkMessage`). `ModelProxy/Views/StatusPopover.swift`: the menu.

## Tests

`LoadedModelResolutionTests`, `LocalModelMenuTests` (new); `ConfigMigrationTests`, `ClaudeSetupMigrationTests`, `ClaudeSetupRecommendationTests`, `SplashTabModelTests`, `SplashManagerTests`, `LocalTargetTests`, `MenuBarUITests` (extended). Filter each as `ZGateTests/<Suite>`.

## Change History

- 2026-12-27 — first version, with the implementation.
- 2026-12-27 — fix wave after the final review: a choice is keyed on the model served, a start in flight spans its stop and is voided by Stop and quit, deleting the served profile moves the record and the engine, a download's rows follow the download.
