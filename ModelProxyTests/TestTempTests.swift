import Foundation
import Testing
@testable import ZGate

/// The sweep behind `.removedAtTestExit`: what the exit hook removes.
@Suite struct TestTempTests {

    @Test func aMarkedPathIsRememberedAndReturned() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zgate-test-temp-\(UUID().uuidString)", isDirectory: true)
        let marked = url.removedAtTestExit
        #expect(marked == url)
        #expect(TestTemp.markedPaths.contains(url))
    }

    @Test func removeTakesAPathWithWhatItHoldsAndForgivesAMissingOne() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("zgate-test-temp-\(UUID().uuidString)", isDirectory: true)
            .removedAtTestExit
        try fm.createDirectory(at: dir.appendingPathComponent("nested/bin"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("nested/bin/stub.sh"))
        let missing = fm.temporaryDirectory
            .appendingPathComponent("zgate-test-temp-\(UUID().uuidString)")
        TestTemp.remove([missing])
        #expect(!fm.fileExists(atPath: missing.path))
        TestTemp.remove([dir])
        #expect(!fm.fileExists(atPath: dir.path))
    }
}
