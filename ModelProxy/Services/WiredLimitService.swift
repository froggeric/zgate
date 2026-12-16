import Foundation

/// Reads and configures macOS's Apple Silicon GPU wired memory ceiling
/// (`iogpu.wired_limit_mb`), either for the current boot session (`sysctl -w`)
/// or persistently across reboots via `/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist`.
///
/// All subprocess and filesystem hooks route through `Deps` so unit tests never
/// invoke `osascript`, `sysctl -w`, or touch `/Library/LaunchDaemons`.
nonisolated struct WiredLimitService: Sendable {
    static let daemonLabel = "local.zgate.mac.wired-limit"
    static let daemonPlistPath = "/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist"
    /// User-authored LaunchDaemon path commonly shared in community guides;
    /// inspected read-only so ZGate reports existing persistent setups truthfully.
    static let legacySysctlPlistPath = "/Library/LaunchDaemons/sysctl.plist"
    static let minimumOSReserveGB = 6
    static let defaultOSReserveGB = 8
    static let minimumWiredLimitMB = 4096

    struct Status: Equatable, Sendable {
        let physicalRAMBytes: UInt64
        /// Live kernel value (`0` = macOS default ~75% wired limit).
        let currentWiredLimitMB: Int
        /// Value persisted in ZGate's LaunchDaemon plist, if present.
        let zgatePersistedLimitMB: Int?
        /// Value persisted in `/Library/LaunchDaemons/sysctl.plist`, if present.
        let externalSysctlPlistLimitMB: Int?

        var totalRAMMB: Int { Int(physicalRAMBytes / 1_048_576) }
        var totalRAMGB: Int { Int(physicalRAMBytes / 1_073_741_824) }
        var defaultCeilingMB: Int { Int(Double(totalRAMMB) * 0.75) }
        var effectiveLimitMB: Int { currentWiredLimitMB > 0 ? currentWiredLimitMB : defaultCeilingMB }
        var isCustomActive: Bool { currentWiredLimitMB > 0 }
        var persistedLimitMB: Int? { zgatePersistedLimitMB ?? externalSysctlPlistLimitMB }
    }

    enum WiredLimitError: LocalizedError, Equatable, Sendable {
        case cancelled
        case plistEncodingFailed
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled:
                return nil
            case .plistEncodingFailed:
                return "Could not serialize the LaunchDaemon property list."
            case .commandFailed(let detail):
                return detail.isEmpty ? "Administrator command failed." : detail
            }
        }
    }

    struct Deps: Sendable {
        var physicalRAMBytes: @Sendable () -> UInt64 = {
            ProcessInfo.processInfo.physicalMemory
        }
        var readCurrentLimitMB: @Sendable () async -> Int = {
            await WiredLimitService.readSysctlWiredLimitMB()
        }
        var readFile: @Sendable (String) -> Data? = { path in
            try? Data(contentsOf: URL(fileURLWithPath: path))
        }
        var writeStagingFile: @Sendable (Data, URL) throws -> Void = { data, url in
            try data.write(to: url, options: .atomic)
        }
        var removeFile: @Sendable (URL) -> Void = { url in
            try? FileManager.default.removeItem(at: url)
        }
        var runPrivilegedShell: @Sendable (String) async throws -> Void = { script in
            try await WiredLimitService.runAdminShellScript(script)
        }
    }

    var deps = Deps()

    // MARK: - Pure calculations & plist helpers

    /// Recommended `(totalGB - osReserveGB) * 1024` MB, enforcing at least
    /// `minimumOSReserveGB` (6 GiB) for macOS + CPU tasks.
    /// Example: 128 GB Mac with 8 GB reserve → `(128 - 8) * 1024 = 122880`.
    static func recommendedLimitMB(physicalRAMBytes: UInt64, osReserveGB: Int = defaultOSReserveGB) -> Int {
        let safeReserveGB = max(minimumOSReserveGB, osReserveGB)
        let totalMB = Int(physicalRAMBytes / 1_048_576)
        return max(minimumWiredLimitMB, totalMB - safeReserveGB * 1024)
    }

    /// Live `iogpu.wired_limit_mb` read on the calling thread (`0` = macOS's
    /// default), for callers that cannot await `readSysctlWiredLimitMB()`.
    /// The kernel stores an int; an 8-byte zeroed buffer reads it on this
    /// little-endian platform whether the OID is 32 or 64 bits wide.
    static func liveWiredLimitMB() -> Int {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname("iogpu.wired_limit_mb", &value, &size, nil, 0) == 0 else { return 0 }
        return max(0, Int(value))
    }

    static func maximumSafeLimitMB(physicalRAMBytes: UInt64) -> Int {
        recommendedLimitMB(physicalRAMBytes: physicalRAMBytes, osReserveGB: minimumOSReserveGB)
    }

    static func clampLimitMB(_ requestedMB: Int, physicalRAMBytes: UInt64) -> Int {
        let maxMB = maximumSafeLimitMB(physicalRAMBytes: physicalRAMBytes)
        return min(max(minimumWiredLimitMB, requestedMB), maxMB)
    }

    /// Generates an Apple XML property list configuring `iogpu.wired_limit_mb` at boot.
    static func plistData(limitMB: Int, label: String = daemonLabel) throws -> Data {
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [
                "/usr/sbin/sysctl",
                "-w",
                "iogpu.wired_limit_mb=\(limitMB)",
            ],
            "RunAtLoad": true,
        ]
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: dict, format: .xml, options: 0)
        } catch {
            throw WiredLimitError.plistEncodingFailed
        }
    }

    /// Extracts `iogpu.wired_limit_mb=<N>` (or legacy `debug.iogpu.wired_limit_mb=<N>`)
    /// from a LaunchDaemon plist's `ProgramArguments`.
    static func parsePlistLimitMB(_ data: Data) -> Int? {
        guard let obj = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil) as? [String: Any],
              let args = obj["ProgramArguments"] as? [String] else { return nil }
        for arg in args {
            for prefix in ["iogpu.wired_limit_mb=", "debug.iogpu.wired_limit_mb="] {
                if arg.hasPrefix(prefix),
                   let value = Int(arg.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)) {
                    return value
                }
            }
        }
        return nil
    }

    /// Copyable CLI snippet for users who prefer running the commands in Terminal.
    static func manualTerminalCommands(limitMB: Int) -> String {
        """
        # Immediate (current boot session):
        sudo /usr/sbin/sysctl -w iogpu.wired_limit_mb=\(limitMB)

        # Verify:
        /usr/sbin/sysctl iogpu.wired_limit_mb
        """
    }

    // MARK: - Operations

    func status() async -> Status {
        let ram = deps.physicalRAMBytes()
        let live = await deps.readCurrentLimitMB()
        let zgatePlist = deps.readFile(Self.daemonPlistPath).flatMap(Self.parsePlistLimitMB)
        let legacyPlist = deps.readFile(Self.legacySysctlPlistPath).flatMap(Self.parsePlistLimitMB)
        return Status(
            physicalRAMBytes: ram,
            currentWiredLimitMB: live,
            zgatePersistedLimitMB: zgatePlist,
            externalSysctlPlistLimitMB: legacyPlist)
    }

    /// Applies `iogpu.wired_limit_mb` immediately until the next reboot.
    @discardableResult
    func applySessionOnly(limitMB: Int) async throws -> Int {
        let clamped = Self.clampLimitMB(limitMB, physicalRAMBytes: deps.physicalRAMBytes())
        let cmd = "/usr/sbin/sysctl -w iogpu.wired_limit_mb=\(clamped)"
        try await deps.runPrivilegedShell(cmd)
        return clamped
    }

    /// Installs `/Library/LaunchDaemons/local.zgate.mac.wired-limit.plist` (`root:wheel`, `0644`),
    /// applies the kernel value immediately (no reboot needed to take effect now),
    /// and registers the LaunchDaemon so it persists across reboots.
    @discardableResult
    func applyPersistent(limitMB: Int) async throws -> Int {
        let clamped = Self.clampLimitMB(limitMB, physicalRAMBytes: deps.physicalRAMBytes())
        let data = try Self.plistData(limitMB: clamped)
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("zgate-wired-limit-\(UUID().uuidString).plist")
        try deps.writeStagingFile(data, staging)
        defer { deps.removeFile(staging) }

        let stagedQuoted = Self.shellSingleQuoted(staging.path)
        let targetQuoted = Self.shellSingleQuoted(Self.daemonPlistPath)
        let script = [
            "/usr/bin/install -o root -g wheel -m 644 \(stagedQuoted) \(targetQuoted)",
            "/usr/sbin/sysctl -w iogpu.wired_limit_mb=\(clamped)",
            "(/bin/launchctl bootout system/\(Self.daemonLabel) >/dev/null 2>&1 || true)",
            "/bin/launchctl bootstrap system \(targetQuoted)",
        ].joined(separator: " && ")
        try await deps.runPrivilegedShell(script)
        return clamped
    }

    /// Resets `iogpu.wired_limit_mb=0` (macOS default ~75%) and removes ZGate's LaunchDaemon.
    func resetToDefault() async throws {
        let targetQuoted = Self.shellSingleQuoted(Self.daemonPlistPath)
        let script = [
            "/usr/sbin/sysctl -w iogpu.wired_limit_mb=0",
            "(/bin/launchctl bootout system/\(Self.daemonLabel) >/dev/null 2>&1 || true)",
            "/bin/rm -f \(targetQuoted)",
        ].joined(separator: " && ")
        try await deps.runPrivilegedShell(script)
    }

    // MARK: - System helpers

    static func shellSingleQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptStringLiteral(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func readSysctlWiredLimitMB() async -> Int {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
            p.arguments = ["-n", "iogpu.wired_limit_mb"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return 0 }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  let val = Int(text) else { return 0 }
            return max(0, val)
        }.value
    }

    private static func runAdminShellScript(_ script: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            let expr = "do shell script \(appleScriptStringLiteral(script)) with administrator privileges"
            p.arguments = ["-e", expr]
            let errPipe = Pipe()
            p.standardOutput = FileHandle.nullDevice
            p.standardError = errPipe
            try p.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus != 0 else { return }
            let errText = (String(data: errData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if errText.contains("(-128)") || errText.lowercased().contains("user canceled") {
                throw WiredLimitError.cancelled
            }
            throw WiredLimitError.commandFailed(errText)
        }.value
    }
}
