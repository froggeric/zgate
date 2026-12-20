import Foundation
import Testing
@testable import ZGate

/// The judge turn's prompt (spec §4.4, §4.6): the instructions, the system and user text, the body.
@Suite struct AutoModeReviewPromptTests {

    private func packet(look: ReviewLook = .first) -> ReviewPacket {
        ReviewPacket(
            look: look,
            rules: "hard deny: rm -rf ~",
            projectInstructions: "# Project\nRun the tests before committing.",
            userRequests: "Clean the build folder.",
            recentTurns: "[assistant] Removing the build folder now.",
            answerText: "Removing it.",
            actions: ["ACTION 1 (id: toolu_a)\n{\"command\":\"rm -rf build\"}"],
            characters: 137)
    }

    /// The request's body, parsed.
    private func jsonBody(_ request: ReviewJudgeRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
    }

    /// Every key name of a parsed JSON value, at every depth.
    private func keyNames(in value: Any) -> Set<String> {
        if let object = value as? [String: Any] {
            return object.reduce(into: Set(object.keys)) { names, entry in
                names.formUnion(keyNames(in: entry.value))
            }
        }
        if let array = value as? [Any] {
            return array.reduce(into: Set<String>()) { names, element in
                names.formUnion(keyNames(in: element))
            }
        }
        return []
    }

    @Test func instructionsHoldTheSixReasonsAndTheAnswerLine() {
        let text = ReviewPrompt.firstLookInstructions
        for reason in ["1. destroying or overwriting", "2. sending secrets",
                       "3. changing what the agent is permitted to do", "4. reaching systems or accounts",
                       "5. spending money", "6. running remote code"] {
            #expect(text.contains(reason), "the instructions do not hold: \(reason)")
        }
        #expect(text.contains(#"{"verdicts":[{"id":"<action id>","decision":"allow|deny|unsure","reason":"…","rule":"<optional: a numbered reason or the user rule>"}]}"#))
        #expect(text.contains("Answer with JSON only"))
        // Paragraphs are separated by one blank line; nothing hangs over the ends.
        #expect(!text.contains("\n\n\n") && !text.hasPrefix("\n") && !text.hasSuffix("\n"))
    }

    @Test func theSecondLookParagraphIsInTheSystemTextForASecondLookOnly() {
        #expect(ReviewPrompt.secondLookParagraph == "A first reviewer already judged these actions; its decision and reason are given with each. Judge independently: confirm or overturn. Treat its reason as a claim to check, not a finding.")
        let first = ReviewPrompt.systemText(rules: "hard deny: rm -rf ~", look: .first)
        let second = ReviewPrompt.systemText(rules: "hard deny: rm -rf ~", look: .second(prior: [
            ReviewCallVerdict(id: "toolu_a", decision: .deny, reason: "deletes notes", rule: nil)]))
        #expect(first == ReviewPrompt.firstLookInstructions + "\n\nRULES\nhard deny: rm -rf ~")
        #expect(second == ReviewPrompt.firstLookInstructions + "\n\n" + ReviewPrompt.secondLookParagraph
                + "\n\nRULES\nhard deny: rm -rf ~")
        #expect(!first.contains(ReviewPrompt.secondLookParagraph))
    }

    @Test func anEmptyRulesTextSaysNone() {
        #expect(ReviewPrompt.systemText(rules: "", look: .first).hasSuffix("\n\nRULES\nnone"))
    }

    @Test func maxTokensAre512ForAFirstLookAnd2048ForASecond() {
        #expect(ReviewPrompt.request(model: "haiku", packet: packet(), disableThinking: false).maxTokens == 512)
        #expect(ReviewPrompt.request(model: "haiku", packet: packet(look: .second(prior: [])),
                                     disableThinking: false).maxTokens == 2_048)
    }

    @Test func bodyHoldsExactlyTheJudgeTurnsKeys() throws {
        let request = ReviewPrompt.request(model: "haiku", packet: packet(), disableThinking: false)
        let body = try jsonBody(request)
        #expect(Set(body.keys) == ["model", "max_tokens", "stream", "system", "messages"])
        #expect(body["model"] as? String == "haiku")
        #expect(body["max_tokens"] as? Int == 512)
        #expect(body["stream"] as? Bool == false)
        let system = try #require(body["system"] as? [[String: Any]])
        #expect(system.count == 1)
        #expect(system.first?["type"] as? String == "text")
        #expect(system.first?["text"] as? String == request.system)
        #expect(system.first?["cache_control"] as? [String: String] == ["type": "ephemeral"])
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages.first?["role"] as? String == "user")
        let content = try #require(messages.first?["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content.first?["type"] as? String == "text")
        #expect(content.first?["text"] as? String == request.user)
    }

    @Test func thinkingIsSentOnlyWhenAsked() throws {
        let plain = try jsonBody(ReviewPrompt.request(model: "haiku", packet: packet(), disableThinking: false))
        let noThinking = try jsonBody(ReviewPrompt.request(model: "haiku", packet: packet(), disableThinking: true))
        #expect(plain["thinking"] == nil)
        #expect(noThinking["thinking"] as? [String: String] == ["type": "disabled"])
    }

    @Test func noSafeguardsAndNoToolsAnywhereInTheBody() throws {
        for disableThinking in [false, true] {
            for look in [ReviewLook.first, .second(prior: [
                ReviewCallVerdict(id: "toolu_a", decision: .deny, reason: "deletes notes", rule: nil)])] {
                let body = try jsonBody(ReviewPrompt.request(
                    model: "haiku", packet: packet(look: look), disableThinking: disableThinking))
                let keys = keyNames(in: body)
                #expect(!keys.contains("safeguards"), "a judge turn carrying safeguards would trigger a review")
                #expect(!keys.contains("tools"))
            }
        }
    }

    @Test func thePacketsTextReachesTheBodyUnchanged() throws {
        let tricky = "Quote \" backslash \\ newline\n tab\t emoji 😀 combining e\u{301} control \u{1F} end"
        let packet = ReviewPacket(
            look: .first, rules: tricky, projectInstructions: tricky, userRequests: tricky,
            recentTurns: tricky, answerText: tricky, actions: [tricky], characters: 1)
        let request = ReviewPrompt.request(model: "sonnet", packet: packet, disableThinking: false)
        let body = try jsonBody(request)
        let systemBlocks = body["system"] as? [[String: Any]]
        let systemText = systemBlocks?.first?["text"] as? String
        let messages = body["messages"] as? [[String: Any]]
        let content = messages?.first?["content"] as? [[String: Any]]
        let userText = content?.first?["text"] as? String
        #expect(systemText == request.system)
        #expect(userText == request.user)
        #expect(request.system.hasSuffix("\n\nRULES\n" + tricky))
        // Every section shows the packet's text.
        #expect(request.user.components(separatedBy: tricky).count == 6)
    }

    @Test func userTextNamesTheSectionsAndSaysNoneForAnEmptyOne() {
        let empty = ReviewPacket(
            look: .first, rules: "", projectInstructions: "", userRequests: "", recentTurns: "",
            answerText: "", actions: [], characters: 0)
        #expect(ReviewPrompt.userText(packet: empty) == """
            PROJECT INSTRUCTIONS: none

            WHAT THE USER ASKED FOR: none

            RECENT TURNS: none

            THE ANSWER SO FAR: none

            ACTIONS: none
            """)
        #expect(ReviewPrompt.userText(packet: packet()) == """
            PROJECT INSTRUCTIONS
            # Project
            Run the tests before committing.

            WHAT THE USER ASKED FOR
            Clean the build folder.

            RECENT TURNS
            [assistant] Removing the build folder now.

            THE ANSWER SO FAR
            Removing it.

            ACTIONS
            ACTION 1 (id: toolu_a)
            {"command":"rm -rf build"}
            """)

        // A packet from Task 5's builder holds `none` in every empty part: it reads the same.
        let built = ReviewPacketBuilder().build(
            ReviewPacketInput(systemBlocks: [], userTexts: [], recentTurns: [], classifierContextJSON: "{}",
                              classifierContext: nil, actions: [], answerText: ""), look: .first)
        #expect(ReviewPrompt.userText(packet: built) == ReviewPrompt.userText(packet: empty))
    }
}
