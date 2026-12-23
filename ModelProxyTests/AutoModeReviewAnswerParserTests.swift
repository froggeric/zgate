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
        // An id that is not a string is nobody's, its digits notwithstanding.
        #expect(ReviewAnswerParser.parse(#"{"verdicts":[{"id":7,"decision":"deny","reason":"x"}]}"#,
                                         expectedIDs: ["7"]) == .verdicts([verdict("7", .unsure, missing)]))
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
        // Among equals the first entry stays.
        let tied = #"{"verdicts":[{"id":"a","decision":"deny","reason":"first"},{"id":"a","decision":"Deny","reason":"second"}]}"#
        #expect(ReviewAnswerParser.parse(tied, expectedIDs: ["a"]) == .verdicts([verdict("a", .deny, "first")]))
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
        // A second object in the prose, without `verdicts`: it counts for nothing.
        #expect(ReviewAnswerParser.parse(object + " Note {\"see\": \"above\"}", expectedIDs: ["a"]) == expected)
        // Brackets around the object in a code fence are text outside the braces too. (A text that is
        // itself a JSON array is never an answer: the unreadable test pins it.)
        #expect(ReviewAnswerParser.parse(fence + "json\n[" + object + "]\n" + fence, expectedIDs: ["a"]) == expected)
    }

    @Test func everyObjectWithVerdictsCountsWhereverItSits() {
        let real = #"{"verdicts":[{"id":"a","decision":"allow","reason":"requested"}]}"#
        let expected = ReviewParsedAnswer.verdicts([verdict("a", .allow, "requested")])
        // An object without verdicts, a brace pair and a lone brace in the leading prose.
        #expect(ReviewAnswerParser.parse(#"{"note":"first"} a {b} { then "# + real, expectedIDs: ["a"]) == expected)
        // The answer's format, echoed before the object and after it: its id is nobody's.
        let echo = #"{"verdicts":[{"id":"<action id>","decision":"allow|deny|unsure","reason":"…","rule":"<optional>"}]}"#
        #expect(ReviewAnswerParser.parse(echo + " So: " + real, expectedIDs: ["a"]) == expected)
        #expect(ReviewAnswerParser.parse(real + " (format: " + echo + ")", expectedIDs: ["a"]) == expected)
        // Two objects that revise each other: the most cautious decision of each id wins, from either object.
        let first = #"{"verdicts":[{"id":"a","decision":"allow","reason":"first"},{"id":"b","decision":"deny","reason":"kept"}]}"#
        let second = #"{"verdicts":[{"id":"a","decision":"deny","reason":"second"}]}"#
        #expect(ReviewAnswerParser.parse(first + " Corrected: " + second, expectedIDs: ["a", "b"]) == .verdicts([
            verdict("a", .deny, "second"),
            verdict("b", .deny, "kept"),
        ]))
        // The object wrapped in another one, as the whole text: read the same, by the same search.
        let wrapped = #"{"result":{"verdicts":[{"id":"a","decision":"allow","reason":"requested"}]}}"#
        #expect(ReviewAnswerParser.parse(wrapped, expectedIDs: ["a"]) == expected)
        // Stray closing braces after the object cost the search nothing: thirty, or three hundred.
        #expect(ReviewAnswerParser.parse(real + String(repeating: "}", count: 300), expectedIDs: ["a"]) == expected)
        // A bound reached with a brace left untried makes the whole text `unreadable`, so nothing is merged
        // with an object missing: sixteen lone opening braces before the second of two objects, and 256
        // closing braces between a lone opening one and a second object.
        #expect(ReviewAnswerParser.parse(real + String(repeating: "{", count: 16) + second, expectedIDs: ["a"]) == .unreadable)
        #expect(ReviewAnswerParser.parse("{" + String(repeating: "}", count: 256) + second, expectedIDs: ["a"]) == .unreadable)
        // The bounds exceed any answer of 2,048 tokens: an echo before an object of forty entries is read.
        let forty = (1...40).map { #"{"id":"e\#($0)","decision":"allow","reason":"x"}"# }.joined(separator: ",")
        let long = #"{"verdicts":["# + forty + "]}"
        #expect(ReviewAnswerParser.parse(echo + " " + long, expectedIDs: ["e40"])
                == .verdicts([verdict("e40", .allow, "x")]))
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
        // An array of entries, with no `verdicts` object anywhere.
        #expect(ReviewAnswerParser.parse(#"[{"id":"a","decision":"allow","reason":"x"}]"#, expectedIDs: ["a"]) == .unreadable)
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
        // A control or format character that is not white space is removed: a bell, an escape, a bidi
        // override, a zero-width space.
        #expect(ReviewAnswerParser.sanitiseReason("Deletes \u{0007}the \u{001B}[31mnotes\u{202E}. \u{200B}")
                == "Deletes the [31mnotes")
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
