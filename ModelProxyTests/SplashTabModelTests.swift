import Foundation
import Testing
@testable import ZGate

@Suite @MainActor struct SplashTabModelTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func stateLineFormats() {
        #expect(SplashTabModel.stateLine(
            .running(profile: "p", since: t0, adopted: false), now: t0.addingTimeInterval(7_980))
            == "running · p · 2h 13m")
        #expect(SplashTabModel.stateLine(
            .running(profile: "p", since: t0, adopted: true), now: t0)
            == "running · p · external")
        #expect(SplashTabModel.stateLine(.starting(profile: "p"), now: t0) == "starting · p")
        #expect(SplashTabModel.stateLine(
            .crashed(profile: "p", lastExit: 1, nextRetry: t0.addingTimeInterval(12.4)), now: t0)
            == "crashed · exit 1 · retry in 12 s")
        #expect(SplashTabModel.stateLine(.stopped, now: t0) == "stopped")
        #expect(SplashTabModel.stateLine(.stopping, now: t0) == "stopping…")
    }

    @Test func buttonStatesFollowOwnership() {
        let owned = SplashTabModel.buttonStates(.running(profile: "p", since: t0, adopted: false))
        #expect(owned == (start: false, stop: true, restart: true))
        let adopted = SplashTabModel.buttonStates(.running(profile: "p", since: t0, adopted: true))
        #expect(adopted.stop == false)
        let stopped = SplashTabModel.buttonStates(.stopped)
        #expect(stopped == (start: true, stop: false, restart: false))
        let crashed = SplashTabModel.buttonStates(.crashed(profile: "p", lastExit: 1, nextRetry: nil))
        #expect(crashed.start && crashed.restart)
    }

    @Test func savePersistsAssembledSettings() async throws {
        // real manager with inert seams (probe false, no binary needed while stopped)
        let manager = SplashManager(
            binaryPathProvider: { URL(fileURLWithPath: "/nonexistent") },
            clock: ManualSplashClock(), probe: { _ in false })
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager, settings: SplashSettings.defaultSeeded(),
            persist: { persisted.append($0) })
        model.keepRunning = false
        model.profiles[0].name = "renamed"
        try await model.saveAndApply()
        #expect(persisted.count == 1)
        #expect(persisted[0].keepRunning == false)
        #expect(persisted[0].profiles[0].name == "renamed")
        #expect(manager.state == .stopped)   // save alone doesn't start anything
    }

    /// Review finding 2 (2026-11-18 wave): an invalid (mid-typing) port must
    /// never reach the config — saveAndApply is a no-op until the port is
    /// valid, whatever caller invoked it.
    @Test func saveAndApplyIgnoresInvalidPort() async throws {
        let manager = SplashManager(
            binaryPathProvider: { URL(fileURLWithPath: "/nonexistent") },
            clock: ManualSplashClock(), probe: { _ in false })
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager, settings: SplashSettings.defaultSeeded(),
            persist: { persisted.append($0) })
        model.port = 81   // mid-typing "81": parseable Int, invalid port
        try await model.saveAndApply()
        #expect(persisted.isEmpty)   // nothing written, nothing applied
        model.port = 8123
        try await model.saveAndApply()
        #expect(persisted.count == 1 && persisted[0].port == 8123)
    }

    @Test func extraArgsSplitOnWhitespace() {
        #expect(SplashProfile.parseExtraArgs(
            "--persistent-cache   --max-cache-disk 20G")
            == ["--persistent-cache", "--max-cache-disk", "20G"])
        #expect(SplashProfile.parseExtraArgs("  ") == [])
    }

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

    @Test func installLineComposes() {
        #expect(SplashTabModel.installLine(
            chip: "M2 Max", variant: "fork", repo: "paperniuk/splash",
            installed: "1.6.2-m1", latest: "1.6.2-m1")
            == "M2 Max · fork · paperniuk/splash · 1.6.2-m1 installed · 1.6.2-m1 available")
        #expect(SplashTabModel.installLine(
            chip: "M2 Max", variant: "fork", repo: "paperniuk/splash", installed: nil, latest: nil)
            == "M2 Max · fork · paperniuk/splash · not installed")
        // Equal versions (and unparseable tokens, below) never append a verdict.
        #expect(SplashTabModel.installLine(
            chip: "M2 Max", variant: "fork", repo: "paperniuk/splash",
            installed: "unknown", latest: "1.7.0-m1")
            == "M2 Max · fork · paperniuk/splash · unknown installed · 1.7.0-m1 available")
    }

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
        await manager.start(profile: a)
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))

        await select(model,b.id, startIfOff: false)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(persisted.last?.keepRunning == false)
        #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    /// A start in flight is parked in the pending-update gate, where no state
    /// says so yet: the old engine still runs. A choice made there is saved
    /// like any other, and its start supersedes the parked one: the engine
    /// ends on the model the record names. The popover's menu is closed
    /// meanwhile; the tab's picker is where such a choice comes from.
    @Test func aChoiceDuringAStartInFlightIsSavedAndSupersedesIt() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        let c = SplashProfile(name: "c", model: "m-c")
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b, c]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)
        let runningA = SplashState.running(profile: "a", since: manager.stateRunningSince!, adopted: false)
        #expect(manager.state == runningA)

        // The gate parks the first choice's start only: a second one that
        // entered it would have to be released for this test to end.
        let gate = OneShotGate()
        var gateCalls = 0
        manager.preStartUpdateGate = {
            gateCalls += 1
            if gateCalls == 1 { await gate.park() }
            return true
        }
        let first = Task { await self.select(model, b.id, startIfOff: false) }
        let parkedBy = Date().addingTimeInterval(5)
        while !gate.parked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(gate.parked)
        #expect(manager.startInFlight)   // visible before the gate, while no state says so
        #expect(manager.state == runningA)

        await select(model, c.id, startIfOff: false)
        #expect(persisted.count == 2)   // saved like any other choice
        #expect(persisted.last?.activeProfileID == c.id)
        #expect(model.activeProfileID == c.id)
        #expect(manager.launchCount == 1)
        #expect(manager.state == runningA)   // the parked start still holds the launch

        gate.open()
        await first.value
        // One replacement, launched for the later choice.
        try #expect(manager.state == .running(profile: "c", since: manager.stateRunningSince!, adopted: false))
        #expect(manager.launchCount == 2)
        #expect(!manager.startInFlight)
        await manager.stop()
    }

    /// A moving save meets a parked start: it persists the record and its
    /// restart supersedes, so the engine ends on the saved profile.
    @Test func aMovingSaveDuringAStartInFlightIsSavedAndSupersedesIt() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)
        let runningA = SplashState.running(profile: "a", since: manager.stateRunningSince!, adopted: false)

        // The tab's Restart button parks in the gate. The gate parks the
        // first start only: a second one that entered it would have to be
        // released for this test to end.
        let gate = OneShotGate()
        var gateCalls = 0
        manager.preStartUpdateGate = {
            gateCalls += 1
            if gateCalls == 1 { await gate.park() }
            return true
        }
        let parked = Task { await manager.restart(profile: a) }
        let parkedStartBy = Date().addingTimeInterval(5)
        while !gate.parked, Date() < parkedStartBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(gate.parked)
        #expect(manager.startInFlight)

        let added = SplashProfile(name: "c", model: "m-c")
        await model.saveProfile(added, activateWhenNew: true, installedVersion: nil, chip: nil, wiredLimitMB: 0)
        #expect(persisted.count == 1)
        #expect(persisted.last?.activeProfileID == added.id)
        #expect(manager.launchCount == 1)
        #expect(manager.state == runningA)   // the parked start still holds the launch

        gate.open()
        await parked.value
        // One replacement, launched for the saved profile.
        try #expect(manager.state == .running(profile: "c", since: manager.stateRunningSince!, adopted: false))
        #expect(manager.launchCount == 2)
        #expect(!manager.startInFlight)
        await manager.stop()
    }

    @Test func anExternalInstanceIsNeverSignalled() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        let settings = SplashSettings(keepRunning: true, activeProfileID: a.id, profiles: [a, b])
        await manager.configure(settings: settings)   // the port answers: adopted, no child
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: true))
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(manager: manager, settings: settings, persist: { persisted.append($0) })

        await select(model,b.id, startIfOff: true)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.child == nil && manager.launchCount == 0)
        guard case .running(_, _, true) = manager.state else {
            Issue.record("the external instance was replaced")
            return
        }
        await manager.stop()   // stands the adopted monitor down
    }

    @Test func withTheEngineOffTheTabRecordsOnlyAndTheMenuStarts() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })

        await select(model,b.id, startIfOff: false)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.state == .stopped && manager.launchCount == 0)

        await select(model,a.id, startIfOff: true)
        #expect(persisted.last?.activeProfileID == a.id)
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func choosingTheModelAnOwnChildRunsRestartsNothing() async throws {
        let manager = stubManager()
        let a = SplashProfile(name: "a", model: "m-a")
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        await select(model,a.id, startIfOff: true)
        #expect(manager.launchCount == 1)
        #expect(persisted.isEmpty)
        await manager.stop()
    }

    @Test func aSaveThatIsNotASelectionNeverReloadsAnOwnChild() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { _ in })
        await manager.start(profile: a)

        await model.saveAndApply()   // the toggle, a port edit, a deleted profile
        #expect(manager.launchCount == 1)
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func anUnknownProfileAndAMidEditPortChangeNothing() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await select(model,UUID(), startIfOff: true)
        #expect(model.activeProfileID == a.id && manager.launchCount == 0)

        model.port = 81   // mid-typing: parseable, invalid
        await select(model,b.id, startIfOff: true)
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

    // MARK: A profile save that moves the loaded profile (fix round on Task 4)

    @Test func addingAProfileThatBecomesActiveRestartsARunningOwnChild() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        await saveProfile(model,b, activateWhenNew: true)   // the preset sheet's add
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.launchCount == 2)
        #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func editingTheActiveProfilesModelRestartsARunningOwnChild() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        var edited = a
        edited.model = "local/other"
        await saveProfile(model,edited, activateWhenNew: false)   // the profile editor's save
        #expect(persisted.last?.profiles.first?.model == "local/other")
        #expect(manager.launchCount == 2)
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func anyOtherProfileSaveRestartsNothing() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        await saveProfile(model,SplashProfile(name: "c", model: "local/c"), activateWhenNew: false)   // added, not active
        var edited = b
        edited.model = "local/other"                    // a non-active profile
        await saveProfile(model,edited, activateWhenNew: false)
        var renamed = a
        renamed.name = "renamed"                        // the active profile's name
        await saveProfile(model,renamed, activateWhenNew: false)
        #expect(persisted.count == 3)                   // each save lands, as before
        #expect(manager.launchCount == 1)               // and none reloads
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func addingAProfileSignalsNoExternalInstance() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        let settings = SplashSettings(keepRunning: true, activeProfileID: a.id, profiles: [a])
        await manager.configure(settings: settings)   // the port answers: adopted, no child
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(manager: manager, settings: settings, persist: { persisted.append($0) })

        await saveProfile(model,b, activateWhenNew: true)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.child == nil && manager.launchCount == 0)
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: true))
        await manager.stop()   // stands the adopted monitor down
    }

    @Test func aProfileSaveStartsAnOffEngineOnlyWithKeepRunningOn() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let off = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        await saveProfile(off,b, activateWhenNew: true)
        #expect(persisted.last?.activeProfileID == b.id && manager.launchCount == 0)   // recorded, not started

        let kept = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: true, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        await saveProfile(kept,b, activateWhenNew: true)
        #expect(manager.launchCount == 1)
        #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func aProfileSaveLandsWithAMidEditPortAndRelaunchesNothing() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        model.port = 81   // mid-typing: parseable, invalid
        await saveProfile(model,b, activateWhenNew: true)
        #expect(persisted.last?.activeProfileID == b.id && persisted.last?.port == 81)   // the save lands, as before
        #expect(manager.launchCount == 1)   // a mid-edit port never relaunches
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    // MARK: A profile save relaunches only onto a profile that can start (fix round 2 on Task 4)

    /// `saveProfile` as the tab calls it with no binary and no chip known,
    /// and with no preset file on disk: a custom profile can start, a
    /// preset profile cannot.
    private func saveProfile(_ tab: SplashTabModel, _ profile: SplashProfile, activateWhenNew: Bool) async {
        await tab.saveProfile(
            profile, activateWhenNew: activateWhenNew, installedVersion: nil,
            chip: nil, wiredLimitMB: 0, fileSizeAt: { _ in nil })
    }

    /// With "keep running" on every applied change relaunches — but a
    /// profile save that leaves the loaded model where it is is not one.
    @Test func anyOtherProfileSaveRestartsNothingWithKeepRunningOn() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: true, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        var renamed = a
        renamed.name = "renamed"
        await saveProfile(model, renamed, activateWhenNew: false)
        await saveProfile(model, SplashProfile(name: "c", model: "local/c"), activateWhenNew: false)
        var edited = b
        edited.model = "local/other"
        await saveProfile(model, edited, activateWhenNew: false)
        #expect(persisted.count == 3)
        #expect(manager.launchCount == 1)   // never reloaded
        #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))

        await manager.stop()   // the user's Stop leaves the toggle on
        renamed.name = "renamed again"
        await saveProfile(model, renamed, activateWhenNew: false)
        #expect(persisted.count == 4 && manager.launchCount == 1 && manager.state == .stopped)   // and no save undoes it
    }

    /// The preset sheet's add starts the new profile's download. A profile
    /// that cannot start is added non-active: the record stays where it is,
    /// and a running own child is not signalled.
    @Test func addingAPresetThatCannotStartLeavesARunningOwnChildAlone() async {
        for keepRunning in [false, true] {   // with the toggle on, every other save relaunches
            let manager = stubManager()
            let a = SplashProfile(name: "a", model: "local/a")
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: a.id, profiles: [a]),
                persist: { persisted.append($0) })
            await manager.start(profile: a)
            let preset = SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))!

            await saveProfile(model, preset, activateWhenNew: true)
            #expect(persisted.count == 1 && persisted.last?.activeProfileID == a.id)   // added, non-active
            #expect(persisted.last?.profiles.contains { $0.id == preset.id } == true)
            #expect(manager.launchCount == 1)
            #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    /// With "keep running" on, the save itself restarts an off engine onto
    /// the selection; the menu's start must not add a second one.
    @Test func selectLaunchesAnOffEngineOnceWithKeepRunningOn() async {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: true, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })

        await select(model,b.id, startIfOff: true)
        #expect(persisted.last?.activeProfileID == b.id)
        #expect(manager.launchCount == 1)
        #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    @Test func anOwnChildServesWhileItRunsOrLoads() {
        #expect(SplashTabModel.ownChildServes(.starting(profile: "p")))
        #expect(SplashTabModel.ownChildServes(.running(profile: "p", since: t0, adopted: false)))
        // An external instance is not ours to wait on.
        #expect(!SplashTabModel.ownChildServes(.running(profile: "p", since: t0, adopted: true)))
        #expect(!SplashTabModel.ownChildServes(.stopped) && !SplashTabModel.ownChildServes(.stopping))
        #expect(!SplashTabModel.ownChildServes(.crashed(profile: "p", lastExit: 1, nextRetry: nil)))
    }

    @Test func selectingTheProfileAnOwnChildIsStillLoadingDoesNothing() async {
        let probe = SplashProbeSwitch()
        let manager = SplashManager(
            binaryPathProvider: { try writeSplashStub() }, clock: ManualSplashClock(),
            probe: { _ in await probe.answers() })
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })

        let loading = Task { await manager.start(profile: a) }
        while manager.state == .stopped { await Task.yield() }   // launched, not answering yet
        await select(model,a.id, startIfOff: true)
        #expect(persisted.isEmpty && manager.launchCount == 1)   // no save, no reload

        await probe.startAnswering()
        await loading.value
        await manager.stop()
    }

    // MARK: A selection never stops an own child for a start that cannot happen (fix round 3 on Task 4)

    /// `select` as the tab calls it with no binary and no chip known, and
    /// with no preset file on disk: a custom profile can start, a preset
    /// profile cannot.
    private func select(_ tab: SplashTabModel, _ profileID: UUID, startIfOff: Bool) async {
        await tab.select(
            profileID: profileID, startIfOff: startIfOff, installedVersion: nil,
            chip: nil, wiredLimitMB: 0, fileSizeAt: { _ in nil })
    }

    /// The popover's menu asks for a start as well as the choice. While an
    /// own child serves the previous model, a choice onto a profile that
    /// cannot start is neither recorded nor signalled, whatever the toggle.
    @Test func selectingOntoAPresetThatCannotStartSparesARunningOwnChild() async {
        let preset = SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))!
        for keepRunning in [false, true] {
            let manager = stubManager()
            let a = SplashProfile(name: "a", model: "local/a")
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: a.id, profiles: [a, preset]),
                persist: { persisted.append($0) })
            await manager.start(profile: a)

            await select(model, preset.id, startIfOff: true)
            #expect(persisted.isEmpty && model.settings().activeProfileID == a.id)   // nothing is saved
            #expect(manager.launchCount == 1)
            #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    // MARK: A loading own child keeps its readiness watch; the record stays off a profile that cannot start (fix round 4 on Task 4)

    /// A manager whose children are the stub process, held in `.starting` by
    /// a probe the test switches on.
    private func loadingManager(_ probe: SplashProbeSwitch) -> SplashManager {
        SplashManager(
            binaryPathProvider: { try writeSplashStub() }, clock: ManualSplashClock(),
            probe: { _ in await probe.answers() })
    }

    /// The preset no test downloads: no file answers the tab's size lookup,
    /// so the tab says it cannot start.
    private func noFilePreset() -> SplashProfile {
        SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))!
    }

    /// With "keep running" off, a choice onto a profile that cannot start is
    /// neither recorded nor signalled while an own child is still loading.
    @Test func selectingOntoAPresetThatCannotStartSparesALoadingOwnChild() async {
        let probe = SplashProbeSwitch()
        let manager = loadingManager(probe)
        let preset = noFilePreset()
        let (a, _) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, preset]),
            persist: { persisted.append($0) })

        let loading = Task { await manager.start(profile: a) }
        while manager.state == .stopped { await Task.yield() }   // launched, not answering yet
        await select(model, preset.id, startIfOff: true)
        #expect(persisted.isEmpty && model.settings().activeProfileID == a.id)   // nothing is saved
        #expect(manager.launchCount == 1 && manager.state == .starting(profile: "a"))   // nothing is signalled

        await probe.startAnswering()
        await loading.value
        if case .running(profile: "a", _, adopted: false) = manager.state {} else {
            Issue.record("expected the child to come up running a, got \(manager.state)")
        }
        await manager.stop()
    }

    /// The preset sheet's add lands while an own child is still loading: the
    /// preset is persisted non-active, and the child is left to come up.
    @Test func addingAPresetThatCannotStartSparesALoadingOwnChild() async {
        let probe = SplashProbeSwitch()
        let manager = loadingManager(probe)
        let preset = noFilePreset()
        let (a, _) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })

        let loading = Task { await manager.start(profile: a) }
        while manager.state == .stopped { await Task.yield() }   // launched, not answering yet
        await saveProfile(model, preset, activateWhenNew: true)
        #expect(persisted.count == 1 && persisted.last?.activeProfileID == a.id)   // persisted, non-active
        #expect(persisted.last?.profiles.contains { $0.id == preset.id } == true)
        #expect(manager.launchCount == 1 && manager.state == .starting(profile: "a"))

        await probe.startAnswering()
        await loading.value
        if case .running(profile: "a", _, adopted: false) = manager.state {} else {
            Issue.record("expected the child to come up running a, got \(manager.state)")
        }
        await manager.stop()
    }

    /// A save that keeps the record where it is still reaches the manager
    /// with the toggle off. That must not stand a loading child's readiness
    /// watch down — only the toggle turning off does — or nothing would ever
    /// notice the engine coming up.
    @Test func aProfileSaveThatKeepsTheRecordSparesALoadingOwnChildsWatch() async {
        let probe = SplashProbeSwitch()
        let manager = loadingManager(probe)
        let (a, _) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })

        let loading = Task { await manager.start(profile: a) }
        while manager.state == .stopped { await Task.yield() }   // launched, not answering yet
        var renamed = a
        renamed.name = "renamed"
        await saveProfile(model, renamed, activateWhenNew: false)
        #expect(persisted.count == 1 && manager.launchCount == 1)
        #expect(manager.state == .starting(profile: "a"))   // still loading: neither stopped nor relaunched

        await probe.startAnswering()
        await loading.value
        if case .running(profile: "a", _, adopted: false) = manager.state {} else {
            Issue.record("expected the child to come up running a, got \(manager.state)")
        }
        await manager.stop()
    }

    /// With the engine off, a choice onto a profile that cannot start is
    /// recorded like any other, and the popover's menu still asks for the
    /// start. `modelDir` set keeps the manager's own missing-files guard
    /// quiet, so the stub launches; the tab's verdict comes from an
    /// installed Splash older than the preset needs.
    @Test func selectingOntoAProfileThatCannotStartStillStartsAnOffEngine() async {
        var blocked = SplashProfile.fromPreset(SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL"))!
        blocked.modelDir = "/tmp/any.gguf"
        let manager = stubManager()
        let (a, _) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, blocked]),
            persist: { persisted.append($0) })
        #expect(model.startBlocker(
            for: blocked, installedVersion: "1.7.3-m1", chip: nil, wiredLimitMB: 0) != nil)

        await model.select(
            profileID: blocked.id, startIfOff: true, installedVersion: "1.7.3-m1",
            chip: nil, wiredLimitMB: 0)
        #expect(persisted.count == 1 && persisted.last?.activeProfileID == blocked.id)   // recorded, as before
        #expect(manager.launchCount == 1)   // and the start attempted
        await manager.stop()
    }

    /// Deleting the active profile empties the record while an own child
    /// keeps running. A preset added then cannot start, so it does not
    /// become the active one either.
    @Test func addingAPresetThatCannotStartStaysNonActiveWithNoRecordOverARunningOwnChild() async {
        let manager = stubManager()
        let a = SplashProfile(name: "a", model: "local/a")
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)
        model.deleteProfile(id: a.id)
        let preset = noFilePreset()

        await saveProfile(model, preset, activateWhenNew: false)   // added where no profile is active
        #expect(persisted.count == 1 && persisted.last?.activeProfileID == nil)   // the record stays empty
        #expect(persisted.last?.profiles.contains { $0.id == preset.id } == true)
        #expect(manager.launchCount == 1)
        if case .running(profile: "a", _, adopted: false) = manager.state {} else {
            Issue.record("expected the child to come up running a, got \(manager.state)")
        }
        await manager.stop()
    }

    // MARK: The non-active rule holds only while an own child runs or loads (fix round 5 on Task 4)

    /// With the engine off, an added profile becomes the active one as
    /// before this plan, download or no download: the first-run flow is add,
    /// wait for the download, Start. Nothing is launched for it, whatever
    /// the toggle.
    @Test func addingAPresetThatCannotStartBecomesActiveWithTheEngineOff() async {
        let preset = noFilePreset()
        for keepRunning in [false, true] {
            let manager = stubManager()
            let a = SplashProfile(name: "a", model: "local/a")
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: a.id, profiles: [a]),
                persist: { persisted.append($0) })

            await saveProfile(model, preset, activateWhenNew: true)
            #expect(persisted.count == 1 && persisted.last?.activeProfileID == preset.id)   // active, as before
            #expect(persisted.last?.profiles.contains { $0.id == preset.id } == true)
            #expect(manager.launchCount == 0 && manager.state == .stopped)   // nothing is launched
        }
    }

    // MARK: The fix wave after the final review

    /// Bounded wait for the stub's first stdout line: the script is
    /// executing, so a stop sent now finds a child to park in its grace.
    private func waitForStubUp(_ manager: SplashManager) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !manager.log.lines.contains("stub up"), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Two profiles of one model are one entry of the popover's menu: the
    /// second is the active one and the one an own child serves. Choosing
    /// the first is choosing that entry — the model the child already
    /// serves — so nothing is saved and nothing reloads.
    @Test func choosingEitherProfileOfTheModelAnOwnChildServesSavesNothing() async throws {
        let manager = stubManager()
        let first = SplashProfile(name: "first", model: "local/one")
        let second = SplashProfile(name: "second", model: "local/one")
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: second.id, profiles: [first, second]),
            persist: { persisted.append($0) })
        await manager.start(profile: second)

        await select(model, first.id, startIfOff: true)
        #expect(persisted.isEmpty && manager.launchCount == 1)   // no save, no reload
        #expect(model.activeProfileID == second.id)
        try #expect(manager.state == .running(profile: "second", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    /// The record on one model, the child on another — what a start that
    /// outlived its choice leaves. Choosing the record's profile is choosing
    /// a model the child does not serve: the engine restarts onto it.
    @Test func choosingTheRecordedProfileWhileTheChildServesAnotherModelRestartsOntoIt() async throws {
        let manager = stubManager()
        let b = SplashProfile(name: "b", model: "m-b")
        let c = SplashProfile(name: "c", model: "m-c")
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: c.id, profiles: [b, c]),
            persist: { persisted.append($0) })
        await manager.start(profile: b)

        await select(model, c.id, startIfOff: false)
        #expect(persisted.count == 1 && persisted.last?.activeProfileID == c.id)
        #expect(manager.launchCount == 2)
        try #expect(manager.state == .running(profile: "c", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    /// A start in flight spans its stop grace: the state says `.stopping`,
    /// which no selection restarts from. A picker choice made in the grace
    /// must still reach the engine — with the toggle off the restart
    /// supersedes the start in flight, and the engine ends on the choice,
    /// not on the model that start was asked for. A choice onto a profile
    /// that cannot start is refused there as well: the record would name
    /// what no engine serves.
    @Test func aPickerChoiceInTheStopGraceEndsOnTheChoiceWithKeepRunningOff() async throws {
        let clock = GatedSplashClock()
        let ignoreTerm = LockedBox(value: true)
        let manager = SplashManager(
            binaryPathProvider: { try! writeSplashStub(ignoreTerm: ignoreTerm.load()) },
            clock: clock, probe: { _ in true })
        let (a, b) = twoProfiles()
        let c = SplashProfile(name: "c", model: "m-c")
        let preset = noFilePreset()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b, c, preset]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)
        try await waitForStubUp(manager)
        ignoreTerm.store(false)          // the engines to come obey TERM

        // The first choice's start parks in its stop grace: the gated first
        // clock sleep. The old engine ignores TERM, so it is still there.
        let first = Task { await self.select(model, b.id, startIfOff: false) }
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(clock.gateParked)
        #expect(manager.state == .stopping)
        #expect(manager.startInFlight)   // up through the grace

        await select(model, c.id, startIfOff: false)
        #expect(persisted.count == 2 && persisted.last?.activeProfileID == c.id)
        #expect(manager.launchCount == 1)   // nothing runs on its own

        await select(model, preset.id, startIfOff: false)
        #expect(persisted.count == 2 && model.activeProfileID == c.id)   // refused: nothing is saved

        clock.openGate()
        await first.value
        // One replacement, launched for the later choice.
        #expect(manager.launchCount == 2)
        try #expect(manager.state == .running(profile: "c", since: manager.stateRunningSince!, adopted: false))
        #expect(!manager.startInFlight)
        await manager.stop()
    }

    /// The delete confirmation as the tab runs it, with either toggle.
    /// Deleting the profile an own child serves is a selection: the record
    /// falls to the first profile left, and the engine restarts onto it.
    @Test func deletingTheProfileAnOwnChildServesMovesTheRecordAndTheEngine() async throws {
        for keepRunning in [false, true] {
            let manager = stubManager()
            let (a, b) = twoProfiles()
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: a.id, profiles: [a, b]),
                persist: { persisted.append($0) })
            await manager.start(profile: a)

            await model.deleteAndApply(a)
            #expect(persisted.count == 1 && persisted.last?.activeProfile?.id == b.id)   // the record follows
            #expect(persisted.last?.profiles.map(\.id) == [b.id])
            #expect(manager.launchCount == 2)   // and the engine follows the record
            try #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    /// No profile is left: nothing can be selected, so the engine stops —
    /// with the toggle on too, since there is nothing left to keep running.
    @Test func deletingTheLastProfileStopsTheEngineThatServedIt() async throws {
        for keepRunning in [false, true] {
            let manager = stubManager()
            let (a, _) = twoProfiles()
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: a.id, profiles: [a]),
                persist: { persisted.append($0) })
            await manager.start(profile: a)

            await model.deleteAndApply(a)
            #expect(persisted.count == 1 && persisted.last?.profiles.isEmpty == true)
            #expect(manager.launchCount == 1)   // nothing is launched
            #expect(manager.state == .stopped && manager.child == nil)
        }
    }

    /// Another profile of the same model is the record once the served one
    /// is deleted: the engine serves that model already, so it keeps
    /// running.
    @Test func deletingTheServedProfileLeavesItsTwinRunning() async throws {
        for keepRunning in [false, true] {
            let manager = stubManager()
            let first = SplashProfile(name: "first", model: "local/one")
            let second = SplashProfile(name: "second", model: "local/one")
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: second.id, profiles: [first, second]),
                persist: { persisted.append($0) })
            await manager.start(profile: second)

            await model.deleteAndApply(second)
            #expect(persisted.count == 1 && persisted.last?.activeProfile?.id == first.id)
            #expect(manager.launchCount == 1)   // never reloaded
            try #expect(manager.state == .running(profile: "second", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    // MARK: The follow-up round after the fix wave's re-review

    /// The served profile was renamed after the engine loaded it: the state
    /// still names the old name, which no saved profile carries. Choosing
    /// the renamed profile is choosing the model the child already serves —
    /// nothing is saved and nothing reloads, with either toggle.
    @Test func choosingARenamedProfileAnOwnChildServesSavesNothing() async throws {
        for keepRunning in [false, true] {
            let manager = stubManager()
            let (a, _) = twoProfiles()
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: a.id, profiles: [a]),
                persist: { persisted.append($0) })
            await manager.start(profile: a)

            var renamed = a
            renamed.name = "renamed"
            await saveProfile(model, renamed, activateWhenNew: false)   // a rename reloads nothing
            try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
            persisted = []

            await select(model, renamed.id, startIfOff: true)
            #expect(persisted.isEmpty && manager.launchCount == 1)   // no save, no reload
            #expect(model.activeProfileID == renamed.id)
            try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    /// The served profile is deleted while a profile of its model remains:
    /// the record falls to that one and the engine keeps running, so the
    /// state still names the deleted profile. Choosing the twin is choosing
    /// the model the child already serves — nothing is saved and nothing
    /// reloads, with either toggle.
    @Test func choosingTheTwinOfADeletedServedProfileSavesNothing() async throws {
        for keepRunning in [false, true] {
            let manager = stubManager()
            let first = SplashProfile(name: "first", model: "local/one")
            let second = SplashProfile(name: "second", model: "local/one")
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: second.id, profiles: [first, second]),
                persist: { persisted.append($0) })
            await manager.start(profile: second)

            await model.deleteAndApply(second)
            #expect(manager.launchCount == 1)   // the twin is the record; nothing reloaded
            #expect(model.settings().activeProfile?.id == first.id)
            try #expect(manager.state == .running(profile: "second", since: manager.stateRunningSince!, adopted: false))
            persisted = []

            await select(model, first.id, startIfOff: true)
            #expect(persisted.isEmpty && manager.launchCount == 1)   // no save, no reload
            try #expect(manager.state == .running(profile: "second", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    // MARK: The third round: the served profile is the one the engine was launched with

    /// The profile an own child serves is the one the manager remembers the
    /// engine was launched with — its id, not the name the state carries.
    /// Renamed after the load, it is still that profile; deleted while a
    /// profile of its model remains, that one stands in; with none left,
    /// nothing does.
    @Test func servedByOwnChildIsTheProfileTheEngineWasLaunchedWith() async throws {
        let manager = stubManager()
        let (a, _) = twoProfiles()
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a]),
            persist: { _ in })
        await manager.start(profile: a)
        #expect(model.servedByOwnChild == a)

        var renamed = a
        renamed.name = "renamed"
        model.upsertProfile(renamed, selectIfNoneActive: false)
        #expect(model.servedByOwnChild == renamed)   // the state still names "a"
        await manager.stop()
        #expect(model.servedByOwnChild == nil)

        let twinManager = stubManager()
        let first = SplashProfile(name: "first", model: "local/one")
        let second = SplashProfile(name: "second", model: "local/one")
        let twinModel = SplashTabModel(
            manager: twinManager,
            settings: SplashSettings(keepRunning: false, activeProfileID: second.id, profiles: [first, second]),
            persist: { _ in })
        await twinManager.start(profile: second)
        twinModel.deleteProfile(id: second.id)
        #expect(twinModel.servedByOwnChild == first)   // the state still names "second"
        twinModel.deleteProfile(id: first.id)
        #expect(twinModel.servedByOwnChild == nil)     // no profile of the launched model is left
        await twinManager.stop()
    }

    /// The served profile was renamed after the engine loaded it, so no saved
    /// profile carries the name the state does. With "keep running" off,
    /// deleting it is deleting the profile the engine serves: the record
    /// falls to the profile left and the engine follows it. Keyed on the
    /// name, it was deleted as a profile the engine does not serve — the
    /// record moved, and nothing restarted.
    @Test func deletingARenamedServedProfileMovesTheRecordAndTheEngineWithIt() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)

        var renamed = a
        renamed.name = "renamed"
        await saveProfile(model, renamed, activateWhenNew: false)   // a rename reloads nothing
        persisted = []

        await model.deleteAndApply(renamed)
        #expect(persisted.count == 1 && persisted.last?.activeProfile?.id == b.id)   // the record follows
        #expect(persisted.last?.profiles.map(\.id) == [b.id])
        #expect(manager.launchCount == 2)   // and the engine follows the record
        try #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    /// The served profile is deleted among twins: the record falls to the
    /// twin and the engine keeps running, under the deleted profile's name.
    /// The twin deleted in turn with "keep running" off, the engine is left
    /// on a model the record no longer names: no profile of the launched
    /// model is left, so the record falls to the profile left — and the
    /// engine follows it.
    @Test func deletingTheTwinOfADeletedServedProfileMovesTheRecordAndTheEngineWithIt() async throws {
        let manager = stubManager()
        let first = SplashProfile(name: "first", model: "local/one")
        let second = SplashProfile(name: "second", model: "local/one")
        let (_, other) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(
                keepRunning: false, activeProfileID: second.id, profiles: [first, second, other]),
            persist: { persisted.append($0) })
        await manager.start(profile: second)

        await model.deleteAndApply(second)   // the record falls to the twin; nothing reloads
        #expect(manager.launchCount == 1)
        persisted = []

        await model.deleteAndApply(first)
        #expect(persisted.count == 1 && persisted.last?.activeProfile?.id == other.id)
        #expect(persisted.last?.profiles.map(\.id) == [other.id])
        #expect(manager.launchCount == 2)   // the engine follows the record
        try #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        await manager.stop()
    }

    /// The engine serves a profile renamed after the load, and the record
    /// names another model. Choosing the record's profile is choosing a model
    /// the engine does not serve: the choice is saved and the engine restarts
    /// onto it. The record stands for no model here — taken for the model
    /// served, the choice did nothing, and Restart was the only way out.
    @Test func choosingTheRecordsProfileWhileTheChildServesARenamedOneRestartsOntoIt() async throws {
        for keepRunning in [false, true] {
            let manager = stubManager()
            let (a, b) = twoProfiles()
            var renamed = a
            renamed.name = "renamed"
            var persisted: [SplashSettings] = []
            let model = SplashTabModel(
                manager: manager,
                settings: SplashSettings(keepRunning: keepRunning, activeProfileID: b.id, profiles: [renamed, b]),
                persist: { persisted.append($0) })
            await manager.start(profile: a)   // launched under the name it had then
            #expect(model.servedByOwnChild == renamed)

            await select(model, b.id, startIfOff: true)
            #expect(persisted.count == 1 && persisted.last?.activeProfileID == b.id)
            #expect(manager.launchCount == 2)   // the engine follows the record
            try #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
            await manager.stop()
        }
    }

    /// A start in flight for another model: the record is on b, its start is
    /// parked in the update gate, and the old engine still serves a. Choosing
    /// a again is not "the model already served" — that start would still
    /// launch b. The choice is saved and supersedes it, so the record and
    /// the engine end together on the latest choice.
    @Test func rechoosingTheServedModelDuringAStartInFlightIsSavedAndSupersedesIt() async throws {
        let manager = stubManager()
        let (a, b) = twoProfiles()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)
        let runningA = SplashState.running(profile: "a", since: manager.stateRunningSince!, adopted: false)

        // The gate parks the first choice's start only: a second one that
        // entered it would have to be released for this test to end.
        let gate = OneShotGate()
        var gateCalls = 0
        manager.preStartUpdateGate = {
            gateCalls += 1
            if gateCalls == 1 { await gate.park() }
            return true
        }
        let first = Task { await self.select(model, b.id, startIfOff: false) }
        let parkedBy = Date().addingTimeInterval(5)
        while !gate.parked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(gate.parked)
        #expect(manager.startInFlight)
        #expect(model.activeProfileID == b.id)   // the record moved; the old engine still runs
        #expect(manager.state == runningA)

        await select(model, a.id, startIfOff: false)
        #expect(persisted.count == 2 && persisted.last?.activeProfileID == a.id)   // saved: it supersedes the parked start
        #expect(manager.launchCount == 1)
        #expect(manager.state == runningA)

        gate.open()
        await first.value
        // One replacement, launched for the later choice.
        try #expect(manager.state == .running(profile: "a", since: manager.stateRunningSince!, adopted: false))
        #expect(manager.launchCount == 2)
        #expect(!manager.startInFlight)
        await manager.stop()
    }

    /// A preset added from the catalog during the stop grace cannot start,
    /// and a start in flight is about to launch another model. The added
    /// preset stays non-active, as while an own child runs or loads: the
    /// record keeps naming the model the engine ends on.
    @Test func addingAPresetThatCannotStartStaysNonActiveThroughAStartInFlight() async throws {
        let clock = GatedSplashClock()
        let ignoreTerm = LockedBox(value: true)
        let manager = SplashManager(
            binaryPathProvider: { try! writeSplashStub(ignoreTerm: ignoreTerm.load()) },
            clock: clock, probe: { _ in true })
        let (a, b) = twoProfiles()
        let preset = noFilePreset()
        var persisted: [SplashSettings] = []
        let model = SplashTabModel(
            manager: manager,
            settings: SplashSettings(keepRunning: false, activeProfileID: a.id, profiles: [a, b]),
            persist: { persisted.append($0) })
        await manager.start(profile: a)
        try await waitForStubUp(manager)
        ignoreTerm.store(false)          // the engines to come obey TERM

        // The choice's start parks in its stop grace: the gated first clock
        // sleep. The old engine ignores TERM, so it is still there.
        let first = Task { await self.select(model, b.id, startIfOff: false) }
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(clock.gateParked)
        #expect(manager.state == .stopping)
        #expect(manager.startInFlight)

        await saveProfile(model, preset, activateWhenNew: true)
        #expect(persisted.last?.activeProfileID == b.id)   // added, non-active: the record stays on the choice
        #expect(persisted.last?.profiles.contains { $0.id == preset.id } == true)

        clock.openGate()
        await first.value
        try #expect(manager.state == .running(profile: "b", since: manager.stateRunningSince!, adopted: false))
        #expect(manager.launchCount == 2)
        #expect(model.settings().activeProfile?.id == b.id)   // the record names the model the engine ended on
        await manager.stop()
    }

    /// A download that is not the active profile's renders under that
    /// profile's rows: each of its rows leads with its model and quant, so
    /// it is never read as one of theirs. The active profile's own download
    /// keeps its wording.
    @Test func aDownloadThatIsNotTheActiveProfilesLeadsItsRowsWithItsModel() {
        let binding = SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL")
        let name = SplashPreset.find(id: binding.presetID)?.name ?? binding.presetID
        let lead = "\(name) (UD-Q8_K_XL): "
        #expect(SplashTabModel.downloadLead(binding, of: nil) == lead)   // no active profile
        #expect(SplashTabModel.downloadLead(binding, of: SplashProfile(name: "a", model: "local/a")) == lead)
        #expect(SplashTabModel.downloadLead(binding, of: SplashProfile.fromPreset(binding)!) == "")
    }


    // MARK: Profile delete (spec §5.2)

    private func tabModel(_ settings: SplashSettings) -> SplashTabModel {
        SplashTabModel(
            manager: SplashManager(
                binaryPathProvider: { URL(fileURLWithPath: "/nonexistent") },
                clock: ManualSplashClock(), probe: { _ in false }),
            settings: settings, persist: { _ in })
    }

    @Test func deleteActiveProfileClearsActiveID() {
        let a = SplashProfile(name: "a", model: "m-a")
        let b = SplashProfile(name: "b", model: "m-b")
        let model = tabModel(SplashSettings(
            keepRunning: false, activeProfileID: a.id, profiles: [a, b]))
        model.deleteProfile(id: a.id)
        let s = model.settings()
        #expect(s.profiles.map(\.id) == [b.id])
        #expect(s.activeProfileID == nil)
    }

    @Test func deleteInactiveProfileKeepsActiveID() {
        let a = SplashProfile(name: "a", model: "m-a")
        let b = SplashProfile(name: "b", model: "m-b")
        let model = tabModel(SplashSettings(
            keepRunning: false, activeProfileID: a.id, profiles: [a, b]))
        model.deleteProfile(id: b.id)
        let s = model.settings()
        #expect(s.profiles.map(\.id) == [a.id])
        #expect(s.activeProfileID == a.id)
    }

    @Test func deleteLastProfileLeavesNilActive() {
        let model = tabModel(SplashSettings.defaultSeeded())   // one profile, active
        model.deleteProfile(id: model.profiles[0].id)
        let s = model.settings()
        #expect(s.profiles.isEmpty)
        #expect(s.activeProfileID == nil)
        #expect(s.activeProfile == nil)   // the nil-active path Start keys on
    }

    // MARK: Install variant (spec §5.3)

    @Test func installVariantFavorsForkOnM1M2AndUnknownChips() {
        #expect(SplashTabModel.installVariant(chipKind: .forkM1M2) == .fork)
        #expect(SplashTabModel.installVariant(chipKind: nil) == .fork)
    }

    @Test func installVariantBrewsOfficialOnM3Plus() {
        #expect(SplashTabModel.installVariant(chipKind: .officialM3Plus) == .brewOfficial)
    }

    // MARK: Install row truth (spec §5, Task 9)

    @Test func installLineIncludesRepoAndVerdict() {
        #expect(SplashTabModel.installLine(
            chip: "Apple M2 Max", variant: "fork", repo: "paperniuk/splash",
            installed: "1.6.1-m1.1", latest: "1.7.0-m1") ==
            "Apple M2 Max · fork · paperniuk/splash · 1.6.1-m1.1 installed · 1.7.0-m1 available · update available")
        #expect(SplashTabModel.installLine(
            chip: "Apple M3", variant: "official", repo: "incoai/splash",
            installed: nil, latest: nil).contains("not installed"))
    }

    @Test func installButtonState() {
        let osOK = SplashChip.macOSSupportsSplash(OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1))
        #expect(SplashTabModel.installButtonState(supportsOS: osOK, installed: nil) == (label: "Install", enabled: true))
        #expect(SplashTabModel.installButtonState(supportsOS: osOK, installed: "1.6.1-m1.1") == (label: "Update", enabled: true))
        #expect(SplashTabModel.installButtonState(supportsOS: false, installed: nil).enabled == false)
    }

    @Test func macOSGateLineOnlyBelow264() {
        #expect(SplashTabModel.macOSGateLine(
            os: OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)) == nil)
        #expect(SplashTabModel.macOSGateLine(
            os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)) == nil)
        #expect(SplashTabModel.macOSGateLine(
            os: OperatingSystemVersion(majorVersion: 26, minorVersion: 3, patchVersion: 1))
            == "splash needs macOS 26.4+ (this Mac: 26.3.1)")
        #expect(SplashTabModel.macOSGateLine(
            os: OperatingSystemVersion(majorVersion: 15, minorVersion: 7, patchVersion: 0)) != nil)
    }

    /// Companion fix A (Task 3 review): a legacy direct-binary override is
    /// cleared after a successful fork install unless it names a managed
    /// shim path — nil override is never touched.
    @Test func staleOverrideClearedUnlessManaged() {
        let managed = ["/opt/homebrew/bin/splash-m1", "/Users/x/.local/bin/splash-m1"]
        #expect(SplashTabModel.shouldClearOverride(current: nil, managedPaths: managed) == false)
        #expect(SplashTabModel.shouldClearOverride(
            current: "/opt/homebrew/bin/splash-m1", managedPaths: managed) == false)
        #expect(SplashTabModel.shouldClearOverride(
            current: "/Users/x/.local/bin/splash-m1", managedPaths: managed) == false)
        #expect(SplashTabModel.shouldClearOverride(
            current: "/Users/x/Library/Application Support/ZGate/bin/splash-m1",
            managedPaths: managed) == true)
    }
}

/// Deterministic clock for tab-model tests.
@MainActor struct ManualSplashClock: SplashClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
    func sleep(seconds: TimeInterval) async throws {}
}

/// A probe the test switches on: an engine that is still loading answers
/// nothing until the test says it is up.
actor SplashProbeSwitch {
    private var answering = false
    func startAnswering() { answering = true }
    func answers() -> Bool { answering }
}
