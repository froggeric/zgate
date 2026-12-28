import Foundation
import Observation
import OSLog

/// Loads and saves AppConfig to ~/Library/Application Support/ModelProxy/config.json.
/// @MainActor because AppConfig is @Observable and mutated from SwiftUI context.
@MainActor
@Observable
final class ConfigStore {
    private(set) var config: AppConfig
    /// True if config.json was corrupt at launch and was reset to defaults.
    private(set) var didResetFromCorrupt: Bool = false

    private let configFileURL: URL

    // MARK: - Init

    init(configFileURL: URL = AppPaths.appSupport.appendingPathComponent("config.json")) {
        self.configFileURL = configFileURL
        let result = ConfigStore.loadOrCreateDefault(from: configFileURL)
        self.config = result.config
        self.didResetFromCorrupt = result.wasCorrupt
    }

    func clearCorruptFlag() {
        didResetFromCorrupt = false
    }

    // MARK: - Load

    private static func loadOrCreateDefault(from fileURL: URL) -> (config: AppConfig, wasCorrupt: Bool) {
        let fm = FileManager.default

        // Ensure directory exists.
        if !fm.fileExists(atPath: fileURL.deletingLastPathComponent().path) {
            try? fm.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        guard fm.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            let defaults = AppConfig.makeDefault()
            try? JSONEncoder.pretty.encode(defaults).write(to: fileURL)
            return (defaults, false)
        }

        do {
            var config = try JSONDecoder().decode(AppConfig.self, from: data)
            let preMigration = try? JSONEncoder.pretty.encode(config)

            // Migration 1: strip trailing /v1 from baseURLs (Phase 2 convention change).
            for i in 0..<config.vendors.count {
                if config.vendors[i].baseURL.hasSuffix("/v1") {
                    config.vendors[i].baseURL = String(config.vendors[i].baseURL.dropLast(3))
                }
            }

            // Migration 2: clients missing defaultUpstream get a sensible default.
            for i in 0..<config.clients.count {
                if config.clients[i].defaultUpstream.isEmpty {
                    config.clients[i].defaultUpstream = config.clients[i].clientName
                        .lowercased().contains("claude")
                        ? "https://api.anthropic.com"
                        : "https://api.openai.com"
                }
            }

            config = applyMigrations(config)

            // Persist launch-path migrations (1-5) the FIRST time they change
            // something: the E2E live-config test, the release swap's
            // post-install checks, and any external reader all see the
            // migrated shape on disk. Write-once by encoded-value comparison —
            // on an already-migrated config the encodings match and this
            // never writes (the migrations are idempotent), so a user edit
            // between launches is never clobbered.
            if let preMigration,
               let postMigration = try? JSONEncoder.pretty.encode(config),
               postMigration != preMigration {
                do {
                    try postMigration.write(to: fileURL, options: .atomic)
                } catch {
                    AppLog.config.error("[ConfigStore] Failed to persist migrated config.json: \(error)")
                }
            }

            return (config, false)
        } catch {
            // Corrupt config: reset to defaults. StatusPopover shows one-time alert via didResetFromCorrupt flag.
            AppLog.config.error("[ConfigStore] Failed to decode config.json: \(error). Resetting to defaults.")
            let defaults = AppConfig.makeDefault()
            try? JSONEncoder.pretty.encode(defaults).write(to: fileURL)
            return (defaults, true)
        }
    }

    // MARK: - Migrations (idempotent, testable)

    /// Package C (spec §6 riders) + the v2.1 one-time pass: seed the splash
    /// section when absent, insert the auto-class peak twin into pre-wave
    /// configs, and bring pre-v2 tier targets to the all-relay v2.1 shape.
    /// Existing rules, ids and order are otherwise preserved; running twice
    /// changes nothing.
    static func applyMigrations(_ config: AppConfig) -> AppConfig {
        var config = config
        // Migration 3: seed splash section only when absent.
        if config.splash == nil {
            config.splash = SplashSettings.defaultSeeded()
        }
        // Migration 4: auto-class peak twin (only when no auto rule already
        // carries a timeWindow condition). Inserted DISABLED — v2.1 ships the
        // twins as a dormant cost lever (user ruling 2026-11-17).
        let hasAutoTwin = config.modelMappings.contains {
            $0.matchClass == .auto && !($0.conditions ?? []).isEmpty
        }
        if !hasAutoTwin {
            let relay = config.vendors.first { $0.vendorKind == .relay }
            if let relayID = relay?.id,
               let plainIndex = config.modelMappings.firstIndex(where: {
                   $0.matchClass == .auto && ($0.conditions ?? []).isEmpty
               }) {
                let twin = ModelMapping(
                    sourceModel: "auto (peak hours)", targetModel: "GLM-5.3-Flash",
                    targetVendorID: relayID, isEnabled: false, matchClass: .auto,
                    conditions: [RuleCondition(
                        type: .timeWindow, days: .weekdays,
                        from: "07:00", to: "11:00", tz: "Europe/Paris")])
                config.modelMappings.insert(twin, at: plainIndex)
            }
        }
        // Migration 5 (v2.1, one-time): tier targets to all-relay (sonnet →
        // GLM-5.3, haiku → GLM-5.3-Flash, backups dropped) and both peak
        // twins disabled. Gated on the FULL pre-v2 default shape — the old
        // sonnet row AND the old haiku row — so it runs exactly once per
        // config: after the pass (or once the user edits either row) the gate
        // goes cold and later launches never fight those edits (re-enabling
        // a twin survives). Shape-gated, not version-marked: reverting BOTH
        // rows to the exact pre-v2 shape re-arms the gate and the pass runs
        // once more — the inherent limit of value-gating without a schema
        // version marker; acceptable.
        let relayID = config.vendors.first { $0.vendorKind == .relay }?.id
        // `isEnabled` in every predicate below (tightened 2026-11-18): the
        // pre-v2 live shape was ENABLED rows, and migration 7 now inserts
        // DISABLED haiku/sonnet qwen rows that must never satisfy this gate
        // or its retarget actions.
        if let relayID,
           config.modelMappings.contains(where: {
               $0.matchClass == .sonnet && $0.targetModel == "GLM-5.3-Flash"
                   && $0.targetVendorID == relayID && $0.isEnabled
           }),
           config.modelMappings.contains(where: {
               $0.matchClass == .haiku && $0.targetModel == "local/qwen3.8-27b-q8"
                   && $0.isEnabled
           }) {
            if let i = config.modelMappings.firstIndex(where: {
                $0.matchClass == .sonnet && $0.targetModel == "GLM-5.3-Flash"
                    && $0.targetVendorID == relayID && $0.isEnabled
            }) {
                config.modelMappings[i].targetModel = "GLM-5.3"
            }
            if let i = config.modelMappings.firstIndex(where: {
                $0.matchClass == .haiku && $0.targetModel == "local/qwen3.8-27b-q8"
                    && $0.isEnabled
            }) {
                config.modelMappings[i].targetModel = "GLM-5.3-Flash"
                config.modelMappings[i].targetVendorID = relayID
                config.modelMappings[i].backupTargetModel = nil
                config.modelMappings[i].backupTargetVendorID = nil
            }
            for i in config.modelMappings.indices where !(config.modelMappings[i].conditions ?? []).isEmpty {
                config.modelMappings[i].isEnabled = false
            }
        }
        // Migration 6 (2026-11-18): splash off port 8000 — it collided with
        // local webservers. Retarget the splash vendor's baseURL to 8123
        // ONLY where it still equals the old default; hand-edited ports
        // survive. (The settings' `port` field itself needs no migration:
        // tolerant decode defaults it.)
        for i in config.vendors.indices
        where config.vendors[i].vendorKind != .relay
            && config.vendors[i].baseURL == "http://127.0.0.1:8000" {
            config.vendors[i].baseURL = "http://127.0.0.1:8123"
        }
        // Migration 7 (2026-11-18): qwen routing lever — two DISABLED rows
        // (haiku + sonnet → splash, local/qwen3.8-27b-q8, relay GLM-5.3-Flash
        // backup) so flipping local routing on later is a single toggle in
        // Settings → Rules. Inserted once per class: absent = insert;
        // present (disabled OR user-enabled) = gate cold.
        let splashID = config.vendors.first { $0.vendorKind != .relay }?.id
        if let splashID, let relayID {
            for cls in [ModelClass.haiku, ModelClass.sonnet] {
                let targetsSplash = config.modelMappings.contains {
                    $0.matchClass == cls && $0.targetVendorID == splashID
                }
                if !targetsSplash, let idx = config.modelMappings.firstIndex(where: {
                    $0.matchClass == cls && ($0.conditions ?? []).isEmpty
                }) {
                    let qwen = ModelMapping(
                        sourceModel: "\(cls.rawValue) (local qwen)",
                        targetModel: "local/qwen3.8-27b-q8",
                        targetVendorID: splashID,
                        backupTargetModel: "GLM-5.3-Flash",
                        backupTargetVendorID: relayID,
                        isEnabled: false, matchClass: cls)
                    config.modelMappings.insert(qwen, at: idx)
                }
            }
        }
        // Migration 8 (spec §3.6, 2026-11-19): one-shot lift of cache flags
        // from the ACTIVE profile's extraArgs into splash.storage so the
        // Storage UI is truthful. Other profiles keep theirs (extraArgs
        // still win per-profile). Guarded by `storage == nil` — a fresh
        // seed already carries storage, so only hand-written configs run it.
        if config.splash?.storage == nil {
            var settings = config.splash ?? SplashSettings()
            let idx = settings.profiles.firstIndex(where: { $0.id == settings.activeProfileID })
                ?? (settings.activeProfileID == nil ? settings.profiles.indices.first : nil)
            if let idx {
                let lifted = SplashStorage.lift(from: &settings.profiles[idx].extraArgs)
                if lifted.persistentCache || lifted.cacheDir != nil
                    || lifted.maxCacheDisk != nil || lifted.maxCacheDiskWrites != nil {
                    settings.storage = lifted
                    config.splash = settings
                }
            }
        }
        // Migration 9 (relay fidelity wave 2026-11-20; REVERTED same day by
        // live probe A): the wave first repinned the relay vendor from the
        // RESOLVED ultra URL to the CLI's baked-in PRE-routing URL
        // (zcode-plan), expecting agent/configs to map it per request. The
        // live probe showed the server's mapping table carries NO
        // zcode-plan entry (its entries map the PUBLIC api hosts —
        // api.z.ai/api/anthropic and open.bigmodel.cn/api/anthropic — INTO
        // the relay), so a zcode-plan-pinned vendor fails open to its own
        // URL and the relay 401-rejects it deterministically; the identical
        // signed request against ultra-zai answers 200. This migration now
        // HEALS any config the reverted build repinned: exact-value gate,
        // user-edited URLs survive, idempotent by construction.
        for i in config.vendors.indices
        where config.vendors[i].vendorKind == .relay
            && config.vendors[i].baseURL == "https://zcode.z.ai/api/v1/zcode-plan/anthropic" {
            config.vendors[i].baseURL = "https://zcode.z.ai/api/v1/ultra-zai/anthropic"
        }
        // Migration 10 (relay fidelity Task 7, 2026-11-20; run-once per
        // controller ruling fix round 1): the unsigned API-key fallback
        // edge. FIRST application only (gated by the persisted
        // `fallbackEdgeSeeded` marker): seed the vendor when absent
        // (identified by the pinned fallback baseURL — a user-edited copy
        // is reused, never duplicated) and attach it as the catch-all
        // rule's backup when that rule has none. After the marker is set
        // the migration never runs again — a user-removed edge vendor or
        // cleared catch-all backup STAYS removed (AC5 held within a
        // session before; now it holds across launches).
        if !config.fallbackEdgeSeeded {
            let fallbackID: UUID
            if let existing = config.vendors.first(where: { ApiKeyMinter.isFallbackEdge($0.baseURL) }) {
                fallbackID = existing.id
            } else {
                let fallback = Vendor(
                    name: "z.ai API key (fallback)",
                    baseURL: ApiKeyMinter.fallbackBaseURL,
                    apiKey: "",
                    connectTimeoutSeconds: 10,
                    readTimeoutSeconds: 300,
                    supportsThinkingBlocks: true,
                    stripsClaudeOnlyRequestFields: true,
                    applyGLMCanonicalization: true)
                config.vendors.append(fallback)
                fallbackID = fallback.id
            }
            if let index = config.modelMappings.firstIndex(where: {
                $0.catchAll && $0.backupTargetVendorID == nil
            }) {
                config.modelMappings[index].backupTargetVendorID = fallbackID
                if config.modelMappings[index].backupTargetModel == nil {
                    config.modelMappings[index].backupTargetModel = config.modelMappings[index].targetModel
                }
            }
            config.fallbackEdgeSeeded = true
        }
        // Migration 11 (off-peak wave 2, 2026-11-20): seed the off-peak rule
        // target vendor. FIRST application only (gated by `offPeakVendorSeeded`,
        // same contract as migration 10): a user-deleted row stays deleted. The
        // row is inert until the user attaches it to a routing rule — seeding it
        // changes no routing by itself.
        if !config.offPeakVendorSeeded {
            if !config.vendors.contains(where: { $0.vendorKind == .offPeak }) {
                config.vendors.append(Vendor(
                    name: "ZCode Off-Peak",
                    baseURL: OffPeakConfig.defaultOrigin,
                    apiKey: "",
                    connectTimeoutSeconds: 15,
                    readTimeoutSeconds: 5400,
                    supportsThinkingBlocks: true,
                    stripsClaudeOnlyRequestFields: true,
                    applyGLMCanonicalization: true,
                    vendorKind: .offPeak))
            }
            config.offPeakVendorSeeded = true
        }
        // Migration 12 (v2.2, GLM-5.4 launch 2026-11-23): the main tiers
        // follow the new default. Gated on the FULL untouched v2.1 shape —
        // exactly one enabled, condition-less, backup-less row in each of
        // the auto/sonnet/opus classes, all targeting GLM-5.3 at the relay —
        // so it runs once per config and never fights an edit (a pinned
        // model, a backup, a condition or an extra row opts the whole set
        // out; an enabled timed twin beside the plain row does not). Same
        // value-gated contract as migration 5.
        do {
            let relayIDs = Set(config.vendors.filter { $0.vendorKind == .relay }.map(\.id))
            var plainRows: [Int] = []
            var untouched = true
            for cls in [ModelClass.auto, .sonnet, .opus] {
                let plain = config.modelMappings.indices.filter {
                    config.modelMappings[$0].matchClass == cls && config.modelMappings[$0].isEnabled
                        && (config.modelMappings[$0].conditions ?? []).isEmpty
                }
                guard plain.count == 1, let row = plain.first,
                      config.modelMappings[row].targetModel == "GLM-5.3",
                      config.modelMappings[row].backupTargetVendorID == nil,
                      relayIDs.contains(config.modelMappings[row].targetVendorID)
                else {
                    untouched = false
                    break
                }
                plainRows.append(row)
            }
            if untouched {
                for row in plainRows { config.modelMappings[row].targetModel = "GLM-5.4" }
            }
        }
        // Migration 13 (configurator v2, 2026-11-23): the `local` routing
        // rule behind the local model id. FIRST application only (gated by
        // `localRuleSeeded`, the contract of migration 10): the target `local`,
        // the model loaded in the engine — what `ClaudeSetupLocalRule.sync`
        // writes since 2026-12-27, the active profile's model id before — with
        // relay Flash as the backup (the
        // levers' behaviour: splash down means the backup serves). Nobody
        // sends `local` until Claude Code is told to, so the rule changes no
        // existing route; without it a `local` request falls to the catch-all
        // and is answered by the relay. A config without a splash vendor or
        // an active profile stays unseeded and is retried at the next launch.
        if !config.localRuleSeeded {
            let seeded = ClaudeSetupLocalRule.sync(into: config)
            if seeded || ClaudeSetupLocalRule.rule(in: config) != nil {
                config.localRuleSeeded = true
            }
        }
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
        return config
    }

    // MARK: - Save

    func save() {
        do {
            let data = try JSONEncoder.pretty.encode(config)
            try data.write(to: configFileURL, options: .atomic)
        } catch {
            AppLog.config.error("[ConfigStore] Failed to save config.json: \(error)")
        }
    }

    /// Save config and push updated routing snapshot to running listeners.
    /// Call this from Settings UI after any config change.
    func saveAndReload(proxyServer: ProxyServer) {
        save()
        proxyServer.updateRouting(config: config)
    }
}

// MARK: - JSONEncoder helper

private extension JSONEncoder {
    nonisolated(unsafe) static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}
