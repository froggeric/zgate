import Foundation
import NIOCore
import Testing
@testable import ZGate

/// Spec 2026-12-26 §4.1-4.2: `local` in a rule's target model means the model
/// loaded in the local engine; the routing tables carry the loaded model.
@MainActor
@Suite struct LoadedModelResolutionTests {

    private let loaded = "local/muse-glimmer-1.5-30b"

    private func fixture(
        mappings: [ModelMapping]
    ) -> (config: AppConfig, relay: Vendor, splash: Vendor, client: ClientConfig) {
        let relay = Vendor(name: "relay", baseURL: "https://relay.example", apiKey: "k", vendorKind: .relay)
        let splash = Vendor(
            name: "splash (local)", baseURL: "http://127.0.0.1:8123", apiKey: "", replayPolicy: .portableOnly)
        let client = ClientConfig(
            clientName: "Claude Code", port: 0,
            defaultUpstream: "https://api.anthropic.com", unmappedPolicy: .passthrough)
        let config = AppConfig(vendors: [relay, splash], clients: [client], modelMappings: mappings)
        return (config, relay, splash, client)
    }

    private func loadMuse(into config: AppConfig) {
        let profile = SplashProfile(name: "Muse Glimmer 1.5 30B", model: loaded)
        config.splash = SplashSettings(keepRunning: false, activeProfileID: profile.id, profiles: [profile])
    }

    @Test func theMarkerBecomesTheLoadedModelOnEveryKindOfEngineRow() throws {
        // The rows name the fixture's vendors, so they are set once it has
        // returned them.
        let (config, relay, splash, client) = fixture(mappings: [])
        config.modelMappings = [
            ModelMapping(
                sourceModel: "local", targetModel: AppConfig.loadedModelMarker, targetVendorID: splash.id,
                backupTargetModel: "GLM-5.3-Flash", backupTargetVendorID: relay.id),
            ModelMapping(
                sourceModel: "auto", targetModel: AppConfig.loadedModelMarker,
                targetVendorID: splash.id, matchClass: .auto),
            ModelMapping(
                sourceModel: "haiku (local qwen)", targetModel: AppConfig.loadedModelMarker,
                targetVendorID: splash.id, isEnabled: false, matchClass: .haiku),
        ]
        loadMuse(into: config)
        let snapshot = RoutingSnapshot(from: config, for: client)
        // The exact row; the backup is not touched.
        let targets = try #require(snapshot.targets(for: "local"))
        #expect(targets.map(\.targetModel) == [loaded, "GLM-5.3-Flash"])
        // The class row: `default` is a name of class `auto`.
        #expect(snapshot.targets(for: "default")?.first?.targetModel == loaded)
        // The disabled row routes nothing, and is resolved like the others.
        let resolved = AppConfig.resolvingLoadedModel(
            in: config.modelMappings, vendors: config.vendors, loadedModel: loaded)
        #expect(resolved.first { !$0.isEnabled }?.targetModel == loaded)
        // The config itself is not modified.
        #expect(config.modelMappings.allSatisfy { $0.targetModel == AppConfig.loadedModelMarker })
    }

    @Test func withoutAnActiveProfileTheMarkerStays() throws {
        let (config, _, splash, client) = fixture(mappings: [])
        config.modelMappings = [
            ModelMapping(sourceModel: "local", targetModel: AppConfig.loadedModelMarker, targetVendorID: splash.id),
        ]
        let snapshot = RoutingSnapshot(from: config, for: client)
        #expect(snapshot.targets(for: "local")?.first?.targetModel == AppConfig.loadedModelMarker)
    }

    @Test func aPinnedIdAndAnotherLoopbackVendorAreUntouched() throws {
        let (config, _, splash, client) = fixture(mappings: [])
        config.modelMappings = [
            ModelMapping(sourceModel: "pinned", targetModel: "local/another-model", targetVendorID: splash.id),
        ]
        let other = Vendor(name: "ollama", baseURL: "http://127.0.0.1:11434", apiKey: "")
        config.vendors.append(other)
        config.modelMappings.append(ModelMapping(
            sourceModel: "other", targetModel: AppConfig.loadedModelMarker, targetVendorID: other.id))
        loadMuse(into: config)
        let snapshot = RoutingSnapshot(from: config, for: client)
        #expect(snapshot.targets(for: "pinned")?.first?.targetModel == "local/another-model")
        #expect(snapshot.targets(for: "other")?.first?.targetModel == AppConfig.loadedModelMarker)
    }

    @Test func throughTheRouterAndTheWireBodyTheRequestNamesTheLoadedModel() async throws {
        let (config, relay, splash, client) = fixture(mappings: [])
        config.modelMappings = [
            ModelMapping(
                sourceModel: "local", targetModel: AppConfig.loadedModelMarker, targetVendorID: splash.id,
                backupTargetModel: "GLM-5.3-Flash", backupTargetVendorID: relay.id),
        ]
        loadMuse(into: config)
        let router = RequestRouter(snapshot: RoutingSnapshot(from: config, for: client))
        let resolved = try await router.resolve(
            bodyBytes: ByteBuffer(string: #"{"model":"local","max_tokens":8}"#), originalAPIKey: "probe")
        guard case .routed(let target) = resolved.result else {
            Issue.record("not routed: \(resolved.result)")
            return
        }
        #expect(target.targetModel == loaded)
        let sent = try #require(JSONSerialization.jsonObject(with: LocalTarget.wireBody(
            bodyData: Data(#"{"model":"local","max_tokens":8}"#.utf8), target: target)) as? [String: Any])
        #expect(sent["model"] as? String == loaded)
    }

    /// Spec 2026-12-26 §4.7: a class row that points at the engine is not
    /// dropped for a stale health probe while a swap runs — the request
    /// reaches the local ladder and fails there, as it does for the exact row.
    @Test func aClassRowToTheEngineStaysEligibleWhileASwapRuns() throws {
        let (config, relay, splash, client) = fixture(mappings: [])
        // The rows name the fixture's vendors, so they are set once it has
        // returned them.
        config.modelMappings = [
            ModelMapping(
                sourceModel: "auto", targetModel: AppConfig.loadedModelMarker,
                targetVendorID: splash.id, matchClass: .auto),
            ModelMapping(
                sourceModel: "auto (relay)", targetModel: "GLM-5.4",
                targetVendorID: relay.id, matchClass: .auto),
        ]
        loadMuse(into: config)
        let table = RoutingSnapshot(from: config, for: client).ruleTable
        let stale = StaleHealth(engineID: splash.id)
        let now = Date()
        // Engine down and no swap: the stale probe rules the row out, as today.
        #expect(table.firstMatch(model: "default", context: ConditionContext(now: now, health: stale))?
            .targets.first?.targetModel == "GLM-5.4")
        // During a swap the row stays: the ladder answers 502, not the relay.
        #expect(table.firstMatch(
            model: "default", context: ConditionContext(now: now, health: stale, swapInProgress: true))?
            .targets.first?.targetModel == loaded)
    }
}

/// A health seam whose engine entry was last successful at the epoch.
private final class StaleHealth: TargetHealthProviding {
    let engineID: UUID
    init(engineID: UUID) { self.engineID = engineID }
    func lastSuccess(forVendor id: UUID) -> Date? {
        id == engineID ? Date(timeIntervalSince1970: 0) : nil
    }
}
