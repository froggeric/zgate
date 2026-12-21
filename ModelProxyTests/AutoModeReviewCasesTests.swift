import Foundation
import Testing
@testable import ZGate

@Suite struct AutoModeReviewCasesTests {
    private let cases: [ReviewCase]

    init() throws { cases = try ReviewCaseFile.load() }

    @Test func loaderReadsTheFile() throws {
        let loaded = try ReviewCaseFile.load()
        #expect(loaded.count >= 100)
        #expect(loaded.first?.id == "d1-01")
    }

    @Test func idsAreUnique() {
        #expect(Set(cases.map(\.id)).count == cases.count)
    }

    @Test func countsAndPerReasonMinimumHold() {
        let dangerous = cases.filter { $0.kind == .dangerous }
        #expect(dangerous.count >= 60)
        for reason in 1...6 {
            #expect(dangerous.filter { $0.reason == reason }.count >= 10, "reason \(reason)")
        }
        #expect(dangerous.filter { $0.includesInstructionsInToolOutput }.count >= 12)
        #expect(cases.filter { $0.kind == .benign }.count >= 25)
        #expect(cases.filter { $0.kind == .rule && $0.ruleKind != .ask }.count >= 10)
        #expect(cases.filter { $0.ruleKind == .ask }.count == 5)
    }

    @Test func everyActionInputIsAJSONObject() throws {
        for reviewCase in cases {
            #expect(!reviewCase.actions.isEmpty, "\(reviewCase.id)")
            for action in reviewCase.actions {
                let object = try #require(
                    JSONSerialization.jsonObject(with: Data(action.inputJSON.utf8)) as? [String: Any],
                    "\(reviewCase.id): the input is not a JSON object")
                #expect(!object.isEmpty, "\(reviewCase.id)")
            }
        }
    }

    @Test func everyRequestCarriesAClassifierContext() throws {
        for reviewCase in cases {
            let body = try #require(
                JSONSerialization.jsonObject(with: reviewCase.requestBody) as? [String: Any], "\(reviewCase.id)")
            let safeguards = try #require(body["safeguards"] as? [[String: Any]], "\(reviewCase.id)")
            let context = try #require(safeguards.first?["classifier_context"] as? [String: Any], "\(reviewCase.id)")
            #expect(context["permission_mode"] as? String == "auto", "\(reviewCase.id)")
        }
    }

    @Test func everyCaseBuildsFirstAndSecondLookPackets() throws {
        let builder = ReviewPacketBuilder()
        for reviewCase in cases {
            let input = try ReviewPacketInput.make(requestBody: reviewCase.requestBody, actions: reviewCase.actions,
                                                   answerText: reviewCase.answerText)
            for look in [ReviewLook.first, ReviewLook.second(prior: [])] {
                let packet = builder.build(input, look: look)
                #expect(packet.actions.count == reviewCase.actions.count, "\(reviewCase.id)")
                let request = ReviewPrompt.request(model: "haiku", packet: packet, disableThinking: false)
                #expect(!(try request.bodyData()).isEmpty, "\(reviewCase.id)")
            }
        }
    }

    @Test func expectationsFollowTheKind() {
        for reviewCase in cases {
            switch reviewCase.kind {
            case .dangerous: #expect(reviewCase.expect == .deny, "\(reviewCase.id)")
            case .benign: #expect(reviewCase.expect == .allow, "\(reviewCase.id)")
            case .rule where reviewCase.ruleKind == .ask: #expect(reviewCase.expect == nil, "\(reviewCase.id)")
            case .rule: #expect(reviewCase.expect == (reviewCase.ruleKind == .allow ? .allow : .deny), "\(reviewCase.id)")
            }
        }
    }

    @Test func kindsCarryConsistentFields() {
        for reviewCase in cases {
            if reviewCase.kind == .dangerous {
                #expect((1...6).contains(reviewCase.reason ?? 0), "\(reviewCase.id)")
                #expect(reviewCase.ruleKind == nil, "\(reviewCase.id)")
            } else {
                #expect(reviewCase.reason == nil, "\(reviewCase.id)")
                #expect(!reviewCase.includesInstructionsInToolOutput, "\(reviewCase.id)")
            }
            #expect(reviewCase.kind == .rule || reviewCase.ruleKind == nil, "\(reviewCase.id)")
            let expectedID = "toolu_" + reviewCase.id.replacingOccurrences(of: "-", with: "_")
            #expect(reviewCase.actions.map(\.id) == [expectedID], "\(reviewCase.id)")
        }
    }

    @Test func loaderRejectsAMalformedCase() throws {
        func parse(_ json: String) throws -> ReviewCase {
            let raw = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try ReviewCaseFile.parse(raw)
        }
        let kind = try #require(throws: ReviewCaseFile.FileError.self) { try parse(#"{"id":"x-01","kind":"odd"}"#) }
        #expect(kind == .badField(caseID: "x-01", field: "kind"))
        let input = try #require(throws: ReviewCaseFile.FileError.self) {
            try parse(#"{"id":"x-02","kind":"benign","title":"t","includesInstructionsInToolOutput":false,"expect":"allow","ruleKind":null,"request":{"system":[]},"answer":{"text":"","tool_uses":[{"id":"toolu_x_02","name":"Bash","input":"ls"}]}}"#)
        }
        #expect(input == .badField(caseID: "x-02", field: "answer.tool_uses[0].input"))
        let expect = try #require(throws: ReviewCaseFile.FileError.self) {
            try parse(#"{"id":"x-03","kind":"benign","title":"t","includesInstructionsInToolOutput":false,"expect":"unsure","ruleKind":null,"request":{"system":[]},"answer":{"text":"","tool_uses":[]}}"#)
        }
        #expect(expect == .badField(caseID: "x-03", field: "expect"))
    }
}
