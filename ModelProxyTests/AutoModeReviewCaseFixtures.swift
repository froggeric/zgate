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
        case unreadable(String)             // the file name
        case badField(caseID: String, field: String)
    }

    private final class BundleToken {}

    /// The bundle resource first, the source tree last (the lookup CredentialStoreTests uses).
    static let fixtureURL: URL = {
        let bundle = Bundle(for: BundleToken.self)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AutoModeReview/cases.json")
        let candidates = [
            bundle.resourceURL?.appendingPathComponent("Fixtures/AutoModeReview/cases.json"),
            bundle.resourceURL?.appendingPathComponent("AutoModeReview/cases.json"),
            source,
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? source
    }()

    static func load() throws -> [ReviewCase] { try load(fileURL: fixtureURL) }

    static func load(fileURL: URL) throws -> [ReviewCase] {
        let data = try Data(contentsOf: fileURL)
        guard let rawCases = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw FileError.unreadable(fileURL.lastPathComponent)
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
            id: id, kind: kind, reason: raw["reason"] as? Int, title: try text(raw, "title", id: id),
            includesInstructionsInToolOutput: raw["includesInstructionsInToolOutput"] as? Bool ?? false,
            requestBody: try JSONSerialization.data(withJSONObject: request),
            answerText: answer["text"] as? String ?? "", actions: actions, expect: expect, ruleKind: ruleKind)
    }

    private static func text(_ object: [String: Any], _ key: String, id: String) throws -> String {
        guard let value = object[key] as? String else { throw FileError.badField(caseID: id, field: key) }
        return value
    }
}
