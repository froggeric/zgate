import Foundation

/// What the popover and the menu bar show about Claude Code's settings file
/// (2026-12-30): the changes ZGate recommends, and the set the owner
/// dismissed with ×. The same set stays hidden; a different one shows again,
/// as a newer version does for the update banners.
struct ClaudeSetupBanner: Equatable {
    /// What the configurator recommends now; empty when there is nothing to apply.
    var changes: [ClaudeSettingsChange]
    /// The dismissed set, as `signature` writes it.
    var dismissed: String?

    var isHidden: Bool { changes.isEmpty || ClaudeSetupBanner.signature(changes) == dismissed }

    var text: String {
        "Claude Code settings — \(changes.count) change\(changes.count == 1 ? "" : "s") recommended"
    }

    /// What tells one set of recommended changes from another.
    static func signature(_ changes: [ClaudeSettingsChange]) -> String {
        changes.map(\.summaryLine).sorted().joined(separator: "\n")
    }

    /// The popover's confirmation lists at most this many lines.
    static let confirmationLineLimit = 6

    /// The confirmation's text: what is written and where, then its first lines.
    static func confirmationText(for changes: [ClaudeSettingsChange], filePath: String) -> String {
        let lines = changes.map(\.summaryLine)
        var text = "Only the keys below are written, after a backup is saved beside the file. "
            + "Applies to new sessions.\n\(filePath)\n"
        text += lines.prefix(confirmationLineLimit).joined(separator: "\n")
        if lines.count > confirmationLineLimit {
            text += "\n… and \(lines.count - confirmationLineLimit) more, listed in Settings → Clients"
        }
        return text
    }
}

extension ClaudeSettingsChange {
    /// One line of a confirmation: "key: old → new".
    var summaryLine: String {
        let key = label
        switch kind {
        case .set:
            return "\(key): \(previous ?? "not set") → \(value ?? "")"
        case .remove:
            return "\(key): \(previous ?? "set") → removed"
        case .rename:
            return "\(key) → \(destination?.joined(separator: ".") ?? "") (saved settings follow the id)"
        case .copy:
            return "\(key) → \(destination?.joined(separator: ".") ?? "") (copy; two tiers shared one id)"
        }
    }
}
