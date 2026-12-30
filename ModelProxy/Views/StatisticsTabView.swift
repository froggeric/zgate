import SwiftUI

struct StatisticsTabView: View {
    @Environment(TokenStatsStore.self) private var tokenStatsStore
    @Environment(ConfigStore.self) private var configStore

    /// The days the tab sums. Today's figure stays live; the others add the day files.
    @State private var period: StatisticsPeriod = .today

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow

            Divider()

            let rows = tokenStatsStore.tableRows(for: period)
            if rows.isEmpty {
                emptyState
            } else {
                statsTable(rows: rows)
                savingsSummary
            }
        }
        .padding()
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack {
            Text("Statistics")
                .font(.headline)
            Spacer()
            Picker("Period", selection: $period) {
                ForEach(StatisticsPeriod.allCases) { period in
                    Text(period.title).tag(period)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Text("\(period.title): \(tokenStatsStore.totalTokens(for: period).compactTokenString) tokens")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "chart.bar")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("No token usage recorded \(period == .today ? "today" : period.description)")
                .font(.body)
                .foregroundStyle(.secondary)
            Text("Token counts appear after the first proxied request.")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    // MARK: - Stats Table

    @ViewBuilder
    private func statsTable(
        rows: [ModelStatsRow]
    ) -> some View {
        let activeMappingRows = self.activeMappings
        let overrides = configStore.config.modelPricingOverrides

        ScrollView {
            VStack(spacing: 0) {
                // Column headers
                HStack {
                    Text("Model")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Fresh input (uncached) — the cache column carries the
                    // re-read context share; both bill as input (DP-003).
                    Text("In new")
                        .frame(width: 56, alignment: .trailing)
                    Text("Cache")
                        .frame(width: 56, alignment: .trailing)
                    Text("Out")
                        .frame(width: 56, alignment: .trailing)
                    Text("Total")
                        .frame(width: 60, alignment: .trailing)
                    Text("Cost")
                        .frame(width: 60, alignment: .trailing)
                    speedHeader("TTFT", width: 56, help: "Mean time from the request to the first generated content: the first text, thinking or tool-call argument.")
                    speedHeader("Prefill", width: 64, help: "Tokens per second that the engine had to process before its first token. The local engine's own measure; other providers send none.")
                    speedHeader("Decode", width: 64, help: "Output tokens per second from the first generated content to the end of the request.")
                    speedHeader("Gen", width: 56, help: "Output tokens per second over the whole request, waiting included.")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)

                Divider()

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    // By model, not by entry: a model served through two entries keeps one label.
                    let candidateMappings = activeMappingRows.filter {
                        $0.targetModel == row.model
                    }
                    let sourceModel = candidateMappings.count == 1 ? candidateMappings[0].sourceModel : nil
                    let price = ModelPrice.lookup(row.model, overrides: overrides)
                    let cost = price?.cost(input: row.record.inputTokens, output: row.record.outputTokens)

                    HStack {
                        // Model column: "source → target" for mapped, plain name for
                        // passthrough; the entries under it when several served the model.
                        VStack(alignment: .leading, spacing: 1) {
                            if let sourceModel {
                                HStack(spacing: 2) {
                                    Text(sourceModel)
                                        .foregroundStyle(.secondary)
                                    Text("→")
                                        .foregroundStyle(.tertiary)
                                    Text(row.model)
                                }
                            } else {
                                Text(row.model)
                            }
                            if let providers = providersText(row.vendorIDs) {
                                Text(providers)
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(row.record.freshInputTokens.compactTokenString)
                            .font(.body.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                        Text(row.record.cacheReadTokens.compactTokenString)
                            .font(.body.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                            .foregroundStyle(.secondary)
                        Text(row.record.outputTokens.compactTokenString)
                            .font(.body.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                        Text((row.record.inputTokens + row.record.outputTokens).compactTokenString)
                            .font(.body.monospacedDigit())
                            .frame(width: 60, alignment: .trailing)
                        Text(costText(cost))
                            .font(.body.monospacedDigit())
                            .frame(width: 60, alignment: .trailing)
                        Text(secondsText(row.record.timing.meanTTFT))
                            .font(.body.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                        Text(rateText(row.record.timing.prefillTokensPerSecond))
                            .font(.body.monospacedDigit())
                            .frame(width: 64, alignment: .trailing)
                        Text(rateText(row.record.timing.decodeTokensPerSecond))
                            .font(.body.monospacedDigit())
                            .frame(width: 64, alignment: .trailing)
                        Text(rateText(row.record.timing.generatedTokensPerSecond))
                            .font(.body.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 4)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.model): fresh input \(row.record.freshInputTokens), cache read \(row.record.cacheReadTokens), output \(row.record.outputTokens), total \(row.record.inputTokens + row.record.outputTokens) tokens, time to first content \(secondsSpoken(row.record.timing.meanTTFT)), decode \(rateSpoken(row.record.timing.decodeTokensPerSecond))")

                    Divider()
                }

                // The unit of the four speed columns: the cells stay bare numbers.
                Text("tok/s = tokens per second · Every speed is all tokens of the period over all seconds of the same requests.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// The names of the entries behind a row, when more than one served its model.
    private func providersText(_ vendorIDs: [UUID]) -> String? {
        guard vendorIDs.count > 1 else { return nil }
        let names = vendorIDs.compactMap { id in
            configStore.config.vendors.first { $0.id == id }?.name
        }
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    private func speedHeader(_ title: String, width: CGFloat, help: String) -> some View {
        Text(title)
            .frame(width: width, alignment: .trailing)
            .help(help)
    }

    /// `1.4s`; "—" when no request of the period showed content.
    private func secondsText(_ seconds: Double?) -> String {
        guard let seconds else { return "—" }
        return seconds < 10 ? String(format: "%.1fs", seconds) : "\(Int(seconds.rounded()))s"
    }

    /// `3,214`, tokens per second; "—" when there is nothing to divide by.
    private func rateText(_ tokensPerSecond: Double?) -> String {
        guard let tokensPerSecond else { return "—" }
        return Int(tokensPerSecond.rounded()).formatted(.number)
    }

    private func secondsSpoken(_ seconds: Double?) -> String {
        seconds.map { String(format: "%.1f seconds", $0) } ?? "none"
    }

    private func rateSpoken(_ tokensPerSecond: Double?) -> String {
        tokensPerSecond.map { "\(Int($0.rounded())) tokens per second" } ?? "none"
    }

    private func costText(_ cost: Double?) -> String {
        guard let cost else { return "—" }
        if cost < 0.01 { return cost > 0 ? "<$0.01" : "$0.00" }
        return String(format: "$%.2f", cost)
    }

    // MARK: - Savings Summary

    @ViewBuilder
    private var savingsSummary: some View {
        let savings = computeSavings()
        if savings > 0.001 {
            Divider()
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
                Text("Estimated savings \(period == .today ? "today" : period.description): $\(savings, specifier: "%.2f")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
        }
    }

    private func computeSavings() -> Double {
        let overrides = configStore.config.modelPricingOverrides
        let mappingsBySourceModel = self.activeMappingBySourceModel
        let sourceRecords = tokenStatsStore.stats(for: period).sourceModelRecords

        var totalSavings = 0.0
        for (sourceModel, record) in sourceRecords {
            guard let sourcePrice = ModelPrice.lookup(sourceModel, overrides: overrides) else { continue }
            guard let mapping = mappingsBySourceModel[sourceModel] else { continue }
            guard let targetPrice = ModelPrice.lookup(mapping.targetModel, overrides: overrides) else { continue }

            let sourceCost = sourcePrice.cost(input: record.inputTokens, output: record.outputTokens)
            let targetCost = targetPrice.cost(input: record.inputTokens, output: record.outputTokens)
            totalSavings += max(0, sourceCost - targetCost)
        }
        return totalSavings
    }

    private var activeMappings: [ModelMapping] {
        var result: [ModelMapping] = []
        var seenSources: Set<String> = []

        for mapping in configStore.config.modelMappings {
            guard mapping.isEnabled,
                  !seenSources.contains(mapping.sourceModel) else { continue }
            seenSources.insert(mapping.sourceModel)
            result.append(mapping)
        }

        return result
    }

    private var activeMappingBySourceModel: [String: ModelMapping] {
        Dictionary(uniqueKeysWithValues: activeMappings.map { ($0.sourceModel, $0) })
    }
}

#Preview {
    StatisticsTabView()
        .environment(TokenStatsStore())
        .environment(ConfigStore())
        .frame(width: 520, height: 400)
}
