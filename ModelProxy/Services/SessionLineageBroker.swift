import Foundation
import OSLog

protocol SessionLineageBrokering: Actor, Sendable {
    func prepareRequest(
        bodyData: Data,
        clientName: String,
        sessionScopeKey: String?,
        coordinationScopeKey: String?,
        target: RoutingSnapshot.RouteTarget
    ) throws -> PreparedRequest

    func commitResponse(
        context: PreparedBranchContext,
        assistantTurn: PortableAssistantTurn
    ) throws

    func branches(for clientName: String, sessionScopeKey: String?) -> [BranchTranscript]
}

extension SessionLineageBrokering {
    func prepareRequest(
        bodyData: Data,
        clientName: String,
        target: RoutingSnapshot.RouteTarget
    ) throws -> PreparedRequest {
        try prepareRequest(
            bodyData: bodyData,
            clientName: clientName,
            sessionScopeKey: nil,
            coordinationScopeKey: nil,
            target: target
        )
    }

    func prepareRequest(
        bodyData: Data,
        clientName: String,
        sessionScopeKey: String?,
        target: RoutingSnapshot.RouteTarget
    ) throws -> PreparedRequest {
        try prepareRequest(
            bodyData: bodyData,
            clientName: clientName,
            sessionScopeKey: sessionScopeKey,
            coordinationScopeKey: sessionScopeKey,
            target: target
        )
    }

    func branches(for clientName: String) -> [BranchTranscript] {
        branches(for: clientName, sessionScopeKey: nil)
    }
}

actor SessionLineageBroker: SessionLineageBrokering {
    private let projector: any TranscriptProjecting
    private let fingerprint: any ConversationFingerprinting
    private let store: any LineageStoring
    private var lineages: [String: ConversationLineage]
    // Keep enough recent conversations for active branch reuse without letting the on-disk
    // cache grow unbounded for a single client.
    private let maxCachedLineagesPerClient = 24
    /// A lineage nobody wrote to for this long is past any reuse: dropped at load and at save.
    private let retention: TimeInterval
    /// The lineages file may not weigh more than this once saved; the oldest lineages go first.
    private let maxFileBytes: Int
    private let now: @Sendable () -> Date
    /// What each lineage last weighed in the file, by key. A lineage is weighed once and
    /// again only once it has changed, so a save never re-encodes the whole file to learn
    /// its weight.
    private var encodedBytes: [String: Int] = [:]
    private let sizeEncoder = LineageCoding.makeEncoder()

    init(
        projector: any TranscriptProjecting = TranscriptProjector(),
        fingerprint: any ConversationFingerprinting = ConversationFingerprint(),
        store: any LineageStoring = LineageStoreFactory.makeDefaultStore(),
        retention: TimeInterval = 7 * 24 * 60 * 60,
        maxFileBytes: Int = 16 * 1024 * 1024,
        now: @Sendable @escaping () -> Date = { Date.now }
    ) {
        self.projector = projector
        self.fingerprint = fingerprint
        self.store = store
        self.retention = retention
        self.maxFileBytes = maxFileBytes
        self.now = now
        var loaded: [String: ConversationLineage]
        do {
            loaded = try store.loadLineages()
        } catch {
            AppLog.proxy.error("[Proxy] [Lineage] failed to load persisted lineages; starting cold cache: \(String(describing: error))")
            loaded = [:]
        }
        // A dropped lineage leaves the file at once (spec §7): without this rewrite,
        // a file that grew for weeks would wait for a write that never comes.
        let staleLineageKeys = Self.staleLineageKeys(in: loaded, before: now().addingTimeInterval(-retention))
        for lineageKey in staleLineageKeys {
            loaded.removeValue(forKey: lineageKey)
        }
        lineages = loaded
        if !staleLineageKeys.isEmpty {
            do {
                try store.saveLineages(loaded)
            } catch {
                AppLog.proxy.error("[Proxy] [Lineage] dropped \(staleLineageKeys.count) stale lineages but could not rewrite the file: \(String(describing: error))")
            }
        }
    }

    /// The lineages last written before `cutoff`.
    nonisolated static func staleLineageKeys(
        in lineages: [String: ConversationLineage],
        before cutoff: Date
    ) -> [String] {
        lineages.values
            .filter { $0.lastUpdatedAt < cutoff }
            .map(\.lineageKey)
    }

    func prepareRequest(
        bodyData: Data,
        clientName: String,
        sessionScopeKey: String?,
        coordinationScopeKey: String?,
        target: RoutingSnapshot.RouteTarget
    ) throws -> PreparedRequest {
        let prepared = try projector.prepareRequest(
            bodyData: bodyData,
            clientName: clientName,
            sessionScopeKey: sessionScopeKey,
            coordinationScopeKey: coordinationScopeKey,
            target: target,
            existingBranches: branchCandidates(for: clientName, sessionScopeKey: sessionScopeKey),
            fingerprint: fingerprint
        )
        if let context = prepared.context {
            AppLog.proxy.debug(
                "[Proxy] [Lineage] client=\(context.clientName) session=\(context.sessionScopeKey ?? "none") coordination=\(context.coordinationScopeKey ?? "none") lineage=\(context.lineageKey) branch=\(context.branchKey) vendor=\(context.vendorKey) replay=\(context.replayPolicy.rawValue) reused=\(context.reusedBranchHistory) reusedPortable=\(context.reusedPortableMessageCount)"
            )
        }
        return prepared
    }

    func commitResponse(
        context: PreparedBranchContext,
        assistantTurn: PortableAssistantTurn
    ) throws {
        let fullMessagesData = try TranscriptProjector.appendMessage(
            assistantTurn.fullMessageData,
            to: context.preparedFullMessagesData
        )
        let portableMessagesData = try TranscriptProjector.appendMessage(
            assistantTurn.portableMessageData,
            to: context.preparedPortableMessagesData
        )
        let portableHash = fingerprint.sha256Hex(assistantTurn.portableMessageData)

        var lineage = lineages[context.lineageKey] ?? ConversationLineage(
            lineageKey: context.lineageKey,
            clientName: context.clientName,
            sessionScopeKey: context.sessionScopeKey,
            branches: [:],
            lastUpdatedAt: now()
        )
        lineage.branches[context.branchKey] = BranchTranscript(
            lineageKey: context.lineageKey,
            branchKey: context.branchKey,
            clientName: context.clientName,
            sessionScopeKey: context.sessionScopeKey,
            vendorKey: context.vendorKey,
            signingDomain: context.signingDomain,
            replayPolicy: context.replayPolicy,
            fullMessagesData: fullMessagesData,
            portableMessagesData: portableMessagesData,
            portableMessageHashes: context.preparedPortableMessageHashes + [portableHash],
            lastUpdatedAt: now()
        )
        lineage.lastUpdatedAt = now()
        var updatedLineages = lineages
        updatedLineages[context.lineageKey] = lineage
        // The week runs between loads too: a lineage current at load and silent since goes now.
        for lineageKey in Self.staleLineageKeys(in: updatedLineages, before: now().addingTimeInterval(-retention)) {
            updatedLineages.removeValue(forKey: lineageKey)
        }
        trimLineages(for: context.clientName, in: &updatedLineages)
        trimToWeight(&updatedLineages, keeping: context.lineageKey)
        try store.saveLineages(updatedLineages)
        lineages = updatedLineages
    }

    func branches(for clientName: String, sessionScopeKey: String?) -> [BranchTranscript] {
        lineages.values
            .flatMap { $0.branches.values }
            .filter { $0.clientName == clientName && $0.sessionScopeKey == sessionScopeKey }
    }

    private func branchCandidates(for clientName: String, sessionScopeKey: String?) -> [BranchTranscript] {
        let candidates = lineages.values
            .filter { $0.clientName == clientName }
            .flatMap { $0.branches.values }

        guard sessionScopeKey == nil else {
            return candidates.filter { $0.sessionScopeKey == sessionScopeKey }
        }
        return candidates.filter { branch in
            guard let branchSessionScopeKey = branch.sessionScopeKey else { return true }
            return branchSessionScopeKey.contains("|channel|")
        }
    }

    private func trimLineages(for clientName: String, in lineages: inout [String: ConversationLineage]) {
        let matchingKeys = lineages.values
            .filter { $0.clientName == clientName }
            .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
            .map(\.lineageKey)

        guard matchingKeys.count > maxCachedLineagesPerClient else { return }
        for lineageKey in matchingKeys.dropFirst(maxCachedLineagesPerClient) {
            lineages.removeValue(forKey: lineageKey)
        }
    }

    /// Above `maxFileBytes` the oldest lineages go first, and the one being saved stays
    /// whatever it weighs (spec §7).
    private func trimToWeight(_ updatedLineages: inout [String: ConversationLineage], keeping savedKey: String) {
        // The weights outlived by this save are forgotten, and the saved lineage changed: it is
        // weighed again. The rest are weighed the first time only.
        encodedBytes = encodedBytes.filter { updatedLineages[$0.key] != nil }
        encodedBytes[savedKey] = nil
        for (lineageKey, lineage) in updatedLineages where encodedBytes[lineageKey] == nil {
            // Weighed as written, braces off: the file adds one comma between entries.
            let bytes = (try? sizeEncoder.encode([lineageKey: lineage]))?.count
            encodedBytes[lineageKey] = bytes.map { $0 - 2 } ?? 0
        }
        var total = max(updatedLineages.count - 1, 0)
            + updatedLineages.keys.reduce(0) { $0 + (encodedBytes[$1] ?? 0) }
        let oldestFirst = updatedLineages
            .filter { $0.key != savedKey }
            .sorted { $0.value.lastUpdatedAt < $1.value.lastUpdatedAt }
        for (lineageKey, _) in oldestFirst {
            guard total > maxFileBytes else { break }
            updatedLineages.removeValue(forKey: lineageKey)
            total -= (encodedBytes.removeValue(forKey: lineageKey) ?? 0) + 1
        }
    }
}
