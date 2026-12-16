import Foundation

/// One named splash serve configuration (spec §4). Fields map 1:1 onto
/// `splash serve` flags; an optional `preset` binding dynamically resolves
/// `--model-dir`, `--draft-model`, `--mmproj`, `--language-only`, and
/// `--ple-memory` against `SplashStorage.modelsDirectory`; `--kv-format` and
/// `--max-context` are emitted only when a caller passes them (spec 2026-12-15
/// §4.2); `extraArgs` carries everything else verbatim and keeps the final
/// override word.
nonisolated struct SplashProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var model: String
    var modelDir: String?
    var draftModel: String?
    var mmproj: String?
    var extraArgs: [String]
    /// Nil for manual/legacy profiles; populated for built-in presets.
    var preset: SplashPresetBinding?

    init(
        id: UUID = UUID(), name: String, model: String,
        modelDir: String? = nil, draftModel: String? = nil, mmproj: String? = nil,
        extraArgs: [String] = [], preset: SplashPresetBinding? = nil
    ) {
        self.id = id; self.name = name; self.model = model
        self.modelDir = modelDir; self.draftModel = draftModel; self.mmproj = mmproj
        self.extraArgs = extraArgs; self.preset = preset
    }

    static func fromPreset(_ binding: SplashPresetBinding, id: UUID = UUID()) -> SplashProfile? {
        guard let def = SplashPreset.find(id: binding.presetID) else { return nil }
        return SplashProfile(
            id: id,
            name: "\(def.name) (\(binding.quant))",
            model: def.servedModelID,
            preset: binding)
    }

    /// Required preset files missing from `storage?.modelsDirectory`.
    /// Empty for custom profiles (`preset == nil`) or when `modelDir` is explicitly overridden.
    func missingPresetFiles(
        storage: SplashStorage?,
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) -> [SplashPresetFile] {
        guard modelDir == nil,
              let binding = preset,
              let def = SplashPreset.find(id: binding.presetID) else { return [] }
        return def.missingFiles(
            for: binding,
            modelsDirectory: storage?.modelsDirectory,
            fileSizeAt: fileSizeAt)
    }

    /// Argv after the binary path (without machine storage or port flags).
    /// `kvFormat` / `maxContext` add `--kv-format` / `--max-context`.
    func launchArguments(kvFormat: SplashKVFormat? = nil, maxContext: Int? = nil) -> [String] {
        var args = ["serve", "--model", model]
        if let modelDir { args += ["--model-dir", modelDir] }
        if let draftModel { args += ["--draft-model", draftModel] }
        if let mmproj { args += ["--mmproj", mmproj] }
        if let binding = preset, let def = SplashPreset.find(id: binding.presetID) {
            if !binding.visionEnabled && mmproj == nil && !extraArgs.contains("--language-only") {
                args.append("--language-only")
            }
            if def.supportsEngram,
               let ple = binding.engramMode.pleMemoryFlag,
               !extraArgs.contains("--ple-memory"),
               !extraArgs.contains(where: { $0.hasPrefix("--ple-memory=") }) {
                args += ["--ple-memory", ple]
            }
        }
        args += kvContextFlags(kvFormat: kvFormat, maxContext: maxContext)
        args += extraArgs
        return args
    }

    /// Serve argv at a configured port: profile/preset flags → `--kv-format` /
    /// `--max-context` (when passed) → storage flags → `extraArgs` (per-profile
    /// extraArgs keep the last word), plus `--port <port>` when not already present.
    func serveArguments(
        port: Int,
        storage: SplashStorage? = nil,
        kvFormat: SplashKVFormat? = nil,
        maxContext: Int? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String] {
        let resolved: SplashPreset.ResolvedPaths?
        let presetDef: SplashPreset?
        if let binding = preset, let def = SplashPreset.find(id: binding.presetID) {
            presetDef = def
            resolved = def.resolvedPaths(
                for: binding,
                modelsDirectory: storage?.modelsDirectory,
                fileExists: fileExists)
        } else {
            presetDef = nil
            resolved = nil
        }

        let effModelDir = modelDir ?? resolved?.modelDir
        let effDraft = draftModel ?? resolved?.draftModel
        let effMmproj = mmproj ?? resolved?.mmproj

        var args = ["serve", "--model", model]
        if let effModelDir { args += ["--model-dir", effModelDir] }
        if let effDraft { args += ["--draft-model", effDraft] }
        if let effMmproj { args += ["--mmproj", effMmproj] }

        if let binding = preset {
            if !binding.visionEnabled && mmproj == nil && !extraArgs.contains("--language-only") {
                args.append("--language-only")
            }
            if presetDef?.supportsEngram == true,
               let ple = binding.engramMode.pleMemoryFlag,
               !extraArgs.contains("--ple-memory"),
               !extraArgs.contains(where: { $0.hasPrefix("--ple-memory=") }) {
                args += ["--ple-memory", ple]
            }
        }

        args += kvContextFlags(kvFormat: kvFormat, maxContext: maxContext)
        args += storage?.launchFlags ?? []
        args += extraArgs
        if !args.contains("--port") && !args.contains(where: { $0.hasPrefix("--port=") }) {
            args += ["--port", String(port)]
        }
        return args
    }

    /// `--kv-format` and `--max-context` (spec 2026-12-15 §4.2): emitted only
    /// when asked for, each skipped when `extraArgs` already carries it in the
    /// `--flag X` or `--flag=X` form — the `--ple-memory` pattern.
    private func kvContextFlags(kvFormat: SplashKVFormat?, maxContext: Int?) -> [String] {
        var args: [String] = []
        if let kvFormat,
           !extraArgs.contains("--kv-format"),
           !extraArgs.contains(where: { $0.hasPrefix("--kv-format=") }) {
            args += ["--kv-format", kvFormat.rawValue]
        }
        if let maxContext,
           !extraArgs.contains("--max-context"),
           !extraArgs.contains(where: { $0.hasPrefix("--max-context=") }) {
            args += ["--max-context", String(maxContext)]
        }
        return args
    }

    // Tolerant decode (same pattern as ModelMapping): optional keys fall back cleanly.
    enum CodingKeys: String, CodingKey {
        case id, name, model, modelDir, draftModel, mmproj, extraArgs, preset
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        model = try c.decode(String.self, forKey: .model)
        modelDir = try? c.decode(String.self, forKey: .modelDir)
        draftModel = try? c.decode(String.self, forKey: .draftModel)
        mmproj = try? c.decode(String.self, forKey: .mmproj)
        extraArgs = (try? c.decode([String].self, forKey: .extraArgs)) ?? []
        preset = try? c.decodeIfPresent(SplashPresetBinding.self, forKey: .preset)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(model, forKey: .model)
        try c.encodeIfPresent(modelDir, forKey: .modelDir)
        try c.encodeIfPresent(draftModel, forKey: .draftModel)
        try c.encodeIfPresent(mmproj, forKey: .mmproj)
        try c.encode(extraArgs, forKey: .extraArgs)
        try c.encodeIfPresent(preset, forKey: .preset)
    }
}

/// Splash supervision settings stored under `AppConfig.splash` (spec §4).
/// Absent section = defaults; seeded on first config write / migration.
nonisolated struct SplashSettings: Codable, Equatable, Sendable {
    var keepRunning: Bool
    var activeProfileID: UUID?
    var profiles: [SplashProfile]
    var binaryPathOverride: String?
    /// Local port the splash server binds (`--port`) and ZGate probes.
    /// Default moved off 8000 (2026-11-18): it collided with local
    /// webservers. Old configs without the key decode to the default.
    var port: Int
    /// Machine-level storage/cache settings (spec §3.6). nil on pre-2026-11-19
    /// configs until migration 8 lifts the active profile's hand-written
    /// cache flags into it.
    var storage: SplashStorage?

    init(
        keepRunning: Bool = true, activeProfileID: UUID? = nil,
        profiles: [SplashProfile] = [], binaryPathOverride: String? = nil,
        port: Int = 8123, storage: SplashStorage? = nil
    ) {
        self.keepRunning = keepRunning
        self.activeProfileID = activeProfileID
        self.profiles = profiles
        self.binaryPathOverride = binaryPathOverride
        self.port = port
        self.storage = storage
    }

    // Tolerant decode (SplashProfile's pattern): keys absent from
    // pre-port configs fall back to defaults instead of failing the
    // whole config decode (which would reset everything to defaults).
    enum CodingKeys: String, CodingKey {
        case keepRunning, activeProfileID, profiles, binaryPathOverride, port, storage
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keepRunning = (try? c.decode(Bool.self, forKey: .keepRunning)) ?? true
        activeProfileID = try? c.decode(UUID.self, forKey: .activeProfileID)
        profiles = (try? c.decode([SplashProfile].self, forKey: .profiles)) ?? []
        binaryPathOverride = try? c.decode(String.self, forKey: .binaryPathOverride)
        port = (try? c.decode(Int.self, forKey: .port)) ?? 8123
        storage = try? c.decode(SplashStorage.self, forKey: .storage)
    }

    /// The profile `activeProfileID` names; a dangling id (hand-edited
    /// config, deleted profile) falls back to the first profile.
    var activeProfile: SplashProfile? {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    /// Fresh-install seed (2026-12-04): seeds the hardware-recommended
    /// **Qwen 3.8 27B** preset (`local/qwen3.8-27b`) with no hardcoded machine
    /// paths. `keepRunning` starts `false` until the user selects a custom
    /// models directory and downloads weights; existing `config.json` files
    /// (`splash != nil`) never re-run this seed and keep their profiles untouched.
    static func defaultSeeded(
        physicalRAMBytes: UInt64 = SplashVRAMAdvisor.systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current
    ) -> SplashSettings {
        let rec = SplashVRAMAdvisor.recommend(
            preset: .qwen38_27B,
            physicalRAMBytes: physicalRAMBytes,
            wiredLimitMB: wiredLimitMB,
            chip: chip)
        let qwen = SplashProfile.fromPreset(rec.binding)
            ?? SplashProfile(name: "Qwen 3.8 27B", model: SplashPreset.qwen38_27B.servedModelID)
        return SplashSettings(
            keepRunning: false,
            activeProfileID: qwen.id,
            profiles: [qwen],
            storage: SplashStorage(
                persistentCache: true,
                maxCacheDisk: "20G"))
    }
}
