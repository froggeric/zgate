import Foundation

enum AppPaths {

    /// Per-run temp base active when this process is an xcodebuild test
    /// host outside E2E mode (item 1, test-host isolation — the suite used
    /// to mutate production config/store state through the host app).
    /// Resolved lazily from the process environment on the FIRST path
    /// read; `ModelProxyApp.init` touches `AppPaths` before any store
    /// does, so the redirect is in place for every later consumer.
    nonisolated static let isolatedBase: URL? = {
        guard isolationWanted(environment: ProcessInfo.processInfo.environment) else { return nil }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zgate-test-host-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            scheduleBaseRemovalAtExit(dir)
            return dir
        } catch {
            // Never block launch on this — fall back to live paths (the
            // pre-isolation behavior) rather than crashing the host.
            NSLog("[ZGate] AppPaths: test-host isolation dir create failed (\(error)) — keeping live paths")
            return nil
        }
    }()

    /// The isolated bases this process removes when it ends. The base is
    /// per run, and nothing removed it before: one folder stayed behind per
    /// test run (2026-12-31). `isolatedBase`'s initializer writes it, once.
    nonisolated(unsafe) static var basesScheduledForExit: [URL] = []

    /// Has the process remove `base` when it ends. A normal exit and
    /// `exit(_:)` run the hook; a signal does not.
    nonisolated static func scheduleBaseRemovalAtExit(_ base: URL) {
        basesScheduledForExit.append(base)
        atexit { AppPaths.removeScheduledBases() }
    }

    /// Removes every scheduled base with what it holds; the exit hook calls it.
    nonisolated static func removeScheduledBases() {
        let bases = basesScheduledForExit
        basesScheduledForExit.removeAll()
        for base in bases { removeIsolatedBase(base) }
    }

    /// Removes one isolated base with what it holds; a missing one is fine.
    nonisolated static func removeIsolatedBase(_ base: URL) {
        try? FileManager.default.removeItem(at: base)
    }

    /// True when the environment asks for test-host isolation: either the
    /// scheme's explicit `ZGATE_TEST_HOST_ISOLATION=1` opt-in or the generic
    /// "this process is an XCTest host" marker (`XCTestConfigurationFilePath`
    /// — auto test plans do not forward scheme env vars, so this is the
    /// reliable signal), unless `ZGATE_E2E=1` overrides it (E2E mode keeps
    /// live-path behavior — its tests deliberately drive a staged app and
    /// read on-disk artifacts).
    nonisolated static func isolationWanted(environment: [String: String]) -> Bool {
        // Only the explicit "=1" opts into E2E live-path mode; any other
        // value (e.g. a stray "0") must NOT silently restore the
        // production-mutation hazard.
        guard environment["ZGATE_E2E"] != "1" else { return false }
        return environment["ZGATE_TEST_HOST_ISOLATION"] == "1"
            || environment["XCTestConfigurationFilePath"] != nil
    }

    /// Explicit app-support redirect — the HIGHEST-priority path signal.
    /// The E2E rig and live probes launch a staged build with
    /// `ZGATE_APP_SUPPORT_DIR=<dir>` so it reads and writes its own
    /// container instead of the user's live
    /// `~/Library/Application Support/ZGate` — required since the installed
    /// build is not sandboxed either and both would otherwise share one
    /// config.json (the rig's marker check used to be the only guard, and
    /// it could not run at all next to a live install). Empty/unset =
    /// live paths, exactly like before.
    nonisolated static func overrideDir(environment: [String: String]) -> URL? {
        guard let raw = environment["ZGATE_APP_SUPPORT_DIR"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    /// Resolved lazily from the process environment on the FIRST path read
    /// (same pattern as `isolatedBase`).
    nonisolated static let appSupportOverride: URL? =
        overrideDir(environment: ProcessInfo.processInfo.environment)

    nonisolated static var appSupport: URL {
        if let appSupportOverride {
            return appSupportOverride
        }
        if let isolatedBase {
            return isolatedBase.appendingPathComponent("ZGate", isDirectory: true)
        }
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
        return base.appendingPathComponent("ZGate", isDirectory: true)
    }

    /// The upstream-era directory (2026-11-18 and earlier). Kept only for
    /// the one-time move below — nothing reads it after that.
    static let legacyAppSupport: URL = {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
        return base.appendingPathComponent("ModelProxy", isDirectory: true)
    }()

    /// One-time directory rename (2026-11-18): upstream's "ModelProxy"
    /// support dir becomes "ZGate". Moves the whole dir (config, logs,
    /// stats, lineages, credentials cache, splash bin) when the legacy dir
    /// exists and the new one doesn't. If both exist the NEW one wins (the
    /// legacy dir is left untouched for manual inspection). Rollback to a
    /// pre-rename app re-seeds defaults — the emergency path accepts that.
    static func migrateLegacyDirIfNeeded() {
        // An isolated test host — or an explicitly redirected launch (rig,
        // probes) — must never move production directories (into the temp
        // base or out of it): the migration is a live-run one-time move
        // only.
        guard isolatedBase == nil, appSupportOverride == nil else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyAppSupport.path),
              !fm.fileExists(atPath: appSupport.path) else { return }
        do {
            try fm.createDirectory(
                at: appSupport.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: legacyAppSupport, to: appSupport)
        } catch {
            // Never block launch: fall back to a fresh ZGate dir. NSLog
            // because AppLog setup ordering isn't guaranteed this early.
            NSLog("[ZGate] AppPaths: legacy dir move failed (\(error)) — starting fresh at %@", appSupport.path)
            try? fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        }
    }
}
