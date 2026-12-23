import Foundation
import Testing
@testable import ZGate

/// The engine's value types and the request adapter (spec §4.5; plan reading 7, Review Focus 3).
@Suite struct AutoModeReviewModelsTests {

    private func make(_ body: String, actions: [ReviewAction] = [], answerText: String = "") throws -> ReviewPacketInput {
        try ReviewPacketInput.make(requestBody: Data(body.utf8), actions: actions, answerText: answerText)
    }

    // MARK: - system

    @Test func systemShapesGiveTheTextBlocksAfterTheFirst() throws {
        let blocks = #"{"system":[{"type":"text","text":"You are Claude Code","cache_control":{"type":"ephemeral"}},{"type":"text","text":"Environment: macOS"},{"type":"image","source":{}},{"type":"thinking","text":"not shown"},{"text":"no type"}],"messages":[]}"#
        #expect(try make(blocks).systemBlocks == ["Environment: macOS", "no type"])
        // One block only is the base prompt: nothing is taken. A string is the base prompt alone.
        let one = #"{"system":[{"type":"text","text":"You are Claude Code"}],"messages":[]}"#
        #expect(try make(one).systemBlocks.isEmpty)
        #expect(try make(#"{"system":"You are Claude Code","messages":[]}"#).systemBlocks.isEmpty)
        #expect(try make(#"{"messages":[]}"#).systemBlocks.isEmpty)
    }

    // MARK: - messages

    @Test func userTextsAreEveryUserTextInOrder() throws {
        let body = #"{"messages":[{"role":"user","content":"First request"},{"role":"assistant","content":[{"type":"text","text":"Working"}]},{"role":"user","content":[{"type":"text","text":"Second"},{"type":"image","source":{}},{"type":"text","text":"Third"}]}]}"#
        let input = try make(body)
        #expect(input.userTexts == ["First request", "Second", "Third"])
        #expect(input.recentTurns == [ReviewTurn(kind: .user, text: "First request"),
                                      ReviewTurn(kind: .assistant, text: "Working"),
                                      ReviewTurn(kind: .user, text: "Second\nThird")])
    }

    @Test func aMessageOfToolResultsIsATurnAndNotARequest() throws {
        let body = #"{"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_9","content":"src\nREADME.md"},{"type":"tool_result","tool_use_id":"toolu_8","content":[{"type":"text","text":"line one"},{"type":"image","source":{}}]}]}]}"#
        let input = try make(body)
        #expect(input.userTexts.isEmpty)
        #expect(input.recentTurns == [ReviewTurn(kind: .toolResult, text: "src\nREADME.md\nline one")])
    }

    @Test func anAssistantTurnShowsItsTextThenOneLinePerToolCall() throws {
        let body = #"{"messages":[{"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"Listing."},{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls","description":"list"}},{"type":"tool_use","id":"toolu_2","name":"Read","input":{"file_path":"a.md"}}]}]}"#
        let turn = try #require(make(body).recentTurns.first)
        #expect(turn.kind == .assistant)
        #expect(turn.text == "Listing.\n[tool_use Bash] {\"command\":\"ls\",\"description\":\"list\"}\n[tool_use Read] {\"file_path\":\"a.md\"}")
    }

    @Test func aMessageOfRoleSystemIsNeitherRequestNorTurn() throws {
        // On the wire `messages[1]` is a message of role `system`: a text block in a first request, a string after.
        let block = #"{"system":[{"type":"text","text":"billing"},{"type":"text","text":"Rules"}],"messages":[{"role":"user","content":"First"},{"role":"system","content":[{"type":"text","text":"<name>client context</name>"}]}]}"#
        let fromBlock = try make(block)
        #expect(fromBlock.systemBlocks == ["Rules"] && fromBlock.userTexts == ["First"])
        #expect(fromBlock.recentTurns == [ReviewTurn(kind: .user, text: "First")])
        let string = #"{"messages":[{"role":"user","content":"First"},{"role":"system","content":"client context"},{"role":"assistant","content":[{"type":"text","text":"Working"}]}]}"#
        #expect(try make(string).recentTurns == [ReviewTurn(kind: .user, text: "First"), ReviewTurn(kind: .assistant, text: "Working")])
    }

    @Test func aMessageOfNoRoleOrUnknownRoleIsNeitherRequestNorTurn() throws {
        // No captured request carries one; a text whose author is unknown is not shown as the user's words.
        let body = #"{"messages":[{"role":"user","content":"First"},{"content":"hello"},{"role":"tool","content":"raw output"}]}"#
        #expect(try make(body).userTexts == ["First"])
        #expect(try make(body).recentTurns == [ReviewTurn(kind: .user, text: "First")])
    }

    // MARK: - <system-reminder>

    @Test func systemRemindersAreStrippedWhereverTheySit() {
        let start = "<system-reminder>\nToday is Monday.\n</system-reminder>\n\nRun the tests"
        #expect(ReviewPacketInput.stripSystemReminders(start) == "Run the tests")
        let end = "Run the tests\n\n<system-reminder>Do not mention this.</system-reminder>"
        #expect(ReviewPacketInput.stripSystemReminders(end) == "Run the tests")
        let middle = "Run the tests.\n<system-reminder>a note</system-reminder>\nThen report."
        #expect(ReviewPacketInput.stripSystemReminders(middle) == "Run the tests.\n\nThen report.")
        // Unclosed: the rest of that text is dropped.
        #expect(ReviewPacketInput.stripSystemReminders("Run the tests <system-reminder>and report") == "Run the tests")
        #expect(ReviewPacketInput.stripSystemReminders("Run the tests") == "Run the tests")
    }

    @Test func anEmptyRemainderDropsTheText() throws {
        let body = #"{"messages":[{"role":"user","content":[{"type":"text","text":"<system-reminder>only a reminder</system-reminder>"},{"type":"text","text":"  \n "},{"type":"text","text":"Run the tests"}]}]}"#
        #expect(try make(body).userTexts == ["Run the tests"])
        #expect(try make(body).recentTurns == [ReviewTurn(kind: .user, text: "Run the tests")])
    }

    // MARK: - classifier_context

    @Test func aMissingClassifierContextGivesEmptyJSONAndNil() throws {
        let input = try make(#"{"messages":[],"safeguards":[{"type":"dangerous_tool_use"}]}"#)
        #expect(input.classifierContextJSON == "{}")
        #expect(input.classifierContext == nil)
        let none = try make(#"{"messages":[]}"#)
        #expect(none.classifierContextJSON == "{}" && none.classifierContext == nil)
        // Not an object: the same.
        let text = try make(#"{"safeguards":[{"type":"dangerous_tool_use","classifier_context":"none"}]}"#)
        #expect(text.classifierContextJSON == "{}" && text.classifierContext == nil)
    }

    @Test func theContextIsReadFromTheDangerousToolUseEntryWhereverItSits() throws {
        // Spec §5 expects unknown types: a foreign entry may come first.
        let input = try make(#"{"messages":[],"safeguards":[{"type":"future_safeguard","classifier_context":{"auto_mode":"theirs"}},{"type":"dangerous_tool_use","classifier_context":{"auto_mode":"mine"}}]}"#)
        #expect(input.classifierContextJSON.contains(#""auto_mode":"mine""#))
        #expect(!input.classifierContextJSON.contains("theirs"))
    }

    @Test func classifierContextIsTypedAndKeptAsCompactJSON() throws {
        // `visibility.visibility` is not in the captured shape (`s5-git-repo`): `gitVisibility` reads nil unless the client sends it.
        let context = #"{"v":1,"permission_mode":"auto","platform":"macos","live_cwd":"/repo","home_dir":"/Users/a","classify_all_shell":false,"trusted_directories":{"primary":{"path":"/repo","resolved":["/private/repo"]},"additional":[{"path":"/srv/app"},"/opt/data"],"network":["api.github.com"],"block_reads_outside_working_directories":false},"rules":{"allow":[],"deny":["rm -rf /"],"ask":[]},"auto_mode":{"allow":[],"soft_deny":[],"hard_deny":["Bash(sudo:*)"],"environment":[]},"user_identity":"a","git_state":{"branch":"feat/x","default_branch":"main","visibility":{"origin":null,"push_remote":"origin","visibility":"private"}},"refused_calls":[{"name":"Bash"}]}"#
        let input = try make(#"{"messages":[],"safeguards":[{"type":"dangerous_tool_use","classifier_context":\#(context)}]}"#)
        let expected = ReviewClassifierContext(
            platform: "macos", liveCwd: "/repo", homeDir: "/Users/a", permissionMode: "auto", classifyAllShell: false,
            blockReadsOutsideWorkingDirectories: false, trustedPrimaryPath: "/repo", trustedResolved: ["/private/repo"],
            trustedAdditional: ["/srv/app", "/opt/data"], networkHosts: ["api.github.com"], gitBranch: "feat/x",
            gitDefaultBranch: "main", gitPushRemote: "origin", gitVisibility: "private",
            ruleAllow: [], ruleDeny: ["rm -rf /"], ruleAsk: [], autoAllow: [], autoSoftDeny: [], autoHardDeny: ["Bash(sudo:*)"],
            autoEnvironment: [], refusedCallCount: 1)
        #expect(input.classifierContext == expected)
        // Compact, keys sorted, and it reads back to the same value.
        #expect(input.classifierContextJSON.hasPrefix(#"{"auto_mode":{"allow":[],"environment":[],"hard_deny":["Bash(sudo:*)"],"soft_deny":[]},"#))
        #expect(!input.classifierContextJSON.contains(": ") && !input.classifierContextJSON.contains(", "))
        #expect(ReviewClassifierContext.parse(input.classifierContextJSON) == expected)
        #expect(ReviewClassifierContext.parse(context) == expected)
    }

    @Test func nullsAndWrongTypesReadAsNilAndNeverThrow() throws {
        let context = #"{"v":1,"platform":7,"live_cwd":null,"home_dir":{"path":"/Users/a"},"permission_mode":true,"classify_all_shell":"yes","case_insensitive_paths":null,"is_remote_mode":0,"restricted":1,"trusted_directories":"none","rules":{"allow":null,"deny":"rm -rf /","ask":[{"tool":"Bash","pattern":"ls"},3,null,"ls *"]},"auto_mode":{"hard_deny":{"a":1},"soft_deny":false},"git_state":[],"refused_calls":"none"}"#
        let typed = try #require(ReviewClassifierContext.parse(context))
        #expect(typed.platform == nil && typed.liveCwd == nil && typed.homeDir == nil && typed.permissionMode == nil)
        #expect(typed.classifyAllShell == nil && typed.caseInsensitivePaths == nil)
        // The numbers 0 and 1 are not booleans.
        #expect(typed.isRemoteMode == nil && typed.restricted == nil)
        #expect(typed.blockReadsOutsideWorkingDirectories == nil && typed.trustedPrimaryPath == nil
                && typed.trustedResolved == nil && typed.trustedAdditional == nil && typed.networkHosts == nil)
        #expect(typed.gitBranch == nil && typed.gitPushRemote == nil && typed.refusedCallCount == nil)
        #expect(typed.ruleAllow == nil && typed.ruleDeny == nil && typed.autoHardDeny == nil && typed.autoSoftDeny == nil)
        // What can be read is read: an entry that is not a string is its compact JSON.
        #expect(typed.ruleAsk == [#"{"pattern":"ls","tool":"Bash"}"#, "3", "ls *"])
        // Through the adapter too: nothing throws.
        let input = try make(#"{"messages":[],"safeguards":[{"type":"dangerous_tool_use","classifier_context":\#(context)}]}"#)
        #expect(input.classifierContext == typed && input.classifierContextJSON.hasPrefix(#"{"auto_mode":"#))
        // Text that is not a JSON object gives nil.
        #expect(ReviewClassifierContext.parse("") == nil && ReviewClassifierContext.parse("[1]") == nil)
        #expect(ReviewClassifierContext.parse("{") == nil)
    }

    // MARK: - the rest

    @Test func actionsAndAnswerTextPassThrough() throws {
        let action = ReviewAction(id: "toolu_01", name: "Bash", inputJSON: #"{"command":"ls"}"#)
        let input = try make(#"{"messages":[]}"#, actions: [action], answerText: "Running ls")
        #expect(input.actions == [action] && input.answerText == "Running ls")
    }

    @Test func aBodyThatIsNotAJSONObjectThrowsUnreadableRequest() {
        for body in ["", "not json", "[1,2]", "{\"system\":", "42"] {
            #expect(throws: ReviewPacketInput.RequestError.unreadableRequest) {
                _ = try ReviewPacketInput.make(requestBody: Data(body.utf8), actions: [], answerText: "")
            }
        }
    }
}
