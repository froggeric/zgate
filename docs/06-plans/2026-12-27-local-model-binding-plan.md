# The Loaded Local Model and the Popover Switcher — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers-extended-cc:subagent-driven-development (recommended) or superpowers-extended-cc:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `local` in a rule mean the model loaded in the local engine on every row that points at it, make a running engine follow the selection, turn the popover's Splash chip into a menu of models with a window question, and fail local requests during a swap instead of answering them on the relay.

**Architecture:** The routing snapshot substitutes the active profile's model when its tables are built (`AppConfig.resolvingLoadedModel`), so every reader gets the resolved routes with no change of signature. Migration 14 and `ClaudeSetupLocalRule` write the marker `local` instead of an id. `SplashTabModel.select` is the one way a model is chosen, shared by the tab's picker and the popover's menu. `SplashManager` holds a thread-safe swap flag; the local ladder and the rule table read it. A pure type, `LocalModelMenu`, derives everything the popover renders.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (`@Suite`, `@Test`, `#expect`, `#require`), SwiftNIO.

**Spec:** `docs/specs/2026-12-26-local-model-binding-design.md` (approved by the owner on 2026-12-27, with the three §9 defaults kept). Every line number below was opened in the working tree at commit `7e219a3`; where a task edits lines an earlier task moved, the task says so and gives verbatim old and new text instead. A line number is a hint, never the locator: an earlier step of the same task moves lines too, so find each site by the quoted text or the named symbol.

## Global Constraints

- **Tests** are Swift Testing. Sources live in `ModelProxyTests/` but compile into the **ZGateTests** target: filter with `ZGateTests/<Suite>`, never `ModelProxyTests/<Suite>` (that filter matches nothing and passes vacuously). Every verify command is `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/<Suite> 2>&1 | tail -15`, and the expected output ends with `** TEST SUCCEEDED **`. The project uses file-system-synchronized groups, so a new `.swift` file under `ModelProxy/` or `ModelProxyTests/` needs no project entry.
- **A whole-target run is flaky** (four tests fail intermittently in parallel runs). A red suite is a regression only when it is red run alone.
- **The marker is one constant:** `AppConfig.loadedModelMarker` (`"local"`). No task writes the literal `"local"` as a target model, in code or in a test.
- **The snapshot names the loaded model when it is built.** Every path that changes the active profile's model must rebuild the proxy's routing (`ProxyServer.updateRouting`, through `ConfigStore.saveAndReload(proxyServer:)`). One place does it: `SplashTabModel.standardPersist`.
- **Never signal an external engine.** `SplashManager.child == nil` means the instance is not ZGate's: no restart, no stop.
- **The proxy layer stays pure NIO:** the swap flag crosses to it as `@Sendable () -> Bool`, never as a reference to SwiftUI state.
- **No request or response body is stored or logged.** No listener on a non-localhost interface.
- **Read the exact lines before any Edit; `old_string` must match verbatim** (em dashes in comments are U+2014).
- **Scope of this plan's writes:** only the files named in each task. `CHANGELOG.md` is left to the release. Never touch `~/Library/Application Support/ZGate`, `~/.claude/settings.json`. Never print `$ANTHROPIC_AUTH_TOKEN` or any environment variable.
- **No engine start, no GPU use** in any task. Task 9's live check runs only on the owner's word.
- **Commit steps:** each task ends with one. The owner named the branch at handoff on 2026-12-27: **straight to `main`, no new branch** — the plan and its task file are committed first, then each task's commit lands on `main` as the task passes its tests and review. An executor told not to commit skips the step and records the task as done-without-commit. Never push.
- **Task map against the spec:** §4.1–4.2 → Task 1; §4.3 migration and rule helpers → Task 2; §4.3 Clients section and §6's recommendation test → Task 3; §4.4 and §4.5 "records" → Task 4; §4.7 → Task 5; §4.5 derivations and §4.6 texts → Task 6; §4.5 view and the label during a load → Task 7; §8 → Task 8; §6 → Task 9, which runs last.

**User decisions (already made):**
- D1: one engine, no dedicated judge; the auto-mode review judges with whatever local model is loaded (Plan 2).
- D2: no `zg` command-line helper.
- D3: two local models at once are not designed now.
- D4: release 1 is the binding and the popover menu; a `/zmodel` mod on a loopback control endpoint is release 2.
- §9, settled on 2026-12-27: a request fails during a swap ZGate started; choosing a model while the engine is off starts it; migration 14 converts hand-written `local/…` ids on engine rows.
- "straight to main, no new branch" was said for the spec, and said again for the code at the execution handoff on 2026-12-27: the plan and its task file are committed first, each task's commit lands on `main`, nothing is pushed. He kept the five readings below as recorded, and chose subagent-driven execution in the authoring session.

**Readings of the spec this plan applies (recorded so a reviewer can object):**
- §4.4 "An external instance is left alone" is read as unconditional: with "keep running" on and an external instance running, a saved selection is recorded and nothing is started. Today that case calls `manager.restart`, which spawns a child on a port the external engine holds. The menu's table in §4.5 says "running, external: records the choice only" with no mention of the toggle, and the tab's picker and the menu must not differ.
- §4.7 is read for every row that points at the engine, not the exact row alone. A class row (the owner's `auto`) is dropped by the health seam once the last successful probe is 60 s old, and its requests would then go to the relay rule behind it. While a swap runs, such a row stays eligible and its request fails in the local ladder like the exact row's.
- §4.7 "the request fails" is read as: a swap's failures do not count toward the ten-failure flip to the backup. Ten retries during one long load would otherwise leave the route on the relay once the engine is back.
- Choosing the model an own child already runs restarts nothing.
- The seed (`AppConfig.makeZGateDefaultRouting`) keeps `local/qwen3.8-27b` on its two lever rows, like the rows migration 7 inserts; migration 14 rewrites them at the first load, as it does for every existing config.

## Review Focus

1. **Ten or more requests during one long swap** → the backup never answers, and `local` still begins with the engine once it is up; no flip to the relay. → Task 5, `forwardLocalSwapFailuresNeitherServeTheBackupNorFlipTheRoute`.
2. **A class row that points at the engine (`auto`), a swap longer than the 60 s health staleness** → the request fails with 502 like the exact row; the relay rule behind it never answers. → Task 5, `aClassRowToTheEngineStaysEligibleWhileASwapRuns`.
3. **A switch that changes the loaded model** → the proxy's routing is rebuilt, or the snapshot keeps naming the previous model and the engine answers 404. → Task 4, `routingIsRebuiltWhenTheLoadedModelChanges`, and the one persist step.
4. **A choice recorded from the popover while Settings → Splash holds unsaved edits** → the tab's picker shows the recorded model and the other unsaved fields are kept. → Task 4, `aChoiceRecordedElsewhereMovesOnlyTheActiveProfile`.
5. **Choosing the model an own child already runs** → nothing restarts and nothing is saved. → Task 4, `choosingTheModelAnOwnChildRunsRestartsNothing`.
6. **The engine reports a smaller window than the preset** (a context the engine clamps) → the window question compares what the engine reports. → Task 6, `theLoadedWindowPrefersWhatTheEngineReports`.

---

### Task 1: The loaded model is substituted when the routing table is built

**Goal:** Add the marker and `AppConfig.resolvingLoadedModel`, and make `RoutingSnapshot.init` read the resolved mappings.

**Files:**
- Modify: `ModelProxy/Models/AppConfig.swift:460-462`
- Modify: `ModelProxy/Proxy/RoutingSnapshot.swift:143-146, 207-208`
- Test: `ModelProxyTests/LoadedModelResolutionTests.swift` (new)

**Acceptance Criteria:**
- [ ] A target model of `local` on a row whose target vendor is the splash vendor becomes the active profile's model: on an exact row, a class row and a disabled row.
- [ ] Backup targets, a pinned id, a row on another loopback vendor, and the marker with no active profile are untouched.
- [ ] Through `RequestRouter.resolve` and `LocalTarget.wireBody`, a request for `local` names the loaded model on the wire.

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/LoadedModelResolutionTests 2>&1 | tail -15` → the four tests of the new suite pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** Create `ModelProxyTests/LoadedModelResolutionTests.swift`:

```swift
import Foundation
import NIOCore
import Testing
@testable import ZGate

/// Spec 2026-12-26 §4.1-4.2: `local` in a rule's target model means the model
/// loaded in the local engine; the routing tables carry the loaded model.
@MainActor
@Suite struct LoadedModelResolutionTests {

    private let loaded = "local/muse-glimmer-1.5-30b"

    private func fixture(
        mappings: [ModelMapping]
    ) -> (config: AppConfig, relay: Vendor, splash: Vendor, client: ClientConfig) {
        let relay = Vendor(name: "relay", baseURL: "https://relay.example", apiKey: "k", vendorKind: .relay)
        let splash = Vendor(
            name: "splash (local)", baseURL: "http://127.0.0.1:8123", apiKey: "", replayPolicy: .portableOnly)
        let client = ClientConfig(
            clientName: "Claude Code", port: 0,
            defaultUpstream: "https://api.anthropic.com", unmappedPolicy: .passthrough)
        let config = AppConfig(vendors: [relay, splash], clients: [client], modelMappings: mappings)
        return (config, relay, splash, client)
    }

    private func loadMuse(into config: AppConfig) {
        let profile = SplashProfile(name: "Muse Glimmer 1.5 30B", model: loaded)
        config.splash = SplashSettings(keepRunning: false, activeProfileID: profile.id, profiles: [profile])
    }

    @Test func theMarkerBecomesTheLoadedModelOnEveryKindOfEngineRow() throws {
        let (config, relay, splash, client) = fixture(mappings: [
            ModelMapping(
                sourceModel: "local", targetModel: AppConfig.loadedModelMarker, targetVendorID: splash.id,
                backupTargetModel: "GLM-5.3-Flash", backupTargetVendorID: relay.id),
            ModelMapping(
                sourceModel: "auto", targetModel: AppConfig.loadedModelMarker,
                targetVendorID: splash.id, matchClass: .auto),
            ModelMapping(
                sourceModel: "haiku (local qwen)", targetModel: AppConfig.loadedModelMarker,
                targetVendorID: splash.id, isEnabled: false, matchClass: .haiku),
        ])
        loadMuse(into: config)
        let snapshot = RoutingSnapshot(from: config, for: client)
        // The exact row; the backup is not touched.
        let targets = try #require(snapshot.targets(for: "local"))
        #expect(targets.map(\.targetModel) == [loaded, "GLM-5.3-Flash"])
        // The class row: `default` is a name of class `auto`.
        #expect(snapshot.targets(for: "default")?.first?.targetModel == loaded)
        // The disabled row routes nothing, and is resolved like the others.
        let resolved = AppConfig.resolvingLoadedModel(
            in: config.modelMappings, vendors: config.vendors, loadedModel: loaded)
        #expect(resolved.first { !$0.isEnabled }?.targetModel == loaded)
        // The config itself is not modified.
        #expect(config.modelMappings.allSatisfy { $0.targetModel == AppConfig.loadedModelMarker })
    }

    @Test func withoutAnActiveProfileTheMarkerStays() throws {
        let (config, _, splash, client) = fixture(mappings: [
            ModelMapping(sourceModel: "local", targetModel: AppConfig.loadedModelMarker, targetVendorID: splash.id),
        ])
        let snapshot = RoutingSnapshot(from: config, for: client)
        #expect(snapshot.targets(for: "local")?.first?.targetModel == AppConfig.loadedModelMarker)
    }

    @Test func aPinnedIdAndAnotherLoopbackVendorAreUntouched() throws {
        let (config, _, splash, client) = fixture(mappings: [
            ModelMapping(sourceModel: "pinned", targetModel: "local/another-model", targetVendorID: splash.id),
        ])
        let other = Vendor(name: "ollama", baseURL: "http://127.0.0.1:11434", apiKey: "")
        config.vendors.append(other)
        config.modelMappings.append(ModelMapping(
            sourceModel: "other", targetModel: AppConfig.loadedModelMarker, targetVendorID: other.id))
        loadMuse(into: config)
        let snapshot = RoutingSnapshot(from: config, for: client)
        #expect(snapshot.targets(for: "pinned")?.first?.targetModel == "local/another-model")
        #expect(snapshot.targets(for: "other")?.first?.targetModel == AppConfig.loadedModelMarker)
    }

    @Test func throughTheRouterAndTheWireBodyTheRequestNamesTheLoadedModel() async throws {
        let (config, relay, splash, client) = fixture(mappings: [
            ModelMapping(
                sourceModel: "local", targetModel: AppConfig.loadedModelMarker, targetVendorID: splash.id,
                backupTargetModel: "GLM-5.3-Flash", backupTargetVendorID: relay.id),
        ])
        loadMuse(into: config)
        let router = RequestRouter(snapshot: RoutingSnapshot(from: config, for: client))
        let resolved = try await router.resolve(
            bodyBytes: ByteBuffer(string: #"{"model":"local","max_tokens":8}"#), originalAPIKey: "probe")
        guard case .routed(let target) = resolved.result else {
            return Issue.record("not routed: \(resolved.result)")
        }
        #expect(target.targetModel == loaded)
        let sent = try #require(JSONSerialization.jsonObject(with: LocalTarget.wireBody(
            bodyData: Data(#"{"model":"local","max_tokens":8}"#.utf8), target: target)) as? [String: Any])
        #expect(sent["model"] as? String == loaded)
    }
}
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: the build fails (`AppConfig.loadedModelMarker` and `resolvingLoadedModel` do not exist).

- [ ] **Step 3: Add the marker and the resolver.** In `ModelProxy/Models/AppConfig.swift`, after the closing brace of `isSplashVendor(name:baseURL:)` (line 462), insert:

```swift

    /// The model `local`, written in a rule's target model on a row that
    /// points at the local engine, means the model loaded in it
    /// (spec 2026-12-26 §4.1).
    static let loadedModelMarker = "local"

    /// The mappings with the marker resolved: on every row whose target
    /// vendor is the splash vendor, a target model of `local` becomes
    /// `loadedModel`. The router reads this copy when it builds its tables,
    /// so a row stops carrying an id that goes stale at the next switch.
    /// Backup targets are not touched; nil or empty `loadedModel` leaves
    /// the marker in place.
    static func resolvingLoadedModel(
        in mappings: [ModelMapping], vendors: [Vendor], loadedModel: String?
    ) -> [ModelMapping] {
        guard let loadedModel, !loadedModel.isEmpty else { return mappings }
        let engineIDs = Set(vendors.filter { isSplashVendor($0) }.map(\.id))
        return mappings.map { mapping in
            var out = mapping
            if engineIDs.contains(out.targetVendorID), out.targetModel == loadedModelMarker {
                out.targetModel = loadedModel
            }
            return out
        }
    }
```

- [ ] **Step 4: Read the resolved mappings in the snapshot.** In `ModelProxy/Proxy/RoutingSnapshot.swift` replace lines 144-146:

```swift
        let vendors = syncedVendors ?? config.vendors
        var mappings: [String: [RouteTarget]] = [:]
        for mapping in config.modelMappings {
```

  with:

```swift
        let vendors = syncedVendors ?? config.vendors
        // The loaded local model is substituted here, once, for every reader
        // (spec 2026-12-26 §4.2): the proxy at start and on reload, and the
        // Clients section.
        let resolvedMappings = AppConfig.resolvingLoadedModel(
            in: config.modelMappings, vendors: vendors,
            loadedModel: config.splash?.activeProfile?.model)
        var mappings: [String: [RouteTarget]] = [:]
        for mapping in resolvedMappings {
```

  and replace line 208 (`            from: config.modelMappings, vendors: vendors, clientID: clientConfig.id)`) with:

```swift
            from: resolvedMappings, vendors: vendors, clientID: clientConfig.id)
```

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: `theMarkerBecomesTheLoadedModelOnEveryKindOfEngineRow`, `withoutAnActiveProfileTheMarkerStays`, `aPinnedIdAndAnotherLoopbackVendorAreUntouched`, `throughTheRouterAndTheWireBodyTheRequestNamesTheLoadedModel` pass.

- [ ] **Step 6: Commit.**

```bash
git add ModelProxy/Models/AppConfig.swift ModelProxy/Proxy/RoutingSnapshot.swift ModelProxyTests/LoadedModelResolutionTests.swift
git commit -m "feat(routing): local on an engine row means the loaded model"
```

```json:metadata
{"files": ["ModelProxy/Models/AppConfig.swift", "ModelProxy/Proxy/RoutingSnapshot.swift", "ModelProxyTests/LoadedModelResolutionTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/LoadedModelResolutionTests 2>&1 | tail -15", "acceptanceCriteria": ["marker resolved on exact, class and disabled engine rows", "backups, pinned ids, other loopback vendors and no-profile case untouched", "router resolve and wireBody name the loaded model"], "modelTier": "standard"}
```

---

### Task 2: Migration 14 and the `local` rule helpers

**Goal:** Rewrite hand-written `local/…` ids on engine rows to the marker at each load, and make `ClaudeSetupLocalRule` write and judge the marker.

**Files:**
- Modify: `ModelProxy/Services/ConfigStore.swift:346-347`
- Modify: `ModelProxy/Services/ClaudeSetupModel.swift:149-150, 166-170, 172-208`
- Test: `ModelProxyTests/ConfigMigrationTests.swift:408-456` (two tests updated, three added)
- Test: `ModelProxyTests/ClaudeSetupMigrationTests.swift:21, 47-57, 79-91, 104-114`
- Depends on: Task 1 (`AppConfig.loadedModelMarker`).

**Acceptance Criteria:**
- [ ] Migration 14 rewrites `local/…` to the marker on every engine row, enabled or disabled, at each load; it is idempotent; other vendors, backups and a row on another loopback vendor keep their text.
- [ ] `sync` writes the marker; `isStale` is true for a rule that carries another id or sits on another vendor, and false for a synced rule.
- [ ] The route, not the row, follows the active profile.

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/ConfigMigrationTests -only-testing:ZGateTests/ClaudeSetupMigrationTests 2>&1 | tail -15` → both suites pass, including `migration14NamesEveryEngineRowLocal`, `migration14LeavesAnotherLoopbackVendorAlone`, `migration14IsIdempotentAndRevertsAHandWrittenId`, `aChangedProfileMovesTheRouteAndLeavesTheRuleAlone`, `aPinnedRuleIsStaleUntilSynced`, `aRuleOnAnotherVendorIsStale`; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.**

  In `ModelProxyTests/ConfigMigrationTests.swift` replace lines 415-417 with:

```swift
        // Migration 14 then names each lever `local` (spec 2026-12-26 §4.3).
        func qwenRows(_ c: AppConfig) -> [ModelMapping] {
            c.modelMappings.filter { $0.targetModel == AppConfig.loadedModelMarker && $0.matchClass != nil }
        }
```

  In the same test replace line 426 with:

```swift
        if let i = enabled.modelMappings.firstIndex(where: { $0.targetModel == AppConfig.loadedModelMarker && $0.matchClass == .sonnet }) {
```

  Replace lines 453-455 (`migration5IgnoresDisabledQwenRows`) with:

```swift
        // Migration 5 left the row alone (still disabled, still on the
        // engine, no backup); migration 14 then names it `local`
        // (spec 2026-12-26 §4.3).
        let disabledQwen = migrated.modelMappings.filter { $0.sourceModel == "haiku (local qwen)" && !$0.isEnabled }
        #expect(disabledQwen.count == 1)
        #expect(disabledQwen.first?.targetModel == AppConfig.loadedModelMarker)
        #expect(disabledQwen.first?.targetVendorID == splashID)
        #expect(disabledQwen.first?.backupTargetVendorID == nil)
```

  Insert immediately before the line `    // MARK: - Migration 8 (splash storage lift, 2026-11-19)`:

```swift
    // MARK: - Migration 14 (the loaded local model, 2026-12-27)

    /// Spec 2026-12-26 §4.3: a rule that points at the local engine says
    /// `local`, enabled or disabled; the router substitutes the loaded model.
    @Test func migration14NamesEveryEngineRowLocal() throws {
        var config = configWithSplashVendor(baseURL: "http://127.0.0.1:8123")
        let splashID = try #require(config.vendors.first { AppConfig.isSplashVendor($0) }?.id)
        let relayID = try #require(config.vendors.first { $0.vendorKind == .relay }?.id)
        config.modelMappings.insert(ModelMapping(
            sourceModel: "auto", targetModel: "local/muse-glimmer-1.5-30b", targetVendorID: splashID,
            backupTargetModel: "GLM-5.3-Flash", backupTargetVendorID: relayID, matchClass: .auto), at: 0)
        let migrated = ConfigStore.applyMigrations(config)
        let engineRows = migrated.modelMappings.filter { $0.targetVendorID == splashID }
        #expect(engineRows.contains { $0.matchClass == .auto && $0.isEnabled })   // the enabled class row
        #expect(engineRows.contains { !$0.isEnabled })                           // the disabled levers
        #expect(engineRows.allSatisfy { $0.targetModel == AppConfig.loadedModelMarker })
        #expect(engineRows.allSatisfy { $0.backupTargetModel == "GLM-5.3-Flash" }) // backups keep their text
        let others = migrated.modelMappings.filter { $0.targetVendorID != splashID }
        #expect(!others.isEmpty)
        #expect(others.allSatisfy { $0.targetModel != AppConfig.loadedModelMarker })
    }

    @Test func migration14LeavesAnotherLoopbackVendorAlone() throws {
        var config = configWithSplashVendor(baseURL: "http://127.0.0.1:8123")
        let other = Vendor(name: "lmstudio", baseURL: "http://127.0.0.1:1234", apiKey: "")
        config.vendors.append(other)
        config.modelMappings.insert(ModelMapping(
            sourceModel: "pinned", targetModel: "local/qwen3.8-27b", targetVendorID: other.id), at: 0)
        let migrated = ConfigStore.applyMigrations(config)
        let row = try #require(migrated.modelMappings.first { $0.sourceModel == "pinned" })
        #expect(row.targetModel == "local/qwen3.8-27b")
    }

    @Test func migration14IsIdempotentAndRevertsAHandWrittenId() throws {
        let once = ConfigStore.applyMigrations(configWithSplashVendor(baseURL: "http://127.0.0.1:8123"))
        let twice = ConfigStore.applyMigrations(once)
        #expect(twice.modelMappings.map(\.targetModel) == once.modelMappings.map(\.targetModel))
        // A row written by hand between two launches reverts at the next one.
        let splashID = try #require(twice.vendors.first { AppConfig.isSplashVendor($0) }?.id)
        let index = try #require(twice.modelMappings.firstIndex { $0.targetVendorID == splashID })
        twice.modelMappings[index].targetModel = "local/qwen3.8-27b-q8"
        #expect(ConfigStore.applyMigrations(twice).modelMappings[index].targetModel == AppConfig.loadedModelMarker)
    }

```

  In `ModelProxyTests/ClaudeSetupMigrationTests.swift` make four edits. Line 21 becomes:

```swift
        #expect(rule.targetModel == AppConfig.loadedModelMarker)
```

  In `theLocalRuleFollowsTheActiveProfile` (line 56) replace the `#expect(localRules(config).first?.targetModel == "local/another-model")` line with:

```swift
        // The row keeps the marker; the route carries the id.
        #expect(localRules(config).first?.targetModel == AppConfig.loadedModelMarker)
        let client = try #require(config.clients.first { $0.clientName.lowercased().contains("claude") })
        let snapshot = RoutingSnapshot(from: config, for: client)
        #expect(snapshot.targets(for: ClaudeSetupSettings.localID)?.first?.targetModel == "local/another-model")
```

  Replace the whole `syncFollowsAChangedProfile` test (lines 79-91) with:

```swift
    /// The row never names the model (spec 2026-12-26 §4.3): a changed
    /// profile moves the route, not the rule, and sync has nothing to do.
    @Test func aChangedProfileMovesTheRouteAndLeavesTheRuleAlone() throws {
        let config = ConfigStore.applyMigrations(AppConfig.makeDefault())
        let settings = try #require(config.splash)
        var other = try #require(settings.profiles.first)
        other.id = UUID()
        other.model = "local/another-model"
        config.splash?.profiles.append(other)
        config.splash?.activeProfileID = other.id
        #expect(!ClaudeSetupLocalRule.isStale(in: config))
        #expect(!ClaudeSetupLocalRule.sync(into: config))
        #expect(localRules(config).first?.targetModel == AppConfig.loadedModelMarker)
        let client = try #require(config.clients.first { $0.clientName.lowercased().contains("claude") })
        let snapshot = RoutingSnapshot(from: config, for: client)
        #expect(snapshot.targets(for: ClaudeSetupSettings.localID)?.first?.targetModel == "local/another-model")
    }

    /// A model id written by hand goes stale at the next switch: the section
    /// says so, and sync points the rule at the loaded model again.
    @Test func aPinnedRuleIsStaleUntilSynced() throws {
        let config = ConfigStore.applyMigrations(AppConfig.makeDefault())
        let index = try #require(config.modelMappings.firstIndex { $0.sourceModel == ClaudeSetupSettings.localID })
        config.modelMappings[index].targetModel = "local/qwen3.8-27b-q8"
        #expect(ClaudeSetupLocalRule.isStale(in: config))
        #expect(ClaudeSetupLocalRule.sync(into: config))
        #expect(localRules(config).first?.targetModel == AppConfig.loadedModelMarker)
        #expect(!ClaudeSetupLocalRule.isStale(in: config))
    }

    @Test func aRuleOnAnotherVendorIsStale() throws {
        let config = ConfigStore.applyMigrations(AppConfig.makeDefault())
        let relay = try #require(config.vendors.first { $0.vendorKind == .relay })
        let index = try #require(config.modelMappings.firstIndex { $0.sourceModel == ClaudeSetupSettings.localID })
        config.modelMappings[index].targetVendorID = relay.id
        #expect(ClaudeSetupLocalRule.isStale(in: config))
        #expect(ClaudeSetupLocalRule.sync(into: config))
        #expect(localRules(config).first?.targetVendorID != relay.id)
        #expect(!ClaudeSetupLocalRule.isStale(in: config))
    }
```

  In `aRequestNamedLikeAPlainRowTakesThatRow` replace line 107 with:

```swift
            $0.matchClass == .haiku && $0.targetModel == AppConfig.loadedModelMarker
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: the three `migration14…` tests, `aChangedProfileMovesTheRouteAndLeavesTheRuleAlone` and `aRuleOnAnotherVendorIsStale` fail; `migration13SeedsTheLocalRuleOnce`, `migration7InsertsDisabledQwenRowsOnce`, `migration5IgnoresDisabledQwenRows` and `aPinnedRuleIsStaleUntilSynced` fail on the id they still find (`local/qwen3.8-27b…`).

- [ ] **Step 3: Add migration 14.** In `ModelProxy/Services/ConfigStore.swift` replace the two lines 346-347 (`        }` closing migration 13, then `        return config`) — anchor on `        return config\n    }\n\n    // MARK: - Save` — so that the block below sits after migration 13 and before `return config`:

```swift
        // Migration 14 (spec 2026-12-26 §4.3, 2026-12-27): a rule that points
        // at the local engine used to name its model by id. The engine serves
        // one model and answers 404 to any other name, so a written id breaks
        // at the next switch. At EACH load, value-gated, enabled rows and
        // disabled ones alike: the row now says `local`, and the router
        // substitutes the loaded model (AppConfig.resolvingLoadedModel). A
        // row written by hand reverts at the next launch; a row that points
        // at another loopback vendor keeps its text.
        let engineIDs = Set(config.vendors.filter { AppConfig.isSplashVendor($0) }.map(\.id))
        for i in config.modelMappings.indices
        where engineIDs.contains(config.modelMappings[i].targetVendorID)
            && config.modelMappings[i].targetModel.hasPrefix("local/") {
            config.modelMappings[i].targetModel = AppConfig.loadedModelMarker
        }
```

- [ ] **Step 4: Make the rule helpers write and judge the marker.** In `ModelProxy/Services/ClaudeSetupModel.swift`:

  Replace lines 149-150 (`/// The \`local\` routing rule behind the configurator's local model id:` and the line after it) with:

```swift
/// The `local` routing rule behind the configurator's local model id:
/// `local` → the model loaded in the local engine, relay Flash as the backup.
/// The row carries the marker, never an id (spec 2026-12-26 §4.3): the router
/// substitutes the active profile's model when it builds its tables.
```

  Replace the doc comment and body of `isStale` (lines 166-170) with:

```swift
    /// True when the rule does not say `local` on the engine's vendor: a
    /// model id written by hand, or another vendor. Such a rule breaks at the
    /// next switch, because the engine serves one model.
    static func isStale(in config: AppConfig) -> Bool {
        guard let rule = rule(in: config) else { return false }
        let onEngine = config.vendors.contains {
            $0.id == rule.targetVendorID && AppConfig.isSplashVendor($0)
        }
        return rule.targetModel != AppConfig.loadedModelMarker || !onEngine
    }
```

  Replace the doc comment above `sync` (its three lines, 172-174, above `@discardableResult`) with:

```swift
    /// Points the rule at the loaded model (the marker), creating it with the
    /// other routes (not behind the catch-all) when absent. Returns true when
    /// the config changed; the caller saves it.
```

  In `sync`, replace the three lines that compare or write the model id, so that each names the marker. They have moved down since the edits above: find them by their old text — `guard rule.targetModel != model || rule.targetVendorID != splashVendor.id` (188), `config.modelMappings[index].targetModel = model` (192) and `sourceModel: localID, targetModel: model, targetVendorID: splashVendor.id,` (199):

```swift
            guard rule.targetModel != AppConfig.loadedModelMarker || rule.targetVendorID != splashVendor.id
```

```swift
            config.modelMappings[index].targetModel = AppConfig.loadedModelMarker
```

```swift
        let rule = ModelMapping(
            sourceModel: localID, targetModel: AppConfig.loadedModelMarker, targetVendorID: splashVendor.id,
            backupTargetModel: backup, backupTargetVendorID: relay?.id)
```

  (`guard let model = activeModel(in: config), !model.isEmpty,` stays at the top of `sync`: a config without an active profile still waits for one.)

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: both suites pass in full.

- [ ] **Step 6: Commit.**

```bash
git add ModelProxy/Services/ConfigStore.swift ModelProxy/Services/ClaudeSetupModel.swift ModelProxyTests/ConfigMigrationTests.swift ModelProxyTests/ClaudeSetupMigrationTests.swift
git commit -m "feat(config): migration 14 and the local rule name the loaded model by its marker"
```

```json:metadata
{"files": ["ModelProxy/Services/ConfigStore.swift", "ModelProxy/Services/ClaudeSetupModel.swift", "ModelProxyTests/ConfigMigrationTests.swift", "ModelProxyTests/ClaudeSetupMigrationTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/ConfigMigrationTests -only-testing:ZGateTests/ClaudeSetupMigrationTests 2>&1 | tail -15", "acceptanceCriteria": ["migration 14 rewrites every engine row at each load and is idempotent", "sync writes the marker; isStale covers a written id and another vendor", "the route, not the row, follows the active profile"], "modelTier": "standard"}
```

---

### Task 3: The Clients section and the configurator's context

**Goal:** Show the loaded model behind the rule, name a stale rule as one that points at another id, and pin that the `local` window follows the route.

**Files:**
- Modify: `ModelProxy/Views/ClaudeSetupSection.swift:259, 262-268`
- Test: `ModelProxyTests/ClaudeSetupRecommendationTests.swift` (one test, inserted before line 100)
- Depends on: Tasks 1 and 2.

**Acceptance Criteria:**
- [ ] The rule line reads `local → the loaded model (<id>) @ <vendor>`.
- [ ] The stale text names the cause — a written id, or a vendor that is not the engine's; its button says "Point the rule at the loaded model".
- [ ] `ClaudeSetupModel.Context.from(config:boundPorts:)` names the loaded model for `local`, whichever profile is active, while the row keeps the marker.
- [ ] The recommended `local` window is what the engine reports for the loaded model while it lists it, and the active preset's when it does not (spec §6).

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/ClaudeSetupRecommendationTests 2>&1 | tail -15` → the suite passes, including `theLocalContextFollowsTheLoadedModelNotTheRow`; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the test.** In `ModelProxyTests/ClaudeSetupRecommendationTests.swift` insert immediately before the line `    @Test func theServedWindowStillWinsOverThePreset() throws {`:

```swift
    /// Spec 2026-12-26 §4.2-4.3 and §6: the row says `local`; the route the
    /// configurator reads names the loaded model, so the window follows the
    /// model in the engine — what it reports while it lists the model, the
    /// active preset when it does not — whichever profile is active.
    @Test func theLocalContextFollowsTheLoadedModelNotTheRow() {
        let config = ConfigStore.applyMigrations(AppConfig.makeDefault())
        config.claudeSetup = ClaudeSetupSettings(localIDEnabled: true)
        #expect(ClaudeSetupLocalRule.rule(in: config)?.targetModel == AppConfig.loadedModelMarker)
        #expect(ClaudeSetupModel.Context.from(config: config, boundPorts: [:]).targets["local"]?.model
            == "local/qwen3.8-27b")

        let q4 = SplashProfile(name: "q4", model: "local/qwen4-35b-a3b",
                               preset: SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL"))
        config.splash?.profiles.append(q4)
        config.splash?.activeProfileID = q4.id
        let context = ClaudeSetupModel.Context.from(config: config, boundPorts: [:])
        #expect(context.targets["local"]?.model == "local/qwen4-35b-a3b")
        #expect(context.targets["local"]?.isSplash == true)
        #expect(context.splashPresetContextLength == 1_000_000)
        // A switch leaves the row as it is; only the route moved.
        #expect(ClaudeSetupLocalRule.rule(in: config)?.targetModel == AppConfig.loadedModelMarker)

        // The window follows that route: the engine's own length while it
        // lists the model, the active preset's when it lists nothing.
        let clamped = SplashModelInfo(id: "local/qwen4-35b-a3b", contextLength: 131_072, vision: true, reasoningEfforts: [])
        #expect(make(context.settings, targets: context.targets, splash: [clamped],
                     boundPort: context.boundPort, preset: context.splashPresetContextLength)
            .windows["local"] == .init(tokens: 131_072, source: .splash))
        #expect(make(context.settings, targets: context.targets, splash: [],
                     boundPort: context.boundPort, preset: context.splashPresetContextLength)
            .windows["local[1m]"] == .init(tokens: 1_000_000, source: .preset))
    }

```

- [ ] **Step 2: Run.** Run the Verify command. Expected: the suite passes, the new test with it. The test pins what Tasks 1 and 2 built — on a tree without them it is red on its first expectation, the row's id. Step 3 changes texts in the view, which have no test.

- [ ] **Step 3: Edit the section.** In `ModelProxy/Views/ClaudeSetupSection.swift` replace line 259 with:

```swift
                    Text(verbatim: "local → the loaded model (\(ClaudeSetupLocalRule.activeModel(in: configStore.config) ?? "none")) @ \(vendor)")
```

  and lines 262-268 with:

```swift
                if ClaudeSetupLocalRule.isStale(in: configStore.config) {
                    if rule.targetModel == AppConfig.loadedModelMarker {
                        // The marker is right; the vendor is not the engine's.
                        Text("The rule points at \(vendor), not at the local engine: local requests go there, "
                             + "whatever model is loaded.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    } else {
                        Text("The rule points at \(rule.targetModel), not at the loaded model: "
                             + "a written id is served only while that one model is loaded.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    Button("Point the rule at the loaded model") { syncLocalRule() }
                }
```

- [ ] **Step 4: Run to verify it passes.** Run the Verify command. Expected: the suite passes in full.

- [ ] **Step 5: Commit.**

```bash
git add ModelProxy/Views/ClaudeSetupSection.swift ModelProxyTests/ClaudeSetupRecommendationTests.swift
git commit -m "feat(clients): the local rule line names the loaded model; a written id is the stale case"
```

```json:metadata
{"files": ["ModelProxy/Views/ClaudeSetupSection.swift", "ModelProxyTests/ClaudeSetupRecommendationTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/ClaudeSetupRecommendationTests 2>&1 | tail -15", "acceptanceCriteria": ["rule line names the loaded model", "stale text names its cause and the button speaks of the loaded model", "the configurator's context follows the route", "the local window follows the route"], "modelTier": "standard"}
```

---

### Task 4: A running engine follows the selection, and one way to choose a model

**Goal:** Make a saved selection reach an engine that is ZGate's own child, gather the recording in `SplashTabModel.select`, share one persist step that rebuilds the proxy's routing, and expose the tab's start verdict per profile.

**Files:**
- Modify: `ModelProxy/Views/SplashTabView.swift:57-73` (`saveAndApply`), `130-142` (`canStartActiveProfile`), `299-307` (persist closure), `311-313` (anchor), `477` (picker), `729` (`versionToken`)
- Test: `ModelProxyTests/SplashTabModelTests.swift` (eleven tests, inserted before line 124)
- Depends on: Tasks 1 and 2.

**Acceptance Criteria:**
- [ ] With "keep running" off, a running own child restarts onto the chosen profile; an external instance is never signalled; with the engine off the tab records only and the menu starts; any other save reloads nothing with the toggle off.
- [ ] Choosing the model an own child already runs saves nothing and restarts nothing; an unknown profile and a mid-edit port change nothing.
- [ ] `standardPersist` rebuilds the proxy's routing when the loaded model changed; `follow` moves only the active profile.
- [ ] `startBlocker` returns `not downloaded` for a profile whose files are missing and nil for one that can start.

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashTabModelTests 2>&1 | tail -15` → the suite passes, including the eleven new tests; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** In `ModelProxyTests/SplashTabModelTests.swift` insert immediately before the line `    // MARK: Profile delete (spec §5.2)`:

```swift
    // MARK: Choosing a model (spec 2026-12-26 §4.4-4.5)

    /// A manager whose children are the stub process SplashManagerTests uses.
    private func stubManager() -> SplashManager {
        SplashManager(binaryPathProvider: { try writeSplashStub() }, clock: ManualSplashClock(), probe: { _ in true })
    }

    private func twoProfiles() -> (a: SplashProfile, b: SplashProfile) {
        (SplashProfile(name: "a", model: "m-a"), SplashProfile(name: "b", model: "m-b"))
    }

    @Test func shouldRestartFollowsTheSpec() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // An own child follows the selection, whatever the toggle says.
        #expect(SplashTabModel.shouldRestart(
            .running(profile: "p", since: t0, adopted: false), keepRunning: false, selectionMoved: true))
        #expect(SplashTabModel.shouldRestart(.starting(profile: "p"), keepRunning: false, selectionMoved: true))
        // Any other save leaves it alone with the toggle off: turning "keep
        // running" off stops it from the view, and never reloads it first.
        #expect(!SplashTabModel.shouldRestart(
            .running(profile: "p", since: t0, adopted: false), keepRunning: false, selectionMoved: false))
        #expect(!SplashTabModel.shouldRestart(.starting(profile: "p"), keepRunning: false, selectionMoved: false))
        // An external instance is never signalled, whatever the toggle says.
        #expect(!SplashTabModel.shouldRestart(
            .running(profile: "p", since: t0, adopted: true), keepRunning: true, selectionMoved: true))
        // Off, crashed or stopping: the toggle decides, as before.
        #expect(!SplashTabModel.shouldRestart(.stopped, keepRunning: false, selectionMoved: true))
        #expect(SplashTabModel.shouldRestart(.stopped, keepRunning: true, selectionMoved: false))
        #expect(!SplashTabModel.shouldRestart(.crashed(profile: "p", lastExit: 1, nextRetry: nil), keepRunning: false, selectionMoved: true))
        #expect(SplashTabModel.shouldRestart(.crashed(profile: "p", lastExit: 1, nextRetry: nil), keepRunning: true, selectionMoved: false))
        #expect(!SplashTabModel.shouldRestart(.stopping, keepRunning: false, selectionMoved: true))
    }

    @Test func aRunningOwnChildFollowsTheSelectionWithKeepRunningOff() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        try await manager.start(profile: a)
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))

        await model.select(profileID: b.id, startIfOff: false)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(persisted.last?.keepRunning == false)
        #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        try await manager.stop()
    }

    @Test func anExternalInstanceIsNeverSignalled() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        let settings = SplashSettings(keepRunning: true, activeProfileID: a.id, profiles: [a, b])
        await manager.configure(settings: settings)   // the port answers: adopted, no child
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: true))
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(manager: manager, settings: settings, persist: { persisted.append($0) })

        await model.select(profileID: b.id, startIfOff: true)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.child == nil && manager.launchCount == 0)
        guard case .running(_, _, true) = manager.state else { return Issue.record("the external instance was replaced") }
    }

    @Test func withTheEngineOffTheTabRecordsOnlyAndTheMenuStarts() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })

        await model.select(profileID: b.id, startIfOff: false)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.state == .stopped && manager.launchCount == 0)

        await model.select(profileID: a.id, startIfOff: true)
        #expect(persisted.last?.activeProfileID == a.id)
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        try await manager.stop()
    }

    @Test func choosingTheModelAnOwnChildRunsRestartsNothing() async throws {
        let manager = stubManager()
        let a = SplashProfile(name: "a", model: "m-a")
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        try await manager.start(profile: a)

        await model.select(profileID: a.id, startIfOff: true)
        #expect(manager.launchCount == 1)
        #expect(persisted.isEmpty)
        try await manager.stop()
    }

    @Test func aSaveThatIsNotASelectionNeverReloadsAnOwnChild() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { _ in })
        try await manager.start(profile: a)

        await model.saveAndApply()   // the toggle, a port edit, a deleted profile
        #expect(manager.launchCount == 1)
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        try await manager.stop()
    }

    @Test func anUnknownProfileAndAMidEditPortChangeNothing() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await model.select(profileID: UUID(), startIfOff: true)
        #expect(model.activeProfileID == a.id && manager.launchCount == 0)

        model.port = 81   // mid-typing: parseable, invalid
        await model.select(profileID: b.id, startIfOff: true)
        #expect(persisted.isEmpty && manager.launchCount == 0 && model.activeProfileID == a.id)
    }

    @Test func aChoiceRecordedElsewhereMovesOnlyTheActiveProfile() {
        let manager = SplashManager(
            binaryPathProvider: { URL(fileURLWithPath: "/nonexistent") },
            clock: ManualSplashClock(), probe: { _ in false })
        let (a, b) = twoProfiles()
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { _ in })
        model.port = 81   // an unsaved, mid-typing edit
        model.follow(activeProfileID: b.id)
        #expect(model.activeProfileID == b.id)
        #expect(model.port == 81)
        model.follow(activeProfileID: b.id)
        #expect(model.settings().activeProfileID == b.id)
    }

    @Test func routingIsRebuiltWhenTheLoadedModelChanges() {
        #expect(SplashTabModel.routingFollows(before: "local/a", after: "local/b", ruleMoved: false))
        #expect(SplashTabModel.routingFollows(before: nil, after: "local/a", ruleMoved: false))
        #expect(SplashTabModel.routingFollows(before: "local/a", after: "local/a", ruleMoved: true))
        #expect(!SplashTabModel.routingFollows(before: "local/a", after: "local/a", ruleMoved: false))
    }


    @Test func aSaveRebuildsTheRoutingOnlyWhenARouteMoved() {
        let config = ConfigStore.applyMigrations(AppConfig.makeDefault())
        let q4 = SplashProfile(name: "q4", model: "local/qwen4-35b-a3b",
                               preset: SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL"))
        let settings = SplashSettings(keepRunning: false, activeProfileID: q4.id, profiles: [q4])

        #expect(SplashTabModel.writeSettings(settings, into: config))       // the loaded model moved
        #expect(config.splash?.activeProfileID == q4.id)
        #expect(ClaudeSetupLocalRule.rule(in: config)?.targetModel == AppConfig.loadedModelMarker)
        #expect(!SplashTabModel.writeSettings(settings, into: config))      // nothing moved: the same settings again
    }

    @Test func startBlockerNamesWhyAProfileCannotStart() {
        let manager = SplashManager(
            binaryPathProvider: { URL(fileURLWithPath: "/nonexistent") },
            clock: ManualSplashClock(), probe: { _ in false })
        let missing = SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))!
        let custom = SplashProfile(name: "c", model: "local/x")
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: custom.id, profiles: [missing, custom]),
            persist: { _ in })
        #expect(model.startBlocker(
            for: missing, installedVersion: nil, chip: nil, wiredLimitMB: 0, fileSizeAt: { _ in nil })
            == "not downloaded")
        #expect(model.startBlocker(for: custom, installedVersion: nil, chip: nil, wiredLimitMB: 0) == nil)
    }

```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: the build fails (`select`, `follow`, `shouldRestart`, `routingFollows`, `startBlocker` do not exist).

- [ ] **Step 3: Replace `saveAndApply` and add the shared step.** In `ModelProxy/Views/SplashTabView.swift` replace lines 57-73 (the doc comment and the whole `saveAndApply`) with:

```swift
    /// Persist; then relaunch onto the active profile. With "keep running" on,
    /// every applied change relaunches, as before. With it off, only a save
    /// that follows a selection does, and only an engine that is ZGate's own
    /// child (spec 2026-12-26 §4.4: switching = restart; an external instance
    /// is never signalled; off with the toggle off → just record). The
    /// manager's settings are refreshed FIRST so its supervision guards
    /// (adopted takeover, backoff relaunch) never act on a stale keepRunning.
    /// Toggle-OFF stops the owned child from the VIEW (`manager.canStop`,
    /// spec §4) — saveAndApply itself never signals a child it does not
    /// restart, and a port edit or a deleted profile reloads nothing.
    func saveAndApply(followingSelection: Bool = false) async {
        guard portIsValid else { return }   // mid-edit ports never persist, rebind, or restart
        let s = settings()
        persist(s)
        manager.applySettings(s)
        // Restart covers port changes too: --port is baked into the
        // running server's argv, so a new port must rebind.
        if let p = s.activeProfile,
           Self.shouldRestart(manager.state, keepRunning: keepRunning, selectionMoved: followingSelection) {
            await manager.restart(profile: p)
        }
    }

    /// Spec 2026-12-26 §4.4: a running or loading own child follows a
    /// selection, whatever the toggle says; an external instance is never
    /// signalled, whatever the toggle says; off, crashed or stopping, the
    /// toggle decides, as before.
    nonisolated static func shouldRestart(
        _ state: SplashState, keepRunning: Bool, selectionMoved: Bool
    ) -> Bool {
        switch state {
        case .running(_, _, let adopted): return !adopted && (keepRunning || selectionMoved)
        case .starting: return keepRunning || selectionMoved
        case .stopped, .crashed, .stopping: return keepRunning
        }
    }

    /// The one way a model is chosen (spec 2026-12-26 §4.4-4.5): the profile
    /// becomes active and the choice is saved and applied. The popover's menu
    /// also starts an engine that is off or crashed (`startIfOff`); the tab's
    /// picker does not. Choosing the model an own child already runs does
    /// nothing — no save, no reload.
    func select(profileID: UUID, startIfOff: Bool) async {
        guard portIsValid, profiles.contains(where: { $0.id == profileID }) else { return }
        if activeProfileID == profileID, manager.child != nil,
           case .running(_, _, false) = manager.state { return }
        activeProfileID = profileID
        await saveAndApply(followingSelection: true)
        guard startIfOff, let p = settings().activeProfile else { return }
        switch manager.state {
        case .stopped, .crashed: await manager.start(profile: p)
        case .starting, .stopping, .running: break
        }
    }

    /// A choice recorded from another surface (the popover's model menu,
    /// spec §5): the picker shows it; every other field, saved or not, is kept.
    func follow(activeProfileID: UUID?) {
        guard activeProfileID != self.activeProfileID else { return }
        self.activeProfileID = activeProfileID
    }

    /// The save step every surface shares — the Splash tab and the popover's
    /// menu: the settings land in the config, the `local` rule stays on the
    /// marker, and the proxy's routing is rebuilt whenever a rule moved or
    /// the loaded model changed. The snapshot names that model when it is
    /// built (spec 2026-12-26 §4.2): without the rebuild it would keep sending
    /// the previous id, and the engine would answer 404.
    static func standardPersist(
        configStore: ConfigStore, proxyServer: ProxyServer
    ) -> @MainActor (SplashSettings) -> Void {
        { cfg in
            if writeSettings(cfg, into: configStore.config) {
                configStore.saveAndReload(proxyServer: proxyServer)
            } else {
                configStore.save()
            }
        }
    }

    /// The body of `standardPersist`, on the config alone. Returns true when
    /// the proxy's routing must be rebuilt: a rule moved, or the loaded model
    /// changed.
    static func writeSettings(_ cfg: SplashSettings, into config: AppConfig) -> Bool {
        let before = ClaudeSetupLocalRule.activeModel(in: config)
        config.splash = cfg
        let ruleMoved = config.localRuleSeeded && ClaudeSetupLocalRule.sync(into: config)
        let after = ClaudeSetupLocalRule.activeModel(in: config)
        return routingFollows(before: before, after: after, ruleMoved: ruleMoved)
    }

    /// Whether a save must rebuild the proxy's routing.
    nonisolated static func routingFollows(before: String?, after: String?, ruleMoved: Bool) -> Bool {
        ruleMoved || before != after
    }
```

- [ ] **Step 4: Expose the start verdict per profile.** In the same file replace `canStartActiveProfile` (now the lines `    func canStartActiveProfile(` through its closing `    }`, formerly 130-142) with:

```swift
    func canStartActiveProfile(
        installedVersion: String?,
        chip: SplashChip?,
        wiredLimitMB: Int,
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) -> Bool {
        guard let active = settings().activeProfile else { return false }
        return startBlocker(
            for: active, installedVersion: installedVersion, chip: chip,
            wiredLimitMB: wiredLimitMB, fileSizeAt: fileSizeAt) == nil
    }

    /// Why `profile` could not be started from the tab: nil when it can. Its
    /// preset files are missing, or the advisor's first blocking issue — the
    /// two verdicts Start and Restart key on (spec 2026-12-26 §4.5).
    func startBlocker(
        for profile: SplashProfile,
        installedVersion: String?,
        chip: SplashChip?,
        wiredLimitMB: Int,
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) -> String? {
        guard profile.missingPresetFiles(storage: storage, fileSizeAt: fileSizeAt).isEmpty else {
            return "not downloaded"
        }
        guard let stored = profile.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return nil }
        let binding = stored.applyingKVOverride(from: profile.extraArgs)
        return SplashVRAMAdvisor.compatibilityIssues(
            preset: preset,
            binding: binding,
            physicalRAMBytes: SplashVRAMAdvisor.systemMemoryBytes(),
            wiredLimitMB: wiredLimitMB,
            chip: chip,
            installedSplashVersion: installedVersion)
            .first(where: \.blocksStart)?.message
    }
```

- [ ] **Step 5: Use the shared step in the tab.** In `SplashTabView` (the view, lower in the same file):

  Replace the model's creation in `.task` (lines 299-307, `model = SplashTabModel(manager: manager, settings: configStore.config.splash) { cfg in` through the closure's closing `                }`) with:

```swift
                model = SplashTabModel(
                    manager: manager, settings: configStore.config.splash,
                    persist: SplashTabModel.standardPersist(configStore: configStore, proxyServer: proxyServer))
```

  Replace lines 311-313 with:

```swift
            refreshInstallLine()
        }
        .onChange(of: configStore.config.splash?.activeProfileID) { _, id in
            // A choice recorded from the popover's model menu (spec
            // 2026-12-26 §5): the picker shows it; unsaved fields stay.
            model?.follow(activeProfileID: id)
        }
        .sheet(item: $editingProfile) { profile in
```

  (the old text is the same three lines without the `.onChange` block).

  Replace the picker's setter (line 477) with:

```swift
                        set: { Task { await m.select(profileID: $0, startIfOff: false) } })) {
```

  Replace line 729 (`    nonisolated private static func versionToken(_ output: String) -> String? {`) with:

```swift
    nonisolated static func versionToken(_ output: String) -> String? {
```

  (Task 7's popover reads the same installed-version token.)

- [ ] **Step 6: Run to verify it passes.** Run the Verify command. Expected: the suite passes in full.

- [ ] **Step 7: Commit.**

```bash
git add ModelProxy/Views/SplashTabView.swift ModelProxyTests/SplashTabModelTests.swift
git commit -m "feat(splash): a running own child follows the selection; one way to choose a model"
```

```json:metadata
{"files": ["ModelProxy/Views/SplashTabView.swift", "ModelProxyTests/SplashTabModelTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashTabModelTests 2>&1 | tail -15", "acceptanceCriteria": ["own child follows the selection; external never signalled; off records only, menu starts", "loaded model chosen again restarts nothing; unknown profile and mid-edit port change nothing", "routing rebuilt when the loaded model changes; follow moves only the active profile", "startBlocker names the reason"], "modelTier": "standard"}
```

---

### Task 5: The swap window

**Goal:** Raise a thread-safe flag in `SplashManager` while a swap runs, make the local ladder skip the backups then without counting toward the backup flip, keep an engine class rule eligible during a swap, and wire the flag from the app to the proxy.

**Files:**
- Modify: `ModelProxy/Services/SplashManager.swift` (after line 73, after line 84, lines 255-263, 269-270, 292-293, 333-334, 369, 438-439, 463-464)
- Modify: `ModelProxy/Proxy/LocalTarget.swift:157-168, 192`
- Modify: `ModelProxy/Proxy/ProxyForwarder.swift:42-44, 536-538, 1360-1371, 1383-1387`
- Modify: `ModelProxy/Proxy/ProxyChannelHandler.swift` (after line 38, line 58, after line 73, after line 151)
- Modify: `ModelProxy/Proxy/ProxyServer.swift` (after line 120, lines 398-401, after line 421)
- Modify: `ModelProxy/Proxy/RequestRouter.swift:13-24, 72`
- Modify: `ModelProxy/Proxy/RouterExtensions.swift` (lines 86, 91-95, before line 273)
- Modify: `ModelProxy/App/ModelProxyApp.swift` (after line 61)
- Test: `ModelProxyTests/SplashManagerTests.swift` (before line 243), `ModelProxyTests/LocalTargetTests.swift` (lines 725-729, 746-747; before lines 602 and 782), `ModelProxyTests/LoadedModelResolutionTests.swift` (append)
- Depends on: Task 1 (the test file it appends to).

**Acceptance Criteria:**
- [ ] A start that displaces an own child raises the flag before the child is signalled and drops it when the state leaves `.starting`; a first start raises nothing.
- [ ] While the flag is raised, the ladder returns `.unreachable` without touching the backups; the forwarder answers 502, does not count the failure toward the flip, and the backup serves again once the flag drops.
- [ ] A class row that points at the engine stays eligible during a swap despite a stale health probe.
- [ ] The app hands the proxy one closure, `splashManager.isSwapping`; no other path starts an engine or touches the GPU.

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/LoadedModelResolutionTests -only-testing:ZGateTests/LocalTargetTests -only-testing:ZGateTests/SplashManagerTests 2>&1 | tail -15` → the three suites pass, including `swapFlagSpansAStartThatDisplacesAnOwnedChild`, `swapInProgressSkipsTheBackup`, `forwardLocalSwapFailuresNeitherServeTheBackupNorFlipTheRoute`, `aClassRowToTheEngineStaysEligibleWhileASwapRuns`; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.**

  In `ModelProxyTests/SplashManagerTests.swift` insert immediately before the line `    @Test func unexpectedExitRelaunchesWithBackoff() async throws {`:

```swift
    /// Spec 2026-12-26 §4.7: a start that displaces an own child raises the
    /// swap flag before the child is signalled; it drops when the state
    /// leaves `.starting`. A first start displaces nothing and raises nothing.
    @Test func swapFlagSpansAStartThatDisplacesAnOwnedChild() async throws {
        let clock = GatedSplashClock()
        let ignoreTerm = LockedBox(value: true)
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub(ignoreTerm: ignoreTerm.load()) },
            clock: clock, probe: { _ in true })
        try await m.start(profile: SplashProfile(name: "a", model: "m"))
        try await waitForStubStdout(m)   // A executing; TERM trap armed
        #expect(!m.isSwapping)

        ignoreTerm.store(false)          // A now obeys TERM
        let swap = Task { await m.start(profile: SplashProfile(name: "b", model: "m")) }
        // The restart parks in its stop-grace window (the gated first sleep).
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(clock.gateParked)
        #expect(m.state == .stopping)
        #expect(m.isSwapping)            // raised before the old child was signalled
        clock.openGate()
        await swap.value
        #expect(m.state == .running(profile: "b", since: m.stateRunningSince!, adopted: false))
        #expect(!m.isSwapping)           // dropped: the state left `.starting`
        try await m.stop()
    }

```

  In `ModelProxyTests/LocalTargetTests.swift` insert immediately before the line `    // MARK: - Stream cut mid-response`:

```swift
    /// Spec 2026-12-26 §4.7: while a swap ZGate started is in progress the
    /// backups are skipped and the request fails.
    @Test func swapInProgressSkipsTheBackup() async throws {
        let gone = MockSplashServer(scripts: [])
        let splashPort = try await gone.start()
        await gone.shutdown()
        let backup = MockSplashServer(scripts: [.json(["servedBy": "backup-marker"])])
        let backupPort = try await backup.start()
        defer { Task { await backup.shutdown() } }
        let httpClient = makeHTTPClient()
        defer { Task { try? await httpClient.shutdown() } }
        let fixture = try makeFallbackFixture(splashPort: splashPort, backupPort: backupPort)

        let outcome = await LocalTarget.executeWithFallback(
            head: postHead(), bodyData: Data(passthroughBody().utf8),
            targets: fixture.targets, httpClient: httpClient, requestID: "t-swap",
            swapInProgress: { true })
        guard case .unreachable(let reason) = outcome else {
            return Issue.record("expected unreachable, got \(outcome)")
        }
        #expect(reason.contains("switching"))
        #expect(backup.requests.isEmpty)
    }

```

  Replace the helper `forward`'s signature (lines 725-729) with:

```swift
    private func forward(
        _ fixture: ForwardFixture, httpClient: HTTPClient, channel: any Channel,
        bodyText: String, localHealth: LocalHealthMonitor? = nil,
        webSearchProvider: (any WebSearchBridgeProviding)? = nil,
        swapInProgress: @escaping @Sendable () -> Bool = { false }
    ) async -> Void {
```

  and its last two arguments (lines 746-747, `            relayContext: nil,` and `            localHealth: localHealth)`) with:

```swift
            relayContext: nil,
            localHealth: localHealth,
            swapInProgress: swapInProgress)
```

  Insert immediately before the line `    @Test func forwardLocalRouteStripsThinkingCredentialsAndRewritesModel() async throws {`:

```swift
    /// Spec 2026-12-26 §4.7: during a swap the backup never answers, and the
    /// failures do not count toward the ten-failure flip — after twelve of
    /// them the route still begins with the engine, and once the swap is over
    /// (engine still down) the backup serves again as before.
    @Test func forwardLocalSwapFailuresNeitherServeTheBackupNorFlipTheRoute() async throws {
        let gone = MockSplashServer(scripts: [])
        let splashPort = try await gone.start()
        await gone.shutdown()
        let backup = MockSplashServer(scripts: [.json(["servedBy": "backup-marker"])])
        let backupPort = try await backup.start()
        defer { Task { await backup.shutdown() } }
        let fixture = try makeForwardFixture(splashPort: splashPort, backupPort: backupPort)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let httpClient = makeHTTPClient()
        defer { Task { try? await httpClient.shutdown() } }

        for _ in 0..<12 {
            let client = EmbeddedChannel()
            await forward(fixture, httpClient: httpClient, channel: client, bodyText: passthroughBody(),
                          swapInProgress: { true })
            let (head, _, sawEnd) = try drainClientResponse(client)
            #expect(head.status == .badGateway)
            #expect(sawEnd)
            finishChannel(client)
        }
        #expect(backup.requests.isEmpty)

        // The route still begins with the engine.
        var body = ByteBufferAllocator().buffer(capacity: 0)
        body.writeData(Data(passthroughBody().utf8))
        let resolved = try await fixture.router.resolve(bodyBytes: body, originalAPIKey: "probe")
        guard case .routed(let target) = resolved.result else { return Issue.record("not routed") }
        #expect(target.vendorID == fixture.splashVendorID)

        // The swap over, the engine still down: today's behaviour — the backup serves.
        let client = EmbeddedChannel()
        await forward(fixture, httpClient: httpClient, channel: client, bodyText: passthroughBody())
        let (head, responseBody, _) = try drainClientResponse(client)
        #expect(head.status == .ok)
        #expect(String(data: responseBody, encoding: .utf8)?.contains("backup-marker") == true)
        finishChannel(client)
    }

```

  In `ModelProxyTests/LoadedModelResolutionTests.swift` insert before the suite's closing brace (and the helper class after it, at the end of the file):

```swift
    /// Spec 2026-12-26 §4.7: a class row that points at the engine is not
    /// dropped for a stale health probe while a swap runs — the request
    /// reaches the local ladder and fails there, as it does for the exact row.
    @Test func aClassRowToTheEngineStaysEligibleWhileASwapRuns() throws {
        let (config, relay, splash, client) = fixture(mappings: [
            ModelMapping(
                sourceModel: "auto", targetModel: AppConfig.loadedModelMarker,
                targetVendorID: splash.id, matchClass: .auto),
            ModelMapping(
                sourceModel: "auto (relay)", targetModel: "GLM-5.4",
                targetVendorID: relay.id, matchClass: .auto),
        ])
        loadMuse(into: config)
        let table = RoutingSnapshot(from: config, for: client).ruleTable
        let stale = StaleHealth(engineID: splash.id)
        let now = Date()
        // Engine down and no swap: the stale probe rules the row out, as today.
        #expect(table.firstMatch(model: "default", context: ConditionContext(now: now, health: stale))?
            .targets.first?.targetModel == "GLM-5.4")
        // During a swap the row stays: the ladder answers 502, not the relay.
        #expect(table.firstMatch(
            model: "default", context: ConditionContext(now: now, health: stale, swapInProgress: true))?
            .targets.first?.targetModel == loaded)
    }
```

```swift
/// A health seam whose engine entry was last successful at the epoch.
private final class StaleHealth: TargetHealthProviding {
    let engineID: UUID
    init(engineID: UUID) { self.engineID = engineID }
    func lastSuccess(forVendor id: UUID) -> Date? {
        id == engineID ? Date(timeIntervalSince1970: 0) : nil
    }
}
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: the build fails (`isSwapping`, `swapInProgress` and `ConditionContext.swapInProgress` do not exist).

- [ ] **Step 3: The flag in the manager.** In `ModelProxy/Services/SplashManager.swift`:

  After the closing brace of `WeakSplashManager` (line 73) insert:

```swift

/// The swap flag's storage: written on the main actor, read from the proxy's
/// threads, so it sits outside the actor (the test target's `LockedBox` idiom).
private final class SwapFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    func set(_ value: Bool) { lock.withLock { raised = value } }
}
```

  After line 84 (`    private(set) var crashAttempts = 0`) insert:

```swift
    /// True while a swap ZGate started is in progress (spec 2026-12-26
    /// §4.7): from the moment a start displaces an own child until the state
    /// leaves `.starting`. The proxy's threads read it, so it lives outside
    /// the main actor.
    nonisolated var isSwapping: Bool { swapFlag.isRaised }
    private let swapFlag = SwapFlag()
```

  In `start(profile:applyPendingUpdate:)` replace the two lines `        await stopChildIfAny()   // restart semantics: never two children` and `        beginStart(profile: profile)` with:

```swift
        // A start that displaces an own child is a swap (spec 2026-12-26
        // §4.7): raised before the child is signalled, so no request of the
        // stop grace window walks to a relay backup.
        if child != nil { swapFlag.set(true) }
        await stopChildIfAny()   // restart semantics: never two children
        beginStart(profile: profile)
```

  The flag drops wherever the state leaves the swap — six insertions. In each block below the first line is the existing line, quoted to locate the insertion and not to be written; only the line added after it is inserted:

```swift
            state = .stopped                        // in beginStart, the missing-files branch (line 334)
            swapFlag.set(false)                     // the swap ended: nothing is loading
```

```swift
            state = .crashed(profile: profile.name, lastExit: -1, nextRetry: nil)   // in beginStart (line 369)
            swapFlag.set(false)                     // the swap ended: the launch failed
```

```swift
        guard p === child else { return }   // stopped-then-replaced: ignore
        child = nil
        if case .starting = state { swapFlag.set(false) }   // the new child died while loading
```

  (the three lines above replace the first two of `handleChildExit`; the guard on `.starting` matters: the old child's exit, seen while the state is still `.stopping`, must not end the swap).

```swift
    private func becameRunning(profile: SplashProfile, adopted: Bool) {
        swapFlag.set(false)   // the swap ended: the new model is up
        crashAttempts = 0
```

```swift
    func stop() async {
        suppressingRelaunch = true
        swapFlag.set(false)   // a deliberate stop ends the swap: the backup serves again
```

```swift
    func terminateFromApp() async {
        suppressingRelaunch = true
        swapFlag.set(false)
```

- [ ] **Step 4: The ladder.** In `ModelProxy/Proxy/LocalTarget.swift` add the parameter to `executeWithFallback` (after `relayContext: RelayTarget.Context? = nil`, line 164):

```swift
        relayContext: RelayTarget.Context? = nil,
        swapInProgress: @escaping @Sendable () -> Bool = { false }
```

  and insert immediately before the line `        for backup in targets.dropFirst() {`:

```swift
        // A swap ZGate started is in progress (spec 2026-12-26 §4.7): the
        // backups stay untouched, so no other model answers under the local
        // route and no relay tokens are spent while the engine loads.
        if swapInProgress() {
            return .unreachable("the local model is switching")
        }

```

- [ ] **Step 5: The forwarder.** In `ModelProxy/Proxy/ProxyForwarder.swift`:

  `forward`'s signature (lines 42-44) becomes:

```swift
        offPeakContext: OffPeakTarget.Context? = nil,
        offPeakMonitor: (any OffPeakAvailabilityMonitoring)? = nil,
        swapInProgress: @escaping @Sendable () -> Bool = { false }
    ) async {
```

  Its call of `executeLocal` (lines 536-538) ends:

```swift
                health: localHealth,
                relayContext: relayContext,
                swapInProgress: swapInProgress
            )
```

  `executeLocal`'s signature (lines 1360-1361) ends:

```swift
        health: LocalHealthMonitor?,
        relayContext: RelayTarget.Context?,
        swapInProgress: @escaping @Sendable () -> Bool
```

  Its call of the ladder (lines 1370-1371) ends:

```swift
            health: health,
            relayContext: relayContext,
            swapInProgress: swapInProgress)
```

  Its `.unreachable` case (lines 1383-1388) becomes:

```swift
        case .unreachable(let reason):
            // A swap's failures are expected and short-lived: they do not
            // count toward the backup flip, or ten retries during one long
            // load would leave the route on the relay once the engine is back
            // (spec 2026-12-26 §4.7).
            if !swapInProgress() {
                routeState.failCount += 1
                if routeState.failCount >= 10 {
                    routeState.activeTarget = (routeState.activeTarget == .primary) ? .backup : .primary
                    routeState.failCount = 0
                }
            }
            return (nil, nil, RelayTarget.UpstreamTerminal(
```

- [ ] **Step 6: The seam to the proxy.** In `ModelProxy/Proxy/ProxyChannelHandler.swift`: after line 38 (`    private let offPeakMonitor: (any OffPeakAvailabilityMonitoring)?`) add `    private let swapInProgress: @Sendable () -> Bool`; after line 58 (`        offPeakMonitor: (any OffPeakAvailabilityMonitoring)? = nil`) add `,\n        swapInProgress: @escaping @Sendable () -> Bool = { false }`; after line 73 (`        self.offPeakMonitor = offPeakMonitor`) add `        self.swapInProgress = swapInProgress`; after line 151 (`                    offPeakMonitor: offPeakMonitor`) add `,\n                    swapInProgress: swapInProgress`.

  In `ModelProxy/Proxy/ProxyServer.swift`: after line 120 add:

```swift
    /// Spec 2026-12-26 §4.7: true while ZGate swaps the loaded model. The
    /// local ladder then fails requests instead of walking to a backup.
    @ObservationIgnored
    var swapInProgress: @Sendable () -> Bool = { false }
```

  Lines 398-401 become:

```swift
            let router = RequestRouter(
                snapshot: snapshot,
                healthProvider: healthProvider,
                quotaProvider: quotaProvider,
                swapInProgress: swapInProgress)
```

  and line 421 (`                                localHealth: self.localHealthMonitor,`) is followed by `                                swapInProgress: swapInProgress,`.

  In `ModelProxy/Proxy/RequestRouter.swift` lines 13-24 become:

```swift
    private let healthProvider: (any TargetHealthProviding)?
    private let quotaProvider: (any QuotaSnapshotProviding)?
    /// Spec 2026-12-26 §4.7: true while a swap ZGate started is in progress.
    private let swapInProgress: @Sendable () -> Bool

    init(
        snapshot: RoutingSnapshot,
        healthProvider: (any TargetHealthProviding)? = nil,
        quotaProvider: (any QuotaSnapshotProviding)? = nil,
        swapInProgress: @escaping @Sendable () -> Bool = { false }
    ) {
        self.snapshot = snapshot
        self.healthProvider = healthProvider
        self.quotaProvider = quotaProvider
        self.swapInProgress = swapInProgress
    }
```

  and the body of `currentConditions()` (line 72) becomes:

```swift
        ConditionContext(
            now: Date(), health: healthProvider, quota: quotaProvider,
            swapInProgress: swapInProgress())
```

- [ ] **Step 7: The class rule stays eligible during a swap.** In `ModelProxy/Proxy/RouterExtensions.swift` `ConditionContext` gains one field and one parameter:

```swift
    var quota: (any QuotaSnapshotProviding)?
    /// True while a swap ZGate started is in progress (spec 2026-12-26 §4.7).
    var swapInProgress: Bool = false

    init(
        now: Date = Date(),
        health: (any TargetHealthProviding)? = nil,
        quota: (any QuotaSnapshotProviding)? = nil,
        swapInProgress: Bool = false
    ) {
        self.now = now
        self.health = health
        self.quota = quota
        self.swapInProgress = swapInProgress
    }
```

  and `isKnownUnhealthy` begins, right after its opening brace:

```swift
        // A swap ZGate started is in progress (spec 2026-12-26 §4.7): the
        // engine's class rule stays eligible, so the request reaches the
        // local ladder and fails there, as it does for the exact row — it
        // never falls to the next rule and is answered on the relay.
        if context.swapInProgress, LocalTarget.isLocalTarget(target) { return false }
```

- [ ] **Step 8: Wire the app.** In `ModelProxy/App/ModelProxyApp.swift` after lines 60-61 (`        let splashManager = SplashManager()` / `        _splashManager = State(initialValue: splashManager)`) insert:

```swift
        // The swap window (spec 2026-12-26 §4.7): the proxy fails local
        // requests while ZGate swaps the loaded model instead of walking to
        // a rule's backup.
        server.swapInProgress = { splashManager.isSwapping }
```

- [ ] **Step 9: Run to verify it passes.** Run the Verify command. Expected: the three suites pass in full.

- [ ] **Step 10: Commit.**

```bash
git add ModelProxy/Services/SplashManager.swift ModelProxy/Proxy/LocalTarget.swift ModelProxy/Proxy/ProxyForwarder.swift ModelProxy/Proxy/ProxyChannelHandler.swift ModelProxy/Proxy/ProxyServer.swift ModelProxy/Proxy/RequestRouter.swift ModelProxy/Proxy/RouterExtensions.swift ModelProxy/App/ModelProxyApp.swift ModelProxyTests/SplashManagerTests.swift ModelProxyTests/LocalTargetTests.swift ModelProxyTests/LoadedModelResolutionTests.swift
git commit -m "feat(proxy): local requests fail during a model swap instead of walking to a relay backup"
```

```json:metadata
{"files": ["ModelProxy/Services/SplashManager.swift", "ModelProxy/Proxy/LocalTarget.swift", "ModelProxy/Proxy/ProxyForwarder.swift", "ModelProxy/Proxy/ProxyChannelHandler.swift", "ModelProxy/Proxy/ProxyServer.swift", "ModelProxy/Proxy/RequestRouter.swift", "ModelProxy/Proxy/RouterExtensions.swift", "ModelProxy/App/ModelProxyApp.swift", "ModelProxyTests/SplashManagerTests.swift", "ModelProxyTests/LocalTargetTests.swift", "ModelProxyTests/LoadedModelResolutionTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/LoadedModelResolutionTests -only-testing:ZGateTests/LocalTargetTests -only-testing:ZGateTests/SplashManagerTests 2>&1 | tail -15", "acceptanceCriteria": ["flag raised before the old child is signalled and dropped when the state leaves starting", "ladder and forwarder fail during a swap without counting toward the flip", "engine class rule stays eligible during a swap", "the app wires one closure"], "modelTier": "standard"}
```

---

### Task 6: `LocalModelMenu`, the pure derivations

**Goal:** Hold everything the popover's menu decides: entries per model with their reason when disabled, the checkmark, the action per engine state, and the window question.

**Files:**
- Modify: `ModelProxy/Views/StatusPopoverModels.swift` (append at the end)
- Test: `ModelProxyTests/LocalModelMenuTests.swift` (new)
- Depends on: nothing.

**Acceptance Criteria:**
- [ ] One entry per model, standing for the first profile of that model; a disabled entry carries its reason.
- [ ] The checkmark, the action and the availability follow spec §4.5's table.
- [ ] The window question appears only for a known shrink, uses what the engine reports for the loaded model, and its text is the spec's.

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/LocalModelMenuTests 2>&1 | tail -15` → the eight tests pass; `** TEST SUCCEEDED **`.

**Steps:**

- [ ] **Step 1: Write the failing tests.** Create `ModelProxyTests/LocalModelMenuTests.swift`:

```swift
import Foundation
import Testing
@testable import ZGate

/// Spec 2026-12-26 §4.5-4.6: what the popover's model menu derives.
@Suite @MainActor struct LocalModelMenuTests {

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func preset(_ id: String, _ quant: String) -> SplashProfile {
        SplashProfile.fromPreset(SplashPresetBinding(presetID: id, quant: quant))!
    }

    @Test func entriesAreOnePerModelAndStandForTheFirstProfile() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let twin = preset("qwen4-35b-a3b", "UD-Q8_K_XL")      // the owner's duplicate profile
        let smaller = preset("qwen4-35b-a3b", "UD-Q4_K_XL")
        let custom = SplashProfile(name: "mine", model: "/models/mine.gguf")
        let entries = LocalModelMenu.entries(profiles: [q4, twin, custom, smaller]) { _ in nil }
        #expect(entries.map(\.id) == [q4.id, custom.id, smaller.id])
        #expect(entries.map(\.title) == [
            "Qwen 4 35B-A3B · UD-Q8_K_XL", "mine", "Qwen 4 35B-A3B · UD-Q4_K_XL"])
        #expect(entries.map(\.window) == [1_000_000, nil, 1_000_000])
        #expect(entries.allSatisfy(\.isEnabled))
    }

    @Test func aDisabledEntryNamesItsReason() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let entry = LocalModelMenu.entries(profiles: [q4]) { _ in "not downloaded" }.first
        #expect(entry?.disabledReason == "not downloaded")
        #expect(entry?.isEnabled == false)
        #expect(entry?.help == "Holds 1,000,000 tokens")
        #expect(LocalModelMenu.entries(profiles: [SplashProfile(name: "c", model: "local/x")]) { _ in nil }
            .first?.help == "Window unknown until the engine lists the model")
    }

    @Test func theCheckmarkFollowsTheEngineState() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let muse = preset("muse-glimmer-1.5-30b", "UD-Q8_K_XL")
        #expect(LocalModelMenu.isChecked(.starting(profile: q4.name), profile: q4))
        #expect(LocalModelMenu.isChecked(.running(profile: q4.name, since: t0, adopted: true), profile: q4))
        #expect(!LocalModelMenu.isChecked(.running(profile: q4.name, since: t0, adopted: false), profile: muse))
        let off: [SplashState] = [.stopped, .stopping, .crashed(profile: q4.name, lastExit: 1, nextRetry: nil)]
        for state in off { #expect(!LocalModelMenu.isChecked(state, profile: q4)) }
    }

    @Test func theActionAndTheAvailabilityFollowTheEngineState() {
        #expect(LocalModelMenu.action(for: .running(profile: "p", since: t0, adopted: false)) == .recordAndRestart)
        #expect(LocalModelMenu.action(for: .running(profile: "p", since: t0, adopted: true)) == .recordOnly)
        #expect(LocalModelMenu.action(for: .stopped) == .recordAndStart)
        #expect(LocalModelMenu.action(for: .crashed(profile: "p", lastExit: 1, nextRetry: nil)) == .recordAndStart)
        #expect(LocalModelMenu.action(for: .starting(profile: "p")) == .none)
        #expect(LocalModelMenu.action(for: .stopping) == .none)
        #expect(!LocalModelMenu.isAvailable(.starting(profile: "p")) && !LocalModelMenu.isAvailable(.stopping))
        #expect(LocalModelMenu.isAvailable(.stopped))
        #expect(LocalModelMenu.isAvailable(.running(profile: "p", since: t0, adopted: true)))
    }

    @Test func theWindowQuestionIsAskedOnlyForAKnownShrink() {
        let big = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let small = preset("qwen3.8-27b", "UD-Q8_K_XL")
        let custom = SplashProfile(name: "mine", model: "/models/mine.gguf")
        #expect(LocalModelMenu.windowShrink(chosen: small, loaded: big, loadedWindow: nil)?.chosen == 262_144)
        #expect(LocalModelMenu.windowShrink(chosen: big, loaded: small, loadedWindow: nil) == nil)    // grows
        #expect(LocalModelMenu.windowShrink(chosen: big, loaded: big, loadedWindow: nil) == nil)      // same
        #expect(LocalModelMenu.windowShrink(chosen: custom, loaded: big, loadedWindow: nil) == nil)   // chosen unknown
        #expect(LocalModelMenu.windowShrink(chosen: small, loaded: custom, loadedWindow: nil) == nil) // loaded unknown
        #expect(LocalModelMenu.windowShrink(chosen: big, loaded: custom, loadedWindow: 2_000_000)?.loaded == 2_000_000)
    }

    @Test func theWindowMessageNamesBothWindowsAndTheLargestRequest() {
        let big = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let small = preset("qwen3.8-27b", "UD-Q8_K_XL")
        let shrink = LocalModelMenu.windowShrink(chosen: small, loaded: big, loadedWindow: nil)!
        #expect(LocalModelMenu.windowShrinkMessage(shrink, largestLocalRequest: nil)
            == "Qwen 3.8 27B · UD-Q8_K_XL holds 262,144 tokens; Qwen 4 35B-A3B · UD-Q8_K_XL holds 1,000,000 tokens. "
            + "A session above 262,144 tokens fails on local until it is compacted or you switch back.")
        #expect(LocalModelMenu.windowShrinkMessage(shrink, largestLocalRequest: 312_000).hasSuffix(
            " Your largest recent local request was 312,000 tokens."))
    }

    @Test func theLargestLocalRequestCountsOnlyWhatTheEngineServed() {
        func entry(_ target: String?, _ tokens: Int?) -> TrafficEntry {
            TrafficEntry(
                model: "local",
                routeType: target.map { TrafficEntry.RouteType.mapped(targetModel: $0) } ?? TrafficEntry.RouteType.passthrough,
                requestKind: .generation, httpStatus: 200, inputTokens: tokens)
        }
        let entries = [
            entry("local/qwen4-35b-a3b", 120_000), entry("local/qwen4-35b-a3b", 90_000),
            entry("GLM-5.3-Flash", 400_000),                     // the relay backup served this one
            entry("local/qwen4-35b-a3b", nil), entry(nil, 50_000),
        ]
        #expect(LocalModelMenu.largestLocalRequest(in: entries) == 120_000)
        #expect(LocalModelMenu.largestLocalRequest(in: []) == nil)
        #expect(LocalModelMenu.largestLocalRequest(in: [entry("GLM-5.3-Flash", 400_000)]) == nil)
    }

    @Test func theLoadedWindowPrefersWhatTheEngineReports() {
        let custom = SplashProfile(name: "mine", model: "/models/mine.gguf")
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        #expect(LocalModelMenu.loadedWindow(profile: nil, engineModels: []) == nil)
        #expect(LocalModelMenu.loadedWindow(profile: custom, engineModels: []) == nil)      // unknown: no question
        #expect(LocalModelMenu.loadedWindow(profile: q4, engineModels: []) == 1_000_000)     // the preset's
        let clamped = [SplashModelInfo(id: q4.model, contextLength: 131_072, vision: true, reasoningEfforts: [])]
        #expect(LocalModelMenu.loadedWindow(profile: q4, engineModels: clamped) == 131_072)  // the engine's
        #expect(LocalModelMenu.loadedWindow(profile: custom, engineModels: clamped) == nil)
    }
}
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: the build fails (`LocalModelMenu` does not exist).

- [ ] **Step 3: Write the type.** Append at the end of `ModelProxy/Views/StatusPopoverModels.swift`:

```swift

// MARK: - Local model menu (spec 2026-12-26, testable)

/// The popover's model menu, derived (spec 2026-12-26 §4.5-4.6): one entry
/// per model, ready or disabled with its reason; the checkmark and the
/// action per engine state; the window question asked before a switch to a
/// smaller context. Pure — the view renders what this returns and nothing else.
enum LocalModelMenu {

    struct Entry: Identifiable, Equatable, Sendable {
        /// The profile this entry stands for.
        let id: UUID
        let title: String
        /// The preset's context window; nil for a custom profile.
        let window: Int?
        /// Why the profile cannot start; nil when it can.
        let disabledReason: String?
        var isEnabled: Bool { disabledReason == nil }
        var help: String {
            window.map { "Holds \(LocalModelMenu.count($0)) tokens" }
                ?? "Window unknown until the engine lists the model"
        }
    }

    enum Action: Equatable, Sendable {
        case none, recordAndRestart, recordOnly, recordAndStart
    }

    /// A switch that shrinks the window `local` gives a session.
    struct WindowShrink: Equatable, Sendable {
        let profileID: UUID
        let chosenName: String
        let chosen: Int
        let loadedName: String
        let loaded: Int
    }

    /// Two profiles are one model when their preset and quant match or, for
    /// custom profiles, when their model path matches.
    nonisolated static func modelKey(_ profile: SplashProfile) -> String {
        if let binding = profile.preset { return "preset:\(binding.presetID)|\(binding.quant)" }
        return "custom:\(profile.model)"
    }

    /// The profile's name and quant: `Qwen 4 35B-A3B · UD-Q8_K_XL`.
    nonisolated static func title(_ profile: SplashProfile) -> String {
        guard let binding = profile.preset,
              let preset = SplashPreset.find(id: binding.presetID) else { return profile.name }
        return "\(preset.name) · \(binding.quant)"
    }

    nonisolated static func window(_ profile: SplashProfile) -> Int? {
        profile.preset.flatMap { SplashPreset.find(id: $0.presetID)?.contextLength }
    }

    /// One entry per model, in profile order; the first profile of a model
    /// stands for it. `startBlocker` is the Splash tab's own verdict.
    nonisolated static func entries(
        profiles: [SplashProfile], startBlocker: (SplashProfile) -> String?
    ) -> [Entry] {
        var seen: Set<String> = []
        return profiles.compactMap { profile in
            guard seen.insert(modelKey(profile)).inserted else { return nil }
            return Entry(
                id: profile.id, title: title(profile), window: window(profile),
                disabledReason: startBlocker(profile))
        }
    }

    /// The menu is closed while a start or a stop is running.
    nonisolated static func isAvailable(_ state: SplashState) -> Bool {
        action(for: state) != .none
    }

    /// What choosing a model does in each engine state (spec §4.5).
    nonisolated static func action(for state: SplashState) -> Action {
        switch state {
        case .starting, .stopping: return .none
        case .running(_, _, true): return .recordOnly
        case .running: return .recordAndRestart
        case .crashed, .stopped: return .recordAndStart
        }
    }

    /// The checkmark sits on the model the engine is starting or running;
    /// on nothing while the engine is off.
    nonisolated static func isChecked(_ state: SplashState, profile: SplashProfile) -> Bool {
        switch state {
        case .starting(let name), .running(let name, _, _): return name == profile.name
        case .stopping, .stopped, .crashed: return false
        }
    }

    /// The question asked before a switch that shrinks the window (spec
    /// §4.6): nil when either window is unknown or the window does not shrink.
    nonisolated static func windowShrink(
        chosen: SplashProfile, loaded: SplashProfile, loadedWindow: Int?
    ) -> WindowShrink? {
        // No window from the engine: the loaded preset's own, as `loadedWindow` gives it.
        let loadedWindow = loadedWindow ?? window(loaded)
        guard let chosenWindow = window(chosen), let loadedWindow, loadedWindow > chosenWindow else {
            return nil
        }
        return WindowShrink(
            profileID: chosen.id, chosenName: title(chosen), chosen: chosenWindow,
            loadedName: title(loaded), loaded: loadedWindow)
    }

    /// The loaded model's window: what the engine reports, else the preset's.
    nonisolated static func loadedWindow(
        profile: SplashProfile?, engineModels: [SplashModelInfo]
    ) -> Int? {
        guard let profile else { return nil }
        return engineModels.first { $0.id == profile.model }?.contextLength ?? window(profile)
    }

    nonisolated static func windowShrinkMessage(
        _ shrink: WindowShrink, largestLocalRequest: Int?
    ) -> String {
        var text = "\(shrink.chosenName) holds \(count(shrink.chosen)) tokens; "
            + "\(shrink.loadedName) holds \(count(shrink.loaded)) tokens. "
            + "A session above \(count(shrink.chosen)) tokens fails on local until it is compacted or you switch back."
        if let largestLocalRequest {
            text += " Your largest recent local request was \(count(largestLocalRequest)) tokens."
        }
        return text
    }

    /// The largest request the traffic ring shows as served by the engine
    /// (a `local/…` target), in tokens.
    nonisolated static func largestLocalRequest(in entries: [TrafficEntry]) -> Int? {
        entries.compactMap { entry -> Int? in
            guard case .mapped(let target) = entry.routeType, target.hasPrefix("local/"),
                  let tokens = entry.inputTokens else { return nil }
            return tokens
        }.max()
    }

    /// 262,144 — grouped as the app's English text writes it, whatever the locale.
    nonisolated static func count(_ tokens: Int) -> String {
        tokens.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}
```

- [ ] **Step 4: Run to verify it passes.** Run the Verify command. Expected: the eight tests pass.

- [ ] **Step 5: Commit.**

```bash
git add ModelProxy/Views/StatusPopoverModels.swift ModelProxyTests/LocalModelMenuTests.swift
git commit -m "feat(popover): pure derivations of the local model menu"
```

```json:metadata
{"files": ["ModelProxy/Views/StatusPopoverModels.swift", "ModelProxyTests/LocalModelMenuTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/LocalModelMenuTests 2>&1 | tail -15", "acceptanceCriteria": ["one entry per model, first profile stands for it, reason when disabled", "checkmark, action and availability follow the table", "window question only for a known shrink, engine report wins, spec text"], "modelTier": "standard"}
```

---

### Task 7: The popover menu and the label during a load

**Goal:** Make the Splash chip the label of a menu of models, ask the window question, open Settings from the menu's two lines, and name the profile while it loads.

**Files:**
- Modify: `ModelProxy/Views/StatusPopover.swift` (after line 28; lines 430-440; after line 457; line 499)
- Modify: `ModelProxy/Views/StatusPopoverModels.swift:206-207`
- Test: `ModelProxyTests/MenuBarUITests.swift:335-337`
- Depends on: Tasks 4 and 6.

**Acceptance Criteria:**
- [ ] The chip is a menu: one item per model with a checkmark on the loaded one, a disabled item names its reason, and two lines open Settings (the second only while the `local` id is on).
- [ ] A choice that shrinks a known window raises a question with **Switch anyway** and **Cancel**; any other choice applies at once.
- [ ] The menu is disabled while the engine starts or stops; the chip reads `splash · starting · <profile>` while it loads.

**Verify:** `xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/MenuBarUITests 2>&1 | tail -15` → `lifecycleChipFaces` passes with the new text; the build of `StatusPopover.swift` succeeds; `** TEST SUCCEEDED **`.

> **Since this plan was written.** Task 4's fix rounds gave `SplashTabModel.select` three more required arguments: `installedVersion: String?`, `chip: SplashChip?` and `wiredLimitMB: Int` (`ModelProxy/Views/SplashTabView.swift`, `func select(`). The code below shows the old two; pass what the tab's picker passes (find its call), because a start verdict computed without them is wrong. Task 6's fix round keyed the checkmark by model (`checkedModelKey(_:in:)` replaced `isChecked(_:profile:)`) and gave `largestLocalRequest` its `servedModel:` argument; the code below carries both.

**Steps:**

- [ ] **Step 1: Write the failing test.** In `ModelProxyTests/MenuBarUITests.swift` replace lines 335-337 with:

```swift
        #expect(SplashLifecycleChip.face(
            for: .starting(profile: "p"), now: t0)
            == .init(symbolName: "circle.lefthalf.filled", text: "splash · starting · p", color: .secondary))
```

- [ ] **Step 2: Run to verify it fails.** Run the Verify command. Expected: `lifecycleChipFaces` fails on the starting text.

- [ ] **Step 3: The chip text.** In `ModelProxy/Views/StatusPopoverModels.swift` replace `        case .starting:` and the line after it (lines 206-207) with:

```swift
        case .starting(let profile):
            return .init(
                symbolName: "circle.lefthalf.filled", text: "splash · starting · \(profile)", color: .secondary)
```

- [ ] **Step 4: The menu.** In `ModelProxy/Views/StatusPopover.swift`:

  After line 28 (`    @State private var tick: Date = .now`) insert:

```swift
    /// The model menu's inputs and its pending question (spec 2026-12-26 §4.5-4.6).
    @State private var menuEntries: [LocalModelMenu.Entry] = []
    @State private var engineModels: [SplashModelInfo] = []
    @State private var windowShrink: LocalModelMenu.WindowShrink?
    @State private var showWindowShrink = false
```

  Replace `splashSection` (lines 430-440, doc comment included) with:

```swift
    /// The Splash chip is the label of a menu of models (spec 2026-12-26
    /// §4.5). The slow tick and the manager's state keep it current.
    @ViewBuilder
    private var splashSection: some View {
        HStack {
            Spacer(minLength: 0)
            splashMenu
        }
        .task(id: splashManager.state) { await refreshModelMenu() }
        .alert(
            "A smaller context window", isPresented: $showWindowShrink, presenting: windowShrink
        ) { shrink in
            Button("Switch anyway") { Task { await applyChoice(shrink.profileID) } }
            Button("Cancel", role: .cancel) {}
        } message: { shrink in
            Text(LocalModelMenu.windowShrinkMessage(
                shrink, largestLocalRequest: LocalModelMenu.largestLocalRequest(
                    in: trafficLog.entries,
                    servedModel: configStore.config.splash?.activeProfile?.model)))
        }
    }

    private var splashMenu: some View {
        let profiles = configStore.config.splash?.profiles ?? []
        return Menu {
            ForEach(menuEntries) { entry in
                Button {
                    choose(entry)
                } label: {
                    HStack(spacing: 6) {
                        ZStack {
                            Color.clear.frame(width: 12, height: 1)
                            if let profile = profiles.first(where: { $0.id == entry.id }),
                               LocalModelMenu.checkedModelKey(splashManager.state, in: profiles)
                                   == LocalModelMenu.modelKey(profile) {
                                Image(systemName: "checkmark")
                            }
                        }
                        Text(entry.title)
                        if let reason = entry.disabledReason {
                            Text(reason).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!entry.isEnabled)
                .help(entry.help)
            }
            Divider()
            Button("Manage models…") { openSettingsWindow() }
            if configStore.config.claudeSetup?.localIDEnabled == true {
                Button("Claude Code's window for local is set in Settings → Clients") { openSettingsWindow() }
            }
        } label: {
            splashChip(splashManager.state)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!LocalModelMenu.isAvailable(splashManager.state))
        .help("Choose the local model")
    }
```

  After the closing brace of `splashChip` (line 457) insert:

```swift

    /// The menu's inputs: the Splash tab's own verdict on each saved profile
    /// — files present, the advisor's blocking issue — with the installed
    /// version, chip and wired limit that tab reads, and what the engine
    /// reports (the loaded model's window).
    private func refreshModelMenu() async {
        let settings = configStore.config.splash
        let binary = SplashManager.resolvedBinaryPath(override: settings?.binaryPathOverride)
        let installed = await SplashInstaller.installedVersion(binaryPath: binary)
            .flatMap(SplashTabView.versionToken)
        let verdicts = SplashTabModel(manager: splashManager, settings: settings, persist: { _ in })
        let wiredLimitMB = WiredLimitService.liveWiredLimitMB()
        menuEntries = LocalModelMenu.entries(profiles: settings?.profiles ?? []) { profile in
            verdicts.startBlocker(
                for: profile, installedVersion: installed, chip: SplashChip.current,
                wiredLimitMB: wiredLimitMB)
        }
        engineModels = await SplashModelsClient().models(
            baseURL: SplashModelsClient.endpoint(port: settings?.port ?? 8123))
    }

    /// Choosing a model: the window question first when the switch shrinks a
    /// known window (spec §4.6), else the shared step at once.
    private func choose(_ entry: LocalModelMenu.Entry) {
        guard let chosen = configStore.config.splash?.profiles.first(where: { $0.id == entry.id }) else { return }
        let loaded = configStore.config.splash?.activeProfile
        if let shrink = LocalModelMenu.windowShrink(
            chosen: chosen, loaded: loaded,
            loadedWindow: LocalModelMenu.loadedWindow(profile: loaded, engineModels: engineModels)) {
            windowShrink = shrink
            showWindowShrink = true
            return
        }
        Task { await applyChoice(entry.id) }
    }

    /// The shared step (spec §4.4-4.5) on a copy of the saved settings: the
    /// choice is recorded, a running own child restarts onto it, and an
    /// engine that is off or crashed starts.
    private func applyChoice(_ profileID: UUID) async {
        let chooser = SplashTabModel(
            manager: splashManager, settings: configStore.config.splash,
            persist: SplashTabModel.standardPersist(configStore: configStore, proxyServer: proxyServer))
        await chooser.select(profileID: profileID, startIfOff: true)
    }

    /// Settings from the popover: the panel closes first (the gear's step).
    private func openSettingsWindow() {
        SettingsPresenter.shared.present(dismiss: { dismiss() }, open: { openSettings() })
    }
```

  Line 499 (`                    SettingsPresenter.shared.present(dismiss: { dismiss() }, open: { openSettings() })`) becomes `                    openSettingsWindow()`.

- [ ] **Step 5: Run to verify it passes.** Run the Verify command. Expected: `lifecycleChipFaces` passes; the build succeeds.

- [ ] **Step 6: Commit.**

```bash
git add ModelProxy/Views/StatusPopover.swift ModelProxy/Views/StatusPopoverModels.swift ModelProxyTests/MenuBarUITests.swift
git commit -m "feat(popover): the Splash chip is a menu of local models, with a question before a smaller window"
```

```json:metadata
{"files": ["ModelProxy/Views/StatusPopover.swift", "ModelProxy/Views/StatusPopoverModels.swift", "ModelProxyTests/MenuBarUITests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/MenuBarUITests 2>&1 | tail -15", "acceptanceCriteria": ["chip is a menu: per-model items with checkmark and reasons, two Settings lines", "window question on a known shrink with Switch anyway and Cancel", "menu disabled while starting or stopping; chip names the profile while loading"], "modelTier": "standard"}
```

---

### Task 8: Documentation

**Goal:** Record the feature page, the README and spec pointers, and mark the spec approved.

**Files:**
- Create: `docs/05-features/2026-12-26-local-model-binding.md`
- Modify: `docs/specs/2026-12-26-local-model-binding-design.md:4, 198`; `README.md:34` and before line 283; `docs/specs/2026-11-16-splash-lifecycle-design.md` (before line 198); `docs/specs/2026-11-23-claude-settings-configurator-design.md` (before line 231); `docs/00-AI-CONTEXT.md` (after line 146)
- Depends on: Tasks 1-7.

**Acceptance Criteria:**
- [ ] The feature page states the behaviour, the boundary cases and the tests; the README and both older specs say what changed; the AI context points at the page.
- [ ] The spec's status line says it is approved (2026-12-27, three §9 defaults kept) and its Change History has the row.

**Verify:** `grep -n 'loaded model' docs/05-features/2026-12-26-local-model-binding.md README.md docs/00-AI-CONTEXT.md | wc -l` → 3 (one on the page, two in the README); `grep -c '2026-12-26-local-model-binding.md' docs/00-AI-CONTEXT.md` → at least 1; `grep -n 'Status:' docs/specs/2026-12-26-local-model-binding-design.md` → the approved line.

**Steps:**

- [ ] **Step 1: The feature page.** Create `docs/05-features/2026-12-26-local-model-binding.md`:

```markdown
# The Loaded Local Model and the Popover Switcher

Spec: `docs/specs/2026-12-26-local-model-binding-design.md` (approved 2026-12-27). Plan: `docs/06-plans/2026-12-27-local-model-binding-plan.md`.

## Behaviour

| Where | What it does |
|---|---|
| A rule that points at the local engine | A target model of `local` means **the model loaded in the engine**. Any row may carry it: the `local` rule, a class rule, a disabled lever. Any other text is sent as written. |
| Routing tables | `AppConfig.resolvingLoadedModel` substitutes the active profile's model when `RoutingSnapshot` is built: at start, on reload, and for the Clients section. Backups are never touched. With no active profile the marker stays and the engine answers 404. |
| Migration 14 | At each load, a `local/…` target model on an engine row becomes `local`, enabled rows and disabled ones alike. A row written by hand reverts at the next launch. |
| The `local` rule | `ClaudeSetupLocalRule.sync` writes the marker; the Clients section shows `local → the loaded model (<id>) @ <vendor>` and calls a rule stale only when it carries another id or sits on another vendor. |
| A saved selection | A running own child restarts onto the chosen profile, with "keep running" on or off. An external instance is never signalled. Any other save (the toggle, a port edit, a deleted profile) reloads nothing with "keep running" off, as before. |
| Choosing a model | `SplashTabModel.select` is the one way: the tab's picker records and restarts; the popover's menu also starts an engine that is off or crashed. Choosing the model an own child already runs does nothing. |
| The popover's menu | The Splash chip is a menu: one item per model (the first profile of a model stands for it), disabled with its reason (`not downloaded`, or the advisor's), a checkmark on the model being loaded or running, `Manage models…`, and — while the `local` id is on — a line about the window in Settings → Clients. The menu is closed while the engine starts or stops. |
| The window question | Before a switch that shrinks a known window: "<Chosen> holds <W> tokens; <loaded> holds <L>. A session above <W> tokens fails on local until it is compacted or you switch back." plus the largest recent local request when the traffic ring holds one. Buttons: Switch anyway, Cancel. |
| A swap | While a swap ZGate started is in progress (a start that displaces an own child, until the state leaves `starting`), a local request fails with `502 Local target unreachable`: the rule's backups are skipped, an engine class rule stays eligible, and the failures do not count toward the ten-failure flip to the backup. A crash or a stop keeps the backup serving. |

## Key code

- `ModelProxy/Models/AppConfig.swift`: `loadedModelMarker`, `resolvingLoadedModel(in:vendors:loadedModel:)`.
- `ModelProxy/Proxy/RoutingSnapshot.swift`: reads the resolved mappings.
- `ModelProxy/Services/ConfigStore.swift`: migration 14. `ModelProxy/Services/ClaudeSetupModel.swift`: `ClaudeSetupLocalRule`.
- `ModelProxy/Views/SplashTabView.swift`: `SplashTabModel.select`, `shouldRestart`, `standardPersist`, `startBlocker`.
- `ModelProxy/Services/SplashManager.swift`: `isSwapping`. `ModelProxy/Proxy/LocalTarget.swift`, `ProxyForwarder.swift`, `RouterExtensions.swift`: the swap window.
- `ModelProxy/Views/StatusPopoverModels.swift`: `LocalModelMenu`. `ModelProxy/Views/StatusPopover.swift`: the menu.

## Tests

`LoadedModelResolutionTests`, `LocalModelMenuTests` (new); `ConfigMigrationTests`, `ClaudeSetupMigrationTests`, `ClaudeSetupRecommendationTests`, `SplashTabModelTests`, `SplashManagerTests`, `LocalTargetTests`, `MenuBarUITests` (extended). Filter each as `ZGateTests/<Suite>`.

## Change History

- 2026-12-27 — first version, with the implementation.
```

- [ ] **Step 2: The spec's status.** In `docs/specs/2026-12-26-local-model-binding-design.md` replace line 4 with:

```markdown
- **Status:** approved by the owner on 2026-12-27, as written and with the three §9 defaults kept
```

  and line 198 (`- 2026-12-26 — first draft.`) with:

```markdown
- 2026-12-26 — first draft.
- 2026-12-27 — approved by the owner, as written and with the three §9 defaults kept: a request fails during a swap ZGate started; choosing a model while the engine is off starts it; migration 14 converts hand-written `local/…` ids on engine rows.
```

- [ ] **Step 3: README.** On line 34 replace the cell text ``splash `local/qwen3.8-27b` `` with ``splash, the loaded model (the rule says `local`)``. Insert immediately before the line `### 4. Point Claude Code at ZGate`:

```markdown
### The local model behind `local`

In a routing rule, a target model of `local` on the local engine means **the model loaded in the engine**, whichever row carries it (2026-12-27). Switch models from the menu-bar popover: the Splash chip is a menu of the models on disk. The loaded model follows the selection at the next request; no rule is edited and no file rewritten. During a switch, a local request fails and is retried; it is never answered on the relay. Details: [`docs/05-features/2026-12-26-local-model-binding.md`](docs/05-features/2026-12-26-local-model-binding.md).

```

- [ ] **Step 4: The two older specs and the AI context.** In `docs/specs/2026-11-16-splash-lifecycle-design.md` insert immediately before the line `## 5. UI`:

```markdown
- **2026-12-27 (spec 2026-12-26 §4.4):** a saved selection now reaches an engine that is ZGate's own child with keep-running off too: it restarts onto the active profile. An external instance is never signalled, whatever the toggle says — with keep-running on, the choice is recorded and nothing is started. See `docs/05-features/2026-12-26-local-model-binding.md`.

```

  In `docs/specs/2026-11-23-claude-settings-configurator-design.md` insert immediately before the line `## Data model`:

```markdown
- **2026-12-27 (spec 2026-12-26 §4.3):** the `local` rule's target model is the marker `local`, never a model id. The router substitutes the loaded model when it builds its tables, so the row follows the active profile without being rewritten. The rule is stale when it carries another id or sits on another vendor; the section offers to point it at the loaded model. See `docs/05-features/2026-12-26-local-model-binding.md`.

```

  In `docs/00-AI-CONTEXT.md` insert after line 146 (the sentence that ends with `` `docs/05-features/2026-12-15-splash-kv-cache-context.md`.``):

```markdown
The local model behind `local`, the popover's model menu and the swap window: `docs/05-features/2026-12-26-local-model-binding.md`.
```

- [ ] **Step 5: Verify.** Run the two commands under **Verify**.

- [ ] **Step 6: Commit.**

```bash
git add docs/05-features/2026-12-26-local-model-binding.md docs/specs/2026-12-26-local-model-binding-design.md docs/specs/2026-11-16-splash-lifecycle-design.md docs/specs/2026-11-23-claude-settings-configurator-design.md docs/00-AI-CONTEXT.md README.md
git commit -m "docs: the loaded local model and the popover switcher"
```

```json:metadata
{"files": ["docs/05-features/2026-12-26-local-model-binding.md", "docs/specs/2026-12-26-local-model-binding-design.md", "docs/specs/2026-11-16-splash-lifecycle-design.md", "docs/specs/2026-11-23-claude-settings-configurator-design.md", "docs/00-AI-CONTEXT.md", "README.md"], "verifyCommand": "grep -n 'loaded model' docs/05-features/2026-12-26-local-model-binding.md README.md docs/00-AI-CONTEXT.md | wc -l", "acceptanceCriteria": ["feature page, README, both older specs and the AI context updated", "spec marked approved with its Change History row"], "modelTier": "mechanical"}
```

---

### Task 9: One verification script for the whole plan

**Goal:** Run every suite the plan touches once, one tally line each.

**Files:**
- Create (outside the repository): `/tmp/zgate-local-model-binding-verify.sh`
- Depends on: Tasks 1-8.

**Acceptance Criteria:**
- [ ] The script prints one line per suite and a tally; every suite passes, or a failure is fixed in its owning task before the plan is called done.

**Verify:** `sh /tmp/zgate-local-model-binding-verify.sh` → ten `PASS` lines and `TALLY TOTAL: 10 suites, 0 failed`.

**Steps:**

- [ ] **Step 1: Write the script.**

```sh
#!/bin/sh
# Every suite the local-model plan touches; one tally line each. Run once per change.
cd /Volumes/ssd/github/zgate || exit 1
FAILED=0
for SUITE in LoadedModelResolutionTests LocalModelMenuTests ConfigMigrationTests \
             ClaudeSetupMigrationTests ClaudeSetupRecommendationTests SplashTabModelTests \
             SplashManagerTests LocalTargetTests RouterTests MenuBarUITests; do
  LOG=/tmp/zgate-local-model-binding-$SUITE.log
  if xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' \
       -only-testing:ZGateTests/$SUITE > "$LOG" 2>&1 && grep -q 'TEST SUCCEEDED' "$LOG"; then
    echo "PASS  $SUITE"
  else
    echo "FAIL  $SUITE  ($LOG)"
    FAILED=$((FAILED + 1))
  fi
done
echo "TALLY TOTAL: 10 suites, $FAILED failed"
[ "$FAILED" -eq 0 ]
```

- [ ] **Step 2: Run it.** Expected: ten `PASS` lines, `TALLY TOTAL: 10 suites, 0 failed`. A suite that is red here and green alone is the target's known flakiness: run it alone and keep its log. A suite that is red alone is a regression: fix it in the owning task and run the script again.

- [ ] **Step 3: Commit.** Nothing in the repository changed; there is no commit.

```json:metadata
{"files": [], "verifyCommand": "sh /tmp/zgate-local-model-binding-verify.sh", "acceptanceCriteria": ["ten PASS lines and TALLY TOTAL: 10 suites, 0 failed"], "modelTier": "mechanical"}
```

---

## Live check (the owner's word for the GPU; not a task)

After a release build is installed, and only once the owner says the engine may start: open the popover and walk spec §4.8. After each switch, the probe below prints the model that answered — it must be the chosen model's id, and during the switch it must answer 502, never a relay model.

```bash
curl -s 127.0.0.1:8787/v1/messages -H 'x-api-key: probe' -H 'anthropic-version: 2023-06-01' \
  -d '{"model":"local","max_tokens":8,"messages":[{"role":"user","content":"x"}]}' | cut -c1-300
```

## Plan self-review

**Spec coverage:** §4.1 and §4.2 → Task 1; §4.3 → Tasks 2 and 3; §4.4 and §4.5's "records" → Task 4; §4.7 → Task 5; §4.5's derivations and §4.6 → Task 6; §4.5's view and the label during a load → Task 7; §8 → Task 8; §6 → Task 9 and the live check; §5's boundary cases are pinned by `withoutAnActiveProfileTheMarkerStays`, `aPinnedIdAndAnotherLoopbackVendorAreUntouched`, `aChoiceRecordedElsewhereMovesOnlyTheActiveProfile`, `theWindowQuestionIsAskedOnlyForAKnownShrink` and `migration14LeavesAnotherLoopbackVendorAlone`.

**Type consistency:** `AppConfig.loadedModelMarker` and `resolvingLoadedModel(in:vendors:loadedModel:)` (Task 1) are used in Tasks 2, 3 and 5. `SplashTabModel.select(profileID:startIfOff:)`, `follow(activeProfileID:)`, `standardPersist(configStore:proxyServer:)`, `shouldRestart(_:keepRunning:)`, `routingFollows(before:after:ruleMoved:)` and `startBlocker(for:installedVersion:chip:wiredLimitMB:fileSizeAt:)` (Task 4) are used in Tasks 6 and 7. `SplashManager.isSwapping` (Task 5) is read in `ModelProxyApp`. `LocalModelMenu.Entry`, `Action`, `WindowShrink`, `entries(profiles:startBlocker:)`, `isChecked(_:profile:)`, `windowShrink(chosen:loaded:loadedWindow:)`, `loadedWindow(profile:engineModels:)`, `windowShrinkMessage(_:largestLocalRequest:)`, `largestLocalRequest(in:)` and `count(_:)` (Task 6) are used in Task 7.

**Review Focus:** each of the six lines names the test that pins it, in the task that owns the code.
