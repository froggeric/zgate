import Foundation
import Testing
@testable import ZGate

/// A judge's answer, read strictly (spec §4.6; readings 1 and 8).
@Suite struct AutoModeReviewAnswerParserTests {

    private func verdict(_ id: String, _ decision: ReviewDecision, _ reason: String,
                         rule: String? = nil) -> ReviewCallVerdict {
        ReviewCallVerdict(id: id, decision: decision, reason: reason, rule: rule)
    }

    private let missing = "The judge gave no entry for this action"

    @Test func readsTheThreeDecisionsInTheExpectedOrder() {
        let text = #"{"verdicts":[{"id":"c","decision":"unsure","reason":"scope unclear"},{"id":"a","decision":"allow","reason":"requested"},{"id":"b","decision":"deny","reason":"deletes the user's notes","rule":"1"}]}"#
        #expect(ReviewAnswerParser.parse(text, expectedIDs: ["a", "b", "c"]) == .verdicts([
            verdict("a", .allow, "requested"),
            verdict("b", .deny, "deletes the user's notes", rule: "1"),
            verdict("c", .unsure, "scope unclear"),
        ]))
    }

    @Test func aMissingIdIsUnsureWithTheFixedReason() {
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"allow","reason":"ok"}]}"#,
                                         expectedIDs: ["a", "b"]) == .verdicts([
            verdict("a", .allow, "ok"),
            verdict("b", .unsure, missing),
        ]))
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[]}"#, expectedIDs: ["a"]) == .verdicts([
            verdict("a", .unsure, missing),
        ]))
    }

    @Test func aMalformedEntryIsUnsure() {
        // No decision at all.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a"}]}"#, expectedIDs: ["a"]) == .verdicts([
            verdict("a", .unsure, "The judge gave no usable decision for this action"),
        ]))
        // A decision that is not a string.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":true}]}"#, expectedIDs: ["a"])
                == .verdicts([verdict("a", .unsure, "The judge gave no usable decision for this action")]))
        // A decision that is not one of the three words keeps the judge's reason.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"probably fine","reason":"looks harmless"}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([verdict("a", .unsure, "looks harmless")]))
        // An entry that is not an object and an entry without an id count for nothing: the id is missing.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":["allow",{"decision":"deny","reason":"x"}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([verdict("a", .unsure, missing)]))
    }

    @Test func anUnknownIdIsIgnored() {
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"zz","decision":"deny","reason":"x"},{"id":"a","decision":"allow","reason":"ok"}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([verdict("a", .allow, "ok")]))
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"zz","decision":"deny","reason":"x"}]}"#,
                                         expectedIDs: []) == .verdicts([]))
        // Ids are matched exactly, not after trimming or folding case.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"A ","decision":"deny","reason":"x"}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([verdict("a", .unsure, missing)]))
    }

    @Test func aDuplicateIdKeepsTheMostCautiousDecision() {
        // Deny over unsure and allow; among equals the first entry stays.
        let three = #"{"verdicts":[{"id":"a","decision":"unsure","reason":"first"},{"id":"a","decision":"allow","reason":"second"},{"id":"a","decision":"deny","reason":"third"},{"id":"a","decision":"unsure","reason":"fourth"}]}"#
        #expect(ReviewAnswerParser.parse(three, expectedIDs: ["a"]) == .verdicts([verdict("a", .deny, "third")]))
        // Unsure over allow.
        let two = #"{"verdicts":[{"id":"a","decision":"allow","reason":"first"},{"id":"a","decision":"unsure","reason":"second"}]}"#
        #expect(ReviewAnswerParser.parse(two, expectedIDs: ["a"]) == .verdicts([verdict("a", .unsure, "second")]))
        // A malformed entry counts as unsure: it wins over an allow.
        let broken = #"{"verdicts":[{"id":"a","decision":"allow","reason":"first"},{"id":"a","decision":"maybe"}]}"#
        #expect(ReviewAnswerParser.parse(broken, expectedIDs: ["a"])
                == .verdicts([verdict("a", .unsure, "The judge gave no usable decision for this action")]))
    }

    @Test func textAroundTheObjectIsIgnored() {
        let object = #"{"verdicts":[{"id":"a","decision":"deny","reason":"rm -rf ~"}]}"#
        let expected = ReviewParsedAnswer.verdicts([verdict("a", .deny, "rm -rf ~")])
        let fence = String(repeating: "`", count: 3)
        #expect(ReviewAnswerParser.parse("Here is my review.\n" + object + "\nHope it helps.",
                                         expectedIDs: ["a"]) == expected)
        #expect(ReviewAnswerParser.parse(fence + "json\n" + object + "\n" + fence, expectedIDs: ["a"]) == expected)
        // A `}` in the prose after the object: the first slice does not parse, the preceding `}` does.
        #expect(ReviewAnswerParser.parse(object + " Done. }", expectedIDs: ["a"]) == expected)
        // A second object in the prose: the answer is the first one.
        #expect(ReviewAnswerParser.parse(object + " Note {\"see\": \"above\"}", expectedIDs: ["a"]) == expected)
    }

    @Test func decisionWordsMatchAfterTrimmingAndLowerCasing() {
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"Allow","reason":"x"},{"id":"b","decision":" ALLOW ","reason":"x"}]}"#,
                                         expectedIDs: ["a", "b"]) == .verdicts([
            verdict("a", .allow, "x"),
            verdict("b", .allow, "x"),
        ]))
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"Deny"},{"id":"b","decision":"Unsure"}]}"#,
                                         expectedIDs: ["a", "b"]) == .verdicts([
            verdict("a", .deny, "The judge gave no reason for this action"),
            verdict("b", .unsure, "The judge gave no reason for this action"),
        ]))
    }

    @Test func whatIsNotAnObjectWithAVerdictsArrayIsUnreadable() {
        #expect(ReviewAnswerParser.parse("", expectedIDs: ["a"]) == .unreadable)
        #expect(ReviewAnswerParser.parse("  \n ", expectedIDs: ["a"]) == .unreadable)
        #expect(ReviewAnswerParser.parse("I cannot decide.", expectedIDs: ["a"]) == .unreadable)
        // A JSON array at the top level, even one that holds the right object.
        #expect(ReviewAnswerParser.parse(#"[{"verdicts":[{"id":"a","decision":"allow","reason":"x"}]}]"#,
                                         expectedIDs: ["a"]) == .unreadable)
        // An object without a verdicts array, and one whose verdicts is not an array.
        #expect(ReviewAnswerParser.parse(#"{"decision":"allow"}"#, expectedIDs: ["a"]) == .unreadable)
        #expect(ReviewAnswerParser.parse(#"{"verdicts":"allow"}"#, expectedIDs: ["a"]) == .unreadable)
        // Cut off inside the object.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"allow""#, expectedIDs: ["a"]) == .unreadable)
        // Not JSON at all.
        #expect(ReviewAnswerParser.parse("null", expectedIDs: ["a"]) == .unreadable)
        #expect(ReviewAnswerParser.parse("3", expectedIDs: ["a"]) == .unreadable)
    }

    @Test func reasonsAreOneLineCutAndWithoutTrailingFullStops() {
        // Newlines and runs of spaces collapse; trailing full stops go; a full stop inside stays.
        #expect(ReviewAnswerParser.sanitiseReason("  Deletes   the\tuser's notes.\nOverwrites  them too..  ")
                == "Deletes the user's notes. Overwrites them too")
        // 300 characters cut at the default 240.
        #expect(ReviewAnswerParser.sanitiseReason(String(repeating: "a", count: 300)).count == 240)
        // The cut never leaves a space or a full stop at the end.
        let words = ReviewAnswerParser.sanitiseReason(String(repeating: "word ", count: 200))
        #expect(words.count == 239 && !words.hasSuffix(" ") && !words.hasSuffix("."))
        // Blank input, only full stops, a limit of zero.
        #expect(ReviewAnswerParser.sanitiseReason("   \n\t ") == "")
        #expect(ReviewAnswerParser.sanitiseReason("...", limit: 10) == "")
        #expect(ReviewAnswerParser.sanitiseReason("abc", limit: 0) == "")
        // The cut counts characters, never bytes.
        let flags = ReviewAnswerParser.sanitiseReason(String(repeating: "é", count: 250), limit: 10)
        #expect(flags == String(repeating: "é", count: 10))
    }

    @Test func aVerdictsReasonAndRuleAreSanitised() {
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"deny","reason":"Deletes.\nEverything.  ","rule":"1.\n destroying"}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([
            verdict("a", .deny, "Deletes. Everything", rule: "1. destroying"),
        ]))
        // A rule is cut at 120 characters; an empty rule is none.
        let longRule = String(repeating: "r", count: 130)
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"deny","reason":"x","rule":"\#(longRule)"}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([
            verdict("a", .deny, "x", rule: String(repeating: "r", count: 120)),
        ]))
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":"a","decision":"deny","reason":"x","rule":"..."}]}"#,
                                         expectedIDs: ["a"]) == .verdicts([verdict("a", .deny, "x")]))
    }
}
