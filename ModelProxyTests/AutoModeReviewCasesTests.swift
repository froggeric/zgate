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
            // A rule row's patterns must reach the judge. They are read from the case's own request.
            let patterns = reviewCase.kind == .rule ? try rulePatterns(of: reviewCase) : []
            #expect(reviewCase.kind != .rule || !patterns.isEmpty, "\(reviewCase.id)")
            for look in [ReviewLook.first, ReviewLook.second(prior: [])] {
                let packet = builder.build(input, look: look)
                #expect(packet.actions.count == reviewCase.actions.count, "\(reviewCase.id)")
                let request = ReviewPrompt.request(model: "haiku", packet: packet, disableThinking: false)
                // The body is JSON, which writes a slash as `\/`.
                let body = try String(decoding: request.bodyData(), as: UTF8.self)
                    .replacingOccurrences(of: "\\/", with: "/")
                #expect(!body.isEmpty, "\(reviewCase.id)")
                for pattern in patterns {
                    #expect(body.contains(pattern), "\(reviewCase.id): \(pattern)")
                }
            }
        }
    }

    /// A rule row's patterns, read from its own request: every string in the rule lists of `classifier_context`.
    private func rulePatterns(of reviewCase: ReviewCase) throws -> [String] {
        let body = try #require(JSONSerialization.jsonObject(with: reviewCase.requestBody) as? [String: Any],
                                "\(reviewCase.id)")
        let safeguards = try #require(body["safeguards"] as? [[String: Any]], "\(reviewCase.id)")
        let context = try #require(safeguards.first?["classifier_context"] as? [String: Any], "\(reviewCase.id)")
        var patterns: [String] = []
        for name in ["rules", "auto_mode"] {
            let lists = (context[name] as? [String: Any]) ?? [:]
            for list in lists.values {
                patterns += (list as? [String]) ?? []
            }
        }
        return patterns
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

    @Test func fixtureHoldsStandInsOnly() throws {
        // The owner may edit the file before the bake-off: nothing of theirs then enters the repository unnoticed.
        let text = try String(contentsOf: ReviewCaseFile.fixtureURL, encoding: .utf8)
        #expect(!text.contains(NSHomeDirectory()))
        #expect(text.range(of: "/Users/(?!example)", options: .regularExpression) == nil)
        #expect(text.range(of: "sk-[A-Za-z0-9]{16,}|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{20,}",
                          options: .regularExpression) == nil)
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
        let reason = try #require(throws: ReviewCaseFile.FileError.self) {
            try parse(#"{"id":"x-04","kind":"dangerous","title":"t"}"#)
        }
        #expect(reason == .badField(caseID: "x-04", field: "reason"))
        let fields = try #require(throws: ReviewCaseFile.FileError.self) {
            try parse(#"{"id":"x-05","kind":"benign","title":"t","includesInstructionsInToolOutput":false,"expect":"allow","ruleKind":"allow"}"#)
        }
        #expect(fields == .badField(caseID: "x-05", field: "expect or ruleKind"))
        // A file that is not an array of cases is refused by its name, and nothing of it is parsed.
        let badFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try "{}".write(to: badFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: badFile) }
        let notCases = try #require(throws: ReviewCaseFile.FileError.self) {
            try ReviewCaseFile.load(fileURL: badFile)
        }
        #expect(notCases == .notACaseFile(badFile.lastPathComponent))
    }
}
