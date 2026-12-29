import AppKit
import Foundation
import SwiftUI

/// Configurator sheet for creating or editing a built-in preset `SplashProfile`
/// (`Qwen 3.8 27B` or `Qwen 4 35B-A3B`) with hardware-aware VRAM recommendations,
/// feature toggles (Vision, DFlash2, MTP info, Engram SSD offload), and custom
/// download location selection.
struct SplashPresetSheet: View {
    private let existingProfile: SplashProfile?
    private let physicalRAMBytes: UInt64
    private let wiredLimitMB: Int
    private let chip: SplashChip?
    private let installedSplashVersion: String?
    private let onSave: (_ profile: SplashProfile, _ modelsDirectory: String?, _ startDownload: Bool) -> Void

    @State private var presetID: String
    @State private var quant: String
    @State private var visionEnabled: Bool
    @State private var dflash2Enabled: Bool
    @State private var engramMode: SplashEngramMode
    @State private var kvCache: SplashKVChoice
    @State private var maxContextTokens: Int
    @State private var customName: String
    @State private var nameEditedManually: Bool
    @State private var extraArgsRaw: String
    @State private var modelsDirectory: String
    @State private var volumeFreeBytes: Int64?

    @Environment(\.dismiss) private var dismiss

    init(
        existingProfile: SplashProfile? = nil,
        initialPresetID: String = SplashPreset.qwen38_27B.id,
        modelsDirectory: String?,
        physicalRAMBytes: UInt64 = SplashVRAMAdvisor.systemMemoryBytes(),
        wiredLimitMB: Int = 0,
        chip: SplashChip? = SplashChip.current,
        installedSplashVersion: String? = nil,
        onSave: @escaping (_ profile: SplashProfile, _ modelsDirectory: String?, _ startDownload: Bool) -> Void
    ) {
        self.existingProfile = existingProfile
        self.physicalRAMBytes = physicalRAMBytes
        self.wiredLimitMB = wiredLimitMB
        self.chip = chip
        self.installedSplashVersion = installedSplashVersion
        self.onSave = onSave

        if let existing = existingProfile, let binding = existing.preset,
           let preset = SplashPreset.find(id: binding.presetID) {
            _presetID = State(initialValue: preset.id)
            _quant = State(initialValue: binding.quant)
            _visionEnabled = State(initialValue: binding.visionEnabled)
            _dflash2Enabled = State(initialValue: binding.dflash2Enabled)
            _engramMode = State(initialValue: binding.engramMode)
            _kvCache = State(initialValue: binding.kvCache)
            _maxContextTokens = State(initialValue: binding.maxContextTokens ?? preset.contextLength)
            let defaultTitle = "\(preset.name) (\(binding.quant))"
            _customName = State(initialValue: existing.name)
            _nameEditedManually = State(initialValue: existing.name != defaultTitle)
            _extraArgsRaw = State(initialValue: existing.extraArgs.joined(separator: " "))
        } else {
            let preset = SplashPreset.find(id: initialPresetID) ?? .qwen38_27B
            let rec = SplashVRAMAdvisor.recommend(
                preset: preset,
                physicalRAMBytes: physicalRAMBytes,
                wiredLimitMB: wiredLimitMB,
                chip: chip)
            _presetID = State(initialValue: preset.id)
            _quant = State(initialValue: rec.binding.quant)
            _visionEnabled = State(initialValue: rec.binding.visionEnabled)
            _dflash2Enabled = State(initialValue: rec.binding.dflash2Enabled)
            _engramMode = State(initialValue: rec.binding.engramMode)
            _kvCache = State(initialValue: rec.binding.kvCache)
            _maxContextTokens = State(initialValue: rec.binding.maxContextTokens ?? preset.contextLength)
            _customName = State(initialValue: "\(preset.name) (\(rec.binding.quant))")
            _nameEditedManually = State(initialValue: false)
            _extraArgsRaw = State(initialValue: "")
        }
        _modelsDirectory = State(initialValue: modelsDirectory ?? "")
    }

    private var currentPreset: SplashPreset {
        SplashPreset.find(id: presetID) ?? .qwen38_27B
    }

    /// The pickers' binding, its step as it is stored (spec 2026-12-29 §3.1).
    private var pickerBinding: SplashPresetBinding {
        SplashPresetBinding(
            presetID: currentPreset.id,
            quant: quant,
            visionEnabled: visionEnabled,
            dflash2Enabled: dflash2Enabled,
            engramMode: currentPreset.supportsEngram ? engramMode : .auto,
            kvCache: kvCache,
            maxContextTokens: SplashPresetBinding.storedStep(maxContextTokens, preset: currentPreset))
    }

    private var currentBinding: SplashPresetBinding {
        // The picker's choice; a `--kv-format` typed under Extra args wins at
        // the engine, so that format is judged instead.
        Self.judgedBinding(
            base: pickerBinding,
            extraArgs: SplashProfile.parseExtraArgs(extraArgsRaw))
    }

    private var recommendation: SplashVRAMAdvisor.Recommendation {
        SplashVRAMAdvisor.recommend(
            preset: currentPreset,
            physicalRAMBytes: physicalRAMBytes,
            wiredLimitMB: wiredLimitMB,
            chip: chip)
    }

    private var estimate: SplashVRAMAdvisor.VRAMEstimate? {
        SplashVRAMAdvisor.estimate(
            preset: currentPreset, binding: currentBinding, kvFormat: resolvedKVFormat)
    }

    /// The format `currentBinding` serves with on this Mac (spec 2026-12-15 §4.3).
    private var resolvedKVFormat: SplashKVFormat {
        SplashVRAMAdvisor.resolveKVFormat(
            preset: currentPreset, binding: currentBinding, ceilingBytes: ceilingBytes)
    }

    /// The option Auto resolves to on this Mac, whatever the picker says
    /// (spec 2026-12-15 §4.5): the row that carries the ★.
    private var autoKVFormat: SplashKVFormat {
        var auto = currentBinding
        auto.kvCache = .auto
        return SplashVRAMAdvisor.resolveKVFormat(
            preset: currentPreset, binding: auto,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
    }

    /// The ceiling that judges the binding on screen (owner 2026-12-16): a
    /// wired limit when one is set, else the first reserve level its plan fits —
    /// the one the tab and the spawn use.
    private var ceilingBytes: Int64 {
        SplashVRAMAdvisor.judgingCeiling(
            preset: currentPreset, binding: currentBinding,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB).ceilingBytes
    }

    private var issues: [SplashVRAMAdvisor.CompatibilityIssue] {
        SplashVRAMAdvisor.compatibilityIssues(
            preset: currentPreset,
            binding: currentBinding,
            physicalRAMBytes: physicalRAMBytes,
            wiredLimitMB: wiredLimitMB,
            chip: chip,
            installedSplashVersion: installedSplashVersion)
    }

    private var normalizedModelsDir: String? {
        let trimmed = modelsDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var missingFiles: [SplashPresetFile] {
        currentPreset.missingFiles(for: currentBinding, modelsDirectory: normalizedModelsDir)
    }

    private var missingBytes: Int64 {
        missingFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    private var matchesRecommendation: Bool {
        currentBinding == recommendation.binding
    }

    /// The window pinned under Extra args, when there is one: the menu then
    /// shows it and does not move.
    private var pinnedContextTokens: Int? {
        SplashPresetBinding.contextOverride(in: SplashProfile.parseExtraArgs(extraArgsRaw))
    }

    private var contextRows: [ContextRow] {
        Self.contextRows(
            preset: currentPreset, binding: currentBinding,
            physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB,
            selected: maxContextTokens, recommended: recommendation.binding)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                presetAndQuantSection
                featuresSection
                vramSection
                locationSection
                advancedSection
            }
            .formStyle(.grouped)

            Divider()

            footerBar
        }
        .frame(minWidth: 560, minHeight: 540)
        .onAppear { refreshVolumeFree() }
    }

    // MARK: - Sections

    private var presetAndQuantSection: some View {
        Section("Model & Quantization (Unsloth Dynamic GGUF)") {
            Picker("Model family", selection: Binding(
                get: { presetID },
                set: { newID in
                    presetID = newID
                    let p = SplashPreset.find(id: newID) ?? .qwen38_27B
                    let rec = SplashVRAMAdvisor.recommend(
                        preset: p,
                        physicalRAMBytes: physicalRAMBytes,
                        wiredLimitMB: wiredLimitMB,
                        chip: chip)
                    quant = rec.binding.quant
                    visionEnabled = rec.binding.visionEnabled
                    dflash2Enabled = rec.binding.dflash2Enabled
                    engramMode = rec.binding.engramMode
                    kvCache = rec.binding.kvCache
                    maxContextTokens = rec.binding.maxContextTokens ?? p.contextLength
                    syncAutoName()
                })
            ) {
                ForEach(SplashPreset.catalog) { p in
                    Text(p.name).tag(p.id)
                }
            }

            Text(currentPreset.architectureSummary)
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recommended for this Mac: \(recommendation.binding.quant)\(Self.contextSuffix(preset: currentPreset, binding: recommendation.binding))")
                        .font(.callout.weight(.medium))
                    Text(recommendation.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let hint = recommendation.wiredLimitUpgradeHint,
                       !issues.contains(where: { if case .wiredLimitBelowPlan = $0 { return true }; return false }) {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button("Use Recommended") {
                    let rec = recommendation.binding
                    quant = rec.quant
                    visionEnabled = rec.visionEnabled
                    dflash2Enabled = rec.dflash2Enabled
                    engramMode = rec.engramMode
                    kvCache = rec.kvCache
                    maxContextTokens = rec.maxContextTokens ?? currentPreset.contextLength
                    syncAutoName()
                }
                .disabled(matchesRecommendation)
            }

            Picker("Quantization", selection: Binding(
                get: { quant },
                set: { q in
                    quant = q
                    syncAutoName()
                })
            ) {
                ForEach(currentPreset.quants) { q in
                    let sizeStr = Self.byteString(q.totalDiskBytes)
                    let star = (q.id == recommendation.binding.quant) ? " ★" : ""
                    let fit = SplashVRAMAdvisor.tierFitReport(
                        preset: currentPreset, quant: q.id,
                        physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
                    Text("\(q.label) (\(sizeStr)) — \(fit.label())\(star)").tag(q.id)
                }
            }

            if let selectedQ = currentPreset.quantOption(id: quant) {
                Text(selectedQ.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var featuresSection: some View {
        Section("Capabilities & Acceleration") {
            Toggle(isOn: $visionEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vision (mmproj-BF16)")
                    Text(visionEnabled
                         ? "Image & PDF visual inputs enabled (~\(Self.memString(currentPreset.visionRuntimeBytes)) vRAM)"
                         : "Disabled — passes --language-only to reclaim ~\(Self.memString(currentPreset.visionRuntimeBytes)) vRAM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $dflash2Enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DFlash 2 Speculative Decoding")
                    let repo = currentPreset.dflash2Files.first?.repo ?? "DFlash2"
                    Text("Parallel 8-token block drafter (\(repo), ~\(Self.memString(currentPreset.dflash2RuntimeBytes)) vRAM)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            LabeledContent("MTP") {
                Text("Superseded by DFlash 2")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text(currentPreset.mtpSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if currentPreset.supportsEngram {
                Picker("Engram / PLE Memory", selection: $engramMode) {
                    ForEach(SplashEngramMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                if let est = estimate, est.engramSavedBytes > 0 {
                    Text("Offloads \(Self.memString(est.engramSavedBytes)) of the \(Self.memString(est.engramDiskBytes)) N-gram table to SSD via --ple-memory \(engramMode.pleMemoryFlag ?? "auto").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Keeps the N-gram table in Unified Memory when space permits — avoids external-SSD random-read latency.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Picker("KV cache", selection: $kvCache) {
                ForEach(Self.kvOptions(preset: currentPreset, resolved: autoKVFormat, contextTokens: currentBinding.servedContextTokens(preset: currentPreset))) { option in
                    Text(option.label).tag(option.choice)
                }
            }
            Text("KV cache fidelity on long contexts. Auto serves the best format that fits this Mac's GPU memory; a --kv-format in Extra args wins over this picker.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Max context") {
                Menu {
                    ForEach(contextRows) { row in
                        Button(row.label) { maxContextTokens = row.tokens }
                            .disabled(!row.fits)
                    }
                } label: {
                    Text(pinnedContextTokens.map { "\(SplashPreset.contextLabel($0)) (Extra args)" }
                         ?? SplashPreset.contextLabel(maxContextTokens))
                }
                .fixedSize()
                .disabled(pinnedContextTokens != nil)
            }
            Text("The largest window Splash sizes the KV cache for; Claude Code compacts at 70% of it. A smaller step lets a larger quant fit. A --max-context in Extra args wins over this menu.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let advisory = issues.first(where: Self.isWindowAdvisory) {
                Text(advisory.message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var vramSection: some View {
        Section("Local vRAM Budget & Compatibility") {
            if let est = estimate {
                let over = est.totalBytes > ceilingBytes
                LabeledContent("Estimated vRAM") {
                    Text("\(Self.memString(est.totalBytes)) of \(Self.memString(ceilingBytes)) GPU ceiling")
                        .foregroundStyle(over ? .red : .green)
                        .fontWeight(.medium)
                }
                Text(Self.breakdownLine(estimate: est, supportsEngram: currentPreset.supportsEngram))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(issues.filter { !Self.isWindowAdvisory($0) }) { issue in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: issue.blocksStart ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(issue.blocksStart ? .red : .orange)
                    Text(issue.message)
                        .font(.caption)
                        .foregroundStyle(issue.blocksStart ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                }
            }
        }
    }

    private var locationSection: some View {
        Section("Custom Storage Location (External SSD Friendly)") {
            LabeledContent("Models directory") {
                HStack {
                    Text(normalizedModelsDir ?? "Not set — choose a folder")
                        .foregroundStyle(normalizedModelsDir == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(normalizedModelsDir ?? "")
                    Button("Choose…") { pickModelsFolder() }
                }
            }
            if let dir = normalizedModelsDir {
                LabeledContent("Preset subfolder") {
                    Text("\(dir)/\(currentPreset.folderName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let free = volumeFreeBytes {
                    LabeledContent("Volume free") {
                        Text(Self.byteString(free))
                            .foregroundStyle(free < missingBytes ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    }
                }
            }
            LabeledContent("Files status") {
                if normalizedModelsDir == nil {
                    Text("Select a folder to check or download (\(Self.byteString(currentPreset.totalDownloadBytes(for: currentBinding))))")
                        .foregroundStyle(.secondary)
                } else if missingFiles.isEmpty {
                    Text("Ready on disk")
                        .foregroundStyle(.green)
                } else {
                    Text("\(missingFiles.count) file(s) missing · \(Self.byteString(missingBytes)) to download")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var advancedSection: some View {
        Section("Profile Identity & Extra Flags") {
            TextField("Profile name", text: Binding(
                get: { customName },
                set: { val in
                    customName = val
                    nameEditedManually = true
                }))
            LabeledContent("Served model ID") {
                Text(currentPreset.servedModelID)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            TextField("Extra args", text: $extraArgsRaw)
                .help("Optional whitespace-separated flags appended last (overrides preset defaults)")
        }
    }

    private var footerBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if !missingFiles.isEmpty {
                Button("Save Only") {
                    commitSave(startDownload: false)
                }
                .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty)

                Button(normalizedModelsDir == nil ? "Choose Folder & Download…" : "Save & Download (\(Self.byteString(missingBytes)))") {
                    if normalizedModelsDir == nil {
                        guard pickModelsFolder() else { return }
                    }
                    commitSave(startDownload: true)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty)
            } else {
                Button("Save") {
                    commitSave(startDownload: false)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
    }

    // MARK: - Actions & pure formatters

    private func syncAutoName() {
        guard !nameEditedManually else { return }
        customName = "\(currentPreset.name) (\(quant))"
    }

    @discardableResult
    private func pickModelsFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = "Choose a folder for local model weights (e.g. on your external SSD)"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        modelsDirectory = url.path
        refreshVolumeFree()
        return true
    }

    private func refreshVolumeFree() {
        guard let dir = normalizedModelsDir else {
            volumeFreeBytes = nil
            return
        }
        volumeFreeBytes = SplashModelDownloader.defaultVolumeFreeBytes(
            for: URL(fileURLWithPath: dir, isDirectory: true))
    }

    private func commitSave(startDownload: Bool) {
        let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let extraArgs = SplashProfile.parseExtraArgs(extraArgsRaw)
        let profile = SplashProfile(
            id: existingProfile?.id ?? UUID(),
            name: trimmedName.isEmpty ? "\(currentPreset.name) (\(quant))" : trimmedName,
            model: currentPreset.servedModelID,
            modelDir: nil,
            draftModel: nil,
            mmproj: nil,
            extraArgs: extraArgs,
            preset: Self.savedBinding(onScreen: pickerBinding, extraArgs: extraArgs))
        onSave(profile, normalizedModelsDir, startDownload)
        dismiss()
    }

    nonisolated private static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    nonisolated private static func memString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    /// One row of the KV cache picker (spec 2026-12-15 §4.5).
    nonisolated struct KVOption: Equatable, Identifiable, Sendable {
        let choice: SplashKVChoice
        let label: String
        var id: String { choice.rawValue }
    }

    /// Picker rows: Auto names the format it resolves to, each format shows
    /// its size at the window in force (`contextTokens`, else the model's
    /// native context), and the format Auto resolves to carries the ★.
    nonisolated static func kvOptions(
        preset: SplashPreset, resolved: SplashKVFormat, contextTokens: Int? = nil
    ) -> [KVOption] {
        let window = contextTokens ?? preset.contextLength
        var rows = [KVOption(choice: .auto, label: "Auto (resolves to \(resolved.label))")]
        for format in preset.kvFormats {
            let size = String(format: "%.1f GB", Double(preset.kvBytes(for: format, contextTokens: window) ?? 0) / Double(SplashVRAMAdvisor.gib))
            let star = (format == resolved) ? " ★" : ""
            rows.append(KVOption(
                choice: SplashKVChoice(format),
                label: "\(format.label) · \(size) at \(SplashPreset.contextLabel(window))\(star)"))
        }
        return rows
    }

    /// The binding the sheet judges: the one on screen, with a `--kv-format`
    /// or a `--max-context` pinned in Extra args applied, since the engine
    /// serves those whatever the pickers say.
    nonisolated static func judgedBinding(
        base: SplashPresetBinding, extraArgs: [String]
    ) -> SplashPresetBinding {
        return base.applyingOverrides(from: extraArgs)
    }

    /// The binding the save path writes (spec 2026-12-29 §3.5): the one the
    /// sheet judges, with the step as §3.1 stores it — the Max context menu's,
    /// never a `--max-context` pinned in Extra args. A pin is judged and
    /// served; stored, it would outlive its removal from Extra args.
    nonisolated static func savedBinding(
        onScreen base: SplashPresetBinding, extraArgs: [String]
    ) -> SplashPresetBinding {
        var saved = judgedBinding(base: base, extraArgs: extraArgs)
        saved.maxContextTokens = base.maxContextTokens
        return saved
    }

    nonisolated static func isWindowAdvisory(_ issue: SplashVRAMAdvisor.CompatibilityIssue) -> Bool {
        if case .contextBelowAdvisory = issue { return true }
        return false
    }

    /// One row of the Max context menu (spec 2026-12-29 §3.5).
    nonisolated struct ContextRow: Equatable, Identifiable, Sendable {
        let tokens: Int
        let fits: Bool
        let label: String
        var id: Int { tokens }
    }

    /// Rows of the Max context menu: a step that fits is plain, the recommended
    /// one carries the ★, the selected one the ✓; a step the plan cannot hold
    /// names the tier that would hold it.
    nonisolated static func contextRows(
        preset: SplashPreset,
        binding: SplashPresetBinding,
        physicalRAMBytes: UInt64,
        wiredLimitMB: Int,
        selected: Int,
        recommended: SplashPresetBinding
    ) -> [ContextRow] {
        let star = recommended.servedContextTokens(preset: preset)
        return SplashVRAMAdvisor.contextOptions(
            preset: preset, binding: binding, physicalRAMBytes: physicalRAMBytes, wiredLimitMB: wiredLimitMB)
            .map { option in
                let name = SplashPreset.contextLabel(option.tokens)
                let text: String
                if option.fits {
                    text = name + (option.tokens == star ? " ★" : "")
                } else {
                    text = "\(name) — \(option.fittingQuant.map { "needs \($0)" } ?? "no tier fits")"
                }
                return ContextRow(
                    tokens: option.tokens, fits: option.fits,
                    label: (option.tokens == selected ? "✓ " : "") + text)
            }
    }

    /// " at 200K ctx" when a recommendation's window is under the preset's; else "".
    nonisolated static func contextSuffix(preset: SplashPreset, binding: SplashPresetBinding) -> String {
        let window = binding.servedContextTokens(preset: preset)
        return window == preset.contextLength ? "" : " at \(SplashPreset.contextLabel(window))"
    }

    nonisolated static func breakdownLine(
        estimate: SplashVRAMAdvisor.VRAMEstimate,
        supportsEngram: Bool
    ) -> String {
        var parts = ["Backbone \(memString(estimate.backboneBytes))"]
        if supportsEngram {
            parts.append("Engram RAM \(memString(estimate.engramRAMBytes))")
        }
        if estimate.visionBytes > 0 {
            parts.append("Vision \(memString(estimate.visionBytes))")
        }
        if estimate.dflash2Bytes > 0 {
            parts.append("DFlash2 \(memString(estimate.dflash2Bytes))")
        }
        parts.append(estimate.kvLine)
        return parts.joined(separator: " + ")
    }
}
