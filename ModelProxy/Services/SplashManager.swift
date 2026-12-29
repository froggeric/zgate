import AppKit
import Darwin
import Foundation
import Observation

// MARK: - Seams

/// Clock seam. MainActor-isolated on purpose: the virtual test clock's
/// `sleep` only advances a date and must execute WITHOUT suspension so a
/// transition → backoff wait → next transition stays inside one main-actor
/// turn (intermediate states are then unobservable to samplers). The system
/// clock suspends for real, so production timing is unchanged.
@MainActor protocol SplashClock: Sendable {
    func now() -> Date
    func sleep(seconds: TimeInterval) async throws
}

struct SystemSplashClock: SplashClock {
    nonisolated init() {}   // default-arg expressions are checked nonisolated
    func now() -> Date { Date() }
    func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// One TCP/HTTP answer from 127.0.0.1:<port> = "splash is serving". Port
/// comes from SplashSettings (default 8123; was 8000 before 2026-11-18).
enum SplashPortProbe {
    static func answers(on port: Int) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/models") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        return (try? await URLSession.shared.data(for: req)) != nil
    }
}

// MARK: - Ownership planning (pure)

// `nonisolated`: value type + pure logic; keeps the Equatable conformance
// usable outside the main actor (default actor isolation is MainActor here).
nonisolated enum SplashOwnership: Equatable, Sendable {
    case startOwned, adoptExternal, none
}

nonisolated enum SplashStartupPlanner: Sendable {
    static func plan(keepRunning: Bool, portAnswers: Bool, hasChild: Bool) -> SplashOwnership {
        switch (keepRunning, portAnswers, hasChild) {
        case (false, _, _): return .none
        case (true, true, false): return .adoptExternal
        case (true, true, true), (true, false, true): return .none
        case (true, false, false): return .startOwned
        }
    }
}

// MARK: - State

nonisolated enum SplashState: Equatable, Sendable {
    case stopped
    case starting(profile: String)
    case running(profile: String, since: Date, adopted: Bool)
    case crashed(profile: String, lastExit: Int32, nextRetry: Date?)
    case stopping
}

// MARK: - Manager

/// Sendable weak box so the willTerminate observer block captures nothing
/// non-Sendable across the thread boundary.
private final class WeakSplashManager: @unchecked Sendable {
    weak var manager: SplashManager?
    init(_ manager: SplashManager?) { self.manager = manager }
}

/// The swap flag's storage: written on the main actor, read from the proxy's
/// threads, so it sits outside the actor (the test target's `LockedBox` idiom).
private nonisolated final class SwapFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    func set(_ value: Bool) { lock.withLock { raised = value } }
}

@MainActor
@Observable
final class SplashManager {
    private(set) var state: SplashState = .stopped
    private(set) var log = LogRingBuffer()
    private(set) var launchCount = 0
    private(set) var child: Process?
    /// Consecutive-failure counter feeding SplashBackoff. Visible for the
    /// accumulation pinning test (and future UI).
    private(set) var crashAttempts = 0
    /// True while a swap ZGate started is in progress (spec 2026-12-26
    /// §4.7): from the moment a start displaces an own child until the state
    /// leaves `.starting`. The proxy's threads read it, so it lives outside
    /// the main actor.
    nonisolated var isSwapping: Bool { swapFlag.isRaised }
    private let swapFlag = SwapFlag()
    /// True while a start is in flight: `start` has taken its request and
    /// has not launched yet. It parks in the pending-update gate, where the
    /// state still says nothing (the old engine runs, or none does), and it
    /// stays in flight through the stop that follows: `.stopping` says a
    /// stop is running, but no rule holds a start back there, and two starts
    /// waiting on one stop grace would both launch — the second then
    /// overwrites `child` while the first replacement still loads. So a
    /// start that arrives while one is in flight supersedes it: the start in
    /// flight launches `requestedProfile`, which the later start replaced.
    /// A stop or a quit voids that request, and the start launches nothing.
    /// The flag drops right before the launch: `.starting`, `.stopped` or
    /// `.crashed` is set before the next suspension, and the existing rules
    /// hold from there.
    private(set) var startInFlight = false
    /// The profile the start in flight launches: the one it was given, until
    /// a later start replaces it or a stop or a quit voids it. Set and
    /// cleared only while a start is in flight, beside `startInFlight`.
    private var requestedProfile: SplashProfile?
    /// What identifies the profile an own child was launched for, as it was
    /// at the launch (`beginStart`) — so that a load in progress counts. The
    /// state carries a name only, and a rename or a delete among twins stops
    /// it matching a saved profile; the id survives both, and the model key
    /// finds a profile of the same model once the launched one is deleted.
    /// Cleared when no own child is left: an exit, a stop, a terminate. Nil
    /// for an adopted instance, which ZGate did not launch.
    private(set) var launchedProfile: LaunchedProfile?

    /// A profile as an own child was launched with it.
    nonisolated struct LaunchedProfile: Equatable, Sendable {
        let id: UUID
        let modelKey: String
    }

    /// Kill a starting engine after this much SILENCE: every new stdout/stderr
    /// line slides the deadline forward (a first start can print calibration
    /// for minutes — Muse Glimmer's Neural Engine setup needs ~6), while a
    /// hung engine still fails this fast.
    static let readinessTimeout: TimeInterval = 120
    static let readinessPollInterval: TimeInterval = 0.5
    static let stopGrace: TimeInterval = 10
    static let adoptedProbeInterval: TimeInterval = 20

    /// Real-time floor between readiness polls (and between stop-grace
    /// checks): keeps a virtual clock from burning a whole deadline in
    /// microseconds and gives real children a chance to answer/exit.
    static let realPollFloorNanos: UInt64 = 2_000_000
    static let realStopFloorNanos: UInt64 = 5_000_000

    /// Stop is available only for an OWNED child (spec §3.1).
    var canStop: Bool { child != nil && state != .stopped && state != .stopping }
    var stateRunningSince: Date? {
        if case .running(_, let since, _) = state { return since }
        return nil
    }

    private var settings: SplashSettings?
    /// Running-start of the CURRENT lifecycle; nil until it reaches readiness.
    /// beginStart clears it so an exit never consults a previous lifecycle.
    private var stableSince: Date?
    private var suppressingRelaunch = false
    /// Monotonic lifecycle token; readiness loops compare it before acting so
    /// a superseded start (stop / restart / newer relaunch) never mutates state.
    private var generation = 0
    private var readinessTask: Task<Void, Never>?
    private var adoptedTask: Task<Void, Never>?
    /// Miss counter for the `runAdoptedSweepNow` test hook — same two-miss
    /// rule as the production monitor in `startAdoptedMonitoring`.
    private var adoptedMisses = 0

    private let binaryPathProvider: @Sendable () throws -> URL
    private let clock: any SplashClock
    private let probe: @Sendable (Int) async -> Bool
    /// Test seam for the readiness silence check: overrides where "engine
    /// output" is counted from; nil reads the log ring.
    private let logLineCountOverride: (@Sendable () -> Int)?
    /// GPU memory ceiling a spawn resolves a preset's KV format against
    /// (spec 2026-12-15 §4.2): the level that judges the binding being launched
    /// (owner 2026-12-16). Injectable; the default reads the Mac.
    private let launchCeilingBytes: @Sendable (SplashPreset, SplashPresetBinding) -> Int64

    /// Awaited before spawning when a start may apply a pending splash
    /// update (spec §3.4). Crash relaunch passes applyPendingUpdate: false
    /// — a down splash never waits on a download. The gate's Bool is
    /// advisory: the start proceeds regardless (a failed apply never
    /// blocks splash).
    var preStartUpdateGate: (@MainActor () async -> Bool)?
    /// Fired (fire-and-forget) after a DELIBERATE stop() lands an owned
    /// child in .stopped — UpdateCenter applies a pending update here.
    var ownedStoppedHook: (@MainActor () -> Void)?

    init(
        binaryPathProvider: @escaping @Sendable () throws -> URL = {
            URL(fileURLWithPath: SplashManager.resolvedBinaryPath())
        },
        clock: any SplashClock = SystemSplashClock(),
        probe: @escaping @Sendable (Int) async -> Bool = { await SplashPortProbe.answers(on: $0) },
        logLineCount: (@Sendable () -> Int)? = nil,
        launchCeilingBytes: @escaping @Sendable (SplashPreset, SplashPresetBinding) -> Int64 = {
            SplashVRAMAdvisor.judgingCeiling(
                preset: $0, binding: $1,
                physicalRAMBytes: SplashVRAMAdvisor.systemMemoryBytes(),
                wiredLimitMB: WiredLimitService.liveWiredLimitMB()).ceilingBytes
        }
    ) {
        self.binaryPathProvider = binaryPathProvider
        self.clock = clock
        self.probe = probe
        self.logLineCountOverride = logLineCount
        self.launchCeilingBytes = launchCeilingBytes
        let box = WeakSplashManager(self)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in await box.manager?.terminateFromApp() }
        }
    }

    /// App-support bin dir. Derived from `AppPaths.appSupport` (a nonisolated
    /// computed var, so binary resolution still works from any isolation)
    /// so every path signal applies — test-host base and the E2E rig /
    /// live-probe `ZGATE_APP_SUPPORT_DIR` redirect alike; a staged build
    /// must never resolve binaries out of the LIVE app-support dir.
    private static let fallbackBinDir = AppPaths.appSupport

    /// Binary resolution (spec §3.1): override (if present) →
    /// /opt/homebrew/bin/<chip binary> → ~/.local/bin/<chip binary> (the
    /// fork installer's fallback) → app-support bin/<chip binary>. A stale
    /// override falls through so it can never brick launches.
    nonisolated static func resolvedBinaryPath(
        override: String? = nil,
        chip: SplashChip? = SplashChip.current,
        fileExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        homebrewBinDir: String = "/opt/homebrew/bin",
        localBinDir: String? = NSHomeDirectory() + "/.local/bin"
    ) -> String {
        if let override, fileExists(override) { return override }
        let name = (chip ?? .forkM1M2).binaryName
        let homebrew = "\(homebrewBinDir)/\(name)"
        if fileExists(homebrew) { return homebrew }
        if let localBinDir {
            let local = "\(localBinDir)/\(name)"
            if fileExists(local) { return local }
        }
        return fallbackBinDir.appendingPathComponent("bin/\(name)").path
    }

    /// Test-context suppression (owner ruling 2026-11-16: this machine cannot
    /// run two splash instances). A hosted XCTest run launches a second ZGate
    /// and XCUITest marks its app-under-test with the disable key; either way
    /// the copy in question must never supervise/stop the user's real splash.
    /// Pure so `ModelProxyApp` can guard its startup call with it.
    nonisolated static func shouldSupervise(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] == nil
            && environment["ZGATE_DISABLE_SPLASH_SUPERVISION"] != "1"
    }

    // MARK: Configure (startup planning)

    func configure(settings: SplashSettings?) async {
        self.settings = settings
        guard let settings, settings.keepRunning else { return }
        let plan = SplashStartupPlanner.plan(
            keepRunning: settings.keepRunning,
            portAnswers: await probe(settings.port),
            hasChild: child != nil)
        switch plan {
        case .startOwned:
            // Fire-and-forget so configure never blocks startup on readiness.
            if let profile = settings.activeProfile {
                Task { await self.start(profile: profile) }
            }
        case .adoptExternal:
            if let profile = settings.activeProfile {
                state = .running(profile: profile.name, since: clock.now(), adopted: true)
                startAdoptedMonitoring(profile: profile)
            }
        case .none: break
        }
    }

    /// Settings refresh from the UI (`SplashTabModel.saveAndApply`): the
    /// manager's in-memory settings must track the persisted config, or the
    /// supervision guards below (adopted takeover, backoff relaunch) act on
    /// a stale `keepRunning == true` after the user toggles OFF — respawning
    /// against user intent while adopted or crashed-in-backoff (final-review
    /// F1). OFF stands supervision down WITHOUT signaling anything: the view
    /// owns stopping an owned child (`canStop`); adopted/external instances
    /// are never ours to signal. `beginStart` re-clears the suppression on
    /// the next deliberate start.
    func applySettings(_ newSettings: SplashSettings?) {
        let turnedOff = settings?.keepRunning == true && newSettings?.keepRunning != true
        settings = newSettings
        guard newSettings?.keepRunning == true else {
            suppressingRelaunch = true
            // The readiness watch is stood down when the toggle TURNS off,
            // not on every save that carries it off: with the toggle off a
            // deliberate start still leaves a loading child to that watch,
            // the only way it leaves `.starting`.
            if turnedOff {
                readinessTask?.cancel(); readinessTask = nil
            }
            adoptedTask?.cancel(); adoptedTask = nil
            if child == nil { state = .stopped }
            return
        }
    }

    // MARK: Start / stop

    func start(profile: SplashProfile, applyPendingUpdate: Bool = true) async {
        // One launch for the latest request. A start that arrives while one
        // is in flight replaces the profile that one will launch, and
        // returns: run on its own, it would wait on the same stop grace and
        // overwrite `child` while the first replacement still loads
        // (see `startInFlight`).
        if startInFlight {
            requestedProfile = profile
            return
        }
        startInFlight = true
        requestedProfile = profile
        // Pending-update gate (spec §3.4): apply before spawning when this
        // start allows it. The gate returns true whatever happened to the
        // apply — a failed update never blocks a start.
        if applyPendingUpdate, let gate = preStartUpdateGate {
            _ = await gate()
        }
        // A start that displaces an own child is a swap (spec 2026-12-26
        // §4.7): raised before the child is signalled, so no request of the
        // stop grace window walks to a relay backup. One voided while it
        // waited in the gate signals nothing.
        guard requestedProfile != nil else { startInFlight = false; return }
        if child != nil { swapFlag.set(true) }
        // The start stays in flight through the stop: a start that arrives
        // in the grace joins this one (the first rule), instead of waiting
        // on the same grace and overwriting `child` while this replacement
        // still loads.
        await stopChildIfAny()   // restart semantics: never two children
        // A start that arrived while this one waited or stopped replaced the
        // request; a stop or a quit voided it, and nothing is launched.
        guard let latest = requestedProfile else {
            startInFlight = false
            swapFlag.set(false)   // nothing launches: no swap is in progress
            return
        }
        requestedProfile = nil
        // Nothing suspends from here to `.starting`, `.stopped` or
        // `.crashed`, so no start can arrive between the two lines below.
        startInFlight = false
        beginStart(profile: latest)
        // Direct starts resolve readiness inline; detached starts (configure,
        // sweep takeover) leave it to the background task.
        if let readinessTask { await readinessTask.value }
    }

    func stop() async {
        suppressingRelaunch = true
        swapFlag.set(false)   // a deliberate stop ends the swap: the backup serves again
        // A start in flight launches nothing: one parked in the update gate
        // would launch its engine once the gate opened, and undo this stop.
        requestedProfile = nil
        // Captured BEFORE the grace window: a stop of an adopted/external
        // instance (no child) must never fire the update hook.
        let hadOwnedChild = child != nil
        await stopChildIfAny()
        // Only declare .stopped when no replacement child appeared while we
        // were parked stopping (rapid toggle off→on races through the grace
        // window; the newer start owns the state — and the child — now).
        if child == nil { state = .stopped }
        adoptedTask?.cancel(); adoptedTask = nil
        // Auto-apply seam (spec §3.4): a deliberate stop that landed an
        // OWNED child in .stopped hands the transition to UpdateCenter.
        if hadOwnedChild, case .stopped = state, let hook = ownedStoppedHook {
            Task { @MainActor in hook() }   // fire-and-forget: stop() returns now
        }
    }

    func restart(profile: SplashProfile) async {
        await start(profile: profile)
    }

    /// App-quit path (spec §3.1): stop owned child, never relaunch.
    func terminateFromApp() async {
        suppressingRelaunch = true
        requestedProfile = nil   // as stop(): a start in flight launches nothing
        swapFlag.set(false)
        await stopChildIfAny()
        adoptedTask?.cancel(); adoptedTask = nil
        state = .stopped
    }

    /// Test hook: run one adopted-monitor sweep immediately. Mirrors one
    /// monitoring iteration with the same two-miss takeover rule as
    /// `startAdoptedMonitoring`; takeover begins the owned start without
    /// awaiting readiness so the sweep returns while still `.starting`.
    func runAdoptedSweepNow() async {
        guard adoptedTask != nil else { return }
        guard await probe(settings?.port ?? 8123) else {
            adoptedMisses += 1
            if adoptedMisses >= 2,
               case .running(_, _, true) = state,
               settings?.keepRunning == true,
               let next = settings?.activeProfile {
                adoptedMisses = 0
                beginStart(profile: next)   // owned takeover
            }
            return
        }
        adoptedMisses = 0
    }

    // MARK: Internals

    /// Spawn phase of a launch — synchronous on the main actor so `child`,
    /// `launchCount` and `state = .starting` become visible atomically.
    private func beginStart(profile: SplashProfile) {
        suppressingRelaunch = false
        adoptedTask?.cancel(); adoptedTask = nil
        adoptedMisses = 0
        // Guard preset-backed profiles whose local files are missing so we
        // never spawn splash into a crash loop or trigger unwanted downloads
        // into ~/.cache/huggingface/hub on the system drive.
        let missing = profile.missingPresetFiles(storage: settings?.storage)
        if !missing.isEmpty {
            readinessTask?.cancel(); readinessTask = nil
            log.append("cannot start \(profile.name): \(missing.count) preset file(s) missing — download in Settings → Splash")
            state = .stopped
            swapFlag.set(false)                     // the swap ended: nothing is loading
            return
        }
        // Fresh lifecycle: stability has not accrued yet. Without this, a
        // pre-readiness death would consult the PREVIOUS lifecycle's
        // stableSince and reset crashAttempts on every exit, defeating
        // backoff escalation (attempt stuck at 1 forever).
        stableSince = nil
        generation += 1
        let g = generation
        state = .starting(profile: profile.name)
        do {
            let p = Process()
            p.executableURL = try effectiveBinaryPath()
            let launch = launchContext(profile)
            p.arguments = profile.serveArguments(
                port: settings?.port ?? 8123, storage: settings?.storage,
                kvFormat: launch.kvFormat, maxContext: launch.maxContext)
            // Storage override (spec §3.6): HF_HUB_CACHE rides the inherited
            // environment; without this the child sees ZGate's env verbatim.
            if let env = settings?.storage?.environment {
                p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
            }
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            Self.wire(pipe: out, into: self)
            Self.wire(pipe: err, into: self)
            wireExitWatch(for: p, profile: profile)   // before run: no exit race
            try p.run()
            child = p
            launchedProfile = LaunchedProfile(id: profile.id, modelKey: LocalModelMenu.modelKey(profile))
            launchCount += 1
            spawnReadinessTask(profile: profile, generation: g)
        } catch {
            readinessTask?.cancel(); readinessTask = nil
            log.append("launch failed: \(error.localizedDescription)")
            state = .crashed(profile: profile.name, lastExit: -1, nextRetry: nil)
            swapFlag.set(false)                     // the swap ended: the launch failed
        }
    }

    /// Spec 2026-12-15 §4.2 and 2026-12-29 §3.3: a preset-backed profile serves
    /// its window in force and KV format — a `--max-context` or `--kv-format`
    /// pinned in `extraArgs` wins at the engine, so both are applied. The KV
    /// format is the binding's choice, else the best that fits the ceiling that
    /// judges this binding: the first reserve level its plan fits (owner
    /// 2026-12-16), the same one the sheet and the tab use.
    /// Custom profiles get neither flag: their geometry is unknown, so their fit
    /// cannot be judged.
    private func launchContext(_ profile: SplashProfile) -> (kvFormat: SplashKVFormat?, maxContext: Int?) {
        guard let stored = profile.preset,
              let preset = SplashPreset.find(id: stored.presetID) else { return (nil, nil) }
        let binding = stored.applyingOverrides(from: profile.extraArgs)
        return (SplashVRAMAdvisor.resolveKVFormat(
                    preset: preset, binding: binding, ceilingBytes: launchCeilingBytes(preset, binding)),
                binding.servedContextTokens(preset: preset))
    }

    private func effectiveBinaryPath() throws -> URL {
        if let override = settings?.binaryPathOverride {
            return URL(fileURLWithPath: Self.resolvedBinaryPath(override: override))
        }
        return try binaryPathProvider()
    }

    private func spawnReadinessTask(profile: SplashProfile, generation g: Int) {
        readinessTask?.cancel()
        readinessTask = Task { [weak self] in
            guard let self else { return }
            // The deadline is one of SILENCE, not of total wait: every new
            // engine output line slides it forward (a first start can print
            // Neural Engine calibration for minutes — Muse Glimmer needs ~6),
            // while a hung engine still dies readinessTimeout after its last
            // word.
            var deadline = self.clock.now().addingTimeInterval(Self.readinessTimeout)
            var lastLineCount = self.activityLineCount()
            while self.clock.now() < deadline {
                if Task.isCancelled { return }
                if await self.probe(self.settings?.port ?? 8123) {
                    guard self.generation == g,
                          case .starting(profile.name) = self.state else { return }
                    self.becameRunning(profile: profile, adopted: false)
                    return
                }
                if Task.isCancelled { return }
                let lines = self.activityLineCount()
                if lines > lastLineCount {
                    lastLineCount = lines
                    deadline = self.clock.now().addingTimeInterval(Self.readinessTimeout)
                }
                try? await self.clock.sleep(seconds: Self.readinessPollInterval)
                try? await Task.sleep(nanoseconds: Self.realPollFloorNanos)
            }
            guard self.generation == g,
                  case .starting(profile.name) = self.state else { return }
            self.killChild()
            self.state = .crashed(profile: profile.name, lastExit: -1, nextRetry: nil)
            swapFlag.set(false)   // the swap ended: the new child never answered
        }
    }

    /// Where "engine output" is counted from: the injected test seam, else the
    /// log ring every stdout/stderr line lands in.
    private func activityLineCount() -> Int {
        if let seam = logLineCountOverride { return seam() }
        return log.lines.count
    }

    private func becameRunning(profile: SplashProfile, adopted: Bool) {
        swapFlag.set(false)   // the swap ended: the new model is up
        crashAttempts = 0
        stableSince = clock.now()
        state = .running(profile: profile.name, since: clock.now(), adopted: adopted)
    }

    /// Registers the exit watch. Uses `terminationHandler` — it fires on a
    /// Foundation background queue. `await p.waitUntilExit()` must NEVER run
    /// on the main actor: under nonsending async it executes inline there and
    /// the blocking call deadlocks the app while the child is alive.
    /// Registered before `run` so an instant-exit child cannot race it.
    private func wireExitWatch(for p: Process, profile: SplashProfile) {
        p.terminationHandler = { [weak self] process in
            Task { @MainActor in
                await self?.handleChildExit(process, profile: profile)
            }
        }
    }

    /// Unexpected-exit handling and relaunch, run INLINE in the exit watch.
    /// `crashed → backoff sleep → start` is one uninterrupted main-actor turn
    /// under the virtual clock (the intermediate `crashed` sample is
    /// unobservable), while the system clock suspends for real so production
    /// shows crashed-with-retry for the whole backoff duration.
    private func handleChildExit(_ p: Process, profile: SplashProfile) async {
        guard p === child else { return }   // stopped-then-replaced: ignore
        child = nil
        launchedProfile = nil
        if case .starting = state { swapFlag.set(false) }   // the new child died while loading
        // An exit while a start is in flight is no crash: it is the stop
        // that start's own launch waits on, or a death that launch follows.
        // The state stays `.stopping` while that start stops the engine —
        // it must not pass through `.stopped`, where the chip blinks off and
        // the popover's menu opens for an instant — and says `.stopped`
        // otherwise, until the launch. With the toggle on, no relaunch is
        // counted or scheduled beside the start already in flight.
        guard !startInFlight else {
            if state != .stopping { state = .stopped }
            return
        }
        let keepRunning = settings?.keepRunning ?? false
        guard !suppressingRelaunch, keepRunning else {
            if state != .stopped { state = .stopped }
            return
        }
        // Stability reset (spec §3.1): only THIS lifecycle's stability counts.
        // stableSince is nil unless this launch reached readiness (beginStart
        // clears it), so consecutive pre-readiness deaths keep accumulating
        // attempts up to the cap, and a crash after a genuinely stable run
        // (readiness + >= stableReset of running) restarts at attempt 1.
        if let stable = stableSince,
           clock.now().timeIntervalSince(stable) >= SplashBackoff.stableReset {
            crashAttempts = 0
        }
        crashAttempts += 1
        let delay = SplashBackoff.delay(attempt: crashAttempts)
        state = .crashed(
            profile: profile.name, lastExit: p.terminationStatus,
            nextRetry: clock.now().addingTimeInterval(delay))
        generation += 1   // stale readiness loops must not act
        try? await clock.sleep(seconds: delay)
        guard !suppressingRelaunch,
              case .crashed(let name, _, _) = state, name == profile.name,
              let next = settings?.activeProfile else { return }
        // Crash relaunch never waits on a download (spec §3.4): the gate is
        // skipped — splash is DOWN, getting it back up comes first.
        await start(profile: next, applyPendingUpdate: false)
    }

    private func startAdoptedMonitoring(profile: SplashProfile) {
        adoptedTask?.cancel()
        var misses = 0
        adoptedTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await self.clock.sleep(seconds: Self.adoptedProbeInterval)
                guard await self.probe(self.settings?.port ?? 8123) else {
                    misses += 1
                    if misses >= 2 {
                        guard case .running(_, _, true) = self.state,
                              self.settings?.keepRunning == true,
                              let next = self.settings?.activeProfile else { return }
                        await self.start(profile: next)   // owned takeover
                        return
                    }
                    continue
                }
                misses = 0
            }
        }
    }

    private func stopChildIfAny() async {
        generation += 1
        readinessTask?.cancel(); readinessTask = nil
        guard let p = child else { return }
        state = .stopping
        p.terminate()   // SIGTERM
        let deadline = clock.now().addingTimeInterval(Self.stopGrace)
        while p.isRunning && clock.now() < deadline {
            try? await clock.sleep(seconds: 0.2)
            // Real floor so a TERM-obeying child can actually exit before
            // escalation even under the instant virtual clock.
            try? await Task.sleep(nanoseconds: Self.realStopFloorNanos)
        }
        if p.isRunning {
            // Escalation hits OUR captured process only: the tracked child
            // may since have been replaced by a newer start that raced
            // through the grace window — never SIGKILL the replacement.
            if child === p { kill(p.processIdentifier, SIGKILL) }
        }
        _ = try? p.waitUntilExit()
        // Identity-guarded epilogue: erasing a replacement child here would
        // orphan it (UI .stopped + canStop false while it still serves on
        // :8000) and defeat quit-time cleanup, which consults `child`.
        if child === p {
            child = nil
            launchedProfile = nil
        }
    }

    private func killChild() {
        guard let p = child, p.isRunning else { child = nil; launchedProfile = nil; return }
        kill(p.processIdentifier, SIGKILL)
        _ = try? p.waitUntilExit()
        child = nil
        launchedProfile = nil
    }

    /// Pipes child output lines into the ring buffer (main-actor hops).
    nonisolated private static func wire(pipe: Pipe, into manager: SplashManager) {
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(data: data, encoding: .utf8) ?? ""
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            guard !lines.isEmpty else { return }
            Task { @MainActor in
                for line in lines { manager.log.append(String(line)) }
            }
        }
    }
}
