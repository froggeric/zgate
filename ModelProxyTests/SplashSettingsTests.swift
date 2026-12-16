import Foundation
import Testing
@testable import ZGate

@Suite struct SplashSettingsTests {

    private func decode(_ json: String) throws -> AppConfig {
        try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
    }

    @Test func launchArgumentsSkipNilFields() {
        let p = SplashProfile(name: "m", model: "the-model")
        #expect(p.launchArguments() == ["serve", "--model", "the-model"])
        let full = SplashProfile(
            name: "f", model: "m", modelDir: "/gguf", draftModel: "/draft",
            mmproj: "/mmproj", extraArgs: ["--persistent-cache", "--max-cache-disk", "20G"])
        #expect(full.launchArguments() == [
            "serve", "--model", "m",
            "--model-dir", "/gguf", "--draft-model", "/draft", "--mmproj", "/mmproj",
            "--persistent-cache", "--max-cache-disk", "20G"])
    }

    @Test func seededProfileUsesRecommendedPresetWithoutHardcodedPaths() throws {
        let seeded = SplashSettings.defaultSeeded(
            physicalRAMBytes: 96 * 1_073_741_824,
            wiredLimitMB: 0,
            chip: .forkM1M2)
        #expect(seeded.keepRunning == false)
        let active = try #require(seeded.activeProfile)
        #expect(active.model == "local/qwen3.8-27b")
        #expect(active.modelDir == nil)
        #expect(active.draftModel == nil)
        #expect(active.mmproj == nil)
        #expect(active.preset?.presetID == "qwen3.8-27b")
        #expect(active.preset?.quant == "UD-Q8_K_XL")
        #expect(seeded.storage?.cacheDir == nil)

        var customStorage = seeded.storage ?? SplashStorage()
        customStorage.modelsDirectory = "/Volumes/ssd/ai/llm-models"
        let argv = active.serveArguments(
            port: seeded.port,
            storage: customStorage,
            fileExists: { _ in false })
        #expect(argv == [
            "serve",
            "--model", "local/qwen3.8-27b",
            "--model-dir", "/Volumes/ssd/ai/llm-models/Qwen3.8-27B/Qwen3.8-27B-UD-Q8_K_XL.gguf",
            "--draft-model", "/Volumes/ssd/ai/llm-models/Qwen3.8-27B/DFlash2",
            "--mmproj", "/Volumes/ssd/ai/llm-models/Qwen3.8-27B/mmproj-BF16.gguf",
            "--persistent-cache",
            "--max-cache-disk", "20G",
            "--port", "8123"])
    }

    @Test func absentSplashKeyDecodesNil() throws {
        let config = try decode(#"{"vendors":[],"clients":[]}"#)
        #expect(config.splash == nil)
    }

    @Test func roundTripIsLossless() throws {
        var config = AppConfig()
        config.splash = SplashSettings.defaultSeeded(
            physicalRAMBytes: 96 * 1_073_741_824,
            wiredLimitMB: 0,
            chip: .forkM1M2)
        let data = try JSONEncoder.prettyForTest.encode(config)
        let back = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(back.splash == config.splash)
    }

    @Test func danglingActiveProfileFallsBackToFirst() {
        var s = SplashSettings.defaultSeeded(
            physicalRAMBytes: 96 * 1_073_741_824,
            wiredLimitMB: 0,
            chip: .forkM1M2)
        s.profiles.append(SplashProfile(name: "second", model: "x"))
        s.activeProfileID = UUID()  // dangling
        #expect(s.activeProfile?.model == "local/qwen3.8-27b")
    }

    @Test func decodeToleratesPartialSplashObject() throws {
        let config = try decode(#"""
        {"vendors":[],"clients":[],
         "splash":{"keepRunning":false,"profiles":[{"id":"00000000-0000-0000-0000-000000000001","name":"n","model":"m"}]}}
        """#)
        #expect(config.splash?.keepRunning == false)
        #expect(config.splash?.profiles.first?.extraArgs == [])
        #expect(config.splash?.profiles.first?.preset == nil)
        #expect(config.splash?.binaryPathOverride == nil)
    }

    @Test func bindingWithoutKVCacheKeyDecodesAsAuto() throws {
        // The owner's stored bindings carry exactly these five keys (spec 2026-12-15 §5).
        let stored = #"{"presetID":"qwen3.8-27b","quant":"UD-Q8_K_XL","visionEnabled":true,"dflash2Enabled":true,"engramMode":"auto"}"#
        #expect(try JSONDecoder().decode(SplashPresetBinding.self, from: Data(stored.utf8)).kvCache == .auto)
        // A value this build does not know (a future format) is tolerated too.
        let future = #"{"presetID":"qwen3.8-27b","quant":"UD-Q8_K_XL","kvCache":"fp8"}"#
        #expect(try JSONDecoder().decode(SplashPresetBinding.self, from: Data(future.utf8)).kvCache == .auto)
    }

    @Test @MainActor func kvChoiceRoundTripsThroughTheConfig() throws {
        let config = AppConfig()
        var profile = SplashProfile(name: "Q4", model: "local/qwen4-35b-a3b")
        profile.preset = SplashPresetBinding(
            presetID: "qwen4-35b-a3b", quant: "UD-Q8_K_XL", engramMode: .auto, kvCache: .nvfp4)
        config.splash = SplashSettings(keepRunning: false, activeProfileID: profile.id, profiles: [profile])
        let data = try JSONEncoder.prettyForTest.encode(config)
        let back = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(back.splash == config.splash)
        #expect(back.splash?.profiles.first?.preset?.kvCache == .nvfp4)
        #expect(String(decoding: data, as: UTF8.self).contains("\"kvCache\":\"nvfp4\""))
    }

    @Test func makeDefaultSeedsSplash() {
        #expect(AppConfig.makeDefault().splash?.profiles.first?.model == "local/qwen3.8-27b")
    }
}

// Test helper used above.
extension JSONEncoder {
    static var prettyForTest: JSONEncoder { JSONEncoder() }
}
