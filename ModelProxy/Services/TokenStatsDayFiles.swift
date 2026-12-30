import Foundation

/// The day files of the statistics: `token-stats-<yyyy-MM-dd>.json`, one per day,
/// named after the local calendar day. Their names are dates, so a day is kept or
/// dropped by its name and the days compare as strings.
enum TokenStatsDayFiles {
    /// A day file stays this many days, today included.
    static let retentionDays = 90

    private static let prefix = "token-stats-"
    private static let suffix = ".json"

    private nonisolated(unsafe) static let formatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        return fmt
    }()

    /// Day arithmetic in the formatter's zone, so a clock change never skips a day.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        return calendar
    }()

    static func name(forDay day: String) -> String {
        prefix + day + suffix
    }

    static func url(forDay day: String, in directory: URL) -> URL {
        directory.appendingPathComponent(name(forDay: day))
    }

    /// The day a file name carries, when it is one of ours; nil for anything else,
    /// which is then never touched.
    static func day(fromFileName name: String) -> String? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let day = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else { return nil }
        return day
    }

    static func dayString(for date: Date) -> String {
        formatter.string(from: date)
    }

    /// The first day of a window of `dayCount` days that ends on `today`.
    static func firstDay(ofWindow dayCount: Int, endingOn today: String) -> String {
        let date = formatter.date(from: today) ?? calendar.startOfDay(for: Date())
        let first = calendar.date(byAdding: .day, value: 1 - dayCount, to: date) ?? date
        return formatter.string(from: first)
    }

    /// Deletes the day files before `firstDay` in `directory`. Best effort, like the
    /// writes: a file left behind costs disk, never a request.
    static func deleteDays(before firstDay: String, in directory: URL) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names {
            guard let day = day(fromFileName: name), day < firstDay else { continue }
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
