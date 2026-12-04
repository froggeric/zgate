import Foundation
import Testing
@testable import ZGate

@Suite struct WiredLimitServiceTests {
    private let gib: UInt64 = 1_073_741_824

    @Test func recommendedLimitMatchesFormulaAndEnforcesOSReserveFloor() {
        // User's exact example: M3 Max 128 GB leaving 8 GB for OS/CPU → (128 - 8) * 1024 = 122880.
        #expect(WiredLimitService.recommendedLimitMB(physicalRAMBytes: 128 * gib, osReserveGB: 8) == 122_880)
        // M2 Max 96 GB leaving 8 GB for OS/CPU → (96 - 8) * 1024 = 90112.
        #expect(WiredLimitService.recommendedLimitMB(physicalRAMBytes: 96 * gib, osReserveGB: 8) == 90_112)
        // OS reserve never drops below 6 GB even if caller asks for 0 GB reserve.
        #expect(WiredLimitService.recommendedLimitMB(physicalRAMBytes: 128 * gib, osReserveGB: 0) == 124_928)
        #expect(WiredLimitService.clampLimitMB(130_000, physicalRAMBytes: 128 * gib) == 124_928)
        #expect(WiredLimitService.clampLimitMB(512, physicalRAMBytes: 128 * gib) == 4_096)
    }

    @Test func plistSerializationRoundTripsAndParsesLegacySysctlPlist() throws {
        let data = try WiredLimitService.plistData(limitMB: 122_880)
        #expect(WiredLimitService.parsePlistLimitMB(data) == 122_880)

        let xml = try #require(String(data: data, encoding: .utf8))
        #expect(xml.contains("<string>local.zgate.mac.wired-limit</string>"))
        #expect(xml.contains("<string>/usr/sbin/sysctl</string>"))
        #expect(xml.contains("<string>-w</string>"))
        #expect(xml.contains("<string>iogpu.wired_limit_mb=122880</string>"))
        #expect(xml.contains("<key>RunAtLoad</key>"))

        // Also parses a hand-authored `/Library/LaunchDaemons/sysctl.plist`.
        let handPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>sysctl</string>
          <key>ProgramArguments</key>
          <array>
            <string>/usr/sbin/sysctl</string>
            <string>-w</string>
            <string>iogpu.wired_limit_mb=90112</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
        </dict>
        </plist>
        """
        #expect(WiredLimitService.parsePlistLimitMB(Data(handPlist.utf8)) == 90_112)
    }

    @Test func sessionPersistentAndResetCommandsComposeSafelyViaSeams() async throws {
        final class Recorder: @unchecked Sendable {
            var scripts: [String] = []
            var stagedData: Data?
            var removedURLs: [URL] = []
        }
        let rec = Recorder()
        let legacyPlist = try WiredLimitService.plistData(limitMB: 81_920, label: "sysctl")

        let service = WiredLimitService(deps: .init(
            physicalRAMBytes: { 96 * 1_073_741_824 },
            readCurrentLimitMB: { 0 },
            readFile: { path in
                path == WiredLimitService.legacySysctlPlistPath ? legacyPlist : nil
            },
            writeStagingFile: { data, _ in rec.stagedData = data },
            removeFile: { url in rec.removedURLs.append(url) },
            runPrivilegedShell: { script in rec.scripts.append(script) }
        ))

        let status = await service.status()
        #expect(status.totalRAMGB == 96)
        #expect(!status.isCustomActive)
        #expect(status.defaultCeilingMB == 73_728)
        #expect(status.externalSysctlPlistLimitMB == 81_920)
        #expect(status.persistedLimitMB == 81_920)

        // Session apply clamps an unsafe value (98,000 MB on 96 GB → clamped to 92,160 MB = 90 GB).
        let sessionApplied = try await service.applySessionOnly(limitMB: 98_000)
        #expect(sessionApplied == 92_160)
        #expect(rec.scripts.last == "/usr/sbin/sysctl -w iogpu.wired_limit_mb=92160")

        // Persistent apply stages valid plist, installs root:wheel 0644, runs sysctl + launchctl, cleans staging.
        let persisted = try await service.applyPersistent(limitMB: 90_112)
        #expect(persisted == 90_112)
        #expect(rec.stagedData.flatMap(WiredLimitService.parsePlistLimitMB) == 90_112)
        #expect(rec.removedURLs.count == 1)
        let persistScript = try #require(rec.scripts.last)
        #expect(persistScript.contains("/usr/bin/install -o root -g wheel -m 644"))
        #expect(persistScript.contains(WiredLimitService.daemonPlistPath))
        #expect(persistScript.contains("iogpu.wired_limit_mb=90112"))
        #expect(persistScript.contains("/bin/launchctl bootstrap system"))

        // Reset restores iogpu.wired_limit_mb=0 and removes the daemon plist.
        try await service.resetToDefault()
        let resetScript = try #require(rec.scripts.last)
        #expect(resetScript.contains("iogpu.wired_limit_mb=0"))
        #expect(resetScript.contains("/bin/rm -f"))
    }
}
