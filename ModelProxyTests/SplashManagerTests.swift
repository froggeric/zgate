import Foundation
import Testing
@testable import ZGate

/// Writes a stub executable; `ignoreTerm` makes it trap SIGTERM. Free
/// function so @Sendable binaryPathProvider closures can capture it without
/// dragging the suite struct in.
func writeSplashStub(ignoreTerm: Bool = false) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("splash-stub-\(UUID().uuidString).sh").removedAtTestExit
    let body = ignoreTerm
        ? #"""
        #!/bin/sh
        echo "stub up"
        trap '' TERM
        while :; do sleep 0.05; done
        """#
        : #"""
        #!/bin/sh
        echo "stub up"
        while :; do sleep 0.05; done
        """#
    try body.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// Clock whose FIRST sleep parks on a gate the test opens — makes a
/// stop-vs-replacement-start interleave deterministic (the stop is held
/// inside its grace window while the replacement start runs to completion;
/// no wake-order race between two parked grace loops).
@MainActor final class GatedSplashClock: SplashClock, @unchecked Sendable {
    let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_700_000_000)
    private var gate: CheckedContinuation<Void, Never>?
    private var gateOpened = false
    private var sleeps = 0
    /// True once the gated first sleep is parked.
    var gateParked: Bool { lock.withLock { gate != nil } }
    nonisolated init() {}   // default-arg expressions are checked nonisolated
    func now() -> Date { lock.withLock { current } }
    func sleep(seconds: TimeInterval) async throws {
        let gated = lock.withLock { () -> Bool in
            sleeps += 1
            if sleeps == 1 && !gateOpened { return true }
            current = current.addingTimeInterval(seconds)
            return false
        }
        if gated {
            await withCheckedContinuation { c in lock.withLock { gate = c } }
            lock.withLock { current = current.addingTimeInterval(seconds) }
        }
    }
    /// Release the parked first sleep (idempotent).
    func openGate() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            gateOpened = true
            let w = gate
            gate = nil
            return w
        }
        waiter?.resume()
    }
}

@Suite(.serialized) @MainActor struct SplashManagerTests {

    /// Virtual clock: sleep() advances time instantly — the readiness loop
    /// and backoff schedule run at full virtual speed. @MainActor matches the
    /// SplashClock requirement, so manager-side clock calls execute without
    /// suspension and state transitions stay atomic per main-actor turn.
    @MainActor final class ManualClock: SplashClock, @unchecked Sendable {
        let lock = NSLock(); var current = Date(timeIntervalSince1970: 1_700_000_000)
        nonisolated init() {}   // default-arg expressions are checked nonisolated
        func now() -> Date { lock.withLock { current } }
        func sleep(seconds: TimeInterval) async throws {
            lock.withLock { current = current.addingTimeInterval(seconds) }
        }
    }

    func makeManager(
        clock: ManualClock = ManualClock(),
        probeResult: @Sendable @escaping (Int) async -> Bool
    ) -> SplashManager {
        SplashManager(
            binaryPathProvider: { try! writeSplashStub() },   // fresh stub per launch
            clock: clock,
            probe: probeResult)
    }

    /// Bounded real-time wait for the stub's first stdout line to reach the
    /// log ring. stdout arrival proves the script is executing (trap line is
    /// the next statement), so signals land post-startup regardless of
    /// machine load — fixed sleeps flaked under full-suite parallel load.
    func waitForStubStdout(_ m: SplashManager, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !m.log.lines.contains("stub up"), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @Test func plannerCoversOwnershipMatrix() {
        #expect(SplashStartupPlanner.plan(keepRunning: false, portAnswers: true, hasChild: false) == .none)
        #expect(SplashStartupPlanner.plan(keepRunning: true, portAnswers: true, hasChild: false) == .adoptExternal)
        #expect(SplashStartupPlanner.plan(keepRunning: true, portAnswers: true, hasChild: true) == .none)
        #expect(SplashStartupPlanner.plan(keepRunning: true, portAnswers: false, hasChild: true) == .none)
        #expect(SplashStartupPlanner.plan(keepRunning: true, portAnswers: false, hasChild: false) == .startOwned)
        // Reviewer hardening: the doubling schedule saturates at the 60 s cap.
        #expect(SplashBackoff.delay(attempt: 100) == 60)
    }

    /// An own child is keyed on the profile it was launched with — its id and
    /// its model key — from the launch on, so that a load in progress counts.
    /// A stop and a quit leave no own child, and forget it; the next launch
    /// remembers its own profile.
    @Test func anOwnChildRemembersTheProfileItWasLaunchedWith() async throws {
        let probe = SplashProbeSwitch()
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub() },   // fresh stub per launch
            clock: ManualClock(), probe: { _ in await probe.answers() })
        let profile = SplashProfile(name: "p", model: "m")
        let remembered = SplashManager.LaunchedProfile(
            id: profile.id, modelKey: LocalModelMenu.modelKey(profile))
        #expect(m.launchedProfile == nil)

        let start = Task { await m.start(profile: profile) }
        let loadingBy = Date().addingTimeInterval(5)
        while m.state != .starting(profile: "p"), Date() < loadingBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(m.state == .starting(profile: "p"))
        #expect(m.launchedProfile == remembered)   // a load in progress counts
        await probe.startAnswering()
        await start.value
        #expect(m.state == .running(profile: "p", since: m.stateRunningSince!, adopted: false))
        #expect(m.launchedProfile == remembered)
        try await m.stop()
        #expect(m.launchedProfile == nil)          // no own child is left

        let other = SplashProfile(name: "q", model: "n")
        await m.start(profile: other)
        #expect(m.launchedProfile == .init(id: other.id, modelKey: LocalModelMenu.modelKey(other)))
        await m.terminateFromApp()
        #expect(m.launchedProfile == nil)
    }

    /// An own child that exits is no child to remember, and an adopted
    /// instance — which ZGate did not launch — is remembered by nothing.
    @Test func anExitAndAnAdoptedInstanceLeaveNoLaunchedProfile() async throws {
        let stubURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-quickexit-\(UUID().uuidString).sh").removedAtTestExit
        try #"""
        #!/bin/sh
        echo "dying"
        """#.write(to: stubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubURL.path)
        // The stub's exit reaches the manager from outside (Foundation's exit
        // watch, then a main-actor task), and the virtual clock must not
        // outpace it. Free-running, the readiness watch spends its 120 s of
        // silence in about half a second of real time. That is about what a
        // freshly launched stub needs merely to start and exit here when the
        // host is otherwise idle, and less than it needs beside other suites'
        // parallel launches: the watch then kills a child that has not got
        // that far and reports `.crashed` (red in every multi-suite run,
        // green alone). So the watch is held at its first poll until the
        // exit watch has run.
        let clock = GatedSplashClock()
        let m = SplashManager(binaryPathProvider: { stubURL }, clock: clock, probe: { _ in false })
        let start = Task { await m.start(profile: SplashProfile(name: "p", model: "m")) }
        // The readiness watch parks on the gate at its first poll.
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        // Held there until the exit watch has run: it clears `child` and sets
        // `.stopped` in one main-actor turn (real time, bounded).
        let exitedBy = Date().addingTimeInterval(10)
        while m.child != nil, Date() < exitedBy {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        clock.openGate()
        await start.value   // returns once the readiness watch gives up
        #expect(m.state == .stopped)
        #expect(m.child == nil)
        #expect(m.launchedProfile == nil)

        let adopted = makeManager { _ in true }
        let saved = SplashProfile(name: "p", model: "m")
        await adopted.configure(settings: SplashSettings(
            keepRunning: true, activeProfileID: saved.id, profiles: [saved]))
        #expect(adopted.state == .running(profile: "p", since: adopted.stateRunningSince!, adopted: true))
        #expect(adopted.launchedProfile == nil)
        await adopted.stop()
    }

    @Test func startReachesRunningAndPipesStdout() async throws {
        let m = makeManager { _ in true }
        try await m.start(profile: SplashProfile(name: "p", model: "m"))
        #expect(m.state == .running(profile: "p", since: m.stateRunningSince!, adopted: false))
        #expect(m.launchCount == 1)
        try await waitForStubStdout(m)
        #expect(m.log.lines.contains("stub up"))
        try await m.stop()
    }

    @Test func readinessTimeoutFailsToCrashed() async throws {
        let m = makeManager { _ in false }
        try await m.start(profile: SplashProfile(name: "p", model: "m"))
        if case .crashed = m.state {} else { Issue.record("expected crashed, got \(m.state)") }
        #expect(m.child == nil)
    }

    /// Seam box feeding the readiness loop a deterministic "engine output"
    /// line count keyed to poll calls (one poll = 0.5 virtual seconds).
    private final class ActivityBox: @unchecked Sendable {
        let lock = NSLock()
        var calls = 0
        var lines = 0
    }

    /// The readiness deadline is one of SILENCE, not of total wait: a first
    /// start that keeps printing (Muse Glimmer's ~6-minute Neural Engine setup)
    /// slides the deadline forward; a hung engine still dies readinessTimeout
    /// after its last output.
    @Test func readinessSurvivesCalibrationOutputAndDiesOnSilence() async throws {
        let clock = ManualClock()
        let box = ActivityBox()
        let t0 = clock.now()
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub() },
            clock: clock,
            probe: { _ in false },
            logLineCount: {
                box.lock.withLock {
                    // "Calibration" output every 10 virtual seconds (20 polls)
                    // for 400 virtual seconds, then silence while still not
                    // serving.
                    box.calls += 1
                    box.lines = box.calls < 800 ? 1 + box.calls / 20 : 41
                    return box.lines
                }
            })
        try await m.start(profile: SplashProfile(name: "p", model: "m"))
        if case .crashed = m.state {} else { Issue.record("expected crashed, got \(m.state)") }
        #expect(m.child == nil)
        let waited = clock.now().timeIntervalSince(t0)
        #expect(waited >= 400)   // outlived the whole calibration burst
        #expect(waited >= 510)   // then served the full silence deadline
        #expect(waited <= 560)   // and did not become an infinite wait
    }

    @Test func stopReapsTermObeyingChild() async throws {
        let m = makeManager { _ in true }
        try await m.start(profile: SplashProfile(name: "p", model: "m"))
        // Wait for the stub to come up so TERM lands on a running shell
        // (not a pre-exec fork) and the reaping path is exercised.
        try await waitForStubStdout(m)
        try await m.stop()
        #expect(m.state == .stopped)
        #expect(m.child == nil)
    }

    @Test func stopEscalatesToKillWhenTermIgnored() async throws {
        let clock = ManualClock()
        // one stub shared: binaryPathProvider must return the TERM-ignorer
        let stub = try writeSplashStub(ignoreTerm: true)
        let m = SplashManager(
            binaryPathProvider: { stub }, clock: clock, probe: { _ in true })
        try await m.start(profile: SplashProfile(name: "p", model: "m"))
        // TERM must land AFTER the stub's `trap '' TERM` line executes or the
        // child dies pre-trap and the escalation path is never exercised.
        // stdout arrival (next statement after the echo) proves it.
        try await waitForStubStdout(m)
        let childProcess = m.child
        let t0 = clock.now()
        try await m.stop()   // virtual grace elapses instantly via ManualClock
        // Escalation pins: the grace loop must actually elapse stopGrace on
        // the virtual clock, and the child must have died to SIGKILL as an
        // uncaught signal — deleting the grace loop or killChild now fails.
        #expect(clock.now().timeIntervalSince(t0) >= SplashManager.stopGrace)
        #expect(childProcess?.terminationReason == .uncaughtSignal)
        #expect(childProcess?.terminationStatus == Int32(SIGKILL))
        #expect(m.state == .stopped)
        #expect(m.child == nil)
    }

    @Test func stopRacingReplacementStartKeepsReplacementChild() async throws {
        // I2 regression (fix round 1): a stop parked in its grace window
        // while a replacement start spawns a new child must not erase (or
        // signal) that child in its epilogue — the old unconditional
        // `child = nil` orphaned the replacement (UI .stopped + canStop
        // false while it still served on :8000; quit-time cleanup then saw
        // child == nil and let it survive the app). The gated clock parks
        // the stop's FIRST grace poll until the test opens the gate, so the
        // replacement start provably completes inside the grace window.
        let clock = GatedSplashClock()
        let ignoreTerm = LockedBox(value: true)
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub(ignoreTerm: ignoreTerm.load()) },
            clock: clock, probe: { _ in true })
        try await m.start(profile: SplashProfile(name: "a", model: "m"))
        try await waitForStubStdout(m)   // A executing; TERM trap armed
        ignoreTerm.store(false)          // the replacement child obeys TERM
        let stopTask = Task { await m.stop() }
        // Wait for the stop to park inside its grace window (first clock sleep).
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(clock.gateParked)
        // Replacement start INSIDE the grace window: its own stopChildIfAny
        // escalates to SIGKILL on A, then B spawns and reaches running.
        try await m.start(profile: SplashProfile(name: "b", model: "m"))
        clock.openGate()
        await stopTask.value
        // The stop's epilogue must not erase the replacement child: B stays
        // tracked, running and stoppable.
        #expect(m.child != nil)
        #expect(m.canStop)
        #expect(m.state == .running(profile: "b", since: m.stateRunningSince!, adopted: false))
        try await m.stop()   // cleanup: replacement obeys TERM, reaps cleanly
        #expect(m.state == .stopped)
        #expect(m.child == nil)
    }

    /// Spec 2026-12-26 §4.7: a start that displaces an own child raises the
    /// swap flag before the child is signalled; it drops when the state
    /// leaves `.starting`. A first start displaces nothing and raises nothing.
    @Test func swapFlagSpansAStartThatDisplacesAnOwnedChild() async throws {
        let clock = GatedSplashClock()
        let ignoreTerm = LockedBox(value: true)
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub(ignoreTerm: ignoreTerm.load()) },
            clock: clock, probe: { _ in true })
        await m.start(profile: SplashProfile(name: "a", model: "m"))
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
        await m.stop()
    }

    /// Spec 2026-12-26 §4.7: the flag also drops when the readiness watch
    /// itself kills the new child — that exit is only observed once `child`
    /// was cleared, so no exit handler can end the swap.
    @Test func swapFlagDropsWhenTheNewChildNeverAnswers() async throws {
        let clock = ManualClock()
        let answering = LockedBox(value: true)
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub() },
            clock: clock, probe: { _ in answering.load() })
        try await m.start(profile: SplashProfile(name: "a", model: "m"))
        #expect(m.child != nil)          // A runs: the next start displaces it

        answering.store(false)          // the port goes dark: B never answers
        try await m.start(profile: SplashProfile(name: "b", model: "m"))
        #expect(m.state == .crashed(profile: "b", lastExit: -1, nextRetry: nil))
        #expect(!m.isSwapping)          // dropped: the readiness timeout ended the swap
    }

    @Test func unexpectedExitRelaunchesWithBackoff() async throws {
        let clock = ManualClock()
        let stubURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-quickexit-\(UUID().uuidString).sh").removedAtTestExit
        try #"""
        #!/bin/sh
        echo "dying"
        """#.write(to: stubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: stubURL.path)
        // Probe silent at configure time (plan = startOwned) and answering
        // from then on (readiness + retries succeed). A constant-true probe
        // would make configure adopt the port instead of ever launching, so
        // no child could exit and launchCount could never reach 2.
        let box = LockedBox(value: false)
        let m = SplashManager(binaryPathProvider: { stubURL }, clock: clock, probe: { _ in box.load() })
        let settings = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        await m.configure(settings: settings)
        box.store(true)
        // child exits after ~50-200 ms of sh startup per cycle (more under
        // parallel-suite load); backoff sleeps are virtual; probe true on
        // retry. 2 s fits several full relaunch cycles so launchCount >= 2
        // has margin.
        try await Task.sleep(nanoseconds: 2_000_000_000)
        #expect(m.launchCount >= 2)
        if case .running = m.state {} else if case .starting = m.state {} else {
            Issue.record("expected running/starting after relaunch, got \(m.state)")
        }
        await m.terminateFromApp()
    }

    @Test func consecutivePreReadinessDeathsAccumulateBackoff() async throws {
        // Regression pin (review round 1): the exit-time stability reset must
        // only consult the EXITED lifecycle's stability. With a stale
        // stableSince from a previous ≥5-min-stable run, every pre-readiness
        // death reset attempts to 0 → attempt 1 → ~1 s relaunch loop forever,
        // 60 s cap unreachable (each cycle can mmap a 28 GB model).
        let clock = ManualClock()
        let stableURL = try writeSplashStub()   // stay-alive: accrues stability
        let poisonURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-quickexit-\(UUID().uuidString).sh").removedAtTestExit
        try #"""
        #!/bin/sh
        echo "dying"
        """#.write(to: poisonURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: poisonURL.path)
        let probeBox = LockedBox(value: false)
        let poison = LockedBox(value: false)
        let m = SplashManager(
            binaryPathProvider: { poison.load() ? poisonURL : stableURL },
            clock: clock, probe: { _ in probeBox.load() })
        let settings = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        await m.configure(settings: settings)   // startOwned (probe silent) → stable stub
        probeBox.store(true)                    // readiness resolves → becameRunning
        try await Task.sleep(nanoseconds: 300_000_000)   // let launch #1 settle
        #expect(m.crashAttempts == 0)
        try await clock.sleep(seconds: SplashBackoff.stableReset)   // virtual +5 min
        // Now the "binary breaks": probe never answers, launches die pre-readiness.
        probeBox.store(false)
        poison.store(true)
        m.child?.terminate()                    // crash the stable lifecycle (own stub)
        try await Task.sleep(nanoseconds: 3_000_000_000)   // several poison cycles
        #expect(m.launchCount >= 3)
        // The fix: beginStart clears stableSince, so pre-readiness deaths
        // accumulate (1, 2, 3, …). The stale-stableSince bug held this at 1.
        #expect(m.crashAttempts >= 3)
        await m.terminateFromApp()
    }

    @Test func adoptExternalWhenPortAnswers() async throws {
        let m = makeManager { _ in true }
        let settings = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        await m.configure(settings: settings)
        #expect(m.state == .running(profile: "p", since: m.stateRunningSince!, adopted: true))
        #expect(m.launchCount == 0)
        #expect(m.canStop == false)
    }

    @Test func adoptedDeathTakesOverWithOwnedStart() async throws {
        // probe answers for the first sweep(s), then stops answering
        let box = LockedBox(value: true)
        let m = makeManager { _ in box.load() }
        let settings = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        await m.configure(settings: settings)
        #expect(m.state == .running(profile: "p", since: m.stateRunningSince!, adopted: true))
        box.store(false)
        await m.runAdoptedSweepNow()   // test hook: two sweeps = takeover
        await m.runAdoptedSweepNow()
        #expect(m.launchCount == 1)
        if case .starting = m.state {} else {
            Issue.record("expected owned start after adopted death, got \(m.state)")
        }
        await m.terminateFromApp()
    }

    @Test func togglingKeepRunningOffStandsDownSupervision() async throws {
        // F1 regression (final review): settings reached the manager only at
        // launch, so after the UI toggle flipped keepRunning OFF the adopted
        // takeover and backoff-relaunch guards still read a stale true and
        // respawned against user intent. Two windows, both pinned here:
        // (a) adopted — toggle off, external dies, sweeps must NOT take over;
        // (b) crashed-in-backoff — toggle off while the relaunch is parked in
        //     its backoff sleep; waking it must NOT spawn.
        let on = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        let off = SplashSettings(keepRunning: false, profiles: [SplashProfile(name: "p", model: "m")])

        // (a) adopted window: probe answers at configure, dies after OFF.
        let box = LockedBox(value: true)
        let adopted = makeManager { _ in box.load() }
        await adopted.configure(settings: on)
        if case .running(_, _, true) = adopted.state {} else {
            Issue.record("expected adopted running, got \(adopted.state)")
        }
        adopted.applySettings(off)   // the saveAndApply path's refresh
        #expect(adopted.state == .stopped)
        box.store(false)
        await adopted.runAdoptedSweepNow()
        await adopted.runAdoptedSweepNow()
        #expect(adopted.launchCount == 0)
        if case .stopped = adopted.state {} else {
            Issue.record("expected stopped after sweeps with keepRunning off, got \(adopted.state)")
        }

        // (b) crashed-in-backoff window: owned running (probe answers, so the
        // inline start resolves readiness without a clock sleep), crash it —
        // the backoff sleep is then the FIRST clock sleep and parks on the
        // gate; OFF while parked; open the gate and the relaunch must abort.
        let clock = GatedSplashClock()
        let stubURL = try writeSplashStub()   // stay-alive, TERM-obeying
        let parked = SplashManager(
            binaryPathProvider: { stubURL }, clock: clock, probe: { _ in true })
        parked.applySettings(on)
        try await parked.start(profile: SplashProfile(name: "p", model: "m"))
        #expect(parked.launchCount == 1)
        if case .running = parked.state {} else {
            Issue.record("expected owned running, got \(parked.state)")
        }
        parked.child?.terminate()
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(clock.gateParked)   // exit handled; relaunch parked in backoff
        if case .crashed = parked.state {} else {
            Issue.record("expected crashed while parked in backoff, got \(parked.state)")
        }
        parked.applySettings(off)   // toggle OFF mid-backoff
        #expect(parked.state == .stopped)
        clock.openGate()   // wake the parked relaunch — must observe OFF
        #expect(parked.launchCount == 1)
        if case .stopped = parked.state {} else {
            Issue.record("expected stopped after backoff wake with keepRunning off, got \(parked.state)")
        }
        await adopted.terminateFromApp()
        await parked.terminateFromApp()
    }

    // MARK: Launch env (Task 4, spec §3.6)

    /// beginStart passes the inherited environment plus HF_HUB_CACHE when
    /// storage.modelCacheLocation is set. The stub script dumps its env and
    /// argv to a file under a temp dir; the spawned process must show BOTH
    /// the override AND the inherited PATH.
    @Test func launchInjectsHFCacheEnv() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-env-\(UUID().uuidString)", isDirectory: true).removedAtTestExit
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dump = dir.appendingPathComponent("launch.txt").path
        let stub = dir.appendingPathComponent("stub.sh")
        try #"""
        #!/bin/sh
        env > 'DUMP'
        printf '%s\n' "$@" >> 'DUMP'
        while :; do sleep 0.05; done
        """#
        .replacingOccurrences(of: "DUMP", with: dump)
        .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let m = SplashManager(
            binaryPathProvider: { stub }, clock: ManualClock(), probe: { _ in true })
        var settings = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        settings.storage = SplashStorage(modelCacheLocation: "/v/hub")
        m.applySettings(settings)
        try await m.start(profile: settings.activeProfile!)

        // Bounded real wait for the dump's CONTENT, not its mere existence
        // (Task 10 companion fix): the stub's `env > dump` redirect creates
        // the file before flushing, so reading right after `fileExists`
        // races the write and intermittently saw a partial dump. Both
        // markers present = the stub finished writing; keep polling until
        // then and let the expectations below fail loudly on timeout.
        let deadline = Date().addingTimeInterval(10)
        var lines: [String] = []
        while Date() < deadline {
            if let text = try? String(contentsOfFile: dump, encoding: .utf8) {
                lines = text.split(separator: "\n").map(String.init)
                if lines.contains(where: { $0.hasPrefix("PATH=") }),
                   lines.contains("HF_HUB_CACHE=/v/hub") {
                    break
                }
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(lines.contains("HF_HUB_CACHE=/v/hub"))
        #expect(lines.contains { $0.hasPrefix("PATH=") })   // inherited env survives

        try await m.stop()
        #expect(m.state == .stopped)
    }

    /// Spec 2026-12-15 §4.2: a preset-backed profile spawns with its resolved
    /// KV format and its preset's window; a custom profile with neither.
    @Test func launchPassesPresetKVFormatAndContext() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-kv-\(UUID().uuidString)", isDirectory: true).removedAtTestExit
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dump = dir.appendingPathComponent("args.txt").path
        let stub = dir.appendingPathComponent("stub.sh")
        try #"""
        #!/bin/sh
        printf '%s\n' "$@" > 'DUMP'
        while :; do sleep 0.05; done
        """#
        .replacingOccurrences(of: "DUMP", with: dump)
        .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let gib: Int64 = 1_073_741_824

        // `modelDir` set keeps the missing-files guard quiet; the binding stays preset-backed.
        func presetProfile(_ presetID: String, extraArgs: [String] = []) -> SplashProfile {
            var p = SplashProfile.fromPreset(SplashPresetBinding(presetID: presetID, quant: "UD-Q8_K_XL"))!
            p.modelDir = "/tmp/any.gguf"
            p.extraArgs = extraArgs
            return p
        }
        func spawn(_ profile: SplashProfile, ceiling: Int64) async throws -> [String] {
            try? "".write(toFile: dump, atomically: true, encoding: .utf8)
            let m = SplashManager(
                binaryPathProvider: { stub }, clock: ManualClock(), probe: { _ in true },
                launchCeilingBytes: { _, _ in ceiling })
            m.applySettings(SplashSettings(keepRunning: true, activeProfileID: profile.id, profiles: [profile]))
            await m.start(profile: profile)
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let text = try? String(contentsOfFile: dump, encoding: .utf8), text.contains("--port") {
                    let argv = text.split(separator: "\n").map(String.init)
                    await m.stop()
                    return argv
                }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            await m.stop()
            return []
        }
        func value(_ argv: [String], _ flag: String) throws -> String {
            let i = try #require(argv.firstIndex(of: flag), "no \(flag) in \(argv)")
            return argv[i + 1]
        }

        // An 88 GiB budget (96 GiB Mac, no wired limit): BF16 at the Qwen 3.8 window.
        let roomy = try await spawn(presetProfile("qwen3.8-27b"), ceiling: 72 * gib)
        #expect(try value(roomy, "--kv-format") == "bf16")
        #expect(try value(roomy, "--max-context") == "262144")
        // A 48 GiB ceiling (a 64 GiB Mac with its wired limit set to 48 GiB): INT8, window unchanged.
        let tight = try await spawn(presetProfile("qwen3.8-27b"), ceiling: 48 * gib)
        #expect(try value(tight, "--kv-format") == "int8")
        #expect(try value(tight, "--max-context") == "262144")
        // 20 GiB ceiling: nothing fits, so the fewest-bytes format goes out,
        // leaving the engine the most room (ruled 2026-12-16).
        let floor = try await spawn(presetProfile("qwen3.8-27b"), ceiling: 20 * gib)
        #expect(try value(floor, "--kv-format") == "int8")
        // Qwen 4: NVFP4 at 1,000,000.
        let q4 = try await spawn(presetProfile("qwen4-35b-a3b"), ceiling: 72 * gib)
        #expect(try value(q4, "--kv-format") == "nvfp4")
        #expect(try value(q4, "--max-context") == "1000000")
        // A format pinned in extraArgs is not duplicated; the window still goes.
        let pinned = try await spawn(presetProfile("qwen3.8-27b", extraArgs: ["--kv-format=int8"]), ceiling: 72 * gib)
        #expect(!pinned.contains("--kv-format") && pinned.contains("--kv-format=int8"))
        #expect(try value(pinned, "--max-context") == "262144")
        // A step saved on the binding (spec 2026-12-29 §3.3) is the window that goes.
        var stepped = try #require(SplashProfile.fromPreset(
            SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL", maxContextTokens: 200_000)))
        stepped.modelDir = "/tmp/any.gguf"
        let step = try await spawn(stepped, ceiling: 20 * gib)
        #expect(try value(step, "--max-context") == "200000")
        // A window pinned in extraArgs wins over the step and is not duplicated.
        stepped.extraArgs = ["--max-context", "131072"]
        let pinnedWindow = try await spawn(stepped, ceiling: 20 * gib)
        #expect(pinnedWindow.filter { $0.hasPrefix("--max-context") }.count == 1)
        #expect(try value(pinnedWindow, "--max-context") == "131072")
        // A custom profile gets neither flag, exactly as in 2.13.
        let plain = try await spawn(
            SplashProfile(name: "custom", model: "local/x", modelDir: "/tmp/x.gguf"), ceiling: 72 * gib)
        #expect(plain == ["serve", "--model", "local/x", "--model-dir", "/tmp/x.gguf", "--port", "8123"])
    }

    @Test func liveWiredLimitMBReadsWhatSysctlPrints() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
        p.arguments = ["-n", "iogpu.wired_limit_mb"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let printed = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(printed != nil)
        #expect(String(WiredLimitService.liveWiredLimitMB()) == printed)
    }

    // MARK: Update hooks (Task 6, spec §3.4 apply side)

    /// The pre-start gate is AWAITED before spawning: while it is parked
    /// no child exists, no launch counted, state untouched.
    @Test func startAwaitsPreStartUpdateGateBeforeSpawn() async throws {
        let m = makeManager { _ in true }
        let gate = OneShotGate()
        var gateCalls = 0
        m.preStartUpdateGate = {
            gateCalls += 1
            await gate.park()
            return true
        }
        let startTask = Task { await m.start(profile: SplashProfile(name: "p", model: "m")) }
        let parkedBy = Date().addingTimeInterval(5)
        while !gate.parked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(gate.parked)
        #expect(gateCalls == 1)
        #expect(m.launchCount == 0)   // gate strictly before the spawn
        #expect(m.child == nil)
        #expect(m.state == .stopped)
        gate.open()
        await startTask.value
        #expect(m.state == .running(profile: "p", since: m.stateRunningSince!, adopted: false))
        #expect(m.launchCount == 1)
        try await m.stop()
    }

    /// A start parked in the gate is in flight, and no state says so: the
    /// old engine still runs. A start that arrives then supersedes it: the
    /// parked start launches the later profile, so one replacement is
    /// launched and `child` tracks it. Run on its own, the second would wait
    /// on the same stop grace and overwrite `child` while the first
    /// replacement still loaded. The flag drops once the start has passed
    /// the gate.
    @Test func aSecondStartSupersedesOneParkedInTheGate() async throws {
        let m = makeManager { _ in true }
        await m.start(profile: SplashProfile(name: "a", model: "m"))
        try await waitForStubStdout(m)
        let runningA = SplashState.running(profile: "a", since: m.stateRunningSince!, adopted: false)
        #expect(!m.startInFlight)
        // The gate parks the first start only: a second one that entered it
        // would have to be released for this test to end.
        let gate = OneShotGate()
        var gateCalls = 0
        m.preStartUpdateGate = {
            gateCalls += 1
            if gateCalls == 1 { await gate.park() }
            return true
        }
        let first = Task { await m.start(profile: SplashProfile(name: "b", model: "m")) }
        let parkedBy = Date().addingTimeInterval(5)
        while !gate.parked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(gate.parked)
        // Visible before the gate, while no state says so.
        #expect(m.startInFlight)
        #expect(m.state == runningA)

        let secondReturned = LockedBox(value: false)
        let second = Task {
            await m.start(profile: SplashProfile(name: "c", model: "m"))
            secondReturned.store(true)
        }
        let returnedBy = Date().addingTimeInterval(5)
        while !secondReturned.load(), Date() < returnedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        // Taken at once, and nothing runs on its own: the parked start still
        // holds the launch.
        #expect(secondReturned.load())
        #expect(gateCalls == 1)
        #expect(m.launchCount == 1)
        #expect(m.state == runningA)
        #expect(m.startInFlight)

        gate.open()
        await first.value
        await second.value
        // One replacement, launched for the later request, and tracked.
        #expect(m.state == .running(profile: "c", since: m.stateRunningSince!, adopted: false))
        #expect(m.launchCount == 2)
        #expect(m.child?.isRunning == true)
        #expect(!m.startInFlight)
        await m.stop()
    }

    /// The crash-relaunch flag's meaning, pinned directly: a start that
    /// skips pending-update application never enters the gate.
    @Test func startWithoutPendingUpdateSkipsGate() async throws {
        let m = makeManager { _ in true }
        var gateCalls = 0
        m.preStartUpdateGate = { gateCalls += 1; return true }
        try await m.start(profile: SplashProfile(name: "p", model: "m"), applyPendingUpdate: false)
        #expect(gateCalls == 0)
        #expect(m.state == .running(profile: "p", since: m.stateRunningSince!, adopted: false))
        try await m.stop()
    }

    /// A crash relaunch (handleChildExit tail) must not wait on a download:
    /// the initial launch enters the gate once, none of the relaunches do.
    @Test func crashRelaunchSkipsPreStartUpdateGate() async throws {
        let clock = ManualClock()
        let stubURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("splash-quickexit-\(UUID().uuidString).sh").removedAtTestExit
        try #"""
        #!/bin/sh
        echo "dying"
        """#.write(to: stubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: stubURL.path)
        let probeBox = LockedBox(value: false)
        let m = SplashManager(binaryPathProvider: { stubURL }, clock: clock, probe: { _ in probeBox.load() })
        let gateCalls = LockedBox(value: 0)
        m.preStartUpdateGate = { gateCalls.store(gateCalls.load() + 1); return true }
        let settings = SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")])
        await m.configure(settings: settings)   // startOwned → detached start → gate once
        probeBox.store(true)
        try await Task.sleep(nanoseconds: 2_000_000_000)   // several relaunch cycles
        #expect(m.launchCount >= 2)
        #expect(gateCalls.load() == 1)   // the relaunch tail never re-enters
        await m.terminateFromApp()
    }

    /// One deliberate stop of an OWNED child fires the hook exactly once;
    /// a second stop with no child never re-fires it.
    @Test func deliberateOwnedStopFiresHookExactlyOnce() async throws {
        let m = makeManager { _ in true }
        try await m.start(profile: SplashProfile(name: "p", model: "m"))
        try await waitForStubStdout(m)
        let fires = LockedBox(value: 0)
        m.ownedStoppedHook = { fires.store(fires.load() + 1) }
        try await m.stop()
        #expect(m.state == .stopped)
        let firedBy = Date().addingTimeInterval(5)
        while fires.load() == 0, Date() < firedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(fires.load() == 1)
        try await m.stop()   // no owned child anymore
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fires.load() == 1)
    }

    /// An adopted instance is never ours to stop — no owned child landed
    /// in .stopped, so the hook must stay silent.
    @Test func adoptedStopNeverFiresHook() async throws {
        let m = makeManager { _ in true }
        await m.configure(
            settings: SplashSettings(keepRunning: true, profiles: [SplashProfile(name: "p", model: "m")]))
        if case .running(_, _, true) = m.state {} else {
            Issue.record("expected adopted running, got \(m.state)")
        }
        let fires = LockedBox(value: 0)
        m.ownedStoppedHook = { fires.store(fires.load() + 1) }
        await m.stop()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fires.load() == 0)
    }

    // MARK: A start in flight spans its stop (fix wave on the local-model plan)

    /// The stop grace belongs to the start that opened it: `startInFlight`
    /// stays up through it, so a start that arrives there joins the first
    /// instead of waiting on the same grace and launching a second engine
    /// over `child`. One replacement is launched, for the later request.
    /// The exit that grace causes is no crash either: nothing runs between
    /// the two engines, and the state still says so — `.stopping`, not the
    /// `.stopped` that made the chip blink off and the menu open.
    @Test func aStartInTheStopGraceJoinsTheFirstAndLeavesOneChild() async throws {
        let clock = GatedSplashClock()
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub() }, clock: clock, probe: { _ in true })
        await m.start(profile: SplashProfile(name: "a", model: "m"))
        try await waitForStubStdout(m)

        let first = Task { await m.start(profile: SplashProfile(name: "b", model: "m")) }
        // The first start parks in its stop grace (the gated first clock sleep).
        let parkedBy = Date().addingTimeInterval(5)
        while !clock.gateParked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(clock.gateParked)
        #expect(m.state == .stopping)
        #expect(m.isSwapping)
        #expect(m.startInFlight)   // up through the grace, not only to it

        let secondReturned = LockedBox(value: false)
        let second = Task {
            await m.start(profile: SplashProfile(name: "c", model: "m"))
            secondReturned.store(true)
        }
        let returnedBy = Date().addingTimeInterval(5)
        while !secondReturned.load(), Date() < returnedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(secondReturned.load())   // taken at once: it joined the first
        #expect(m.launchCount == 1)

        // A obeys TERM and is gone while the grace still parks its first
        // sleep: nothing runs, and the state has not left `.stopping`.
        let exitedBy = Date().addingTimeInterval(5)
        while m.child != nil, Date() < exitedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(m.child == nil)
        #expect(m.state == .stopping)   // never `.stopped` in between
        #expect(m.isSwapping)           // and the swap window is still shut

        clock.openGate()
        await first.value
        await second.value
        // One replacement, launched for the later request, and tracked.
        #expect(m.launchCount == 2)
        try #expect(m.state == .running(profile: "c", since: m.stateRunningSince!, adopted: false))
        #expect(m.child?.isRunning == true)
        #expect(!m.startInFlight)
        #expect(!m.isSwapping)
        await m.stop()
        #expect(m.state == .stopped)
        #expect(m.child == nil)
    }

    /// Stop pressed while a start waits in the update gate: the stop voids
    /// that start, which launches nothing once the gate opens. Stop is not
    /// undone, and no swap flag is left behind.
    @Test func aStopVoidsAStartParkedInTheGate() async throws {
        let m = makeManager { _ in true }
        await m.start(profile: SplashProfile(name: "a", model: "m"))
        try await waitForStubStdout(m)
        let gate = OneShotGate()
        m.preStartUpdateGate = { await gate.park(); return true }
        let parked = Task { await m.start(profile: SplashProfile(name: "b", model: "m")) }
        let parkedBy = Date().addingTimeInterval(5)
        while !gate.parked, Date() < parkedBy {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(gate.parked)
        #expect(m.startInFlight)

        await m.stop()
        #expect(m.state == .stopped)
        #expect(m.child == nil)
        #expect(!m.isSwapping)

        gate.open()
        await parked.value
        // Stop stands: nothing is launched once the gate opens.
        #expect(m.launchCount == 1)
        #expect(m.child == nil)
        #expect(m.state == .stopped)
        #expect(!m.startInFlight)
        #expect(!m.isSwapping)
    }

    /// With "keep running" on, the exit a swap's stop causes is no crash
    /// either: it is not counted, and no relaunch is scheduled beside the
    /// start already in flight. The replacement never answers here, so the
    /// count the swap left is the one the test reads.
    @Test func aSwapWithKeepRunningOnCountsNoCrash() async throws {
        let answering = LockedBox(value: true)
        let a = SplashProfile(name: "a", model: "m")
        let b = SplashProfile(name: "b", model: "m")
        let m = SplashManager(
            binaryPathProvider: { try! writeSplashStub() },
            clock: ManualClock(), probe: { _ in answering.load() })
        m.applySettings(SplashSettings(keepRunning: true, activeProfileID: b.id, profiles: [a, b]))
        await m.start(profile: a)
        #expect(m.child != nil)          // A runs: the next start displaces it

        answering.store(false)          // the port goes dark: B never answers
        await m.start(profile: b)
        #expect(m.launchCount == 2)
        #expect(m.state == .crashed(profile: "b", lastExit: -1, nextRetry: nil))
        #expect(m.crashAttempts == 0)   // the restart was no crash
    }

    // MARK: Test-context suppression guard (Task 7, pure predicate)

    @Test func shouldSuperviseAllowsPlainEnvironment() {
        #expect(SplashManager.shouldSupervise(environment: [:]))
    }

    @Test func shouldSuperviseBlocksHostedXCTestRun() {
        // Any value counts: the runner sets a configuration-file path.
        #expect(!SplashManager.shouldSupervise(environment: [
            "XCTestConfigurationFilePath": "/var/folders/xx/test.xctestconfiguration"]))
        #expect(!SplashManager.shouldSupervise(environment: ["XCTestConfigurationFilePath": ""]))
    }

    @Test func shouldSuperviseBlocksExplicitOptOut() {
        #expect(!SplashManager.shouldSupervise(
            environment: ["ZGATE_DISABLE_SPLASH_SUPERVISION": "1"]))
    }

    @Test func shouldSuperviseIgnoresOtherValuesAndKeys() {
        #expect(SplashManager.shouldSupervise(
            environment: ["ZGATE_DISABLE_SPLASH_SUPERVISION": "0"]))
        #expect(SplashManager.shouldSupervise(environment: ["SOME_OTHER_KEY": "value"]))
    }
}

/// Tiny atomic box for probe closures shared across sendable closures.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(value: T) { v = value }
    func load() -> T { lock.withLock { v } }
    func store(_ n: T) { lock.withLock { v = n } }
}

/// One-shot async gate for the pre-start hook test: park() suspends its
/// (single) waiter until open(); `parked` flips true once the waiter enters.
final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Never>?
    private var entered = false
    var parked: Bool { lock.withLock { entered } }
    func park() async {
        await withCheckedContinuation { c in
            lock.withLock {
                entered = true
                waiter = c
            }
        }
    }
    func open() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let w = waiter; waiter = nil; return w
        }
        w?.resume()
    }
}
