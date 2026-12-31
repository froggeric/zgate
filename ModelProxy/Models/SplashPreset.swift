import Foundation

// MARK: - Engram / PLE memory mode

/// Controls Splash's `--ple-memory` flag for architectures with a Per-Layer
/// N-gram Embedding ("Engram" / PLE) table such as `Qwen4-35B-A3B`.
nonisolated enum SplashEngramMode: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    /// Omit `--ple-memory`: Splash keeps the table resident when Unified Memory
    /// permits and streams automatically otherwise. Best on 96 GB+ Macs,
    /// especially when weights sit on an external SSD (avoids random-read IOPS stalls).
    case auto
    /// `--ple-memory 2G`: offload table to SSD with a 2 GiB RAM row cache.
    case ssdCache2G
    /// `--ple-memory 4G`: offload table to SSD with a 4 GiB RAM row cache.
    case ssdCache4G
    /// `--ple-memory 8G`: offload table to SSD with an 8 GiB RAM row cache.
    case ssdCache8G
    /// `--ple-memory off`: stream with minimal RAM residency.
    case off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto (keep in RAM if space allows)"
        case .ssdCache8G: return "SSD Offload · 8 GB RAM cache"
        case .ssdCache4G: return "SSD Offload · 4 GB RAM cache"
        case .ssdCache2G: return "SSD Offload · 2 GB RAM cache"
        case .off: return "SSD Stream · Minimal RAM (off)"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto (RAM)"
        case .ssdCache8G: return "SSD (8G cache)"
        case .ssdCache4G: return "SSD (4G cache)"
        case .ssdCache2G: return "SSD (2G cache)"
        case .off: return "SSD (off)"
        }
    }

    /// Value passed to `--ple-memory`, or nil when `.auto` omits the flag.
    var pleMemoryFlag: String? {
        switch self {
        case .auto: return nil
        case .ssdCache2G: return "2G"
        case .ssdCache4G: return "4G"
        case .ssdCache8G: return "8G"
        case .off: return "off"
        }
    }

    /// Estimated Unified Memory footprint of the Engram/PLE table under this mode.
    func ramFootprintBytes(fullTableBytes: Int64) -> Int64 {
        guard fullTableBytes > 0 else { return 0 }
        let gib: Int64 = 1_073_741_824
        switch self {
        case .auto: return fullTableBytes
        case .ssdCache8G: return min(fullTableBytes, 8 * gib)
        case .ssdCache4G: return min(fullTableBytes, 4 * gib)
        case .ssdCache2G: return min(fullTableBytes, 2 * gib)
        case .off: return 268_435_456 // ~256 MiB streaming workspace
        }
    }
}

// MARK: - KV cache format

/// Splash's `--kv-format` (spec 2026-12-15 §4.2); raw values are the flag's.
nonisolated enum SplashKVFormat: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case bf16
    case int8
    case nvfp4
    /// Muse Glimmer's 4-bit KV (group size 32, fp16 zero point) — 13 full-
    /// attention layers only; sliding-window layers stay BF16.
    case q4_gs32_zpf16

    var id: String { rawValue }

    /// Upper-case form for labels and notices ("BF16").
    var label: String { rawValue.uppercased() }
}

/// The KV cache choice stored on a preset binding. `auto` lets the advisor
/// serve the best format that fits; a binding saved before the field existed
/// decodes as `auto`.
nonisolated enum SplashKVChoice: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case auto
    case bf16
    case int8
    case nvfp4
    case q4_gs32_zpf16

    var id: String { rawValue }

    init(_ format: SplashKVFormat) {
        self = SplashKVChoice(rawValue: format.rawValue) ?? .auto
    }

    /// The format this choice names; nil for `auto`.
    var format: SplashKVFormat? {
        SplashKVFormat(rawValue: rawValue)
    }

    /// The format `extraArgs` pins, in the `--flag X` or `--flag=X` form
    /// (the last one wins, as at the engine); nil when `extraArgs` name none.
    init?(overrideIn extraArgs: [String]) {
        guard let value = SplashProfile.pinnedRawValue("--kv-format", in: extraArgs),
              value.lowercased() != "auto",
              let choice = SplashKVChoice(rawValue: value.lowercased()) else { return nil }
        self = choice
    }
}

nonisolated extension SplashPresetBinding {
    /// The binding as the engine serves it: a `--kv-format` pinned in `extraArgs`
    /// wins at the engine, so it replaces the stored choice; else unchanged.
    func applyingKVOverride(from extraArgs: [String]) -> SplashPresetBinding {
        guard let pinned = SplashKVChoice(overrideIn: extraArgs) else { return self }
        var binding = self
        binding.kvCache = pinned
        return binding
    }

    /// The same for the window (spec 2026-12-29 §3.1): a `--max-context` pinned
    /// in `extraArgs`, the last one, replaces the stored step.
    func applyingContextOverride(from extraArgs: [String]) -> SplashPresetBinding {
        guard let pinned = SplashPresetBinding.contextOverride(in: extraArgs) else { return self }
        var binding = self
        binding.maxContextTokens = pinned
        return binding
    }

    /// Both pins applied: the binding to judge and the one to serve.
    func applyingOverrides(from extraArgs: [String]) -> SplashPresetBinding {
        applyingKVOverride(from: extraArgs).applyingContextOverride(from: extraArgs)
    }

    /// The window in force: the binding's step, else the preset's window. A
    /// step past the window, zero or negative is the window.
    func servedContextTokens(preset: SplashPreset) -> Int {
        guard let step = maxContextTokens, step > 0, step < preset.contextLength else {
            return preset.contextLength
        }
        return step
    }

    /// How a step is stored: the window is nil, so a profile at the window
    /// reads the same as one saved before the step existed.
    static func storedStep(_ tokens: Int, preset: SplashPreset) -> Int? {
        tokens == preset.contextLength ? nil : tokens
    }

    /// The `--max-context` `extraArgs` pin, in the `--flag X` or `--flag=X`
    /// form (the last one wins, as at the engine); nil when they name none or
    /// the value is not a positive integer.
    static func contextOverride(in extraArgs: [String]) -> Int? {
        guard let value = SplashProfile.pinnedRawValue("--max-context", in: extraArgs),
              let tokens = Int(value), tokens > 0 else { return nil }
        return tokens
    }
}

nonisolated extension SplashProfile {
    /// The raw value a flag is pinned to in `extraArgs`, in the `--flag X` or
    /// `--flag=X` form: the last one wins, trimmed; nil when they name none.
    /// The one scan behind both Extra-args pins (`--kv-format`, `--max-context`),
    /// so they keep one grammar; the caller judges the value.
    static func pinnedRawValue(_ flag: String, in extraArgs: [String]) -> String? {
        var raw: String?
        let equals = flag + "="
        for (i, arg) in extraArgs.enumerated() {
            if arg == flag, i + 1 < extraArgs.count { raw = extraArgs[i + 1] }
            if arg.hasPrefix(equals) { raw = String(arg.dropFirst(equals.count)) }
        }
        return raw?.trimmingCharacters(in: .whitespaces)
    }

    /// The window in force of a preset-backed profile (spec 2026-12-29 §3.1):
    /// a `--max-context` pinned in Extra args, else the binding's step, else
    /// the preset's window. nil for a custom profile.
    var windowInForce: Int? {
        guard let stored = preset, let p = SplashPreset.find(id: stored.presetID) else { return nil }
        return stored.applyingOverrides(from: extraArgs).servedContextTokens(preset: p)
    }
}

// MARK: - Persisted preset binding on SplashProfile

/// Binds a `SplashProfile` to a built-in preset so quant, Vision, DFlash2,
/// Engram settings and the KV cache format resolve dynamically against
/// `SplashStorage.modelsDirectory`.
nonisolated struct SplashPresetBinding: Codable, Equatable, Sendable {
    var presetID: String
    var quant: String
    var visionEnabled: Bool
    var dflash2Enabled: Bool
    var engramMode: SplashEngramMode
    /// KV cache format; `auto` follows the advisor (spec 2026-12-15 §4.2).
    var kvCache: SplashKVChoice
    /// The max context as a step of the preset's grid (spec 2026-12-29 §3.1);
    /// nil is the preset's window — and what a binding saved before the field
    /// existed decodes as.
    var maxContextTokens: Int?

    init(
        presetID: String,
        quant: String,
        visionEnabled: Bool = true,
        dflash2Enabled: Bool = true,
        engramMode: SplashEngramMode = .auto,
        kvCache: SplashKVChoice = .auto,
        maxContextTokens: Int? = nil
    ) {
        self.presetID = presetID
        self.quant = quant
        self.visionEnabled = visionEnabled
        self.dflash2Enabled = dflash2Enabled
        self.engramMode = engramMode
        self.kvCache = kvCache
        self.maxContextTokens = maxContextTokens
    }

    enum CodingKeys: String, CodingKey {
        case presetID, quant, visionEnabled, dflash2Enabled, engramMode, kvCache, maxContextTokens
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        presetID = try c.decode(String.self, forKey: .presetID)
        quant = try c.decode(String.self, forKey: .quant)
        visionEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .visionEnabled)) ?? true
        dflash2Enabled = (try? c.decodeIfPresent(Bool.self, forKey: .dflash2Enabled)) ?? true
        engramMode = (try? c.decodeIfPresent(SplashEngramMode.self, forKey: .engramMode)) ?? .auto
        kvCache = (try? c.decodeIfPresent(SplashKVChoice.self, forKey: .kvCache)) ?? .auto
        maxContextTokens = (try? c.decodeIfPresent(Int.self, forKey: .maxContextTokens)) ?? nil
    }
}

// MARK: - Preset file & quant descriptors

/// One downloadable artifact from Hugging Face mapped into `<modelsDirectory>/<presetFolder>/<localRelativePath>`.
nonisolated struct SplashPresetFile: Equatable, Sendable, Identifiable {
    let repo: String
    let remotePath: String
    /// Relative to `<modelsDirectory>/<preset.folderName>/`.
    let localRelativePath: String
    let sizeBytes: Int64
    /// Lowercase 64-hex SHA-256 for LFS blobs; nil for small non-LFS metadata (`config.json`).
    let sha256: String?
    /// Commit the file is read from; nil follows branch `main`.
    var revision: String? = nil

    var id: String { "\(repo):\(remotePath)" }

    var downloadURL: URL {
        let encodedPath = remotePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: "https://huggingface.co/\(repo)/resolve/\(revision ?? "main")/\(encodedPath)?download=true")!
    }

    func destinationURL(presetRoot: URL) -> URL {
        presetRoot.appendingPathComponent(localRelativePath, isDirectory: false)
    }
}

/// One quantization tier inside a `SplashPreset`.
nonisolated struct SplashQuantOption: Equatable, Sendable, Identifiable {
    let id: String
    let label: String
    let summary: String
    /// Main model backbone bytes (excluding separable Engram shard when sharded).
    let backboneBytes: Int64
    /// Per-Layer N-gram Embedding ("Engram" / PLE) shard bytes; 0 for dense models.
    let engramBytes: Int64
    let files: [SplashPresetFile]

    var totalDiskBytes: Int64 {
        files.reduce(0) { $0 + $1.sizeBytes }
    }

    /// Relative path (under `<modelsDirectory>/<preset.folderName>/`) passed to `--model-dir`.
    /// For sharded GGUFs, points to `-00001-of-00002.gguf` sitting beside shard 2.
    var primaryLocalRelativePath: String {
        files[0].localRelativePath
    }
}

// MARK: - Preset catalog

nonisolated struct SplashPreset: Equatable, Sendable, Identifiable {
    struct ResolvedPaths: Equatable, Sendable {
        let modelDir: String
        let draftModel: String?
        let mmproj: String?
    }

    let id: String
    let name: String
    /// Stable served ID (`--model`) so routing rules stay valid across quant changes.
    let servedModelID: String
    /// Subdirectory under `SplashStorage.modelsDirectory`.
    let folderName: String
    let architectureSummary: String
    let contextLength: Int
    /// KV cache formats in fidelity order; the first is the model's best
    /// (BF16 for Qwen 3.8 27B, NVFP4 for Qwen 4 35B-A3B — spec 2026-12-15 §4.2).
    let kvFormats: [SplashKVFormat]
    /// KV cache bytes per token per format, from GGUF geometry and calibrated
    /// against `/status` (spec §4.7).
    let kvBytesPerToken: [SplashKVFormat: Double]
    let supportsEngram: Bool
    /// Vision gives way before the quant tier (owner 2026-12-29, Mistral 5
    /// Nano only; spec 2026-12-29 §2.3). False everywhere else: the ruling of
    /// 2026-12-16 stands, Vision goes only in the floor.
    let tierOutranksVision: Bool
    /// Minimum Splash semver (`[1, 7, 6]` for Qwen 4); nil when all supported Splash builds run it.
    let minimumSplashVersion: [Int]?
    let quants: [SplashQuantOption]
    let visionFile: SplashPresetFile
    /// Alternate local filenames accepted as satisfying Vision if already present (e.g. `mmproj-F16.gguf`).
    let alternateVisionRelativePaths: [String]
    let visionRuntimeBytes: Int64
    let dflash2Files: [SplashPresetFile]
    let dflash2RelativeDir: String
    let dflash2RuntimeBytes: Int64
    let mtpSummary: String

    static let catalog: [SplashPreset] = [
        .qwen38_27B, .qwen4_35B_A3B, .museGlimmer_15_30B, .mistral5Nano,
        .qwen38_27B_Uncensored, .qwen4_35B_A3B_Uncensored,
        .museGlimmer_15_30B_Uncensored, .mistral5Nano_Uncensored,
    ]

    static func find(id: String) -> SplashPreset? {
        catalog.first { $0.id == id }
    }

    func quantOption(id quantID: String) -> SplashQuantOption? {
        quants.first { $0.id == quantID }
    }

    /// KV cache bytes one format needs at `contextTokens` (the preset's window
    /// by default): `ceil(bytesPerToken × tokens)`; nil for a format this
    /// model does not offer, or for a negative window or one that overflows
    /// an Int64.
    func kvBytes(for format: SplashKVFormat, contextTokens: Int? = nil) -> Int64? {
        let tokens = contextTokens ?? contextLength
        guard let perToken = kvBytesPerToken[format], tokens >= 0,
              perToken * Double(tokens) < Double(Int64.max) else { return nil }
        return Int64((perToken * Double(tokens)).rounded(.up))
    }

    /// The fewest-bytes format: what is served when nothing fits, so the engine gets the most room.
    var smallestKVFormat: SplashKVFormat {
        kvFormats.min {
            (kvBytesPerToken[$0] ?? .infinity) < (kvBytesPerToken[$1] ?? .infinity)
        } ?? .int8
    }

    /// "262K ctx" / "1M ctx": thousands and millions of tokens, as the menu
    /// has always shown them (262,144 prints 262K, not 256K).
    var contextLabel: String { Self.contextLabel(contextLength) }

    static func contextLabel(_ tokens: Int) -> String {
        if tokens >= 1_000_000 { return "\(tokens / 1_000_000)M ctx" }
        return "\(tokens / 1_000)K ctx"
    }

    /// The window as steps of 100K (spec 2026-12-29 §2.1): every multiple up to
    /// the window, then the window itself when it is not one.
    var contextSteps: [Int] {
        var steps = Array(stride(from: 100_000, through: contextLength, by: 100_000))
        if steps.last != contextLength { steps.append(contextLength) }
        return steps
    }

    /// Where the recommender starts: 500K, or the window when it is shorter
    /// (owner 2026-12-29: not past 500K even when 1M is available).
    var recommendedStartTokens: Int { min(contextLength, 500_000) }

    /// Under this window ZGate advises, never refuses (spec 2026-12-29 §2.2).
    var advisoryFloorTokens: Int { 200_000 }

    /// "262K", "200K", "1M": the window label without "ctx".
    static func shortContextLabel(_ tokens: Int) -> String {
        String(contextLabel(tokens).dropLast(4))
    }

    func presetRoot(modelsDirectory: String) -> URL {
        URL(fileURLWithPath: modelsDirectory, isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// Exact list of files needed for `binding`. Vision & DFlash2 files live at
    /// shared paths inside `<modelsDirectory>/<folderName>/`, so switching quants
    /// reuses them without re-downloading.
    func requiredFiles(for binding: SplashPresetBinding) -> [SplashPresetFile] {
        guard let q = quantOption(id: binding.quant) else { return [] }
        var out = q.files
        if binding.visionEnabled { out.append(visionFile) }
        if binding.dflash2Enabled { out += dflash2Files }
        return out
    }

    /// Total download footprint of `binding` before checking existing files on disk.
    func totalDownloadBytes(for binding: SplashPresetBinding) -> Int64 {
        requiredFiles(for: binding).reduce(0) { $0 + $1.sizeBytes }
    }

    /// Resolves CLI flag paths under `modelsDirectory`, or nil when `modelsDirectory`
    /// is unset/empty or `binding.quant` is unknown.
    func resolvedPaths(
        for binding: SplashPresetBinding,
        modelsDirectory: String?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ResolvedPaths? {
        guard let dir = modelsDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !dir.isEmpty,
              let q = quantOption(id: binding.quant) else { return nil }
        let root = presetRoot(modelsDirectory: dir)
        let modelPath = root.appendingPathComponent(q.primaryLocalRelativePath).path
        let draftPath = binding.dflash2Enabled
            ? root.appendingPathComponent(dflash2RelativeDir, isDirectory: true).path
            : nil
        let mmprojPath: String?
        if binding.visionEnabled {
            let primary = root.appendingPathComponent(visionFile.localRelativePath).path
            if fileExists(primary) {
                mmprojPath = primary
            } else if let alt = alternateVisionRelativePaths
                .map({ root.appendingPathComponent($0).path })
                .first(where: { fileExists($0) })
            {
                mmprojPath = alt
            } else {
                mmprojPath = primary
            }
        } else {
            mmprojPath = nil
        }
        return ResolvedPaths(modelDir: modelPath, draftModel: draftPath, mmproj: mmprojPath)
    }

    /// Returns files from `requiredFiles(for:)` that are missing or incomplete under `modelsDirectory`.
    /// When `modelsDirectory` is nil/empty, all required files are reported missing.
    func missingFiles(
        for binding: SplashPresetBinding,
        modelsDirectory: String?,
        fileSizeAt: (String) -> Int64? = SplashPreset.defaultFileSizeAt
    ) -> [SplashPresetFile] {
        let required = requiredFiles(for: binding)
        guard let dir = modelsDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !dir.isEmpty else {
            return required
        }
        let root = presetRoot(modelsDirectory: dir)
        return required.filter { file in
            let target = file.destinationURL(presetRoot: root).path
            if let actual = fileSizeAt(target), Self.fileSatisfiesSize(file: file, actualSize: actual) {
                return false
            }
            // Accept an already-downloaded alternate mmproj (e.g. mmproj-F16.gguf).
            if file.id == visionFile.id {
                for altRel in alternateVisionRelativePaths {
                    let altPath = root.appendingPathComponent(altRel).path
                    if let actual = fileSizeAt(altPath), actual > 100_000_000 {
                        return false
                    }
                }
            }
            return true
        }
    }

    static func fileSatisfiesSize(file: SplashPresetFile, actualSize: Int64) -> Bool {
        if file.sha256 != nil {
            return actualSize == file.sizeBytes
        }
        // Small non-LFS JSON config files may vary slightly if upstream reformats whitespace.
        return actualSize > 0
    }

    static func defaultFileSizeAt(_ path: String) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }
}

// MARK: - Verified built-in definitions (2026-12-04 live HF LFS manifests)

nonisolated extension SplashPreset {
    private static let qwen38Repo = "unsloth/Qwen3.8-27B-GGUF"
    private static let qwen38DFlashRepo = "incoai/Qwen3.8-27B-DFlash2"

    static let qwen38_27B = SplashPreset(
        id: "qwen3.8-27b",
        name: "Qwen 3.8 27B",
        servedModelID: "local/qwen3.8-27b",
        folderName: "Qwen3.8-27B",
        architectureSummary: "Dense 27B multimodal · Gated DeltaNet + Attention · 262K native context",
        contextLength: 262_144,
        kvFormats: [.bf16, .int8],
        kvBytesPerToken: [.bf16: 65_536, .int8: 33_280],
        supportsEngram: false,
        tierOutranksVision: false,
        minimumSplashVersion: nil,
        quants: [
            SplashQuantOption(
                id: "UD-Q3_K_XL",
                label: "UD-Q3_K_XL · Dynamic 3-bit XL",
                summary: "Compact dynamic 3-bit",
                backboneBytes: 13_146_393_504,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-UD-Q3_K_XL.gguf",
                        localRelativePath: "Qwen3.8-27B-UD-Q3_K_XL.gguf",
                        sizeBytes: 13_146_393_504,
                        sha256: "7b20f0679da6f5c6ec7971e241630f44fe1e123e5c99bfea90c433268b355723")
                ]),
            SplashQuantOption(
                id: "UD-Q4_K_M",
                label: "UD-Q4_K_M · Dynamic 4-bit M",
                summary: "Fast, compact 4-bit dynamic quant",
                backboneBytes: 16_564_259_744,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-UD-Q4_K_M.gguf",
                        localRelativePath: "Qwen3.8-27B-UD-Q4_K_M.gguf",
                        sizeBytes: 16_564_259_744,
                        sha256: "1bce504dfecd84153666928a41d8a66706f0158d3a317bc5196b72819d7dc529")
                ]),
            SplashQuantOption(
                id: "UD-Q4_K_XL",
                label: "UD-Q4_K_XL · Dynamic 4-bit XL",
                summary: "Calibrated 4-bit XL sweet spot",
                backboneBytes: 17_659_407_264,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-UD-Q4_K_XL.gguf",
                        localRelativePath: "Qwen3.8-27B-UD-Q4_K_XL.gguf",
                        sizeBytes: 17_659_407_264,
                        sha256: "2a5f3565f39cf885103da591182c1266da64745737b42b452fd3e675369f1211")
                ]),
            SplashQuantOption(
                id: "UD-Q5_K_XL",
                label: "UD-Q5_K_XL · Dynamic 5-bit XL",
                summary: "High-accuracy 5-bit dynamic quant",
                backboneBytes: 20_976_962_464,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-UD-Q5_K_XL.gguf",
                        localRelativePath: "Qwen3.8-27B-UD-Q5_K_XL.gguf",
                        sizeBytes: 20_976_962_464,
                        sha256: "a9c4a1d9f7298dfb00c95dd83241530bc07b141ee01ec6962cd31b39d746837c")
                ]),
            SplashQuantOption(
                id: "UD-Q6_K_XL",
                label: "UD-Q6_K_XL · Dynamic 6-bit XL",
                summary: "Near-lossless coding and agentic quality",
                backboneBytes: 25_299_061_664,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-UD-Q6_K_XL.gguf",
                        localRelativePath: "Qwen3.8-27B-UD-Q6_K_XL.gguf",
                        sizeBytes: 25_299_061_664,
                        sha256: "701d8fa9ed214ab21bfc130cd2a7df19ca89bbef7713e2dfb19f3c63696aa917")
                ]),
            SplashQuantOption(
                id: "Q8_0",
                label: "Q8_0 · Standard 8-bit",
                summary: "Uniform 8-bit, all tensors",
                backboneBytes: 29_047_086_048,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-Q8_0.gguf",
                        localRelativePath: "Qwen3.8-27B-Q8_0.gguf",
                        sizeBytes: 29_047_086_048,
                        sha256: "a680f44a06920e5d689774823782006aa3acc8db95750323373b24139b67e348")
                ]),
            SplashQuantOption(
                id: "UD-Q8_K_XL",
                label: "UD-Q8_K_XL · Dynamic 8-bit XL",
                summary: "Maximum-precision dynamic 8-bit",
                backboneBytes: 31_457_991_680,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: qwen38Repo,
                        remotePath: "Qwen3.8-27B-UD-Q8_K_XL.gguf",
                        localRelativePath: "Qwen3.8-27B-UD-Q8_K_XL.gguf",
                        sizeBytes: 31_457_991_680,
                        sha256: "af36ecb6b5db1407953345b746c14ac93f0657dda413910b4348683a2d990377")
                ]),
        ],
        visionFile: SplashPresetFile(
            repo: qwen38Repo,
            remotePath: "mmproj-BF16.gguf",
            localRelativePath: "mmproj-BF16.gguf",
            sizeBytes: 931_146_432,
            sha256: "83ee4f4f205fa514161778c41df1ea14144faa0f713510893b63c2395f5c2d53"),
        alternateVisionRelativePaths: ["mmproj-F16.gguf"],
        visionRuntimeBytes: 1_610_612_736, // ~1.5 GiB (weights + encoder buffers)
        dflash2Files: [
            SplashPresetFile(
                repo: qwen38DFlashRepo,
                remotePath: "config.json",
                localRelativePath: "DFlash2/config.json",
                sizeBytes: 1_239,
                sha256: nil),
            SplashPresetFile(
                repo: qwen38DFlashRepo,
                remotePath: "model.safetensors",
                localRelativePath: "DFlash2/model.safetensors",
                sizeBytes: 3_848_817_896,
                sha256: "67fc76d68dc5a9415511a4f394ef744d67510cd20e93b37cc2cc7d28e4bab65c"),
        ],
        dflash2RelativeDir: "DFlash2",
        dflash2RuntimeBytes: 4_294_967_296, // ~4.0 GiB (1.9B BF16 drafter + buffers)
        mtpSummary: "Splash uses DFlash 2 parallel 8-token block speculation instead of sequential MTP heads — faster decode with no separate MTP file needed."
    )

    private static let qwen4Repo = "unsloth/Qwen4-35B-A3B-GGUF"
    private static let qwen4DFlashRepo = "incoai/Qwen4-35B-A3B-DFlash2"

    private static func qwen4Shards(
        quant: String,
        shard1Bytes: Int64, shard1SHA: String,
        shard2Bytes: Int64, shard2SHA: String
    ) -> [SplashPresetFile] {
        let s1 = "\(quant)/Qwen4-35B-A3B-\(quant)-00001-of-00002.gguf"
        let s2 = "\(quant)/Qwen4-35B-A3B-\(quant)-00002-of-00002.gguf"
        return [
            SplashPresetFile(
                repo: qwen4Repo, remotePath: s1, localRelativePath: s1,
                sizeBytes: shard1Bytes, sha256: shard1SHA),
            SplashPresetFile(
                repo: qwen4Repo, remotePath: s2, localRelativePath: s2,
                sizeBytes: shard2Bytes, sha256: shard2SHA),
        ]
    }

    static let qwen4_35B_A3B = SplashPreset(
        id: "qwen4-35b-a3b",
        name: "Qwen 4 35B-A3B",
        servedModelID: "local/qwen4-35b-a3b",
        folderName: "Qwen4-35B-A3B",
        architectureSummary: "MoE 35B (3.8B active) + 20.5B Engram/PLE · Gated DeltaNet + QSA · 1M native context",
        contextLength: 1_000_000,
        kvFormats: [.nvfp4, .bf16, .int8],
        kvBytesPerToken: [.nvfp4: 7_040, .bf16: 21_760, .int8: 11_680],
        supportsEngram: true,
        tierOutranksVision: false,
        minimumSplashVersion: [1, 7, 6],
        // shard 1 digests re-pinned 2026-12-16 from the Hub's LFS metadata at revision 3260a77d
        // (Unsloth's MTP re-release of 2026-12-07; sizes unchanged); not re-hashed locally
        quants: [
            SplashQuantOption(
                id: "UD-Q3_K_XL",
                label: "UD-Q3_K_XL · Dynamic 3-bit XL",
                summary: "Compact dynamic 3-bit + IQ4_NL Engram (best with SSD offload)",
                backboneBytes: 19_360_743_520,
                engramBytes: 11_520_258_240,
                files: qwen4Shards(
                    quant: "UD-Q3_K_XL",
                    shard1Bytes: 19_360_743_520,
                    shard1SHA: "8f74f0d5a9dda914c5dc2046249002d529cdbb84155559514921779d68b61810",
                    shard2Bytes: 11_520_258_240,
                    shard2SHA: "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4")),
            SplashQuantOption(
                id: "UD-Q4_K_M",
                label: "UD-Q4_K_M · Dynamic 4-bit M",
                summary: "Balanced dynamic 4-bit + IQ4_NL Engram",
                backboneBytes: 23_664_328_800,
                engramBytes: 11_520_258_240,
                files: qwen4Shards(
                    quant: "UD-Q4_K_M",
                    shard1Bytes: 23_664_328_800,
                    shard1SHA: "d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433",
                    shard2Bytes: 11_520_258_240,
                    shard2SHA: "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4")),
            SplashQuantOption(
                id: "UD-Q4_K_XL",
                label: "UD-Q4_K_XL · Dynamic 4-bit XL",
                summary: "Calibrated 4-bit XL + IQ4_NL Engram",
                backboneBytes: 24_719_106_144,
                engramBytes: 11_520_258_240,
                files: qwen4Shards(
                    quant: "UD-Q4_K_XL",
                    shard1Bytes: 24_719_106_144,
                    shard1SHA: "df7f699db92f4950ec820c89925eb40d912ea6a4c3f0388610b37ffe8a9421e6",
                    shard2Bytes: 11_520_258_240,
                    shard2SHA: "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4")),
            SplashQuantOption(
                id: "UD-Q5_K_XL",
                label: "UD-Q5_K_XL · Dynamic 5-bit XL",
                summary: "High-accuracy 5-bit XL + Q5_1 Engram",
                backboneBytes: 27_838_636_640,
                engramBytes: 15_360_344_256,
                files: qwen4Shards(
                    quant: "UD-Q5_K_XL",
                    shard1Bytes: 27_838_636_640,
                    shard1SHA: "22db74d363c3e30d1c5d6aee2a73cecbf845cb4d072119bafe2b942cd26639a3",
                    shard2Bytes: 15_360_344_256,
                    shard2SHA: "936673997e4764f046df6db5b59875c26b2b7cd0dfeb4e369458b02bb9c2f25e")),
            SplashQuantOption(
                id: "UD-Q6_K_XL",
                label: "UD-Q6_K_XL · Dynamic 6-bit XL",
                summary: "Near-lossless coding and agentic quality + Q8_0 Engram",
                backboneBytes: 30_450_999_392,
                engramBytes: 21_760_487_616,
                files: qwen4Shards(
                    quant: "UD-Q6_K_XL",
                    shard1Bytes: 30_450_999_392,
                    shard1SHA: "106ea147064cf7844dd3c078c294542cdf71280bb71cd9fed33a3cfebbf41f33",
                    shard2Bytes: 21_760_487_616,
                    shard2SHA: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e")),
            SplashQuantOption(
                id: "Q8_0",
                label: "Q8_0 · Standard 8-bit",
                summary: "Uniform 8-bit, all tensors + Q8_0 Engram",
                backboneBytes: 38_232_743_776,
                engramBytes: 21_760_487_616,
                files: qwen4Shards(
                    quant: "Q8_0",
                    shard1Bytes: 38_232_743_776,
                    shard1SHA: "6c05843b3969dfe5cddd363859390cbd3c945442feee71928c03a15ac539ba04",
                    shard2Bytes: 21_760_487_616,
                    shard2SHA: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e")),
            SplashQuantOption(
                id: "UD-Q8_K_XL",
                label: "UD-Q8_K_XL · Dynamic 8-bit XL",
                summary: "Maximum-precision dynamic 8-bit + Q8_0 Engram",
                backboneBytes: 40_530_169_952,
                engramBytes: 21_760_487_616,
                files: qwen4Shards(
                    quant: "UD-Q8_K_XL",
                    shard1Bytes: 40_530_169_952,
                    shard1SHA: "30782cc438e6bf541166a1794252426276413fcb038ad1acd742ebc543011ee8",
                    shard2Bytes: 21_760_487_616,
                    shard2SHA: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e")),
        ],
        visionFile: SplashPresetFile(
            repo: qwen4Repo,
            remotePath: "mmproj-BF16.gguf",
            localRelativePath: "mmproj-BF16.gguf",
            sizeBytes: 902_822_144,
            sha256: "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e"),
        alternateVisionRelativePaths: ["mmproj-F16.gguf"],
        visionRuntimeBytes: 1_610_612_736, // ~1.5 GiB
        dflash2Files: [
            SplashPresetFile(
                repo: qwen4DFlashRepo,
                remotePath: "config.json",
                localRelativePath: "DFlash2/config.json",
                sizeBytes: 2_072,
                sha256: nil),
            SplashPresetFile(
                repo: qwen4DFlashRepo,
                remotePath: "model.safetensors",
                localRelativePath: "DFlash2/model.safetensors",
                sizeBytes: 790_326_328,
                sha256: "9b707b7f542bedc150929ccaa303f1d9a86214d9ea8dabdb24f09189373881a1"),
        ],
        dflash2RelativeDir: "DFlash2",
        dflash2RuntimeBytes: 1_073_741_824, // ~1.0 GiB (395M BF16 Inco drafter + buffers)
        mtpSummary: "Inco's 395M DFlash 2 drafter — fine-tuned from RadixArk's on long contexts and Splash's default for Qwen 4 since 1.8.0 — verifies 8 tokens per step in parallel inside Splash, superseding Qwen 4's sequential 2B MTP head."
    )

    private static let museRepo = "unsloth/Muse-Glimmer-1.5-30B-GGUF"
    private static let museDraftRepo = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"

    /// Muse Glimmer 1.5 30B — Splash 1.9.1-m1 (2026-12-22), NE setup fixed in
    /// 1.9.1-m1.1. Manifest from the Hub's LFS metadata, 2026-12-25; not
    /// re-hashed locally. KV from the GGUF geometry (52 layers = 13 full
    /// attention + 39 sliding-window at 2,048; 2 KV heads × 128 head_dim),
    /// pending /status calibration like the other presets (spec §4.7).
    static let museGlimmer_15_30B = SplashPreset(
        id: "muse-glimmer-1.5-30b",
        name: "Muse Glimmer 1.5 30B",
        servedModelID: "local/muse-glimmer-1.5-30b",
        folderName: "Muse-Glimmer-1.5-30B",
        architectureSummary: "Dense 30B multimodal (images + video) · 13 full-attention + 39 sliding-window layers · 1M native context",
        contextLength: 1_000_000,
        // BF16 is the best format; INT8 is the engine's default; the 4-bit
        // format wins at long context while sliding-window layers stay BF16,
        // so short chats can use more memory than INT8 (upstream 1.9.1).
        kvFormats: [.bf16, .int8, .q4_gs32_zpf16],
        kvBytesPerToken: [.bf16: 13_312, .int8: 6_864, .q4_gs32_zpf16: 4_160],
        supportsEngram: false,
        tierOutranksVision: false,
        minimumSplashVersion: [1, 9, 1],   // Meta's INT4 draft needs 1.9.1
        quants: [
            SplashQuantOption(
                id: "UD-Q2_K_XL",
                label: "UD-Q2_K_XL · Dynamic 2-bit XL",
                summary: "Smallest dynamic 2-bit — 16 GB Macs (vision off advised)",
                backboneBytes: 12_439_331_104,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-UD-Q2_K_XL.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-UD-Q2_K_XL.gguf",
                        sizeBytes: 12_439_331_104,
                        sha256: "757a054e63a25605232c29a333909737d67536b99e1ba04416fdcd706ce95b26")
                ]),
            SplashQuantOption(
                id: "UD-Q3_K_XL",
                label: "UD-Q3_K_XL · Dynamic 3-bit XL",
                summary: "Compact dynamic 3-bit — 24 GB Macs",
                backboneBytes: 14_115_152_160,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-UD-Q3_K_XL.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-UD-Q3_K_XL.gguf",
                        sizeBytes: 14_115_152_160,
                        sha256: "8a52c27e22b8b87391d601a379ba122d27dc7e23b97ac7a477e85ea34cf8e5e0")
                ]),
            SplashQuantOption(
                id: "UD-Q4_K_XL",
                label: "UD-Q4_K_XL · Dynamic 4-bit XL",
                summary: "Meta's own INT4-Q4_K layout — the release-notes benchmark quant",
                backboneBytes: 15_686_273_120,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf",
                        sizeBytes: 15_686_273_120,
                        sha256: "638bff03d01a73b9a6efb869f8044e629f42664e947d1fc41956cdc192d584fa")
                ]),
            SplashQuantOption(
                id: "UD-Q5_K_M",
                label: "UD-Q5_K_M · Dynamic 5-bit M",
                summary: "Balanced 5-bit — 48 GB Macs",
                backboneBytes: 19_194_299_168,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-UD-Q5_K_M.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-UD-Q5_K_M.gguf",
                        sizeBytes: 19_194_299_168,
                        sha256: "522167651d54599f1531eff28071d08617be6128256eb2079afae07f0662f349")
                ]),
            SplashQuantOption(
                id: "UD-Q5_K_XL",
                label: "UD-Q5_K_XL · Dynamic 5-bit XL",
                summary: "High-accuracy 5-bit XL",
                backboneBytes: 21_777_060_128,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-UD-Q5_K_XL.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-UD-Q5_K_XL.gguf",
                        sizeBytes: 21_777_060_128,
                        sha256: "875403b2b9fa8764ad62953b323f196814361ef3067f50e645f329f31869cb54")
                ]),
            SplashQuantOption(
                id: "UD-Q6_K_XL",
                label: "UD-Q6_K_XL · Dynamic 6-bit XL",
                summary: "Near-lossless — 64 GB Macs",
                backboneBytes: 26_245_435_936,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-UD-Q6_K_XL.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-UD-Q6_K_XL.gguf",
                        sizeBytes: 26_245_435_936,
                        sha256: "0ebdc4f468f57a18a26afb9bb1d62cef9afb8d98d88c2dc669a6632412606bfc")
                ]),
            SplashQuantOption(
                id: "Q8_0",
                label: "Q8_0 · Standard 8-bit",
                summary: "Uniform 8-bit, all tensors",
                backboneBytes: 29_612_982_336,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-Q8_0.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-Q8_0.gguf",
                        sizeBytes: 29_612_982_336,
                        sha256: "3ecb6a111c87cd1ebf51898b2f5472d2d4faeb639ca9dfa058d34fac19a3e77f")
                ]),
            SplashQuantOption(
                id: "BF16",
                label: "BF16 · Reference fidelity",
                summary: "Unquantized weights — 128 GB-class Macs",
                backboneBytes: 55_725_521_120,
                engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: museRepo,
                        remotePath: "Muse-Glimmer-1.5-30B-BF16.gguf",
                        localRelativePath: "Muse-Glimmer-1.5-30B-BF16.gguf",
                        sizeBytes: 55_725_521_120,
                        sha256: "f370c4c7b51cf69b9e53070555a724067efb1e11ac64b324cc17e802dd953e87")
                ]),
        ],
        visionFile: SplashPresetFile(
            repo: museRepo,
            remotePath: "mmproj-Muse-Glimmer-1.5-30B-BF16.gguf",
            localRelativePath: "mmproj-Muse-Glimmer-1.5-30B-BF16.gguf",
            sizeBytes: 3_852_786_720,
            sha256: "96ae317bb6741636efe642451abe709c223b6d435977b0ba3134e0483ad2f057"),
        alternateVisionRelativePaths: [],
        visionRuntimeBytes: 5_368_709_120, // ~5.0 GiB (3.59 GiB mmproj weights + encoder buffers)
        dflash2Files: [
            SplashPresetFile(
                repo: museDraftRepo,
                remotePath: "config.json",
                localRelativePath: "DFlash2/config.json",
                sizeBytes: 1_356,
                sha256: nil),
            SplashPresetFile(
                repo: museDraftRepo,
                remotePath: "model.safetensors",
                localRelativePath: "DFlash2/model.safetensors",
                sizeBytes: 1_750_416_504,
                sha256: "65247c973f2469b9766c89d3792a57f58977aef0231b0509dab86810ba5d962e"),
        ],
        dflash2RelativeDir: "DFlash2",
        dflash2RuntimeBytes: 2_147_483_648, // ~2.0 GiB (INT4 drafter + buffers)
        mtpSummary: "Meta's INT4 assistant drafter (1.75 GB, supported since Splash 1.9.1) verifies 8 tokens per step in parallel through Splash's DFlash 2 pipeline; upstream's default BF16 draft costs 5.6 GB more RAM."
    )

    private static let nanoRepo = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
    private static let nanoDraftRepo = "tlwu/NemoChonk-Nano-95B-A7B-DFlash2"

    /// Mistral 5 Nano (family NemoChonk-Nano-95B-A7B) — Splash 1.9.3
    /// (2026-12-28); the -m1 fork's port shipped as 1.9.3-m1. Manifest from
    /// the Hub's LFS metadata, 2026-12-29; not re-hashed locally. KV and the
    /// vision runtime are derived, pending /status calibration (spec
    /// 2026-12-29 §4.2). Tiers: the owner ruled Unsloth for every one.
    static let mistral5Nano = SplashPreset(
        id: "mistral-5-nano",
        name: "Mistral 5 Nano 95B A7B",
        servedModelID: "local/mistral-5-nano",
        folderName: "Mistral-5-Nano-95B-A7B",
        architectureSummary: "MoE 95B total · 6.7B active (512 experts, 10 active) · 32 linear-attention + 8 sparse-attention layers · text and images · 1M context · Preview weights under the Mistral 5 Ecosystem Open-Weight License (a MaaS business or $1B of revenue needs an agreement)",
        contextLength: 1_000_000,
        // Mistral keeps its KV in FP8 by design — Splash's INT8 slot. BF16 would
        // be an upcast of it at twice the bytes, so it is not offered.
        kvFormats: [.int8],
        // 8 layers × (256 K + 256 V + 128 indexer + 5 scales).
        kvBytesPerToken: [.int8: 5_160],
        supportsEngram: false,
        tierOutranksVision: true,
        minimumSplashVersion: [1, 9, 3],
        quants: [
            SplashQuantOption(
                id: "UD-IQ2_XXS", label: "UD-IQ2_XXS · Dynamic 2-bit XXS",
                summary: "Smallest — 36 GB Macs, text only",
                backboneBytes: 26_760_020_512, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf",
                    sizeBytes: 26_760_020_512,
                    sha256: "72a642e0b534291b6af359d08813d31d674d33cd0c5312ee035c0dc081b55839")]),
            SplashQuantOption(
                id: "UD-Q2_K_XL", label: "UD-Q2_K_XL · Dynamic 2-bit XL",
                summary: "2-bit XL — 48 GB Macs, text only",
                backboneBytes: 38_325_811_744, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q2_K_XL.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q2_K_XL.gguf",
                    sizeBytes: 38_325_811_744,
                    sha256: "fd09188dc98e3e33729367362be9d7287440c0c5a727de7b8f621d54efbad329")]),
            SplashQuantOption(
                id: "UD-IQ3_XXS", label: "UD-IQ3_XXS · Dynamic 3-bit XXS",
                summary: "Compact 3-bit",
                backboneBytes: 41_400_149_536, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ3_XXS.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ3_XXS.gguf",
                    sizeBytes: 41_400_149_536,
                    sha256: "188ff74867fc4e4658269c961164232537bb8a7bc1666b6d91a780c1a5861e29")]),
            SplashQuantOption(
                id: "UD-Q3_K_XL", label: "UD-Q3_K_XL · Dynamic 3-bit XL",
                summary: "3-bit XL",
                backboneBytes: 49_906_151_968, engramBytes: 0,
                files: [SplashPresetFile(
                    repo: nanoRepo, remotePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q3_K_XL.gguf",
                    localRelativePath: "NemoChonk-Nano-95B-A7B-Preview-UD-Q3_K_XL.gguf",
                    sizeBytes: 49_906_151_968,
                    sha256: "47fc2bff47fa9bfa7298aac15229bb436e843fd4d1340b29928a1d7f48687821")]),
            SplashQuantOption(
                id: "UD-Q4_K_XL", label: "UD-Q4_K_XL · Dynamic 4-bit XL",
                summary: "4-bit XL — 64 GB Macs, text only",
                backboneBytes: 53_382_844_864, engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf",
                        localRelativePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf",
                        sizeBytes: 49_524_185_280,
                        sha256: "acaa1922b5c5ec587179a7781ae1d144a985b7929406e9a21c4d59dc0a594c8d"),
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00002-of-00002.gguf",
                        localRelativePath: "UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00002-of-00002.gguf",
                        sizeBytes: 3_858_659_584,
                        sha256: "c874ab8b2eac25887ac94889ef1bf966f91945e35f107f020d1f1b84b94ff5c4"),
                ]),
            SplashQuantOption(
                id: "UD-Q8_K_XL", label: "UD-Q8_K_XL · Dynamic 8-bit XL",
                summary: "Lossless — 96 GB Macs, with images",
                backboneBytes: 58_024_759_744, engramBytes: 0,
                files: [
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00001-of-00002.gguf",
                        localRelativePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00001-of-00002.gguf",
                        sizeBytes: 49_963_182_176,
                        sha256: "6ec65a7884ab65aa334d30bdfd8f918a779ee9d35745221f1950abf883701392"),
                    SplashPresetFile(
                        repo: nanoRepo, remotePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00002-of-00002.gguf",
                        localRelativePath: "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00002-of-00002.gguf",
                        sizeBytes: 8_061_577_568,
                        sha256: "9186494fce5b6b12c1dd8a3dfc8ce05d28cc10bd8b6d5e82c95be21d1b286c26"),
                ]),
        ],
        visionFile: SplashPresetFile(
            repo: nanoRepo, remotePath: "mmproj-BF16.gguf", localRelativePath: "mmproj-BF16.gguf",
            sizeBytes: 3_375_479_264,
            sha256: "6bbdcc3e5c69bc909d19fbd9f7eaaf35096018354398ec723198d932b0b1087b"),
        alternateVisionRelativePaths: [],
        visionRuntimeBytes: 4_080_218_931, // ~3.8 GiB (3.14 GiB mmproj weights + encoder buffers); derived
        dflash2Files: [
            SplashPresetFile(
                repo: nanoDraftRepo, remotePath: "config.json", localRelativePath: "DFlash2/config.json",
                sizeBytes: 1_234, sha256: nil),
            SplashPresetFile(
                repo: nanoDraftRepo, remotePath: "model.safetensors", localRelativePath: "DFlash2/model.safetensors",
                sizeBytes: 1_119_685_744,
                sha256: "928390b772c95b052c76b27d497ac7e5ba568f4556c11dc439517a38f58bcf53"),
        ],
        dflash2RelativeDir: "DFlash2",
        dflash2RuntimeBytes: 2_147_483_648, // ~2.0 GiB (1.04 GiB drafter + buffers)
        mtpSummary: "The model's own MTP head is not loaded; tlwu's DFlash 2 draft — the one upstream names for Mistral 5 Nano — verifies 8 tokens per step in parallel through Splash's DFlash 2 pipeline."
    )
}
