import Foundation
import Observation

/// The configurator's state for the Settings section. Every action re-reads
/// the file; writes go through `ClaudeSettingsFileStore`, never around it.
@MainActor
@Observable
final class ClaudeSetupModel {

    /// What the model needs from the app to recommend.
    struct Context: Equatable {
        var settings = ClaudeSetupSettings()
        var configuredPort = 8787
        var boundPort: Int?
        /// Where each id Claude Code asks for is routed right now.
        var targets: [String: ClaudeSetupTarget] = [:]
        var splashPort = 8123
        /// The active Splash preset's window, nil for a custom or absent profile.
        var splashPresetContextLength: Int? = nil

        /// From the live config: the Claude client's port, and each id's
        /// primary target as a routing snapshot built from the config resolves it.
        static func from(config: AppConfig, boundPorts: [String: Int]) -> Context {
            let settings = config.claudeSetup ?? ClaudeSetupSettings()
            let client = config.clients.first { $0.clientName.lowercased().contains("claude") }
            var context = Context(
                settings: settings,
                configuredPort: client?.port ?? 8787,
                boundPort: client.flatMap { boundPorts[$0.clientName] },
                splashPort: config.splash?.port ?? 8123,
                splashPresetContextLength: config.splash?.activeProfile?.windowInForce)
            guard let client else { return context }
            let vendors = AppConfig.syncingSplashVendor(config.vendors, splashPort: config.splash?.port)
            let snapshot = RoutingSnapshot(from: config, for: client, vendors: vendors)
            for role in ClaudeSetupSettings.roles where role != "local" || settings.localIDEnabled {
                let id = ClaudeSetupSettings.withoutOneM(settings.id(for: role))
                guard let target = snapshot.targets(for: id)?.first else { continue }
                context.targets[id] = ClaudeSetupTarget(
                    model: target.targetModel,
                    isSplash: AppConfig.isSplashVendor(name: target.vendorName, baseURL: target.baseURL),
                    vendor: target.vendorName)
            }
            return context
        }
    }

    private(set) var review = ClaudeSetupReview.empty
    /// What the file was when it was read; a write must find it again.
    private(set) var fingerprint: String?
    private(set) var backups: [URL] = []
    private(set) var lastBackup: String?
    private(set) var errorMessage: String?
    private(set) var isLoading = false

    let store: ClaudeSettingsFileStore

    private let splashClient: SplashModelsClient
    private var context = Context()
    private var splashModels: [SplashModelInfo] = []

    /// With no store, the file is Claude Code's own: `settings.json` in
    /// `$CLAUDE_CONFIG_DIR`, or in `~/.claude`.
    init(store: ClaudeSettingsFileStore? = nil, splashClient: SplashModelsClient? = nil) {
        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            .flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        self.store = store ?? ClaudeSettingsFileStore(fileURL: ClaudeSettingsFileStore.defaultFileURL(configDir: configDir))
        self.splashClient = splashClient ?? SplashModelsClient()
    }

    var filePath: String { store.fileURL.path }

    /// Reads the file and rebuilds the review.
    func refresh(context: Context) async {
        self.context = context
        isLoading = true
        defer { isLoading = false }
        // Splash's context lengths only matter once an id routes there.
        if context.targets.values.contains(where: \.isSplash) {
            splashModels = await splashClient.models(baseURL: SplashModelsClient.endpoint(port: context.splashPort))
        } else {
            splashModels = []
        }
        let recommendation = ClaudeSetupRecommendation.make(
            settings: context.settings, boundPort: context.boundPort, configuredPort: context.configuredPort,
            target: { context.targets[$0] }, splashModels: splashModels,
            presetContextLength: context.splashPresetContextLength)
        do {
            let snapshot = try store.read()
            fingerprint = snapshot.fingerprint
            review = ClaudeSetupReviewer.review(document: snapshot.root, readError: nil,
                                                recommendation: recommendation, targets: context.targets)
        } catch let error as ClaudeSettingsFileStore.ReadError {
            // A file that could not be read has no fingerprint to expect.
            fingerprint = nil
            review = ClaudeSetupReviewer.review(document: nil, readError: error,
                                                recommendation: recommendation, targets: context.targets)
        } catch {
            errorMessage = String(describing: error)
        }
        backups = store.backups()
        lastBackup = backups.first?.lastPathComponent
    }

    /// Writes the reviewed changes, then reads the file again. From the
    /// popover's banner as from the section: the same store, the same backup.
    func apply() async {
        guard review.canApply, !review.changes.isEmpty else { return }
        isApplying = true
        defer { isApplying = false }
        perform { try store.apply(review.changes, expecting: fingerprint) }
        fileStamp = Self.stamp(of: store.fileURL)
        await refresh(context: context)
    }

    /// Puts the newest backup back, then reads the file again.
    func restoreLastBackup() async {
        guard let backup = backups.first else { return }
        perform { try store.restore(backup, expecting: fingerprint) }
        await refresh(context: context)
    }

    // MARK: - Popover banner

    /// What the popover and the menu bar show: the recommended changes,
    /// unless the owner dismissed that very set with ×.
    var banner: ClaudeSetupBanner {
        ClaudeSetupBanner(changes: review.state == .differs ? review.changes : [],
                          dismissed: dismissedBanner)
    }

    /// The set dismissed with ×; kept for this run only.
    private(set) var dismissedBanner: String?
    /// Set while Apply writes: the banner's button then reads "Applying…".
    private(set) var isApplying = false

    /// Hides the banner until another set of changes is recommended.
    func dismissBanner() {
        dismissedBanner = ClaudeSetupBanner.signature(review.changes)
    }

    // MARK: - Kept current while the app runs

    @ObservationIgnored private var makeContext: (() -> Context)?
    /// Set when an input changes while a refresh runs: one more follows.
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var fileSource: DispatchSourceFileSystemObject?
    /// The file's date and size when it was last read or noticed.
    @ObservationIgnored private var fileStamp: String?

    /// From launch on, the review follows the config, the ports, the engine
    /// and the file on the disk, whether or not the popover is open. Idempotent.
    func start(configStore: ConfigStore, proxyServer: ProxyServer, splashManager: SplashManager) {
        start(
            inputs: {
                _ = configStore.config
                _ = proxyServer.boundPorts
                _ = splashManager.state
            },
            context: { Context.from(config: configStore.config, boundPorts: proxyServer.boundPorts) })
    }

    func start(inputs: @escaping () -> Void, context: @escaping () -> Context) {
        guard makeContext == nil else { return }
        track(inputs: inputs, context: context)
        watchFile()
        Task { await self.refresh(context: context()) }
    }

    /// Reads the inputs once inside observation tracking; a change refreshes
    /// the review, then reads again.
    func track(inputs: @escaping () -> Void, context: @escaping () -> Context) {
        makeContext = context
        withObservationTracking {
            inputs()
        } onChange: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.track(inputs: inputs, context: context)
                self.refreshSoon()
            }
        }
    }

    /// Reads the file again; the popover asks each time it opens.
    func refreshNow() async {
        guard let makeContext else { return }
        await refresh(context: makeContext())
    }

    private func refreshSoon() {
        guard let makeContext else { return }
        if isLoading { needsRefresh = true; return }
        Task {
            repeat {
                self.needsRefresh = false
                await self.refresh(context: makeContext())
            } while self.needsRefresh
        }
    }

    private func watchFile() {
        let url = store.fileURL
        // The store writes through a temporary file renamed over: the folder's
        // events report a new file. Only this file's date and size count.
        let descriptor = open(url.deletingLastPathComponent().path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.fileMayHaveChanged(url) }
        }
        source.setCancelHandler { close(descriptor) }
        fileStamp = Self.stamp(of: url)
        source.resume()
        fileSource = source
    }

    private func fileMayHaveChanged(_ url: URL) {
        let stamp = Self.stamp(of: url)
        guard stamp != fileStamp else { return }
        fileStamp = stamp
        refreshSoon()
    }

    private static func stamp(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attributes[.modificationDate] as? Date else { return nil }
        return "\(date.timeIntervalSince1970) \(attributes[.size] ?? 0)"
    }

    // MARK: - Private

    /// Runs one store action and turns its failure into a line for the section.
    private func perform(_ action: () throws -> String?) {
        errorMessage = nil
        do {
            if let name = try action() { lastBackup = name }
        } catch let error as ClaudeSettingsFileStore.WriteError {
            errorMessage = Self.message(for: error)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private static func message(for error: ClaudeSettingsFileStore.WriteError) -> String {
        switch error {
        case .changedSincePreview:
            return "The file changed since this preview. Nothing was written; the list below is recalculated."
        case .read(.invalidJSON(let reason)):
            return "Nothing was written: the file is not valid JSON (\(reason))."
        case .read(.unreadable(let reason)):
            return "Nothing was written: the file could not be read (\(reason))."
        case .read(.missing):
            return "Nothing was written: the file is missing."
        case .io(let reason):
            return "The file was left as it was: \(reason)"
        }
    }
}

/// The `local` routing rule behind the configurator's local model id:
/// `local` → the model loaded in the local engine, relay Flash as the backup.
/// The row carries the marker, never an id (spec 2026-12-26 §4.3): the router
/// substitutes the active profile's model when it builds its tables.
enum ClaudeSetupLocalRule {

    static let backupModel = "GLM-5.3-Flash"

    static func rule(in config: AppConfig) -> ModelMapping? {
        let localID = ClaudeSetupSettings.localID
        return config.modelMappings.first { $0.sourceModel == localID && $0.matchClass == nil && !$0.catchAll }
    }

    /// The model of the active splash profile.
    static func activeModel(in config: AppConfig) -> String? {
        guard let settings = config.splash else { return nil }
        return settings.activeProfile?.model
    }

    /// True when the rule's vendor is the local engine's. A rule off it is
    /// stale whatever id it carries, so the section names the vendor first.
    static func isOnEngineVendor(_ rule: ModelMapping, in config: AppConfig) -> Bool {
        config.vendors.contains { $0.id == rule.targetVendorID && AppConfig.isSplashVendor($0) }
    }

    /// True when the rule does not say `local` on the engine's vendor: a
    /// model id written by hand, or another vendor. Such a rule breaks at the
    /// next switch, because the engine serves one model.
    static func isStale(in config: AppConfig) -> Bool {
        guard let rule = rule(in: config) else { return false }
        return rule.targetModel != AppConfig.loadedModelMarker || !isOnEngineVendor(rule, in: config)
    }

    /// Points the rule at the loaded model (the marker), creating it with the
    /// other routes (not behind the catch-all) when absent. Returns true when
    /// the config changed; the caller saves it.
    @discardableResult
    static func sync(into config: AppConfig) -> Bool {
        let localID = ClaudeSetupSettings.localID
        guard let model = activeModel(in: config), !model.isEmpty,
              let splashVendor = config.vendors.first(where: { AppConfig.isSplashVendor($0) }) else {
            return false
        }
        let relay = config.vendors.first { $0.vendorKind == .relay }
        let backup = relay == nil ? nil : backupModel
        if let index = config.modelMappings.firstIndex(where: {
            $0.sourceModel == localID && $0.matchClass == nil && !$0.catchAll
        }) {
            let rule = config.modelMappings[index]
            guard rule.targetModel != AppConfig.loadedModelMarker || rule.targetVendorID != splashVendor.id
                || rule.backupTargetModel != backup || rule.backupTargetVendorID != relay?.id else {
                return false
            }
            config.modelMappings[index].targetModel = AppConfig.loadedModelMarker
            config.modelMappings[index].targetVendorID = splashVendor.id
            config.modelMappings[index].backupTargetModel = backup
            config.modelMappings[index].backupTargetVendorID = relay?.id
            return true
        }
        let rule = ModelMapping(
            sourceModel: localID, targetModel: AppConfig.loadedModelMarker, targetVendorID: splashVendor.id,
            backupTargetModel: backup, backupTargetVendorID: relay?.id)
        if let catchAll = config.modelMappings.firstIndex(where: { $0.catchAll }) {
            config.modelMappings.insert(rule, at: catchAll)
        } else {
            config.modelMappings.append(rule)
        }
        config.localRuleSeeded = true
        return true
    }
}
