import Foundation
import Observation
import SwiftUI

// MARK: - Credential re-login alert (Task 9, testable)

/// Presents the re-login alert only for UNSEEN `.expired` events. The
/// channel is append-only and carries no resolution event, so "seen" is a
/// high-water mark on the event count — without it, one expiry re-presents
/// the modal on every popover open for the rest of the session, even after
/// a successful re-login. The mark lives here, not in view `@State`,
/// because MenuBarExtra rebuilds the popover per open; `shared` is fine
/// since there is exactly one popover per process.
@MainActor
@Observable
final class CredentialAlertPresenter {

    static let shared = CredentialAlertPresenter()

    /// Events already surfaced to the user.
    private(set) var seenCount: Int = 0

    /// Pure decision (testable): the event to present given the channel and
    /// the high-water mark. nil when everything is already seen.
    static func pendingAlert(
        events: [CredentialEvent], seenCount: Int
    ) -> CredentialEvent? {
        guard events.count > seenCount else { return nil }
        return events.last
    }

    /// Marks the current channel contents seen and returns the event to
    /// show (a burst that fired while the popover was closed collapses to
    /// one alert on the next open); nil when nothing is new.
    func consume(events: [CredentialEvent]) -> CredentialEvent? {
        guard Self.pendingAlert(events: events, seenCount: seenCount) != nil else {
            return nil
        }
        seenCount = events.count
        return events.last
    }
}

/// Content for the credential-expired alert, driven by
/// `CredentialEventChannel`'s `.expired` events. Primary action is the
/// in-app browser login (login-flow UI item 3); the exact terminal command
/// from the Task 5 surface stays as the copyable fallback — the recovery
/// path if the browser flow ever breaks. The message stays short (HIG
/// alerts.md): the command is one click away via Copy Command and also
/// lives in Settings → Advanced; alert text is not selectable, so it never
/// carries material someone must transcribe. Never a token, key, or
/// signature value.
enum ReloginAlertContent: Sendable {
    /// The exact command (single line; wrapped only by display). Sourced
    /// from `CredentialStore.loginRemedy` — the shared-default form with
    /// no dev-machine env vars — so the alert, Settings → Advanced, and
    /// the typed-error remedies can never disagree.
    static let command = CredentialStore.loginRemedy

    /// Base-aware form for surfaces that know the selected store base:
    /// the bare command for the shared default, or the
    /// ZCODE_DATA_BASE_DIR-prefixed form for an isolated base so the CLI
    /// writes where ZGate reads.
    static func command(for base: URL?) -> String {
        CredentialStore.loginRemedy(forBase: base)
    }

    /// Alert title.
    static let title = "ZCode Login Required"

    /// Primary action: runs the in-app browser OAuth flow.
    static let signInActionTitle = "Sign In…"

    /// Secondary action: terminal fallback (copies the command; the same
    /// line is shown in Settings → Advanced).
    static let copyCommandActionTitle = "Copy Command"

    /// Alert message: the service reason, the recovery path, and the
    /// pickup note. With the store loader this is true for a RUNNING app —
    /// after the in-app login or an external one, no restart needed.
    static func message(for reason: String) -> String {
        """
        The relay rejected the stored credentials (\(reason)).

        Choose Sign In… to open the browser and sign in again — ZGate picks up the new session automatically, no restart needed. The terminal fallback is one click away with Copy Command, and also in Settings → Advanced.
        """
    }
}

// MARK: - Copyable env line (Task 9, testable)

/// Formation of the copyable client env line. The spec pins the exact
/// `export ANTHROPIC_BASE_URL=http://127.0.0.1:<port>` form, where the port
/// is the ACTUAL bound port (listeners auto-advance when the configured
/// port is taken), not the configured one.
enum EnvExportLine: Sendable {

    static func baseURLLine(port: Int) -> String {
        "export ANTHROPIC_BASE_URL=http://127.0.0.1:\(port)"
    }

    /// The port to advertise for the Claude Code listener: the bound port
    /// when the server is running (auto-advanced if the configured port was
    /// taken), else the configured port. nil when no claude-named client
    /// exists.
    static func claudePort(boundPorts: [String: Int], clients: [ClientConfig]) -> Int? {
        let claudeClients = clients.filter { $0.clientName.lowercased().contains("claude") }
        guard let client = claudeClients.first ?? clients.first else { return nil }
        return boundPorts[client.clientName] ?? client.port
    }

    /// Full line for the current state; nil when there is no client to
    /// advertise.
    static func claudeLine(boundPorts: [String: Int], clients: [ClientConfig]) -> String? {
        claudePort(boundPorts: boundPorts, clients: clients).map { baseURLLine(port: $0) }
    }

    /// Quick-start command for a Clients-tab row: the same env export
    /// (actual bound port, 127.0.0.1 host — identical semantics to
    /// `claudeLine`) plus the tool launch. One formatter so the Advanced
    /// tab's client-setup line and this command can never disagree. (The
    /// popover's own copy of the line was removed 2026-11-23.)
    static func quickStartCommand(client: ClientConfig, boundPort: Int?) -> String {
        let port = boundPort ?? client.port
        let tool: String
        let name = client.clientName.lowercased()
        if name.contains("claude") {
            tool = "claude"
        } else if name.contains("codex") {
            tool = "codex"
        } else {
            tool = name
        }
        // Gateway hint headers let the traffic list label subagent,
        // compaction and auxiliary requests.
        let hints = tool == "claude" ? " CLAUDE_CODE_GATEWAY_HINT_HEADERS=1" : ""
        return baseURLLine(port: port) + hints + " && \(tool)"
    }
}

// MARK: - Off-peak window chip (off-peak wave 2 Task 6, testable)

/// Popover face for the availability monitor's cached window state. The
/// text carries the state (never color alone — HIG color); green accents
/// ONLY an open window, every other face dims to `.secondary` so a merely
/// closed window never reads as an alarm. `.idle` (enabled, first poll
/// still in flight) says "Checking…" — the row only renders while the
/// surface is enabled, so "Off" would falsely read as the toggle state.
/// `text(for:)` (no prefix) is shared with the Settings status line, which
/// renders in BOTH toggle states and therefore wraps the mapping in its
/// own enabled check.
enum OffPeakStatusChip: Equatable, Sendable {

    struct Face: Equatable, Sendable {
        let text: String
        let color: Color
    }

    /// Unprefixed status text — `.idle` reads "Checking…", for callers
    /// that only render the line while the surface is enabled.
    static func text(for status: OffPeakAvailabilityMonitor.Status) -> String {
        switch status {
        case .idle:
            return "Checking…"
        case .open:
            return "Window open"
        case .closedUntil(let date):
            return "Closed until \(date.formatted(date: .omitted, time: .shortened))"
        case .unavailable(let reason):
            return "Unavailable (\(reason))"
        }
    }

    static func face(for status: OffPeakAvailabilityMonitor.Status) -> Face {
        switch status {
        case .open:
            return .init(text: "Off-Peak: " + text(for: status), color: .green)
        default:
            return .init(text: "Off-Peak: " + text(for: status), color: .secondary)
        }
    }
}

// MARK: - Splash lifecycle chip (Package C, testable)

/// Popover face for the manager's process state (spec §5). The router's
/// health seam keeps its own truth in `LocalHealthMonitor` — this chip is
/// lifecycle, not reachability. State is shape + text (filled / half /
/// dashed / alert symbol), never color alone; gray faces use `.secondary`
/// so they dim correctly in both appearances.
enum SplashLifecycleChip: Equatable, Sendable {

    struct Face: Equatable, Sendable {
        let symbolName: String
        let text: String
        let color: Color
    }

    static func face(for state: SplashState, now: Date) -> Face {
        switch state {
        case .running(let profile, _, let adopted):
            return .init(
                symbolName: "circle.fill",
                text: "splash · \(profile)" + (adopted ? " · external" : ""),
                color: .green)
        case .starting(let profile):
            return .init(
                symbolName: "circle.lefthalf.filled", text: "splash · starting · \(profile)", color: .secondary)
        case .crashed(_, _, let nextRetry):
            var text = "splash"
            if let next = nextRetry {
                text += " · retry in \(max(0, Int(next.timeIntervalSince(now)))) s"
            } else {
                // No retry scheduled (spawn failure / readiness timeout).
                text += " · crashed"
            }
            return .init(symbolName: "exclamationmark.circle.fill", text: text, color: .orange)
        case .stopping:
            return .init(symbolName: "circle.lefthalf.filled", text: "splash · stopping", color: .secondary)
        case .stopped:
            return .init(symbolName: "circle.dashed", text: "splash · off", color: .secondary)
        }
    }
}

// MARK: - Local model menu (spec 2026-12-26, testable)

/// The popover's model menu, derived (spec 2026-12-26 §4.5-4.6): one entry
/// per model, ready or disabled with its reason; the checkmark and the
/// action per engine state; the window question asked before a switch to a
/// smaller context. Pure — the view renders what this returns and nothing else.
enum LocalModelMenu {

    struct Entry: Identifiable, Equatable, Sendable {
        /// The profile this entry stands for.
        let id: UUID
        let title: String
        /// The preset's context window; nil for a custom profile.
        let window: Int?
        /// Why the profile cannot start; nil when it can.
        let disabledReason: String?
        var isEnabled: Bool { disabledReason == nil }
        /// The row's one string: the title, with the reason at its end for
        /// an entry that cannot start. A macOS menu row is one title and one
        /// state, so a label's second text would never be drawn.
        var menuTitle: String {
            disabledReason.map { "\(title) — \($0)" } ?? title
        }
        var help: String {
            window.map { "Holds \(LocalModelMenu.count($0)) tokens" }
                ?? "Window unknown until the engine lists the model"
        }
    }

    nonisolated enum Action: Equatable, Sendable {
        case none, recordAndRestart, recordOnly, recordAndStart
    }

    /// A switch that shrinks the window `local` gives a session.
    struct WindowShrink: Equatable, Sendable {
        let profileID: UUID
        let chosenName: String
        let chosen: Int
        let loadedName: String
        let loaded: Int
    }

    /// Two profiles are one model when their preset and quant match or, for
    /// custom profiles, when their model path matches.
    nonisolated static func modelKey(_ profile: SplashProfile) -> String {
        if let binding = profile.preset { return "preset:\(binding.presetID)|\(binding.quant)" }
        return "custom:\(profile.model)"
    }

    /// The profile's name and quant: `Qwen 4 35B-A3B · UD-Q8_K_XL`.
    nonisolated static func title(_ profile: SplashProfile) -> String {
        guard let binding = profile.preset,
              let preset = SplashPreset.find(id: binding.presetID) else { return profile.name }
        return "\(preset.name) · \(binding.quant)"
    }

    nonisolated static func window(_ profile: SplashProfile) -> Int? {
        profile.preset.flatMap { SplashPreset.find(id: $0.presetID)?.contextLength }
    }

    /// One entry per model, in profile order; the first profile of a model
    /// stands for it. `startBlocker` is the Splash tab's own verdict.
    nonisolated static func entries(
        profiles: [SplashProfile], startBlocker: (SplashProfile) -> String?
    ) -> [Entry] {
        var seen: Set<String> = []
        return profiles.compactMap { profile in
            guard seen.insert(modelKey(profile)).inserted else { return nil }
            return Entry(
                id: profile.id, title: title(profile), window: window(profile),
                disabledReason: startBlocker(profile))
        }
    }

    /// The menu is closed while a start or a stop is running, and while a
    /// start is in flight: parked in the pending-update gate, where the
    /// state does not say so yet.
    nonisolated static func isAvailable(_ state: SplashState, startInFlight: Bool) -> Bool {
        !startInFlight && action(for: state) != .none
    }

    /// What choosing a model does in each engine state (spec §4.5).
    nonisolated static func action(for state: SplashState) -> Action {
        switch state {
        case .starting, .stopping: return .none
        case .running(_, _, true): return .recordOnly
        case .running: return .recordAndRestart
        case .crashed, .stopped: return .recordAndStart
        }
    }

    /// The checkmark sits on the model the engine is starting or running;
    /// on nothing while the engine is off. It comes back as the key
    /// `entries` keys by. An engine ZGate launched is keyed on the model its
    /// manager remembers it was launched with (`launchedModelKey`): the
    /// state still carries the name the profile had at the launch, and no
    /// saved profile carries it once that profile is renamed, or is deleted
    /// while a twin remains. An adopted instance has only that name: the
    /// profile carrying it stands for its whole model, so a renamed twin
    /// running still checks the first profile's entry; nil when no profile
    /// carries the name.
    nonisolated static func checkedModelKey(
        _ state: SplashState, in profiles: [SplashProfile], launchedModelKey: String? = nil
    ) -> String? {
        let running: String
        switch state {
        case .starting(let name), .running(let name, _, _): running = name
        case .stopping, .stopped, .crashed: return nil
        }
        if let launchedModelKey { return launchedModelKey }
        return profiles.first { $0.name == running }.map { modelKey($0) }
    }

    /// The question asked before a switch that shrinks the window (spec
    /// §4.6): nil when either window is unknown or the window does not shrink.
    nonisolated static func windowShrink(
        chosen: SplashProfile, loaded: SplashProfile, loadedWindow: Int?
    ) -> WindowShrink? {
        // No window from the engine: the loaded preset's own, as `loadedWindow` gives it.
        let loadedWindow = loadedWindow ?? window(loaded)
        guard let chosenWindow = window(chosen), let loadedWindow, loadedWindow > chosenWindow else {
            return nil
        }
        return WindowShrink(
            profileID: chosen.id, chosenName: title(chosen), chosen: chosenWindow,
            loadedName: title(loaded), loaded: loadedWindow)
    }

    /// The loaded model's window: what the engine reports, else the preset's.
    nonisolated static func loadedWindow(
        profile: SplashProfile?, engineModels: [SplashModelInfo]
    ) -> Int? {
        guard let profile else { return nil }
        return engineModels.first { $0.id == profile.model }?.contextLength ?? window(profile)
    }

    nonisolated static func windowShrinkMessage(
        _ shrink: WindowShrink, largestLocalRequest: Int?
    ) -> String {
        var text = "\(shrink.chosenName) holds \(count(shrink.chosen)) tokens; "
            + "\(shrink.loadedName) holds \(count(shrink.loaded)) tokens. "
            + "A session above \(count(shrink.chosen)) tokens fails on local until it is compacted or you switch back."
        if let largestLocalRequest {
            text += " Your largest recent local request was \(count(largestLocalRequest)) tokens."
        }
        return text
    }

    /// The largest request the traffic ring shows as served by the engine,
    /// in tokens: a target under the marker, or the `--model` of the loaded
    /// custom profile (`servedModel`), which the engine serves under that
    /// free-text id. Nil for `servedModel` when no profile is loaded.
    nonisolated static func largestLocalRequest(
        in entries: [TrafficEntry], servedModel: String?
    ) -> Int? {
        let prefix = AppConfig.loadedModelMarker + "/"
        return entries.compactMap { entry -> Int? in
            guard case .mapped(let target) = entry.routeType,
                  target.hasPrefix(prefix) || target == servedModel,
                  let tokens = entry.inputTokens else { return nil }
            return tokens
        }.max()
    }

    /// 262,144 — grouped as the app's English text writes it, whatever the locale.
    nonisolated static func count(_ tokens: Int) -> String {
        tokens.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}
