import Foundation

/// Paths the tests create under the temp directory, removed when the test
/// process ends.
///
/// Swift Testing has no teardown hook and the temp directory is shared with
/// every other process, so nothing else removes these paths: the suites left
/// about 4,700 entries in nine days (2026-12-23 to 2026-12-31). A new path
/// under the temp directory ends with `.removedAtTestExit`. A normal exit
/// and `exit(_:)` run the sweep; a signal does not.
enum TestTemp {}

nonisolated extension TestTemp {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var marked: [URL] = []
    nonisolated(unsafe) private static var exitHookInstalled = false

    /// The paths marked so far, oldest first.
    static var markedPaths: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return marked
    }

    /// Marks `url` for removal when the test process ends and returns it.
    /// The path need not exist yet.
    static func removeAtExit(_ url: URL) -> URL {
        lock.lock()
        defer { lock.unlock() }
        marked.append(url)
        if !exitHookInstalled {
            exitHookInstalled = true
            atexit { TestTemp.removeMarkedPaths() }
        }
        return url
    }

    /// Removes every marked path; the exit hook calls it.
    static func removeMarkedPaths() {
        lock.lock()
        let paths = marked
        marked.removeAll()
        lock.unlock()
        remove(paths)
    }

    /// Removes each of `urls` with what it holds; a missing one is fine.
    static func remove(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

extension URL {
    /// This path, marked for removal when the test process ends.
    var removedAtTestExit: URL { TestTemp.removeAtExit(self) }
}
