import Foundation

// MARK: - Playback log (batch 33)
//
// A tiny playback-only logger so a "won't play" report can be traced
// to the step that failed, instead of guessed at. Yuan asked for it
// 2026-12-11: playback only, last 3 days only.
//
// Shape:
// - Levels info / warn / error, each entry timestamped (to the
//   second) and tagged with a category (playback / resolve / player).
// - In-memory ring buffer (latest 500 entries) + one file per day
//   under Caches/xmgo-logs/log-YYYY-MM-DD.txt. The directory is
//   separate from xmgo-disk-cache and xmgo-image-cache, so the
//   account page's cache clearing never deletes logs.
// - Files older than 3 days are pruned at launch (AppLog.startUp,
//   called from XMGOApp.init) and again on first write per launch.
// - All state lives behind one serial queue, so the logger is safe
//   to call from the @MainActor engine and from the client's
//   background tasks alike. File reads are the source of truth for
//   the viewer (the buffer is empty after a restart, the files are
//   not), so a failure survives an app kill and can still be read.
//
// Privacy: never log passwords, tokens or full signed URLs. A URL is
// recorded as host + path + query parameter *names* only (no values);
// error text is scrubbed the same way, so a signed audio URL can
// never leak through an error description either.

enum AppLog {
    enum Level: String {
        case info
        case warn
        case error
    }

    enum Category: String {
        case playback
        case resolve
        case player
    }

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        let level: Level
        let category: Category
        let message: String
    }

    /// In-memory ring buffer cap. The files hold the full 3 days;
    /// the buffer is only the fast in-process copy.
    static let maxBufferEntries = 500
    /// Files kept: today + the two days before it.
    static let retentionDays = 3
    /// Viewer cap so a pathological day cannot stall the list.
    static let maxViewerEntries = 1000

    private static let queue = DispatchQueue(label: "xmgo.applog")
    private static var buffer: [Entry] = []
    private static var didPruneThisLaunch = false

    // MARK: - Public API

    /// Prunes files older than the retention window. Called once at
    /// launch from XMGOApp.init; also runs lazily on first write.
    static func startUp() {
        queue.async {
            pruneOldFilesLocked()
            didPruneThisLaunch = true
        }
    }

    static func info(_ category: Category, _ message: String) {
        log(level: .info, category: category, message)
    }

    static func warn(_ category: Category, _ message: String) {
        log(level: .warn, category: category, message)
    }

    static func error(_ category: Category, _ message: String) {
        log(level: .error, category: category, message)
    }

    static func log(level: Level, category: Category, _ message: String) {
        let entry = Entry(date: Date(), level: level, category: category,
                          message: sanitized(message))
        queue.async {
            if !didPruneThisLaunch {
                pruneOldFilesLocked()
                didPruneThisLaunch = true
            }
            buffer.append(entry)
            if buffer.count > maxBufferEntries {
                buffer.removeFirst(buffer.count - maxBufferEntries)
            }
            appendLineLocked(format(entry))
        }
    }

    /// All entries from the last 3 days, newest first. Reads the
    /// files (not the buffer) so entries survive an app restart.
    static func recentEntries() -> [Entry] {
        queue.sync { recentEntriesLocked() }
    }

    /// Error entries only, newest first.
    static func errorEntries() -> [Entry] {
        recentEntries().filter { $0.level == .error }
    }

    /// Export text: all entries from the last 3 days, oldest first
    /// (chronological order reads better in a shared file).
    static func exportText() -> String {
        queue.sync {
            recentEntriesLocked().reversed().map(format).joined(separator: "\n")
        }
    }

    /// Writes the export text to a temp file for ShareLink and
    /// returns its URL, or nil when the write fails. The file name
    /// carries today's date.
    static func prepareExportFile() -> URL? {
        let text = exportText()
        let name = "xmgo-log-\(dayString(Date())).txt"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    /// Deletes every log file and clears the buffer.
    static func clearAll() {
        queue.sync {
            buffer.removeAll()
            guard let dir = directory() else { return }
            guard let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return }
            for name in names where name.hasPrefix("log-") {
                try? FileManager.default.removeItem(
                    at: dir.appendingPathComponent(name))
            }
        }
    }

    // MARK: - Redaction

    /// Host + path + query parameter names only — values (tokens,
    /// signatures, ids) are dropped.
    static func redactURL(_ url: URL) -> String {
        var out = ""
        if let scheme = url.scheme { out += scheme + "://" }
        if let host = url.host { out += host }
        out += url.path
        if let query = url.query, !query.isEmpty {
            let names = query.split(separator: "&").compactMap {
                $0.split(separator: "=", maxSplits: 1).first.map(String.init)
            }
            if !names.isEmpty { out += "?" + names.joined(separator: "&") }
        }
        return out
    }

    /// One-line error detail without secrets: the Xmly error code
    /// (which is also the failing step) plus its message, or the
    /// NSError domain + code + description. Any URL embedded in the
    /// text is redacted first.
    static func errorDetail(_ error: Error) -> String {
        if let exception = error as? XmlyException {
            return "code=\(exception.code) \(scrubURLs(in: exception.message))"
        }
        let ns = error as NSError
        return "domain=\(ns.domain) code=\(ns.code) \(scrubURLs(in: ns.localizedDescription))"
    }

    /// Replaces any http(s) URL in free text with its redacted form.
    static func scrubURLs(in text: String) -> String {
        guard text.contains("http") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "https?://[^\\s\"'<>]+") else { return text }
        let range = NSRange(text.startIndex..., in: text)
        var result = text
        for match in regex.matches(in: text, range: range).reversed() {
            guard let matchRange = Range(match.range, in: text) else { continue }
            let raw = String(text[matchRange])
            if let url = URL(string: raw) {
                result.replaceSubrange(matchRange, with: redactURL(url))
            } else {
                result.replaceSubrange(matchRange, with: "<url>")
            }
        }
        return result
    }

    // MARK: - Internals (all run on `queue`)

    private static func directory() -> URL? {
        guard let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("xmgo-logs", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(for date: Date) -> URL? {
        guard let dir = directory() else { return nil }
        return dir.appendingPathComponent("log-\(dayString(date)).txt")
    }

    private static func appendLineLocked(_ line: String) {
        guard let url = fileURL(for: Date()) else { return }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                return
            }
        } else {
            try? data.write(to: url, options: [])
        }
    }

    private static func recentEntriesLocked() -> [Entry] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var all: [Entry] = []
        for back in 0..<retentionDays {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today),
                  let url = fileURL(for: day),
                  let text = try? String(contentsOf: url, encoding: .utf8)
            else { continue }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                if let entry = parse(String(line)) { all.append(entry) }
            }
        }
        all.sort { $0.date > $1.date }
        if all.count > maxViewerEntries {
            all.removeLast(all.count - maxViewerEntries)
        }
        return all
    }

    private static func pruneOldFilesLocked() {
        guard let dir = directory(),
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let cutoff = calendar.date(
            byAdding: .day, value: -(retentionDays - 1), to: today) else { return }
        for name in names where name.hasPrefix("log-") && name.hasSuffix(".txt") {
            let dayPart = name.dropFirst("log-".count).dropLast(".txt".count)
            guard let day = dayFormatter().date(from: String(dayPart)),
                  day < cutoff else { continue }
            try? FileManager.default.removeItem(
                at: dir.appendingPathComponent(name))
        }
    }

    // MARK: - Formatting

    private static func dayString(_ date: Date) -> String {
        dayFormatter().string(from: date)
    }

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func lineFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    /// `2026-12-11 18:42:33 [error] [player] message`
    private static func format(_ entry: Entry) -> String {
        "\(lineFormatter().string(from: entry.date)) [\(entry.level.rawValue)] [\(entry.category.rawValue)] \(entry.message)"
    }

    private static func parse(_ line: String) -> Entry? {
        guard line.count > 19 else { return nil }
        let dateText = String(line.prefix(19))
        guard let date = lineFormatter().date(from: dateText) else { return nil }
        let rest = line.dropFirst(19)
        let parts = rest.split(separator: "]", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let levelText = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " ["))
        let categoryText = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " ["))
        guard let level = Level(rawValue: levelText),
              let category = Category(rawValue: categoryText) else { return nil }
        let message = parts[2].trimmingCharacters(in: .whitespaces)
        return Entry(date: date, level: level, category: category, message: message)
    }

    /// One entry is one line: newlines inside a message would break
    /// the file format (and the parser), so they become spaces.
    private static func sanitized(_ message: String) -> String {
        message.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
