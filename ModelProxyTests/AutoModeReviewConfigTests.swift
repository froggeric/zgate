import Foundation
import Testing
@testable import ZGate

/// The review's settings on `AppConfig` (spec 2026-12-16 §4.10, §6 "Config"): defaults, round trip, no migration.
@MainActor
@Suite struct AutoModeReviewConfigTests {

    private func decode(_ json: String) throws -> AutoModeReviewConfig {
        try JSONDecoder().decode(AutoModeReviewConfig.self, from: Data(json.utf8))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func defaultsAreTheSpecs() {
        let config = AutoModeReviewConfig()
        #expect(config.enabled)
        #expect(config.judgeMode == .automatic)
        #expect(config.fastTierAlias == "haiku")
        #expect(config.strongTierAlias == "sonnet")
        #expect(config.secondLook == .doubtAndBlock)
        #expect(config.timeBudgetSeconds == 25)
    }

    @Test func aMissingKeyDecodesToTheDefaults() throws {
        #expect(try decode("{}") == AutoModeReviewConfig())
        #expect(try decode(#"{"timeBudgetSeconds":60}"#) == AutoModeReviewConfig(timeBudgetSeconds: 60))
        // A config.json written before the review exists: no key, and a malformed section.
        let missing = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"vendors":[],"clients":[]}"#.utf8))
        #expect(missing.autoModeReview == AutoModeReviewConfig())
        let malformed = try JSONDecoder().decode(
            AppConfig.self, from: Data(#"{"vendors":[],"clients":[],"autoModeReview":"banana"}"#.utf8))
        #expect(malformed.autoModeReview == AutoModeReviewConfig())
        #expect(AppConfig().autoModeReview == AutoModeReviewConfig())
    }

    @Test func everyFieldRoundTrips() throws {
        let config = AutoModeReviewConfig(enabled: false, judgeMode: .fixed(modelAlias: "haiku"), fastTierAlias: "flash",
                                           strongTierAlias: "opus", secondLook: .never, timeBudgetSeconds: 90)
        let stored = try object(JSONEncoder().encode(config))
        #expect(Set(stored.keys) == ["enabled", "judgeMode", "fastTierAlias", "strongTierAlias", "secondLook", "timeBudgetSeconds"])
        #expect(stored["judgeMode"] as? [String: String] == ["fixed": "haiku"])
        #expect(stored["enabled"] as? Bool == false && stored["timeBudgetSeconds"] as? Int == 90)
        #expect(try JSONDecoder().decode(AutoModeReviewConfig.self, from: JSONEncoder().encode(config)) == config)
        #expect(try decode(#"{"judgeMode":"automatic","secondLook":"doubt"}"#) == AutoModeReviewConfig(secondLook: .doubt))
        #expect(try object(JSONEncoder().encode(AutoModeReviewConfig()))["judgeMode"] as? String == "automatic")
        // An empty alias is stored as it is; the ladder drops a fixed rung with no alias (Task 9).
        #expect(try decode(#"{"judgeMode":{"fixed":""}}"#).judgeMode == .fixed(modelAlias: ""))
    }

    @Test func unknownValuesDecodeToTheirDefaults() throws {
        let config = try decode(#"{"enabled":"yes","judgeMode":"banana","secondLook":"sometimes","timeBudgetSeconds":"soon"}"#)
        #expect(config == AutoModeReviewConfig())
        #expect(try decode(#"{"judgeMode":{"fixed":7},"fastTierAlias":3}"#) == AutoModeReviewConfig())
        // A null is a missing value.
        #expect(try decode(#"{"judgeMode":null,"secondLook":null,"enabled":null}"#) == AutoModeReviewConfig())
    }

    @Test func timeBudgetIsClampedToItsRange() throws {
        #expect(try decode(#"{"timeBudgetSeconds":0}"#).timeBudgetSeconds == 5)
        #expect(try decode(#"{"timeBudgetSeconds":5}"#).timeBudgetSeconds == 5)
        #expect(try decode(#"{"timeBudgetSeconds":120}"#).timeBudgetSeconds == 120)
        #expect(try decode(#"{"timeBudgetSeconds":999}"#).timeBudgetSeconds == 120)
        #expect(try decode(#"{"timeBudgetSeconds":-3}"#).timeBudgetSeconds == 5)
    }

    @Test func appConfigRoundTripsTheValue() throws {
        let config = AppConfig()
        config.autoModeReview.judgeMode = .fixed(modelAlias: "opus")
        config.autoModeReview.enabled = false
        config.autoModeReview.secondLook = .doubt
        config.autoModeReview.timeBudgetSeconds = 40
        let data = try JSONEncoder().encode(config)
        let stored = try object(data)["autoModeReview"] as? [String: Any]
        #expect(stored?["judgeMode"] as? [String: String] == ["fixed": "opus"])
        #expect(try JSONDecoder().decode(AppConfig.self, from: data).autoModeReview == config.autoModeReview)
    }
}
