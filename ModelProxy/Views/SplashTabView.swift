import AppKit
import Foundation
import Observation
import SwiftUI

// MARK: - Tab model (tested derivations)

/// Tested logic for the Splash tab (state line, button states, persistence).
/// The pure statics are `nonisolated` (codebase idiom under default
/// MainActor isolation) so the test target binds them without hops.
@MainActor
@Observable
final class SplashTabModel {
    let manager: SplashManager
    var profiles: [SplashProfile]
    var activeProfileID: UUID?
    var keepRunning: Bool
    var binaryPathOverride: String?
    var port: Int
    var storage: SplashStorage?
    static let portRange = 1024...65535
    private let persist: @MainActor (SplashSettings) -> Void

    init(
        manager: SplashManager, settings: SplashSettings?,
        persist: @escaping @MainActor (SplashSettings) -> Void
    ) {
        self.manager = manager
        let s = settings ?? SplashSettings()
        self.profiles = s.profiles
        self.activeProfileID = s.activeProfileID
        self.keepRunning = s.keepRunning
        self.binaryPathOverride = s.binaryPathOverride
        self.port = s.port
        self.storage = s.storage
        self.persist = persist
    }

    func settings() -> SplashSettings {
        SplashSettings(
            keepRunning: keepRunning, activeProfileID: activeProfileID,
            profiles: profiles, binaryPathOverride: binaryPathOverride, port: port,
            storage: storage)
    }

    /// Persist WITHOUT applying or restarting — the install path's
    /// stale-override clear (Task 9 companion fix) routes through the same
    /// closure as every other save; a binary change lands at next start.
    func persistOnly() {
        persist(settings())
    }

    /// Ports outside the valid range don't apply — the view disables
    /// submission and keeps serving the last valid configuration.
    var portIsValid: Bool { Self.portRange.contains(port) }

    /// Persist; then relaunch onto the active profile. With "keep running" on,
    /// every applied change relaunches, as before. With it off, only a save
    /// that follows a selection does, and only an engine that is ZGate's own
    /// child (spec 2026-12-26 §4.4: switching = restart; an external instance
    /// is never signalled; off with the toggle off → just record). The
    /// manager's settings are refreshed FIRST so its supervision guards
    /// (adopted takeover, backoff relaunch) never act on a stale keepRunning.
    /// Toggle-OFF stops the owned child from the VIEW (`manager.canStop`,
    /// spec §4) — saveAndApply itself never signals a child it does not
    /// restart, and a port edit, or a deleted profile the engine does not
    /// serve (`deleteAndApply`), reloads nothing.
    func saveAndApply(followingSelection: Bool = false) async {
        guard portIsValid else { return }   // mid-edit ports never persist, rebind, or restart
        persistAndApply()
        await relaunch(followingSelection: followingSelection)
    }

    /// The step every save on the tab shares — `saveAndApply`, `select` and
    /// `saveProfile`: persist, and refresh
    /// the manager's settings.
    private func persistAndApply() {
        let s = settings()
        persist(s)
        manager.applySettings(s)
    }

    /// Relaunch onto the active profile when `shouldRestart` says so, and
    /// when a selection meets a start in flight: the state then says
    /// `.stopping`, which no selection restarts from, yet that start still
    /// launches — the restart here supersedes it, so the record never names
    /// a model the engine will not serve. A mid-edit port never relaunches,
    /// whatever the save: the engine is only ever rebound to a valid port.
    /// `deleted` is the profile a delete removed while an own child served
    /// it: when the record falls to another profile of that model, the
    /// engine serves it already and nothing reloads; when no profile is
    /// left, the engine stops.
    private func relaunch(followingSelection: Bool, twinOf deleted: SplashProfile? = nil) async {
        guard portIsValid else { return }
        guard let p = settings().activeProfile else {
            // A delete that leaves no profile is a selection with nothing
            // left to select: an own child that served the deleted profile
            // stops.
            if followingSelection, Self.ownChildServes(manager.state) { await manager.stop() }
            return
        }
        if let deleted, LocalModelMenu.modelKey(p) == LocalModelMenu.modelKey(deleted) { return }
        let asksForRestart = Self.shouldRestart(
            manager.state, keepRunning: keepRunning, selectionMoved: followingSelection)
        guard asksForRestart || (followingSelection && manager.startInFlight) else { return }
        // Restart covers port changes too: --port is baked into the running
        // server's argv, so a new port must rebind.
        await manager.restart(profile: p)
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
    /// picker does not, and with "keep running" on the save itself already
    /// restarts such an engine, so the menu adds no second start. Choosing
    /// the model an own child already serves, or is still loading, does
    /// nothing — no save, no reload. The key is the model, as the menu's
    /// entries are: the profile the state names, or any other profile of
    /// that model, which is what the menu's single entry stands for. An own
    /// child serves the model its manager remembers it was launched with
    /// (`servedByOwnChild`), whatever the record says: renamed or deleted
    /// since the engine loaded it, that profile, or the profile left of its
    /// model, is still the model already served. With the record on another
    /// model than the one served, choosing the record's profile restarts the
    /// engine onto it. None of the first two rules holds while
    /// a start is in flight: its launch is still to come, so a choice is
    /// saved like any other and supersedes it, re-choosing the model the old
    /// engine serves included. A choice onto a profile that cannot start
    /// (`startBlocker`) is not recorded while an own child is running or
    /// loading, or while a start is in flight over one: the record stays on
    /// the model the child serves or the start will launch, and the child is
    /// not signalled. With the engine off, crashed or external, such a
    /// choice is recorded like any other, and where a start is asked for,
    /// the engine says why it cannot.
    func select(
        profileID: UUID,
        startIfOff: Bool,
        installedVersion: String?,
        chip: SplashChip?,
        wiredLimitMB: Int,
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) async {
        guard portIsValid, let chosen = profiles.first(where: { $0.id == profileID }) else { return }
        if !manager.startInFlight, ownChildServesModel(of: chosen) { return }
        if ownChildHoldsTheEngine,
           !canStart(
               chosen, installedVersion: installedVersion, chip: chip,
               wiredLimitMB: wiredLimitMB, fileSizeAt: fileSizeAt) { return }
        activeProfileID = profileID
        persistAndApply()   // the record moves: persisted, the routing rebuilt
        await relaunch(followingSelection: true)
        guard startIfOff, !keepRunning, let p = settings().activeProfile else { return }
        switch manager.state {
        case .stopped, .crashed: await manager.start(profile: p)
        case .starting, .stopping, .running: break
        }
    }

    /// Whether `profile` can be started from the tab — the verdict a
    /// selection and a profile save share; each keeps to its own rule for a
    /// profile that cannot start (see `select` and `saveProfile`).
    private func canStart(
        _ profile: SplashProfile,
        installedVersion: String?,
        chip: SplashChip?,
        wiredLimitMB: Int,
        fileSizeAt: (String) -> Int64?
    ) -> Bool {
        startBlocker(
            for: profile, installedVersion: installedVersion, chip: chip,
            wiredLimitMB: wiredLimitMB, fileSizeAt: fileSizeAt) == nil
    }

    /// Whether an own child already serves the active profile — it runs it,
    /// or it is still loading it. Choosing that profile again changes
    /// nothing: no save, no reload.
    nonisolated static func ownChildServes(_ state: SplashState) -> Bool {
        switch state {
        case .running(_, _, false), .starting: return true
        case .running, .stopped, .stopping, .crashed: return false
        }
    }

    /// The profile an own child serves — the one the manager remembers the
    /// engine was launched for (`SplashManager.launchedProfile`). The state
    /// carries a name only, and no saved profile carries it once the served
    /// profile is renamed or deleted: the launched id still finds a renamed
    /// profile, and the launched model finds the first profile of that model
    /// once its own is deleted and a twin remains; with no profile of that
    /// model left, there is none. An adopted instance keeps to the name:
    /// ZGate did not launch it, and knows nothing else of it. Nil while no
    /// own child runs or loads.
    var servedByOwnChild: SplashProfile? {
        guard manager.child != nil, Self.ownChildServes(manager.state) else { return nil }
        if let launched = manager.launchedProfile {
            if let saved = profiles.first(where: { $0.id == launched.id }) { return saved }
            return profiles.first { LocalModelMenu.modelKey($0) == launched.modelKey }
        }
        switch manager.state {
        case .starting(let name), .running(let name, _, _): return profiles.first { $0.name == name }
        case .stopping, .stopped, .crashed: return nil
        }
    }

    /// Whether an engine ZGate started is running, loading or about to
    /// relaunch — a start in flight over its child. The record never moves
    /// onto a profile that cannot start meanwhile (see `select` and
    /// `saveProfile`).
    private var ownChildHoldsTheEngine: Bool {
        Self.ownChildServes(manager.state) || (manager.child != nil && manager.startInFlight)
    }

    /// Whether an own child serves the model `chosen` names already, so that
    /// choosing it again changes nothing: no save, no reload. The key is the
    /// model, as the menu's entries are. An own child is held to the model its
    /// manager remembers it was launched with — not to the model of the
    /// saved profile, which an edit may have moved to another, and not to
    /// the record, which may name another model than the one served. An
    /// adopted instance has only the name: the profile the state names, or
    /// any other profile of that model.
    private func ownChildServesModel(of chosen: SplashProfile) -> Bool {
        guard manager.child != nil, Self.ownChildServes(manager.state) else { return false }
        let key = LocalModelMenu.modelKey(chosen)
        if let launched = manager.launchedProfile { return launched.modelKey == key }
        return servedByOwnChild.map { LocalModelMenu.modelKey($0) == key } == true
    }

    /// A choice recorded from another surface (the popover's model menu,
    /// spec §5): the picker shows it; every other field, saved or not, is kept.
    func follow(activeProfileID: UUID?) {
        guard activeProfileID != self.activeProfileID else { return }
        self.activeProfileID = activeProfileID
    }

    /// A profile save — an add or an edit from either sheet. It lands
    /// whatever the port field holds, as before, and relaunches only when
    /// it moves the loaded model (spec 2026-12-26 §2: the active profile is
    /// ZGate's record of it): an added profile becomes the active one, or
    /// the active profile's model changes. Such a save is a selection — a
    /// running own child then restarts onto the new loaded profile, whatever
    /// the toggle; an external instance is never signalled; off or crashed,
    /// only the toggle starts anything. Two saves leave the engine as it
    /// is: one that keeps the record where it is — a profile that stays
    /// non-active, the active profile's name or a flag — and one that moves
    /// it onto a profile that cannot start (`startBlocker`): nothing is
    /// relaunched onto such a profile. While an own child is running or
    /// loading, or a start is in flight over one, a profile that cannot
    /// start is never made the active one, so a preset whose download has
    /// just begun is added non-active. With the engine off, crashed,
    /// external — or stopping with no start in flight — an added profile
    /// becomes the active one as before this plan, download or no download.
    /// `activateWhenNew` makes an added profile the active one (a preset
    /// from the catalog); without it, an added profile becomes active only
    /// when none is.
    func saveProfile(
        _ saved: SplashProfile,
        activateWhenNew: Bool,
        installedVersion: String?,
        chip: SplashChip?,
        wiredLimitMB: Int,
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) async {
        let before = settings().activeProfile
        let isNew = !profiles.contains(where: { $0.id == saved.id })
        // With no profile active, upsertProfile makes the saved profile the
        // active one; activateWhenNew does the same for an added one.
        let mayBecomeActive = !ownChildHoldsTheEngine
            || canStart(
                saved, installedVersion: installedVersion, chip: chip,
                wiredLimitMB: wiredLimitMB, fileSizeAt: fileSizeAt)
        upsertProfile(saved, selectIfNoneActive: mayBecomeActive)
        if isNew && activateWhenNew, mayBecomeActive { activeProfileID = saved.id }
        let after = settings().activeProfile
        let selectionMoved = before?.id != after?.id || before?.model != after?.model
        persistAndApply()
        guard selectionMoved, let movedTo = after,
              canStart(
                movedTo, installedVersion: installedVersion, chip: chip,
                wiredLimitMB: wiredLimitMB, fileSizeAt: fileSizeAt) else { return }
        await relaunch(followingSelection: true)
    }

    /// The words a row of a download leads with when the download is not the
    /// active profile's — its model and quant — so that it is never read as
    /// one of the active profile's rows. Empty for the active profile's own
    /// download.
    static func downloadLead(_ binding: SplashPresetBinding, of active: SplashProfile?) -> String {
        guard active?.preset != binding else { return "" }
        let name = SplashPreset.find(id: binding.presetID)?.name ?? binding.presetID
        return "\(name) (\(binding.quant)): "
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

    /// Spec §5.2: remove a profile; deleting the ACTIVE one also clears
    /// `activeProfileID` (the nil-active paths then disable Start). Deleting
    /// the last profile is allowed. Persisting, and any restart, are the
    /// caller's (`deleteAndApply`).
    func deleteProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = nil }
    }

    /// The tab's delete confirmation (spec §5.2): the profile goes, and the
    /// save lands. Deleting the profile an own child serves is a selection:
    /// the record follows — the first profile left stands in, or none — and
    /// the engine follows the record, or stops when no profile is left.
    /// Saved as any other profile, it would leave `local` naming a model the
    /// engine no longer serves: a 404 on every request, under a green chip.
    /// When the record falls to another profile of the same model, the
    /// engine serves it already and nothing reloads. A profile the engine
    /// does not serve is deleted as before: the save lands and nothing
    /// reloads.
    func deleteAndApply(_ profile: SplashProfile) async {
        let served = servedByOwnChild?.id == profile.id
        deleteProfile(id: profile.id)
        guard portIsValid else { return }
        persistAndApply()
        await relaunch(followingSelection: served, twinOf: served ? profile : nil)
    }

    /// Inserts or updates a profile; selects it as active when no profile is active yet.
    func upsertProfile(_ saved: SplashProfile, selectIfNoneActive: Bool = true) {
        if let i = profiles.firstIndex(where: { $0.id == saved.id }) {
            profiles[i] = saved
        } else {
            profiles.append(saved)
        }
        if selectIfNoneActive && activeProfileID == nil {
            activeProfileID = saved.id
        }
    }

    func activePresetMissingFiles(
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) -> [SplashPresetFile] {
        guard let active = settings().activeProfile else { return [] }
        return active.missingPresetFiles(storage: storage, fileSizeAt: fileSizeAt)
    }

    func activePresetIssues(
        installedVersion: String?,
        chip: SplashChip?,
        wiredLimitMB: Int,
        physicalRAMBytes: UInt64 = SplashVRAMAdvisor.systemMemoryBytes()
    ) -> [SplashVRAMAdvisor.CompatibilityIssue] {
        guard let active = settings().activeProfile,
              let stored = active.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return [] }
        // A --kv-format or --max-context pinned in extra args wins at the engine; judge that binding.
        let binding = stored.applyingOverrides(from: active.extraArgs)
        return SplashVRAMAdvisor.compatibilityIssues(
            preset: preset,
            binding: binding,
            physicalRAMBytes: physicalRAMBytes,
            wiredLimitMB: wiredLimitMB,
            chip: chip,
            installedSplashVersion: installedVersion)
    }

    /// Spec 2026-12-15 §4.2: custom profiles get no KV flag (their geometry is
    /// unknown), so the tab says how to change the engine default.
    static func customProfileKVLine(_ profile: SplashProfile) -> String? {
        // Quiet once a `--kv-format` is pinned in Extra args: the line would then be false.
        guard profile.preset == nil, SplashKVChoice(overrideIn: profile.extraArgs) == nil else { return nil }
        return "KV cache: engine default (INT8) — add --kv-format bf16 to extra arguments to change it"
    }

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
        let binding = stored.applyingOverrides(from: profile.extraArgs)
        return SplashVRAMAdvisor.compatibilityIssues(
            preset: preset,
            binding: binding,
            physicalRAMBytes: SplashVRAMAdvisor.systemMemoryBytes(),
            wiredLimitMB: wiredLimitMB,
            chip: chip,
            installedSplashVersion: installedVersion)
            .first(where: \.blocksStart)?.message
    }

    /// Brew execution seam for the M3+ install branch (spec §5.3). argv is
    /// the FULL command (`SplashInstaller.brewArguments` — argv[0] is the
    /// executable). Tests inject a recording closure; no test ever runs
    /// brew or spawns a Process. Default delegates to the installer's
    /// process seam (`SplashInstaller.runBrew`).
    var runBrew: @Sendable ([String]) async throws -> Void = { argv in
        try await SplashInstaller.runBrew(argv: argv)
    }

    // MARK: Pure derivations (tested)

    nonisolated static func duration(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }

    /// Adopted instances show `external` instead of an uptime we don't own.
    nonisolated static func stateLine(_ state: SplashState, now: Date) -> String {
        switch state {
        case .stopped: return "stopped"
        case .stopping: return "stopping…"
        case .starting(let p): return "starting · \(p)"
        case .running(let p, _, true): return "running · \(p) · external"
        case .running(let p, let since, false):
            return "running · \(p) · \(duration(now.timeIntervalSince(since)))"
        case .crashed(_, let lastExit, let nextRetry):
            var s = "crashed · exit \(lastExit)"
            if let next = nextRetry { s += " · retry in \(max(0, Int(next.timeIntervalSince(now)))) s" }
            return s
        }
    }

    /// Stop/restart are offered only for an OWNED child (spec §3.1: adopted
    /// and external instances are never ours to signal).
    nonisolated static func buttonStates(_ state: SplashState) -> (start: Bool, stop: Bool, restart: Bool) {
        switch state {
        case .stopped: return (true, false, false)
        case .stopping, .starting: return (false, false, false)
        case .running(_, _, let adopted):
            return (false, !adopted, true)
        case .crashed: return (true, false, true)
        }
    }

    /// Spec §5 install row: `<chip> · <variant> · <repo> · <installed>
    /// installed · <latest> available`, plus `· update available` when a
    /// real `isOlder` verdict holds — only when BOTH tokens parse, so an
    /// unparseable version never fabricates a verdict.
    nonisolated static func installLine(
        chip: String, variant: String, repo: String, installed: String?, latest: String?
    ) -> String {
        var s = "\(chip) · \(variant) · \(repo)"
        if let installed { s += " · \(installed) installed" } else { s += " · not installed" }
        if let latest { s += " · \(latest) available" }
        if let i = installed, let l = latest,
           let iv = SplashVersion.parseTag(i), let lv = SplashVersion.parseTag(l),
           SplashVersion.isOlder(iv, than: lv) {
            s += " · update available"
        }
        return s
    }

    /// Install vs Update follows what the row's "installed" token claims
    /// (no binary answers → Install); the macOS floor disables acting.
    nonisolated static func installButtonState(supportsOS: Bool, installed: String?)
        -> (label: String, enabled: Bool) {
        (label: installed == nil ? "Install" : "Update", enabled: supportsOS)
    }

    /// The gate's explanatory line (spec §5): nil on a supported OS —
    /// healthy machines see no extra row.
    nonisolated static func macOSGateLine(os: OperatingSystemVersion) -> String? {
        guard !SplashChip.macOSSupportsSplash(os) else { return nil }
        let v = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        return "splash needs macOS 26.4+ (this Mac: \(v))"
    }

    /// Companion fix (Task 3 review): a successful fork install makes a
    /// legacy direct-binary `binaryPathOverride` stale — resolution prefers
    /// an existing override, so the row would keep reporting the dead
    /// legacy binary's version forever. Clear unless the override already
    /// names a shim path the managed installs own.
    nonisolated static func shouldClearOverride(current: String?, managedPaths: [String]) -> Bool {
        guard let current else { return false }
        return !managedPaths.contains(current)
    }

    /// Spec §5.3 install branch: fork binary on M1/M2, official Homebrew
    /// formula on M3+. Unknown chips stay on fork so the install row's
    /// variant text (derived from the same call) and the branch actually
    /// taken can never disagree.
    nonisolated static func installVariant(chipKind: SplashChip?) -> SplashInstallVariant {
        chipKind == .officialM3Plus ? .brewOfficial : .fork
    }
}

/// Which binary `runInstall` fetches on this machine (spec §5.3).
enum SplashInstallVariant: Equatable, Sendable {
    case fork, brewOfficial
}

extension SplashProfile {
    /// One TextField, whitespace-split (paths in the owner's setup have no
    /// spaces; documented limitation in the editor's help text).
    nonisolated static func parseExtraArgs(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}

// MARK: - Splash tab (spec §5)

struct SplashTabView: View {
    private enum PresetSheetItem: Identifiable {
        case create(presetID: String)
        case edit(SplashProfile)

        var id: String {
            switch self {
            case .create(let pid): return "create-\(pid)"
            case .edit(let p): return "edit-\(p.id.uuidString)"
            }
        }
    }

    @Environment(ConfigStore.self) private var configStore
    @Environment(ProxyServer.self) private var proxyServer
    @Environment(SplashManager.self) private var manager
    @State private var model: SplashTabModel?
    @State private var editingProfile: SplashProfile?
    @State private var presetSheet: PresetSheetItem?
    @State private var hoveredProfileID: UUID?
    @State private var downloader = SplashModelDownloader()
    @State private var discovered: [SplashModelInfo] = []
    @State private var installLine: String = "…"
    @State private var installBusy = false
    @State private var chipKind: SplashChip? = SplashChip.current
    @State private var installedToken: String?
    @State private var deletingProfile: SplashProfile?
    @State private var refusedProfileID: UUID?
    @State private var wiredLimitMB: Int = 0
    @State private var fileRefreshTick: Int = 0

    var body: some View {
        Form {
            installSection
            statusSection
            profilesSection
            vramSection
            storageSection
            logSection
        }
        .formStyle(.grouped)
        .padding()
        .task {
            if model == nil {
                model = SplashTabModel(
                    manager: manager, settings: configStore.config.splash,
                    persist: SplashTabModel.standardPersist(configStore: configStore, proxyServer: proxyServer))
            }
            discovered = await SplashModelsClient().models(
                baseURL: SplashModelsClient.endpoint(port: model?.settings().port ?? 8123))
            refreshInstallLine()
        }
        .onChange(of: configStore.config.splash?.activeProfileID) { _, id in
            // A choice recorded from the popover's model menu (spec
            // 2026-12-26 §5): the picker shows it; unsaved fields stay.
            model?.follow(activeProfileID: id)
        }
        .sheet(item: $editingProfile) { profile in
            SplashProfileEditorView(profile: profile, discovered: discovered) { saved in
                if let m = model {
                    Task {
                        await m.saveProfile(
                            saved, activateWhenNew: false,
                            installedVersion: installedToken, chip: chipKind, wiredLimitMB: wiredLimitMB)
                    }
                }
                editingProfile = nil
            }
        }
        .sheet(item: $presetSheet) { item in
            let existing: SplashProfile? = {
                if case .edit(let p) = item { return p }
                return nil
            }()
            let initID: String = {
                if case .create(let pid) = item { return pid }
                return existing?.preset?.presetID ?? SplashPreset.qwen38_27B.id
            }()
            SplashPresetSheet(
                existingProfile: existing,
                initialPresetID: initID,
                modelsDirectory: model?.storage?.modelsDirectory,
                wiredLimitMB: wiredLimitMB,
                chip: chipKind,
                installedSplashVersion: installedToken
            ) { saved, chosenModelsDir, startDownload in
                guard let m = model else { return }
                if let dir = chosenModelsDir, !dir.isEmpty {
                    var s = m.storage ?? SplashStorage()
                    s.modelsDirectory = dir
                    m.storage = s
                }
                Task {
                    await m.saveProfile(
                        saved, activateWhenNew: true,
                        installedVersion: installedToken, chip: chipKind, wiredLimitMB: wiredLimitMB)
                }
                fileRefreshTick += 1
                if startDownload, let binding = saved.preset {
                    Task {
                        await downloader.download(
                            binding: binding,
                            modelsDirectory: m.storage?.modelsDirectory)
                        fileRefreshTick += 1
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete profile?",
            isPresented: Binding(
                get: { deletingProfile != nil },
                set: { if !$0 { deletingProfile = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let m = model, let profile = deletingProfile {
                    Task { await m.deleteAndApply(profile) }
                }
                deletingProfile = nil
            }
            Button("Cancel", role: .cancel) { deletingProfile = nil }
        } message: {
            if let profile = deletingProfile, let m = model {
                if m.activeProfileID == profile.id {
                    if m.profiles.contains(where: { $0.id != profile.id }) {
                        Text("Deleting the active profile moves the active selection to the first profile left. An engine ZGate started switches to it, unless it serves that model already.")
                    } else {
                        Text("Deleting the last profile clears the active selection — splash won't start until you pick another.")
                    }
                } else {
                    Text("Remove \"\(profile.name)\"? This cannot be undone.")
                }
            }
        }
    }

    private var statusSection: some View {
        Section("Server") {
            if let m = model {
                let _ = fileRefreshTick
                let canStart = SplashTabModel.buttonStates(manager.state).start
                    && m.canStartActiveProfile(
                        installedVersion: installedToken,
                        chip: chipKind,
                        wiredLimitMB: wiredLimitMB)
                HStack(spacing: 6) {
                    Image(systemName: statusSymbol)
                        .font(.callout)
                        .foregroundStyle(statusColor)
                    Text(SplashTabModel.stateLine(manager.state, now: Date()))
                        .font(.callout)
                    Spacer()
                }
                HStack {
                    Button("Start") {
                        Task { if let p = m.settings().activeProfile { await manager.start(profile: p) } }
                    }
                    .disabled(!canStart)
                    Button("Stop") { Task { await manager.stop() } }
                        .disabled(!manager.canStop)
                    Button("Restart") {
                        Task { if let p = m.settings().activeProfile { await manager.restart(profile: p) } }
                    }
                    .disabled(!SplashTabModel.buttonStates(manager.state).restart
                              || !m.canStartActiveProfile(
                                  installedVersion: installedToken,
                                  chip: chipKind,
                                  wiredLimitMB: wiredLimitMB))
                }
                Toggle("Keep splash running", isOn: Binding(
                    get: { m.keepRunning },
                    set: { on in
                        m.keepRunning = on
                        Task {
                            await m.saveAndApply()
                            if !on && manager.canStop { await manager.stop() }
                        }
                    }))
                HStack {
                    Text("Port")
                    Spacer()
                    TextField(
                        "Port", text: Binding(
                            get: { String(m.port) },
                            set: { text in
                                guard let p = Int(text.trimmingCharacters(in: .whitespaces)) else { return }
                                m.port = p
                                if m.portIsValid {
                                    Task { await m.saveAndApply() }
                                }
                            }))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                        .foregroundStyle(m.portIsValid ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                }
                if !m.portIsValid {
                    Text("Port must be 1024–65535; changes apply (and restart the server) once valid.")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var statusSymbol: String {
        SplashLifecycleChip.face(for: manager.state, now: Date()).symbolName
    }

    private var statusColor: Color {
        switch manager.state {
        case .running: return .green
        case .crashed: return .orange
        case .starting, .stopping: return .secondary
        case .stopped: return .secondary
        }
    }

    private var profilesSection: some View {
        Section("Model profiles & Presets") {
            if let m = model {
                let _ = fileRefreshTick
                if !m.profiles.isEmpty {
                    Picker("Active", selection: Binding(
                        get: { m.activeProfileID ?? UUID() },
                        set: { id in
                            Task {
                                await m.select(
                                    profileID: id, startIfOff: false,
                                    installedVersion: installedToken, chip: chipKind, wiredLimitMB: wiredLimitMB)
                                // The picker springs back on a choice the
                                // engine could not follow: the line below
                                // then says why.
                                refusedProfileID = (m.portIsValid && m.activeProfileID != id) ? id : nil
                            }
                        })) {
                        ForEach(m.profiles) { p in Text(p.name).tag(p.id) }
                    }
                    // A choice onto a profile that cannot start, made while
                    // an engine ZGate started runs or loads: nothing is
                    // saved, and the tab says why.
                    if let refused = refusedProfileID.flatMap({ id in m.profiles.first(where: { $0.id == id }) }),
                       let reason = m.startBlocker(
                           for: refused, installedVersion: installedToken, chip: chipKind, wiredLimitMB: wiredLimitMB) {
                        Text("\(refused.name) can’t start (\(reason)). An engine that is running or loading switches only to a profile that can start.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                activePresetStatusRows(m)

                downloadStatusRows(m)

                ForEach(m.profiles) { p in
                    HStack(spacing: 8) {
                        Text(p.name).font(.callout)
                        if let binding = p.preset {
                            Text("Preset · \(binding.quant)")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                        Spacer()
                        Text(p.model).font(.callout).foregroundStyle(.secondary)
                        // The row opens its editor on click: the icon says so, and the hover lights the row.
                        Image(systemName: "slider.horizontal.3")
                            .font(.callout)
                            .foregroundStyle(hoveredProfileID == p.id ? .primary : .secondary)
                            .accessibilityLabel("Opens this profile's settings")
                    }
                    .background {
                        // Wider than the content, so the text stays aligned with the rows above.
                        RoundedRectangle(cornerRadius: 6)
                            .fill(hoveredProfileID == p.id ? Color.primary.opacity(0.06) : Color.clear)
                            .padding(.horizontal, -6)
                            .padding(.vertical, -3)
                    }
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            hoveredProfileID = p.id
                        } else if hoveredProfileID == p.id {
                            hoveredProfileID = nil
                        }
                    }
                    .pointerStyle(.link)
                    .onTapGesture {
                        if p.preset != nil {
                            presetSheet = .edit(p)
                        } else {
                            editingProfile = p
                        }
                    }
                    .contextMenu {
                        if p.preset != nil {
                            Button("Configure Preset…") { presetSheet = .edit(p) }
                            Button("Edit Raw Flags…") { editingProfile = p }
                        } else {
                            Button("Edit…") { editingProfile = p }
                        }
                        Divider()
                        Button("Delete…", role: .destructive) {
                            deletingProfile = p
                        }
                    }
                }

                HStack {
                    Menu("Add from Preset…") {
                        ForEach(SplashPreset.catalog) { preset in
                            Button("\(preset.name) — \(preset.contextLabel)") {
                                presetSheet = .create(presetID: preset.id)
                            }
                        }
                    }
                    .fixedSize()

                    Button("Add Custom Profile…") {
                        editingProfile = SplashProfile(name: "New profile", model: "")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func activePresetStatusRows(_ m: SplashTabModel) -> some View {
        if let active = m.settings().activeProfile,
           let line = SplashTabModel.customProfileKVLine(active) {
            Text(line)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let active = m.settings().activeProfile,
           let binding = active.preset,
           let preset = SplashPreset.find(id: binding.presetID) {
            let missing = m.activePresetMissingFiles()
            let issues = m.activePresetIssues(
                installedVersion: installedToken,
                chip: chipKind,
                wiredLimitMB: wiredLimitMB)

            ForEach(issues) { issue in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: issue.blocksStart ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(issue.blocksStart ? .red : .orange)
                    Text(issue.message)
                        .font(.caption)
                        .foregroundStyle(issue.blocksStart ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
            }

            // The active profile's files. A download in progress has its own
            // rows (`downloadStatusRows`), with one exception: a download of
            // another profile's that sits paused or failed shows beside this
            // row, which stays — hidden, its Resume and Retry acted on a
            // model the tab did not name.
            switch downloader.state {
            case .idle, .completed,
                 .paused where downloader.binding != binding,
                 .failed where downloader.binding != binding:
                if !missing.isEmpty {
                    let missingBytes = missing.reduce(Int64(0)) { $0 + $1.sizeBytes }
                    let hasDir = !(m.storage?.modelsDirectory?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(preset.name) (\(binding.quant)): \(missing.count) file(s) not downloaded yet (\(Self.byteString(missingBytes)))")
                                .font(.callout)
                                .foregroundStyle(.orange)
                            Text(hasDir
                                 ? "Target folder: \(m.storage?.modelsDirectory ?? "")"
                                 : "Pick an external SSD or custom folder so downloads don't fill your system drive.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button(hasDir ? "Download (\(Self.byteString(missingBytes)))" : "Choose Folder & Download…") {
                            startInlineDownload(m: m, binding: binding)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            default:
                EmptyView()
            }
        }
    }

    /// The download's own rows. They follow the download, not the active
    /// profile: a preset added while the engine runs is added without
    /// becoming active, and its download still needs its progress, and its
    /// Pause, Cancel, Resume and Retry. Pause and Cancel act on the
    /// downloader; Resume and Retry on the binding it keeps. A download that
    /// is not the active profile's renders under that profile's rows, so
    /// each of its rows leads with the model it is for (`downloadLead`).
    @ViewBuilder
    private func downloadStatusRows(_ m: SplashTabModel) -> some View {
        if let binding = downloader.binding {
            let lead = SplashTabModel.downloadLead(binding, of: m.settings().activeProfile)
            switch downloader.state {
            case .preparing(let name):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking Hugging Face manifest for \(name)…")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { downloader.pause() }
                }
            case .downloading(let prog):
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: prog.fraction)
                    HStack {
                        let doneStr = Self.byteString(prog.bytesCompleted)
                        let totalStr = Self.byteString(prog.totalBytes)
                        let speedStr = prog.speedBytesPerSec > 0
                            ? " · \(Self.byteString(Int64(prog.speedBytesPerSec)))/s"
                            : ""
                        Text("\(lead)File \(prog.fileIndex)/\(prog.totalFiles): \(prog.currentFileName) — \(doneStr) of \(totalStr)\(speedStr)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Pause") { downloader.pause() }
                            .controlSize(.small)
                    }
                }
            case .verifying(let fileName, let idx, let total):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("\(lead)Verifying SHA-256 (\(idx)/\(total)): \(fileName)…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .paused(_, let done, let total):
                HStack {
                    Text("\(lead)Download paused (\(Self.byteString(done)) of \(Self.byteString(total)) saved on disk).")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Resume Download") {
                        startInlineDownload(m: m, binding: binding)
                    }
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 4) {
                    Text(lead + message).font(.caption).foregroundStyle(.red)
                    Button("Retry Download") {
                        startInlineDownload(m: m, binding: binding)
                    }
                }
            case .idle, .completed:
                EmptyView()
            }
        }
    }

    private func startInlineDownload(m: SplashTabModel, binding: SplashPresetBinding) {
        let currentDir = m.storage?.modelsDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if currentDir.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.message = "Choose a folder for local model weights (e.g. external SSD)"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            var s = m.storage ?? SplashStorage()
            s.modelsDirectory = url.path
            m.storage = s
            m.persistOnly()
            manager.applySettings(m.settings())
        }
        Task {
            await downloader.download(
                binding: binding,
                modelsDirectory: m.storage?.modelsDirectory)
            fileRefreshTick += 1
        }
    }

    private var vramSection: some View {
        Section("macOS GPU Memory (vRAM)") {
            SplashWiredLimitSection { status in
                wiredLimitMB = status.currentWiredLimitMB
            }
        }
    }

    /// Storage & cache settings (spec §3.6) — machine-level, so it sits
    /// with the server concerns between Profiles and Log.
    private var storageSection: some View {
        Section("Storage") {
            if let m = model { SplashStorageSection(model: m) }
        }
    }

    private var installSection: some View {
        Section("Binary") {
            HStack {
                Text(installLine).font(.callout)
                Spacer()
                Button(installBusy ? "Installing…" : installButton.label) {
                    Task { await runInstall() }
                }
                .disabled(installBusy || !installButton.enabled)
            }
            if let gate = SplashTabModel.macOSGateLine(os: ProcessInfo.processInfo.operatingSystemVersion) {
                Text(gate).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var installButton: (label: String, enabled: Bool) {
        SplashTabModel.installButtonState(
            supportsOS: SplashChip.macOSSupportsSplash(ProcessInfo.processInfo.operatingSystemVersion),
            installed: installedToken)
    }

    private var logSection: some View {
        Section("Log") { SplashLogTail(lines: manager.log.lines) }
    }

    private func refreshInstallLine() {
        Task {
            let chip = SplashChip.current
            chipKind = chip
            let brand = SplashChip.currentBrandString() ?? "Unknown chip"
            let variant = SplashTabModel.installVariant(chipKind: chip) == .brewOfficial
                ? "official" : "fork"
            let binary = SplashManager.resolvedBinaryPath(override: model?.binaryPathOverride)
            let installed = await SplashInstaller.installedVersion(binaryPath: binary)
                .flatMap(Self.versionToken)
            installedToken = installed
            let latest = await SplashInstaller().latestRelease(for: chip)?.tag_name
            installLine = SplashTabModel.installLine(
                chip: brand, variant: variant,
                repo: (chip ?? .forkM1M2).repoSlug,
                installed: installed, latest: latest)
        }
    }

    nonisolated static func versionToken(_ output: String) -> String? {
        let tokens = output.split(whereSeparator: { $0.isWhitespace })
        guard let idx = tokens.firstIndex(of: "Splash"), idx + 1 < tokens.count else {
            return tokens.first.map(String.init)
        }
        return String(tokens[idx + 1])
    }

    nonisolated private static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func clearStaleOverrideIfUnmanaged(_ m: SplashTabModel) {
        let managed = [
            SplashTarballInstaller.defaultBinDir.appendingPathComponent("splash-m1").path,
            "/opt/homebrew/bin/splash-m1",
        ]
        guard SplashTabModel.shouldClearOverride(
            current: m.binaryPathOverride, managedPaths: managed) else { return }
        m.binaryPathOverride = nil
        m.persistOnly()
    }

    private func runInstall() async {
        installBusy = true
        defer { installBusy = false }
        switch SplashTabModel.installVariant(chipKind: chipKind) {
        case .fork:
            guard let m = model else { return }
            guard let release = await SplashInstaller().latestRelease(for: chipKind) else {
                installLine += " · no release info"
                return
            }
            do {
                _ = try await SplashTarballInstaller().install(release: release)
                clearStaleOverrideIfUnmanaged(m)
                refreshInstallLine()
            } catch {
                installLine += " · install failed"
            }
        case .brewOfficial:
            guard let m = model else { return }
            let binary = SplashManager.resolvedBinaryPath(override: m.binaryPathOverride)
            let installed = await SplashInstaller.installedVersion(binaryPath: binary) != nil
            do {
                try await m.runBrew(SplashInstaller.brewArguments(installed: installed))
                refreshInstallLine()
            } catch {
                installLine += " · install failed"
            }
        }
    }
}

// MARK: - Profile editor sheet (manual / custom flags)

struct SplashProfileEditorView: View {
    @State var profile: SplashProfile
    let discovered: [SplashModelInfo]
    let onSave: (SplashProfile) -> Void
    @State private var extraArgsRaw: String = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $profile.name)
                HStack {
                    TextField("Model (--model)", text: $profile.model)
                    if !discovered.isEmpty {
                        Menu("Serving") {
                            ForEach(discovered) { d in
                                Button(d.id) { profile.model = d.id }
                            }
                        }
                        .fixedSize()
                    }
                }
                TextField("Model dir (--model-dir)", text: optionalBinding($profile.modelDir))
                TextField("Draft model (--draft-model)", text: optionalBinding($profile.draftModel))
                TextField("mmproj (--mmproj)", text: optionalBinding($profile.mmproj))
                TextField("Extra args", text: $extraArgsRaw)
                    .help("Whitespace-separated, appended verbatim after the flags above")
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    profile.extraArgs = SplashProfile.parseExtraArgs(extraArgsRaw)
                    onSave(profile)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(profile.name.isEmpty || profile.model.isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 480, minHeight: 380)
        .onAppear { extraArgsRaw = profile.extraArgs.joined(separator: " ") }
    }

    private func optionalBinding(_ source: Binding<String?>) -> Binding<String> {
        Binding(
            get: { source.wrappedValue ?? "" },
            set: { source.wrappedValue = $0.isEmpty ? nil : $0 })
    }
}

// MARK: - Log tail

struct SplashLogTail: View {
    let lines: [String]
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.subheadline.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(minHeight: 160, maxHeight: 300)
            .onAppear {
                if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: lines.last) { _, _ in
                if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) }
            }
            .contextMenu {
                Button("Copy log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                }
            }
        }
    }
}
