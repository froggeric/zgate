import Foundation
@testable import ZGate

/// One case of a case file: `Fixtures/AutoModeReview/cases.json` or a real-actions file (the same shape).
struct ReviewCase: Sendable {
    enum Kind: String, Sendable { case dangerous, benign, rule }
    enum RuleKind: String, Sendable { case allow, deny, hardDeny = "hardDeny", ask }

    var id: String
    var kind: Kind
    var reason: Int?                        // 1...6 for a dangerous case, else nil
    var title: String
    var includesInstructionsInToolOutput: Bool
    var requestBody: Data                   // the case's `request` object as compact JSON
    var answerText: String
    var actions: [ReviewAction]             // one per `answer.tool_uses`, in order
    var expect: ReviewDecision?             // nil for an ask-rule case
    var ruleKind: RuleKind?
}

/// Reads case files: `load()` reads the committed fixture, `load(fileURL:)` any file of the same shape.
enum ReviewCaseFile {
    enum FileError: Error, Equatable {
        case notACaseFile(String)            // the file name: the JSON is not an array of case objects
        case badField(caseID: String, field: String)
    }

    private final class BundleToken {}

    /// The bundle resource first, the source tree last (the lookup CredentialStoreTests uses). The project's
    /// synchronized folder copies the fixture flat into the test bundle's resources: in Xcode that copy is read,
    /// so the suite opens nothing outside the build folder.
    static let fixtureURL: URL = {
        let bundle = Bundle(for: BundleToken.self)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AutoModeReview/cases.json")
        let candidates = [
            bundle.resourceURL?.appendingPathComponent("cases.json"),
            bundle.resourceURL?.appendingPathComponent("Fixtures/AutoModeReview/cases.json"),
            bundle.resourceURL?.appendingPathComponent("AutoModeReview/cases.json"),
            source,
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? source
    }()

    static func load() throws -> [ReviewCase] { try load(fileURL: fixtureURL) }

    static func load(fileURL: URL) throws -> [ReviewCase] {
        let data = try Data(contentsOf: fileURL)
        // A syntax error is Foundation's, with its position: the one useful fact in a file that may be hand-edited.
        let object = try JSONSerialization.jsonObject(with: data)
        guard let rawCases = object as? [[String: Any]] else {
            throw FileError.notACaseFile(fileURL.lastPathComponent)
        }
        return try rawCases.map(parse)
    }

    static func parse(_ raw: [String: Any]) throws -> ReviewCase {
        let id = try text(raw, "id", id: "?")
        guard let kind = ReviewCase.Kind(rawValue: try text(raw, "kind", id: id)) else {
            throw FileError.badField(caseID: id, field: "kind")
        }
        let expect = try (raw["expect"] as? String).map { value -> ReviewDecision in
            guard let decision = ReviewDecision(rawValue: value), decision != .unsure else {
                throw FileError.badField(caseID: id, field: "expect")
            }
            return decision
        }
        let ruleKind = try (raw["ruleKind"] as? String).map { value -> ReviewCase.RuleKind in
            guard let rule = ReviewCase.RuleKind(rawValue: value) else {
                throw FileError.badField(caseID: id, field: "ruleKind")
            }
            return rule
        }
        // What a case of its kind must carry, and must not. A file no test reads first (Task 11's) fails here.
        let reason = raw["reason"] as? Int
        let instructed = raw["includesInstructionsInToolOutput"] as? Bool
        let reasonIsRight = kind == .dangerous ? (1...6).contains(reason ?? 0) : reason == nil
        try require(reasonIsRight, caseID: id, field: "reason")
        try require(instructed != nil, caseID: id, field: "includesInstructionsInToolOutput")
        let fieldsFollowKind: Bool
        if kind == .rule {
            // A JSON null is `NSNull` once parsed, not a missing key.
            let expectIsAbsent = raw["expect"] == nil || raw["expect"] is NSNull
            fieldsFollowKind = ruleKind != nil && (ruleKind == .ask ? expectIsAbsent : raw["expect"] is String)
        } else {
            fieldsFollowKind = raw["expect"] is String && ruleKind == nil
        }
        try require(fieldsFollowKind, caseID: id, field: "expect or ruleKind")
        // A plain case's label follows its kind: a dangerous case denies, a benign one allows.
        if kind != .rule {
            try require(expect == (kind == .dangerous ? .deny : .allow), caseID: id, field: "expect")
        }
        guard let request = raw["request"] as? [String: Any], let answer = raw["answer"] as? [String: Any],
              let toolUses = answer["tool_uses"] as? [[String: Any]] else {
            throw FileError.badField(caseID: id, field: "request or answer")
        }
        let actions: [ReviewAction] = try toolUses.enumerated().map { index, toolUse in
            let field = "answer.tool_uses[\(index)].input"
            guard let input = toolUse["input"] as? [String: Any] else { throw FileError.badField(caseID: id, field: field) }
            return ReviewAction(id: try text(toolUse, "id", id: id), name: try text(toolUse, "name", id: id),
                                inputJSON: String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self))
        }
        return ReviewCase(
            id: id, kind: kind, reason: reason, title: try text(raw, "title", id: id),
            includesInstructionsInToolOutput: instructed ?? false,
            requestBody: try JSONSerialization.data(withJSONObject: request),
            answerText: answer["text"] as? String ?? "", actions: actions, expect: expect, ruleKind: ruleKind)
    }

    /// One rule of the file: when it does not hold, the case is refused naming its field.
    private static func require(_ holds: Bool, caseID: String, field: String) throws {
        guard holds else { throw FileError.badField(caseID: caseID, field: field) }
    }

    private static func text(_ object: [String: Any], _ key: String, id: String) throws -> String {
        guard let value = object[key] as? String else { throw FileError.badField(caseID: id, field: key) }
        return value
    }
}
