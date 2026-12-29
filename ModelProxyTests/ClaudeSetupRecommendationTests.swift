import Foundation
import Testing
@testable import ZGate

/// The values the configurator recommends for Claude Code's settings file
/// (owner requirements of 2026-11-23: GLM at 1M, a local model at its own
/// window, compaction at a percentage of the window, ids that stay valid).
@MainActor
@Suite struct ClaudeSetupRecommendationTests {

    private let relay = ClaudeSetupTarget(model: "GLM-5.4", isSplash: false)
    @MainActor private let qwen = SplashModelInfo(id: "local/qwen3.8-27b-q8", contextLength: 262144,
                                       vision: true, reasoningEfforts: [])

    private func make(_ settings: ClaudeSetupSettings = ClaudeSetupSettings(),
                      targets: [String: ClaudeSetupTarget] = [:],
                      splash: [SplashModelInfo]? = nil,
                      boundPort: Int? = 8787,
                      preset: Int? = nil) -> ClaudeSetupRecommendation {
        ClaudeSetupRecommendation.make(settings: settings, boundPort: boundPort, configuredPort: 8787,
                                       target: { targets[$0] }, splashModels: splash ?? [qwen],
                                       presetContextLength: preset)
    }

    private func splashTarget(_ model: String) -> ClaudeSetupTarget {
        ClaudeSetupTarget(model: model, isSplash: true)
    }

    @Test func windowFollowsTheModelZGateRoutesTheIDTo() {
        let rec = make(ClaudeSetupSettings(localIDEnabled: true), targets: [
            "opus": relay, "haiku": splashTarget("local/qwen3.8-27b-q8"),
            "local": splashTarget("local/qwen3.8-27b-q8"),
        ])
        #expect(rec.windows["opus[1m]"] == .init(tokens: 1_000_000, source: .defaultWindow))
        #expect(rec.windows["sonnet[1m]"] == .init(tokens: 1_000_000, source: .defaultWindow))
        // Under a million the id stays bare: [1m] would pin it to 1M.
        #expect(rec.windows["haiku"] == .init(tokens: 262144, source: .splash))
        #expect(rec.windows["local"] == .init(tokens: 262144, source: .splash))
        #expect(rec.haikuID == "haiku")
    }

    @Test func theGlobalCapIsTheLocalModelsWindow() {
        // [1m] ids ignore CLAUDE_CODE_MAX_CONTEXT_TOKENS; `local` and any id typed
        // by hand take it, so it is set to the local model's window.
        let on = make(ClaudeSetupSettings(localIDEnabled: true),
                      targets: ["local": splashTarget("local/qwen3.8-27b-q8")])
        #expect(on.contextCap == 262_144)
        #expect(make().contextCap == nil, "no local id, nothing for the cap to protect")
    }

    @Test func aBareTierRaisesTheCapAboveTheLocalWindow() {
        // A tier routed under a million carries no [1m]; the cap must not cut it.
        let settings = ClaudeSetupSettings(localIDEnabled: true, defaultContextWindow: 400_000)
        let rec = make(settings, targets: ["local": splashTarget("local/qwen3.8-27b-q8")])
        #expect(rec.opusID == "opus" && rec.localIDEnabled)
        #expect(rec.contextCap == 400_000)
    }

    @Test func aWindowSetHereWinsOverTheRoute() {
        let rec = make(ClaudeSetupSettings(contextWindows: ["opus": 400_000]), targets: ["opus": relay])
        #expect(rec.windows["opus"] == .init(tokens: 400_000, source: .setHere))
        #expect(rec.opusID == "opus")
    }

    @Test func aSplashModelWithoutAKnownLengthFallsBackToTheDefault() {
        let rec = make(targets: ["haiku": splashTarget("some/other-model")])
        #expect(rec.windows["haiku[1m]"] == .init(tokens: 1_000_000, source: .defaultWindow))
        #expect(rec.haikuID == "haiku[1m]")
    }

    @Test func aSplashRoutedTierTakesTheActivePresetWindowWhenTheListLacksItsModel() {
        let rec = make(targets: ["haiku": splashTarget("some/other-model")], splash: [qwen], preset: 262_144)
        #expect(rec.windows["haiku"] == .init(tokens: 262_144, source: .preset))
    }

    @Test func localWindowFallsBackToTheActivePresetWhenSplashIsDown() {
        // Splash down: `/v1/models` lists nothing. The active preset's window
        // is the rung above the default (spec 2026-12-15 §4.6).
        let q38 = make(ClaudeSetupSettings(localIDEnabled: true),
                      targets: ["local": splashTarget("local/qwen3.8-27b")],
                      splash: [], preset: 262_144)
        #expect(q38.windows["local"] == .init(tokens: 262_144, source: .preset))
        #expect(q38.windows["local[1m]"] == nil)     // under a million the id stays bare
        #expect(q38.contextCap == 262_144)

        let q4 = make(ClaudeSetupSettings(localIDEnabled: true),
                      targets: ["local": splashTarget("local/qwen4-35b-a3b")],
                      splash: [], preset: 1_000_000)
        #expect(q4.windows["local[1m]"] == .init(tokens: 1_000_000, source: .preset))
        #expect(q4.windows["local"] == nil)
        #expect(q4.contextCap == nil)     // local[1m] ignores the cap: nothing for it to protect

        // No active preset (a custom profile): the default rung, as before.
        let custom = make(ClaudeSetupSettings(localIDEnabled: true),
                          targets: ["local": splashTarget("local/qwen3.8-27b-q8")],
                          splash: [], preset: nil)
        #expect(custom.windows["local[1m]"] == .init(tokens: 1_000_000, source: .defaultWindow))
    }

    /// Spec 2026-12-26 §4.2-4.3 and §6: the row says `local`; the route the
    /// configurator reads names the loaded model, so the window follows the
    /// model in the engine — what it reports while it lists the model, the
    /// active preset when it does not — whichever profile is active.
    @Test func theLocalContextFollowsTheLoadedModelNotTheRow() {
        let config = ConfigStore.applyMigrations(AppConfig.makeDefault())
        config.claudeSetup = ClaudeSetupSettings(localIDEnabled: true)
        #expect(ClaudeSetupLocalRule.rule(in: config)?.targetModel == AppConfig.loadedModelMarker)
        #expect(ClaudeSetupModel.Context.from(config: config, boundPorts: [:]).targets["local"]?.model
            == "local/qwen3.8-27b")

        let q4 = SplashProfile(name: "q4", model: "local/qwen4-35b-a3b",
                               preset: SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL"))
        config.splash?.profiles.append(q4)
        config.splash?.activeProfileID = q4.id
        let context = ClaudeSetupModel.Context.from(config: config, boundPorts: [:])
        #expect(context.targets["local"]?.model == "local/qwen4-35b-a3b")
        #expect(context.targets["local"]?.isSplash == true)
        #expect(context.splashPresetContextLength == 1_000_000)
        // A switch leaves the row as it is; only the route moved.
        #expect(ClaudeSetupLocalRule.rule(in: config)?.targetModel == AppConfig.loadedModelMarker)

        // The window follows that route: the engine's own length while it
        // lists the model, the active preset's when it lists nothing.
        let clamped = SplashModelInfo(id: "local/qwen4-35b-a3b", contextLength: 131_072, vision: true, reasoningEfforts: [])
        #expect(make(context.settings, targets: context.targets, splash: [clamped],
                     boundPort: context.boundPort, preset: context.splashPresetContextLength)
            .windows["local"] == .init(tokens: 131_072, source: .splash))
        #expect(make(context.settings, targets: context.targets, splash: [],
                     boundPort: context.boundPort, preset: context.splashPresetContextLength)
            .windows["local[1m]"] == .init(tokens: 1_000_000, source: .preset))
    }

    @Test func theServedWindowStillWinsOverThePreset() {
        // Splash up but its budget clamped the window to 131,072: what it
        // reports wins, so Claude Code compacts at the served window.
        let clamped = SplashModelInfo(id: "local/qwen3.8-27b", contextLength: 131_072, vision: true, reasoningEfforts: [])
        let rec = make(ClaudeSetupSettings(localIDEnabled: true),
                       targets: ["local": splashTarget("local/qwen3.8-27b")],
                       splash: [clamped], preset: 262_144)
        #expect(rec.windows["local"] == .init(tokens: 131_072, source: .splash))
    }

    @Test func contextTakesThePresetWindowFromTheActiveProfile() {
        // The rung is fed from the live config: a preset-backed active
        // profile carries its window; a custom profile, or none, carries none.
        let q38 = SplashProfile(name: "q38", model: "local/qwen3.8-27b",
                                preset: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL"))
        let custom = SplashProfile(name: "custom", model: "local/x")
        let config = AppConfig()
        func length() -> Int? {
            ClaudeSetupModel.Context.from(config: config, boundPorts: [:]).splashPresetContextLength
        }
        #expect(length() == nil)

        config.splash = SplashSettings(activeProfileID: q38.id, profiles: [q38, custom])
        #expect(length() == 262_144)

        config.splash?.activeProfileID = custom.id
        #expect(length() == nil)

        let q4 = SplashProfile(name: "q4", model: "local/qwen4-35b-a3b",
                               preset: SplashPresetBinding(presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL"))
        config.splash = SplashSettings(activeProfileID: q4.id, profiles: [q4])
        #expect(length() == 1_000_000)

        // The window in force (spec 2026-12-29 §3.1): the step saved on the
        // binding; a `--max-context` pinned in Extra args replaces it.
        let stepped = SplashProfile(name: "stepped", model: "local/qwen3.8-27b",
                                    preset: SplashPresetBinding(presetID: "qwen3.8-27b", quant: "UD-Q8_K_XL",
                                                                maxContextTokens: 200_000))
        config.splash = SplashSettings(activeProfileID: stepped.id, profiles: [stepped])
        #expect(length() == 200_000)

        config.splash?.profiles[0].extraArgs = ["--max-context", "100000"]
        #expect(length() == 100_000)
    }

    @Test func aSmallModelIsRaisedToTheSmallestWindowClaudeCodeAccepts() {
        let small = SplashModelInfo(id: "tiny", contextLength: 32768, vision: false, reasoningEfforts: [])
        let rec = make(ClaudeSetupSettings(localIDEnabled: true), targets: ["local": splashTarget("tiny")],
                       splash: [small])
        #expect(rec.windows["local"] == .init(tokens: 100_000, source: .splash))
    }

    @Test func compactionRunsAtThePercentageOfTheWindowMinusTheReplyReserve() {
        // Measured on Claude Code 2.1.323: the window less 20,000, times the percentage.
        #expect(ClaudeSetupRecommendation.Window(tokens: 1_000_000, source: .defaultWindow)
            .compactionThreshold(percent: 70) == 686_000)
        #expect(ClaudeSetupRecommendation.Window(tokens: 262_144, source: .splash)
            .compactionThreshold(percent: 70) == 169_500)
    }

    @Test func baseURLUsesTheBoundPortAndFallsBackToTheConfiguredOne() {
        #expect(make(boundPort: 8790).baseURL == "http://127.0.0.1:8790")
        #expect(make(boundPort: nil).baseURL == "http://127.0.0.1:8787")
    }

    @Test(arguments: [(0, 1), (70, 70), (150, 100)])
    func percentageStaysBetweenOneAndAHundred(_ pair: (Int, Int)) {
        #expect(make(ClaudeSetupSettings(compactPercent: pair.0)).compactPercent == pair.1)
    }

    @Test func theDefaultsCarryTheOneMSuffixAndNoLocalID() {
        // [1m] pins an id's window to 1M whatever CLAUDE_CODE_MAX_CONTEXT_TOKENS says.
        let rec = make()
        #expect(rec.opusID == "opus[1m]" && rec.sonnetID == "sonnet[1m]" && rec.haikuID == "haiku[1m]")
        #expect(rec.compactPercent == 70)
        #expect(rec.windows["local"] == nil)
        #expect(rec.windows.count == 3)
        // Saved settings and the wire id go without the suffix.
        #expect(ClaudeSetupRecommendation.settingsKey(for: "opus[1m]") == "opus")
        #expect(ClaudeSetupRecommendation.settingsKey(for: "local") == "local")
    }

    @Test(arguments: ["opus", "opus[1m]", " opus "])
    func theSuffixIsWrittenOnceAndFollowsTheWindow(_ typed: String) {
        #expect(make(ClaudeSetupSettings(opusID: typed)).opusID == "opus[1m]")
        // A smaller window must not carry [1m].
        #expect(make(ClaudeSetupSettings(opusID: typed, contextWindows: ["opus": 400_000])).opusID == "opus")
    }
}

@MainActor
@Suite struct ClaudeSetupSettingsCodableTests {

    /// Same layout as ConfigStore's writer.
    private static let pretty: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    @Test func absentKeysFallBackToTheDefaults() throws {
        let settings = try JSONDecoder().decode(ClaudeSetupSettings.self, from: Data(#"{"compactPercent": 65}"#.utf8))
        #expect(settings == ClaudeSetupSettings(compactPercent: 65))
    }

    @Test func aConfigWithoutTheSectionStaysByteStable() throws {
        let config = AppConfig(clients: [ClientConfig(clientName: "Claude Code", port: 8787, defaultUpstream: "x")])
        let plain = try Self.pretty.encode(config)
        let edited = config
        edited.claudeSetup = ClaudeSetupSettings()
        #expect(try Self.pretty.encode(edited) == plain)
        edited.claudeSetup?.compactPercent = 65
        edited.localRuleSeeded = true
        let text = String(decoding: try Self.pretty.encode(edited), as: UTF8.self)
        #expect(text.contains("\"compactPercent\" : 65"))
        #expect(text.contains("\"localRuleSeeded\" : true"))
        let back = try JSONDecoder().decode(AppConfig.self, from: Data(text.utf8))
        #expect(back.claudeSetup?.compactPercent == 65)
        #expect(back.localRuleSeeded)
    }
}
