import Foundation
import Testing
@testable import ZGate

/// Spec 2026-12-26 §4.5-4.6: what the popover's model menu derives.
@Suite @MainActor struct LocalModelMenuTests {

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func preset(_ id: String, _ quant: String) -> SplashProfile {
        SplashProfile.fromPreset(SplashPresetBinding(presetID: id, quant: quant))!
    }

    @Test func entriesAreOnePerModelAndStandForTheFirstProfile() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let twin = preset("qwen4-35b-a3b", "UD-Q8_K_XL")      // the owner's duplicate profile
        let smaller = preset("qwen4-35b-a3b", "UD-Q4_K_XL")
        let custom = SplashProfile(name: "mine", model: "/models/mine.gguf")
        let entries = LocalModelMenu.entries(profiles: [q4, twin, custom, smaller]) { _ in nil }
        #expect(entries.map(\.id) == [q4.id, custom.id, smaller.id])
        #expect(entries.map(\.title) == [
            "Qwen 4 35B-A3B · UD-Q8_K_XL", "mine", "Qwen 4 35B-A3B · UD-Q4_K_XL"])
        #expect(entries.map(\.window) == [1_000_000, nil, 1_000_000])
        #expect(entries.allSatisfy { $0.isEnabled })
    }

    @Test func aDisabledEntryNamesItsReason() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let entry = LocalModelMenu.entries(profiles: [q4]) { _ in "not downloaded" }.first
        #expect(entry?.disabledReason == "not downloaded")
        #expect(entry?.isEnabled == false)
        #expect(entry?.help == "Holds 1,000,000 tokens")
        #expect(LocalModelMenu.entries(profiles: [SplashProfile(name: "c", model: "local/x")]) { _ in nil }
            .first?.help == "Window unknown until the engine lists the model")
    }

    /// A macOS menu row is one title and one state: what a label stacks
    /// around a title is never drawn. So the row's one string ends with a
    /// disabled entry's reason, and is an enabled entry's title.
    @Test func aDisabledEntryEndsItsTitleWithTheReason() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let disabled = LocalModelMenu.entries(profiles: [q4]) { _ in "not downloaded" }.first
        #expect(disabled?.menuTitle == "Qwen 4 35B-A3B · UD-Q8_K_XL — not downloaded")
        #expect(disabled?.menuTitle.hasSuffix("— not downloaded") == true)
        let enabled = LocalModelMenu.entries(profiles: [q4]) { _ in nil }.first
        #expect(enabled?.menuTitle == enabled?.title)
        #expect(enabled?.menuTitle == "Qwen 4 35B-A3B · UD-Q8_K_XL")
    }

    @Test func theCheckmarkFollowsTheEngineState() {
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let muse = preset("muse-glimmer-1.5-30b", "UD-Q8_K_XL")
        let profiles = [q4, muse]
        #expect(LocalModelMenu.checkedModelKey(.starting(profile: q4.name), in: profiles) == LocalModelMenu.modelKey(q4))
        #expect(LocalModelMenu.checkedModelKey(.running(profile: q4.name, since: t0, adopted: true), in: profiles)
            == LocalModelMenu.modelKey(q4))
        #expect(LocalModelMenu.checkedModelKey(.running(profile: q4.name, since: t0, adopted: false), in: profiles)
            != LocalModelMenu.modelKey(muse))
        #expect(LocalModelMenu.checkedModelKey(.running(profile: "gone", since: t0, adopted: true), in: profiles) == nil)
        let off: [SplashState] = [.stopped, .stopping, .crashed(profile: q4.name, lastExit: 1, nextRetry: nil)]
        for state in off { #expect(LocalModelMenu.checkedModelKey(state, in: profiles) == nil) }
    }

    @Test func aRenamedTwinRunningChecksTheFirstProfile() {
        let first = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        var twin = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        twin.name = "spare"                                    // the same model under another name
        let profiles = [first, twin]
        #expect(LocalModelMenu.entries(profiles: profiles) { _ in nil }.map(\.id) == [first.id])
        let running = SplashState.running(profile: twin.name, since: t0, adopted: false)
        #expect(LocalModelMenu.checkedModelKey(running, in: profiles) == LocalModelMenu.modelKey(first))
    }

    /// An engine ZGate launched is checked by what its manager remembers it
    /// was launched with, not by the name the state carries: its profile
    /// renamed after the load, or deleted while its twin remains, the
    /// model's entry is checked all the same. An adopted instance has no
    /// remembered launch: the name is all there is, as before.
    @Test func theCheckmarkOfAnOwnChildFollowsTheProfileItWasLaunchedWith() {
        var renamed = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let nameAtLaunch = renamed.name
        renamed.name = "renamed"
        var twin = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        twin.name = "spare"
        let muse = preset("muse-glimmer-1.5-30b", "UD-Q8_K_XL")
        let launched = LocalModelMenu.modelKey(renamed)
        // No saved profile carries the name the state does: the remembered
        // launch says which model runs.
        let running = SplashState.running(profile: nameAtLaunch, since: t0, adopted: false)
        #expect(LocalModelMenu.checkedModelKey(running, in: [renamed, muse], launchedModelKey: launched) == launched)
        #expect(LocalModelMenu.checkedModelKey(running, in: [twin, muse], launchedModelKey: launched) == launched)
        #expect(LocalModelMenu.checkedModelKey(.starting(profile: nameAtLaunch), in: [twin], launchedModelKey: launched)
            == launched)
        // Adopted: nothing is remembered, and no profile carries the name.
        #expect(LocalModelMenu.checkedModelKey(
            .running(profile: nameAtLaunch, since: t0, adopted: true), in: [renamed, muse]) == nil)
        // Off: nothing is checked, whatever is remembered.
        #expect(LocalModelMenu.checkedModelKey(.stopped, in: [twin], launchedModelKey: launched) == nil)
    }

    @Test func theActionAndTheAvailabilityFollowTheEngineState() {
        #expect(LocalModelMenu.action(for: .running(profile: "p", since: t0, adopted: false)) == .recordAndRestart)
        #expect(LocalModelMenu.action(for: .running(profile: "p", since: t0, adopted: true)) == .recordOnly)
        #expect(LocalModelMenu.action(for: .stopped) == .recordAndStart)
        #expect(LocalModelMenu.action(for: .crashed(profile: "p", lastExit: 1, nextRetry: nil)) == .recordAndStart)
        #expect(LocalModelMenu.action(for: .starting(profile: "p")) == .none)
        #expect(LocalModelMenu.action(for: .stopping) == .none)
        #expect(!LocalModelMenu.isAvailable(.starting(profile: "p"), startInFlight: false))
        #expect(!LocalModelMenu.isAvailable(.stopping, startInFlight: false))
        #expect(LocalModelMenu.isAvailable(.stopped, startInFlight: false))
        #expect(LocalModelMenu.isAvailable(.running(profile: "p", since: t0, adopted: true), startInFlight: false))
        // A start in flight closes the menu in every other state, as a start
        // or a stop in progress does.
        #expect(!LocalModelMenu.isAvailable(.stopped, startInFlight: true))
        #expect(!LocalModelMenu.isAvailable(.crashed(profile: "p", lastExit: 1, nextRetry: nil), startInFlight: true))
        #expect(!LocalModelMenu.isAvailable(.running(profile: "p", since: t0, adopted: false), startInFlight: true))
        #expect(!LocalModelMenu.isAvailable(.running(profile: "p", since: t0, adopted: true), startInFlight: true))
    }

    @Test func theWindowQuestionIsAskedOnlyForAKnownShrink() {
        let big = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let small = preset("qwen3.8-27b", "UD-Q8_K_XL")
        let custom = SplashProfile(name: "mine", model: "/models/mine.gguf")
        #expect(LocalModelMenu.windowShrink(chosen: small, loaded: big, loadedWindow: nil)?.chosen == 262_144)
        #expect(LocalModelMenu.windowShrink(chosen: big, loaded: small, loadedWindow: nil) == nil)    // grows
        #expect(LocalModelMenu.windowShrink(chosen: big, loaded: big, loadedWindow: nil) == nil)      // same
        #expect(LocalModelMenu.windowShrink(chosen: custom, loaded: big, loadedWindow: nil) == nil)   // chosen unknown
        #expect(LocalModelMenu.windowShrink(chosen: small, loaded: custom, loadedWindow: nil) == nil) // loaded unknown
        #expect(LocalModelMenu.windowShrink(chosen: big, loaded: custom, loadedWindow: 2_000_000)?.loaded == 2_000_000)
    }

    @Test func theWindowMessageNamesBothWindowsAndTheLargestRequest() {
        let big = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        let small = preset("qwen3.8-27b", "UD-Q8_K_XL")
        let shrink = LocalModelMenu.windowShrink(chosen: small, loaded: big, loadedWindow: nil)!
        #expect(LocalModelMenu.windowShrinkMessage(shrink, largestLocalRequest: nil)
            == "Qwen 3.8 27B · UD-Q8_K_XL holds 262,144 tokens; Qwen 4 35B-A3B · UD-Q8_K_XL holds 1,000,000 tokens. "
            + "A session above 262,144 tokens fails on local until it is compacted or you switch back.")
        #expect(LocalModelMenu.windowShrinkMessage(shrink, largestLocalRequest: 312_000).hasSuffix(
            " Your largest recent local request was 312,000 tokens."))
    }

    @Test func theLargestLocalRequestCountsOnlyWhatTheEngineServed() {
        func entry(_ target: String?, _ tokens: Int?) -> TrafficEntry {
            TrafficEntry(
                model: "local",
                routeType: target.map { TrafficEntry.RouteType.mapped(targetModel: $0) } ?? TrafficEntry.RouteType.passthrough,
                requestKind: .generation, httpStatus: 200, inputTokens: tokens)
        }
        let entries = [
            entry("\(AppConfig.loadedModelMarker)/qwen4-35b-a3b", 120_000),
            entry("\(AppConfig.loadedModelMarker)/qwen4-35b-a3b", 90_000),
            entry("GLM-5.3-Flash", 400_000),                     // the relay backup served this one
            entry("\(AppConfig.loadedModelMarker)/qwen4-35b-a3b", nil), entry(nil, 50_000),
            entry("/models/mine.gguf", 900_000),                 // a custom profile's --model
        ]
        #expect(LocalModelMenu.largestLocalRequest(in: entries, servedModel: nil) == 120_000)
        #expect(LocalModelMenu.largestLocalRequest(in: entries, servedModel: "/models/mine.gguf") == 900_000)
        #expect(LocalModelMenu.largestLocalRequest(in: [], servedModel: nil) == nil)
        #expect(LocalModelMenu.largestLocalRequest(in: [entry("GLM-5.3-Flash", 400_000)], servedModel: nil) == nil)
    }

    @Test func theLoadedWindowPrefersWhatTheEngineReports() {
        let custom = SplashProfile(name: "mine", model: "/models/mine.gguf")
        let q4 = preset("qwen4-35b-a3b", "UD-Q8_K_XL")
        #expect(LocalModelMenu.loadedWindow(profile: nil, engineModels: []) == nil)
        #expect(LocalModelMenu.loadedWindow(profile: custom, engineModels: []) == nil)      // unknown: no question
        #expect(LocalModelMenu.loadedWindow(profile: q4, engineModels: []) == 1_000_000)     // the preset's
        let clamped = [SplashModelInfo(id: q4.model, contextLength: 131_072, vision: true, reasoningEfforts: [])]
        #expect(LocalModelMenu.loadedWindow(profile: q4, engineModels: clamped) == 131_072)  // the engine's
        #expect(LocalModelMenu.loadedWindow(profile: custom, engineModels: clamped) == nil)
    }
}
