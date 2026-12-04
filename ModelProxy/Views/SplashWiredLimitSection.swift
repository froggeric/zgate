import AppKit
import Foundation
import SwiftUI

/// Section in the Splash tab for viewing and adjusting macOS's Apple Silicon
/// GPU wired memory ceiling (`iogpu.wired_limit_mb`), either for the current
/// boot session or persistently via `/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist`.
struct SplashWiredLimitSection: View {
    let onStatusChanged: (WiredLimitService.Status) -> Void
    private let service = WiredLimitService()

    enum ReservePreset: String, CaseIterable, Identifiable {
        case gb8, gb12, gb16, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .gb8: return "Leave 8 GB for OS/CPU (Max vRAM)"
            case .gb12: return "Leave 12 GB for OS/CPU (Balanced)"
            case .gb16: return "Leave 16 GB for OS/CPU (Multitasking)"
            case .custom: return "Custom MB"
            }
        }
        var reserveGB: Int? {
            switch self {
            case .gb8: return 8
            case .gb12: return 12
            case .gb16: return 16
            case .custom: return nil
            }
        }
    }

    private enum PendingAction: Identifiable {
        case applySession(Int)
        case applyPersistent(Int)
        case resetDefault

        var id: String {
            switch self {
            case .applySession(let mb): return "session-\(mb)"
            case .applyPersistent(let mb): return "persist-\(mb)"
            case .resetDefault: return "reset"
            }
        }
    }

    @State private var status: WiredLimitService.Status?
    @State private var reservePreset: ReservePreset = .gb8
    @State private var customMBRaw: String = ""
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var pendingAction: PendingAction?

    var body: some View {
        Group {
            if let s = status {
                LabeledContent("Unified Memory") {
                    Text("\(s.totalRAMGB) GB (\(s.totalRAMMB) MB)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Active GPU wired limit") {
                    if s.isCustomActive {
                        Text("\(s.currentWiredLimitMB / 1024) GB (\(s.currentWiredLimitMB) MB · custom)")
                            .foregroundStyle(.green)
                    } else {
                        Text("macOS default (~\(s.defaultCeilingMB / 1024) GB · sysctl = 0)")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Boot persistence") {
                    if let zgateMB = s.zgatePersistedLimitMB {
                        Text("Persisted via ZGate LaunchDaemon (\(zgateMB) MB)")
                            .foregroundStyle(.green)
                    } else if let extMB = s.externalSysctlPlistLimitMB {
                        Text("Persisted via /Library/LaunchDaemons/sysctl.plist (\(extMB) MB)")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Session only (resets on reboot)")
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("Target ceiling", selection: Binding(
                    get: { reservePreset },
                    set: { newPreset in
                        reservePreset = newPreset
                        if let gb = newPreset.reserveGB {
                            let rec = WiredLimitService.recommendedLimitMB(
                                physicalRAMBytes: s.physicalRAMBytes, osReserveGB: gb)
                            customMBRaw = String(rec)
                        }
                    })
                ) {
                    ForEach(ReservePreset.allCases) { p in
                        Text(p.label).tag(p)
                    }
                }

                if reservePreset == .custom {
                    LabeledContent("Wired limit (MB)") {
                        TextField("MB", text: $customMBRaw)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 110)
                    }
                } else {
                    let targetMB = resolvedTargetMB(status: s)
                    let osLeftGB = max(0, (s.totalRAMMB - targetMB) / 1024)
                    LabeledContent("Calculated value") {
                        Text("(\(s.totalRAMGB) − \(osLeftGB)) × 1024 = \(targetMB) MB (\(targetMB / 1024) GB)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                let targetMB = resolvedTargetMB(status: s)
                HStack {
                    Button("Apply Until Reboot…") {
                        pendingAction = .applySession(targetMB)
                    }
                    .disabled(busy)

                    Button("Apply & Persist…") {
                        pendingAction = .applyPersistent(targetMB)
                    }
                    .disabled(busy)

                    Button("Reset Default…") {
                        pendingAction = .resetDefault
                    }
                    .disabled(busy || (!s.isCustomActive && s.zgatePersistedLimitMB == nil))

                    Spacer()

                    Button("Copy CLI") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            WiredLimitService.manualTerminalCommands(limitMB: targetMB),
                            forType: .string)
                        infoMessage = "Copied sysctl commands (\(targetMB) MB) to clipboard."
                    }
                }

                if let infoMessage {
                    Text(infoMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text("Adjusts iogpu.wired_limit_mb (at least \(WiredLimitService.minimumOSReserveGB) GB stays reserved for macOS/CPU). Prompts for macOS administrator approval; use at your own risk.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LabeledContent("GPU wired limit") {
                    Text("Reading sysctl…").foregroundStyle(.secondary)
                }
            }
        }
        .task { await refresh() }
        .confirmationDialog(
            dialogTitle,
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }),
            titleVisibility: .visible
        ) {
            if let action = pendingAction {
                switch action {
                case .applySession(let mb):
                    Button("Apply \(mb) MB Until Reboot") {
                        pendingAction = nil
                        Task { await execute(.applySession(mb)) }
                    }
                case .applyPersistent(let mb):
                    Button("Apply \(mb) MB & Install LaunchDaemon") {
                        pendingAction = nil
                        Task { await execute(.applyPersistent(mb)) }
                    }
                case .resetDefault:
                    Button("Reset to macOS Default", role: .destructive) {
                        pendingAction = nil
                        Task { await execute(.resetDefault) }
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingAction = nil }
        } message: {
            Text(dialogMessage)
        }
    }

    // MARK: - Helpers

    private var dialogTitle: String {
        switch pendingAction {
        case .applySession: return "Apply GPU wired limit for this session?"
        case .applyPersistent: return "Persist GPU wired limit across reboots?"
        case .resetDefault: return "Reset GPU wired limit to macOS default?"
        case nil: return ""
        }
    }

    private var dialogMessage: String {
        guard let s = status, let action = pendingAction else { return "" }
        switch action {
        case .applySession(let mb):
            let leftGB = max(0, (s.totalRAMMB - mb) / 1024)
            return "Sets iogpu.wired_limit_mb=\(mb) (\(mb / 1024) GB GPU ceiling, ~\(leftGB) GB left for macOS/CPU) until the next reboot. Use at your own risk."
        case .applyPersistent(let mb):
            let leftGB = max(0, (s.totalRAMMB - mb) / 1024)
            return "Applies iogpu.wired_limit_mb=\(mb) immediately (~ \(leftGB) GB left for macOS/CPU) and writes \(WiredLimitService.daemonPlistPath) so it persists across reboots. Use at your own risk."
        case .resetDefault:
            return "Resets iogpu.wired_limit_mb=0 (~75% macOS default) and removes \(WiredLimitService.daemonPlistPath)."
        }
    }

    private func resolvedTargetMB(status s: WiredLimitService.Status) -> Int {
        if let gb = reservePreset.reserveGB {
            return WiredLimitService.recommendedLimitMB(
                physicalRAMBytes: s.physicalRAMBytes, osReserveGB: gb)
        }
        let parsed = Int(customMBRaw.trimmingCharacters(in: .whitespaces))
            ?? WiredLimitService.recommendedLimitMB(physicalRAMBytes: s.physicalRAMBytes)
        return WiredLimitService.clampLimitMB(parsed, physicalRAMBytes: s.physicalRAMBytes)
    }

    private func refresh() async {
        let latest = await service.status()
        status = latest
        if customMBRaw.isEmpty {
            let initial = latest.persistedLimitMB
                ?? (latest.isCustomActive ? latest.currentWiredLimitMB : nil)
                ?? WiredLimitService.recommendedLimitMB(physicalRAMBytes: latest.physicalRAMBytes)
            customMBRaw = String(initial)
            let rec8 = WiredLimitService.recommendedLimitMB(physicalRAMBytes: latest.physicalRAMBytes, osReserveGB: 8)
            let rec12 = WiredLimitService.recommendedLimitMB(physicalRAMBytes: latest.physicalRAMBytes, osReserveGB: 12)
            let rec16 = WiredLimitService.recommendedLimitMB(physicalRAMBytes: latest.physicalRAMBytes, osReserveGB: 16)
            if initial == rec8 { reservePreset = .gb8 }
            else if initial == rec12 { reservePreset = .gb12 }
            else if initial == rec16 { reservePreset = .gb16 }
            else { reservePreset = .custom }
        }
        onStatusChanged(latest)
    }

    private func execute(_ action: PendingAction) async {
        busy = true
        errorMessage = nil
        infoMessage = nil
        defer { busy = false }
        do {
            switch action {
            case .applySession(let mb):
                let applied = try await service.applySessionOnly(limitMB: mb)
                infoMessage = "Applied iogpu.wired_limit_mb=\(applied) for this session."
            case .applyPersistent(let mb):
                let applied = try await service.applyPersistent(limitMB: mb)
                infoMessage = "Applied iogpu.wired_limit_mb=\(applied) and installed LaunchDaemon."
            case .resetDefault:
                try await service.resetToDefault()
                infoMessage = "Reset GPU wired limit to macOS default."
            }
            await refresh()
        } catch WiredLimitService.WiredLimitError.cancelled {
            // User cancelled the macOS authentication dialog — silent no-op.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
