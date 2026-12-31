import Foundation
import Testing
@testable import ZGate

/// The popover's warning about Claude Code's settings file: when it shows,
/// what it says, what the confirmation lists, and how it stays current.
@Suite @MainActor struct ClaudeSetupBannerTests {

    private static func set(_ key: String, to value: String) -> ClaudeSettingsChange {
        ClaudeSettingsChange(kind: .set, path: ["env", key], previous: nil, value: value, number: false)
    }

    private static let context = ClaudeSetupModel.Context()

    /// A store whose file is exactly what ZGate recommends: nothing to warn about.
    private func upToDateStore() throws -> (store: ClaudeSettingsFileStore, url: URL, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ClaudeSetupBannerTests-\(UUID().uuidString)").removedAtTestExit
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "settings.json")
        let store = ClaudeSettingsFileStore(fileURL: url)
        try "{}".write(to: url, atomically: true, encoding: .utf8)
        let recommendation = ClaudeSetupRecommendation.make(
            settings: Self.context.settings, boundPort: Self.context.boundPort,
            configuredPort: Self.context.configuredPort, target: { _ in nil }, splashModels: [])
        try store.apply(ClaudeSetupPlanner.changes(
            for: try JSONText(parsing: "{}").root, recommendation: recommendation),
            expecting: try store.read().fingerprint)
        return (store, url, directory)
    }

    /// Makes the file differ from the recommendation: one key, another value.
    private func replace(in inFile: URL, _ old: String, with new: String) throws {
        let text = try String(contentsOf: inFile, encoding: .utf8)
        try #require(text.contains(old))
        try text.replacingOccurrences(of: old, with: new).write(to: inFile, atomically: true, encoding: .utf8)
    }

    private func until(_ condition: @MainActor @autoclosure () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: - What shows

    @Test func theBannerNamesHowManyChangesAreRecommended() {
        let two = ClaudeSetupBanner(changes: [Self.set("A", to: "1"), Self.set("B", to: "2")], dismissed: nil)
        #expect(!two.isHidden)
        #expect(two.text == "Claude Code settings — 2 changes recommended")
        #expect(ClaudeSetupBanner(changes: [Self.set("A", to: "1")], dismissed: nil).text
            == "Claude Code settings — 1 change recommended")
    }

    @Test func nothingShowsWhenNoChangeIsRecommended() {
        #expect(ClaudeSetupBanner(changes: [], dismissed: nil).isHidden)
    }

    @Test func aDismissedSetStaysHiddenUntilAnotherChangeIsRecommended() {
        let a = Self.set("A", to: "1")
        let dismissed = ClaudeSetupBanner.signature([a])
        // The same set stays hidden; another change, or another value, shows again.
        #expect(ClaudeSetupBanner(changes: [a], dismissed: dismissed).isHidden)
        #expect(!ClaudeSetupBanner(changes: [a, Self.set("B", to: "2")], dismissed: dismissed).isHidden)
        #expect(!ClaudeSetupBanner(changes: [Self.set("A", to: "3")], dismissed: dismissed).isHidden)
    }

    @Test func theConfirmationNamesTheFileAndListsTheFirstLines() {
        let changes = (1...8).map { Self.set("KEY\($0)", to: "v\($0)") }
        let text = ClaudeSetupBanner.confirmationText(for: changes, filePath: "/tmp/settings.json")
        #expect(text.contains("/tmp/settings.json"))
        #expect(text.contains("env.KEY1: not set → v1") && text.contains("env.KEY6: not set → v6"))
        #expect(!text.contains("env.KEY7"))
        #expect(text.contains("and 2 more"))
    }

    // MARK: - Kept current

    @Test func aChangeOfTheFileOnTheDiskIsSeenWithoutThePopover() async throws {
        let (store, url, directory) = try upToDateStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ClaudeSetupModel(store: store)
        await model.refresh(context: Self.context)
        #expect(model.banner.isHidden)
        model.start(inputs: {}, context: { Self.context })
        try replace(in: url, "\"70\"", with: "\"65\"")
        try await until(!model.banner.isHidden)
        #expect(model.banner.text == "Claude Code settings — 1 change recommended")
        // Dismissed: hidden. Another change on the disk: shown again.
        model.dismissBanner()
        #expect(model.banner.isHidden)
        try replace(in: url, "\"65\"", with: "\"60\"")
        try await until(!model.banner.isHidden)
    }

    @Test func aChangeOfWhatTheRecommendationDependsOnIsSeen() async throws {
        let (store, url, directory) = try upToDateStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ClaudeSetupModel(store: store)
        await model.refresh(context: Self.context)
        let inputs = InputBox()
        model.track(inputs: { _ = inputs.value }, context: { Self.context })
        // Nothing watches the file here: only the tracked inputs.
        try replace(in: url, "\"70\"", with: "\"65\"")
        #expect(model.banner.isHidden)
        inputs.value += 1
        try await until(!model.banner.isHidden)
    }

    @Test func applyWritesTheRecommendedFileAndTheBannerGoes() async throws {
        let (store, url, directory) = try upToDateStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ClaudeSetupModel(store: store)
        try replace(in: url, "\"70\"", with: "\"65\"")
        await model.refresh(context: Self.context)
        #expect(!model.banner.isHidden)
        await model.apply()
        #expect(model.errorMessage == nil)
        #expect(model.banner.isHidden)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("\"70\""))
    }
}

@Observable private final class InputBox {
    var value = 0
}
