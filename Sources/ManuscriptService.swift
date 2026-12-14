import CommonCrypto
import Foundation

// MARK: - AI manuscript service (batch 46)
//
// Probe round 2 identified the official synced AI manuscript:
// the decrypted baseInfo payload's trackInfo carries
// `playAIDocUrl`, a signed audiopay CDN .txt. This service
// fetches that URL fresh per track (XmlyClient.aiDocURL),
// downloads the file straight from the CDN, and parses it
// tolerantly — the exact txt format is not yet confirmed on
// device, so the parser tries JSON, JSON lines, LRC, SRT and
// plain timed lines before falling back to untimed paragraphs.
// Parsed content is cached in memory per track; the signed URL
// itself is never cached (it expires).

/// A parsed manuscript: timed lines when a timeline was
/// recognized, otherwise plain paragraphs with start 0.
struct ManuscriptContent {
    let lines: [TimedLine]
    let timed: Bool
    /// First 2000 characters of the source text (diagnostics).
    let rawHead: String
}

/// One timed manuscript line: start offset in seconds + text.
/// (Moved here from the probe in batch 55 when the probe page
/// was deleted; the production parsers below own it now.)
struct TimedLine: Equatable {
    let start: Double
    let text: String
    /// End of the line in seconds when known (AIDoc JSON).
    var end: Double? = nil
    /// Word-level pieces for karaoke highlighting (AIDoc JSON
    /// wordPieces); empty for other formats.
    var words: [TimedWord] = []
}

/// One word piece of an AIDoc line (batch 54).
struct TimedWord: Equatable {
    let start: Double
    let end: Double
    let text: String
}

enum ManuscriptServiceError: Error {
    case downloadFailed(String)
}

@MainActor
enum ManuscriptService {
    private static var cache: [String: ManuscriptContent] = [:]

    /// Fetches and parses the AI manuscript for a track.
    /// Returns nil when the track has no AI manuscript
    /// (playAIDocUrl missing/empty); throws on network or
    /// download failure so the UI can offer a retry. A
    /// downloaded file that yields no timed lines still
    /// returns content (untimed paragraphs), never nil.
    static func fetchManuscript(trackId: String,
                                services: AppServices) async throws -> ManuscriptContent? {
        if let cached = cache[trackId] { return cached }
        let client = try services.makeClient()
        guard let url = try await client.aiDocURL(trackId: trackId) else {
            return nil
        }
        let download = try await downloadText(from: url)
        // Batch 54: the txt is hex-encoded DES/ECB ciphertext.
        // The key was recovered from the official Android app
        // (EncryptUtil key "read_asr_track_key" =
        // "xmly&asr&track&2022@#$%^&", DES uses its first 8
        // bytes) and verified against a device-downloaded file:
        // the plaintext is the AIDoc JSON timeline.
        var text = download.text
        if looksLikeHexCiphertext(text) {
            guard let decrypted = decryptAIDoc(text) else {
                throw ManuscriptServiceError.downloadFailed(
                    "文稿解密失败，请重试")
            }
            text = decrypted
        }
        let content = parse(text)
        cache[trackId] = content
        return content
    }

    /// DES/ECB/PKCS7 decrypt of the hex-encoded AIDoc file.
    /// Returns the UTF-8 plaintext, or nil when the hex or
    /// the decryption does not check out.
    static func decryptAIDoc(_ hexText: String) -> String? {
        let trimmed = hexText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count % 2 == 0 else { return nil }
        var cipher = Data()
        cipher.reserveCapacity(trimmed.count / 2)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else {
                return nil
            }
            cipher.append(byte)
            index = next
        }
        let key = Array("xmly&asr".utf8)
        let capacity = cipher.count + kCCBlockSizeDES
        var out = [UInt8](repeating: 0, count: capacity)
        var outLength = 0
        let status = CCCrypt(
            CCOperation(kCCDecrypt),
            CCAlgorithm(kCCAlgorithmDES),
            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            key, key.count,
            nil,
            [UInt8](cipher), cipher.count,
            &out, capacity,
            &outLength)
        guard status == kCCSuccess else { return nil }
        return String(bytes: Array(out[..<outLength]), encoding: .utf8)
    }

    /// True when the text is one long hex string (the AIDoc
    /// ciphertext shape seen on device), as opposed to any
    /// readable manuscript format.
    static func looksLikeHexCiphertext(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1000 else { return false }
        let hexCount = trimmed.reduce(0) { count, ch in
            count + (ch.isHexDigit ? 1 : 0)
        }
        return Double(hexCount) / Double(trimmed.count) > 0.95
    }

    /// Plain CDN download: no Ximalaya cookies or signing
    /// headers (the URL's own signature authorizes it), system
    /// default UA, 20s timeout, 2xx only. Also used by probe
    /// candidate s, which reports the raw outcome.
    static func downloadText(from url: URL) async throws -> (status: Int, text: String) {
        // Batch 48: try the URL as given (https after the
        // aiDocURL upgrade); on a transport-level failure fall
        // back to the cleartext variant, which the xmcdn.com
        // ATS exception in Info.plist permits. HTTP status
        // errors are final (an expired signature will not heal
        // by switching scheme).
        var candidates = [url]
        if url.scheme == "https",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "http"
            if let fallback = components.url { candidates.append(fallback) }
        }
        var lastError: Error?
        for candidate in candidates {
            do {
                return try await downloadOnce(from: candidate)
            } catch let error as ManuscriptServiceError {
                throw error
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ManuscriptServiceError.downloadFailed("文稿下载失败，请重试")
    }

    private static func downloadOnce(from url: URL) async throws -> (status: Int, text: String) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ManuscriptServiceError.downloadFailed("文稿下载失败，请重试")
        }
        guard (200...299).contains(http.statusCode) else {
            // A 403/404 here most likely means the signed URL
            // expired between fetching it and downloading;
            // retrying re-fetches a fresh URL.
            throw ManuscriptServiceError.downloadFailed(
                "文稿下载失败（HTTP \(http.statusCode)），请重试")
        }
        if data.count > 4 * 1024 * 1024 {
            throw ManuscriptServiceError.downloadFailed("文稿文件过大，无法打开")
        }
        return (http.statusCode, decodeText(data))
    }

    private static func decodeText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let gbEncoding = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let gb = String(data: data, encoding: gbEncoding) { return gb }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Parsing

    /// Tolerant parse, in order: JSON (objects/arrays with a
    /// numeric time field + a text field, incl. data/lines/
    /// segments wrappers and manuscript strings carrying LRC),
    /// JSON lines, LRC, SRT, plain timed lines, then untimed
    /// paragraphs. Never fails: worst case is the raw text.
    static func parse(_ text: String) -> ManuscriptContent {
        let rawHead = String(text.prefix(2000))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Batch 54: the decrypted AIDoc shape — an array of
        // {start, end, text, wordPieces: [{start, end, word}]}
        // with millisecond times. Parsed specifically so the
        // word pieces stay attached to their sentence instead
        // of becoming one-character lines of their own.
        if trimmed.hasPrefix("["), let lines = parseAIDoc(text), !lines.isEmpty {
            return ManuscriptContent(lines: lines, timed: true, rawHead: rawHead)
        }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
            if let lines = parseJSON(text), !lines.isEmpty {
                return ManuscriptContent(lines: lines, timed: true, rawHead: rawHead)
            }
        }
        if let lines = parseJSONLines(text), !lines.isEmpty {
            return ManuscriptContent(lines: lines, timed: true, rawHead: rawHead)
        }
        let lrc = parseLRC(text)
        if !lrc.isEmpty {
            return ManuscriptContent(lines: lrc, timed: true, rawHead: rawHead)
        }
        if let lines = parseSRT(text), !lines.isEmpty {
            return ManuscriptContent(lines: lines, timed: true, rawHead: rawHead)
        }
        if let lines = parseTimedLines(text), !lines.isEmpty {
            return ManuscriptContent(lines: lines, timed: true, rawHead: rawHead)
        }
        return ManuscriptContent(lines: paragraphs(text), timed: false, rawHead: rawHead)
    }

    // MARK: AIDoc JSON (batch 54)

    /// Formats a line start as m:ss for the manuscript page.
    static func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// LRC parser (moved from the probe in batch 55): lines
    /// with one or more [mm:ss.xx] stamps; at least two
    /// distinct lines must survive normalization.
    private static func parseLRC(_ text: String) -> [TimedLine] {
        var lines: [TimedLine] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = String(rawLine)
            var stamps: [Double] = []
            while rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let inside = String(rest[rest.index(after: rest.startIndex)..<close])
                guard let stamp = lrcStamp(inside) else { break }
                stamps.append(stamp)
                rest = String(rest[rest.index(after: close)...])
            }
            let lyric = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            if stamps.isEmpty || lyric.isEmpty { continue }
            for stamp in stamps {
                lines.append(TimedLine(start: stamp, text: lyric))
            }
        }
        return normalizedLRC(lines)
    }

    private static func lrcStamp(_ inside: String) -> Double? {
        let parts = inside.split(separator: ":")
        if parts.count == 2 {
            guard let minutes = Double(parts[0]),
                  let seconds = Double(parts[1]) else { return nil }
            return minutes * 60 + seconds
        }
        if parts.count == 3 {
            guard let hours = Double(parts[0]),
                  let minutes = Double(parts[1]),
                  let seconds = Double(parts[2]) else { return nil }
            return hours * 3600 + minutes * 60 + seconds
        }
        return nil
    }

    private static func normalizedLRC(_ lines: [TimedLine]) -> [TimedLine] {
        if lines.count < 2 { return [] }
        let sorted = lines.sorted { $0.start < $1.start }
        var unique: [TimedLine] = []
        for line in sorted {
            if let last = unique.last, last.start == line.start, last.text == line.text {
                continue
            }
            unique.append(line)
        }
        return unique.count >= 2 ? unique : []
    }

    private static func parseAIDoc(_ text: String) -> [TimedLine]? {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self,
                                                      from: Data(text.utf8)),
              let items = decoded.arrayValue else { return nil }
        var lines: [TimedLine] = []
        for item in items {
            guard let map = item.objectValue,
                  let startMs = map["start"]?.doubleValue,
                  let lineText = map["text"]?.stringValue?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !lineText.isEmpty else { continue }
            var words: [TimedWord] = []
            if let pieces = map["wordPieces"]?.arrayValue {
                for piece in pieces {
                    guard let pieceMap = piece.objectValue,
                          let wordStart = pieceMap["start"]?.doubleValue,
                          let wordEnd = pieceMap["end"]?.doubleValue,
                          let word = pieceMap["word"]?.stringValue,
                          !word.isEmpty else { continue }
                    words.append(TimedWord(start: wordStart / 1000,
                                           end: wordEnd / 1000,
                                           text: word))
                }
            }
            lines.append(TimedLine(
                start: startMs / 1000,
                text: lineText,
                end: map["end"]?.doubleValue.map { $0 / 1000 },
                words: words))
        }
        let normalizedLines = normalized(lines)
        return normalizedLines.isEmpty ? nil : normalizedLines
    }

    // MARK: JSON

    private static let timeKeys = [
        "start", "begin", "time", "startTime", "beginTime",
        "start_time", "begin_time", "bt", "offset", "timestamp",
        "startMs", "beginMs", "start_ms", "begin_ms",
    ]
    private static let textKeys = [
        "text", "content", "sentence", "line", "lyric",
        "words", "word", "txt",
    ]

    private static func parseJSON(_ text: String) -> [TimedLine]? {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self,
                                                      from: Data(text.utf8))
        else { return nil }
        var collected: [TimedLine] = []
        collectTimed(decoded, depth: 0, into: &collected)
        let lines = normalized(collected)
        if !lines.isEmpty { return lines }
        // A manuscript string field may itself carry LRC/SRT.
        var strings: [String] = []
        collectStrings(decoded, depth: 0, into: &strings)
        for string in strings {
            let lrc = parseLRC(string)
            if !lrc.isEmpty { return lrc }
            if let srt = parseSRT(string), !srt.isEmpty { return srt }
            if let plain = parseTimedLines(string), !plain.isEmpty { return plain }
        }
        return nil
    }

    private static func parseJSONLines(_ text: String) -> [TimedLine]? {
        var collected: [TimedLine] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("{"), line.hasSuffix("}"),
                  let decoded = try? JSONDecoder().decode(JSONValue.self,
                                                          from: Data(line.utf8)),
                  let map = decoded.objectValue,
                  let timed = timedLine(from: map)
            else { continue }
            collected.append(timed)
        }
        let lines = normalized(collected)
        return lines.isEmpty ? nil : lines
    }

    private static func collectTimed(_ value: JSONValue, depth: Int,
                                     into out: inout [TimedLine]) {
        if depth > 8 || out.count >= 5000 { return }
        switch value {
        case .object(let map):
            if let line = timedLine(from: map) {
                out.append(line)
            }
            for child in map.values {
                collectTimed(child, depth: depth + 1, into: &out)
            }
        case .array(let list):
            for child in list {
                collectTimed(child, depth: depth + 1, into: &out)
            }
        case .null, .bool, .number, .string:
            return
        }
    }

    private static func timedLine(from map: [String: JSONValue]) -> TimedLine? {
        var start: Double?
        for key in timeKeys {
            if let value = map[key]?.doubleValue {
                start = value
                break
            }
            // Times sometimes arrive as numeric strings.
            if let text = map[key]?.stringValue, let value = Double(text) {
                start = value
                break
            }
        }
        var text: String?
        for key in textKeys {
            if let value = map[key]?.stringValue {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    text = trimmed
                    break
                }
            }
            // Word-level shapes: "words": [{"text": ...}, ...]
            // or a plain string array — join the pieces.
            if let list = map[key]?.arrayValue {
                var pieces: [String] = []
                for item in list {
                    if let piece = item.stringValue {
                        pieces.append(piece)
                    } else if let inner = item.objectValue {
                        for innerKey in textKeys {
                            if let piece = inner[innerKey]?.stringValue {
                                pieces.append(piece)
                                break
                            }
                        }
                    }
                }
                let joined = pieces.joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty {
                    text = joined
                    break
                }
            }
        }
        guard let rawStart = start, let lineText = text else { return nil }
        // Values past a day in seconds are milliseconds.
        let seconds = rawStart > 86_400 ? rawStart / 1000 : rawStart
        if seconds < 0 || seconds > 86_400 { return nil }
        return TimedLine(start: seconds, text: lineText)
    }

    private static func collectStrings(_ value: JSONValue, depth: Int,
                                       into out: inout [String]) {
        if depth > 6 || out.count >= 12 { return }
        switch value {
        case .object(let map):
            for child in map.values {
                collectStrings(child, depth: depth + 1, into: &out)
            }
        case .array(let list):
            for child in list.prefix(20) {
                collectStrings(child, depth: depth + 1, into: &out)
            }
        case .string(let text):
            if text.count >= 40 { out.append(text) }
        case .null, .bool, .number:
            return
        }
    }

    // MARK: SRT

    private static func parseSRT(_ text: String) -> [TimedLine]? {
        var lines: [TimedLine] = []
        let blocks = text.components(separatedBy: "\n\n")
        for block in blocks {
            let rows = block.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let timeIndex = rows.firstIndex(where: { $0.contains("-->") }),
                  let start = srtStart(rows[timeIndex])
            else { continue }
            let body = rows[(timeIndex + 1)...].joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            if !body.isEmpty {
                lines.append(TimedLine(start: start, text: body))
            }
        }
        let normalizedLines = normalized(lines)
        return normalizedLines.isEmpty ? nil : normalizedLines
    }

    private static func srtStart(_ line: String) -> Double? {
        guard let arrow = line.range(of: "-->") else { return nil }
        let stamp = line[..<arrow.lowerBound]
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let parts = stamp.split(separator: ":")
        if parts.count == 3 {
            guard let hours = Double(parts[0]),
                  let minutes = Double(parts[1]),
                  let seconds = Double(parts[2]) else { return nil }
            return hours * 3600 + minutes * 60 + seconds
        }
        if parts.count == 2 {
            guard let minutes = Double(parts[0]),
                  let seconds = Double(parts[1]) else { return nil }
            return minutes * 60 + seconds
        }
        return nil
    }

    // MARK: Plain timed lines

    /// Lines shaped "start end text", "start|end|text" or
    /// "start,end,text" (seconds or milliseconds). Accepted
    /// only when at least three lines match and the starts are
    /// mostly non-decreasing, so numbered prose is not mistaken
    /// for a timeline.
    private static func parseTimedLines(_ text: String) -> [TimedLine]? {
        var lines: [TimedLine] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let timed = timedLine(fromPlain: line) {
                lines.append(timed)
            }
        }
        if lines.count < 3 { return nil }
        var nonDecreasing = 0
        for index in 1..<lines.count where lines[index].start >= lines[index - 1].start {
            nonDecreasing += 1
        }
        if Double(nonDecreasing) < Double(lines.count - 1) * 0.8 { return nil }
        let normalizedLines = normalized(lines)
        return normalizedLines.isEmpty ? nil : normalizedLines
    }

    private static func timedLine(fromPlain line: String) -> TimedLine? {
        for separator in ["|", ","] {
            let parts = line.components(separatedBy: separator)
            if parts.count >= 3,
               let start = Double(parts[0].trimmingCharacters(in: .whitespaces)),
               Double(parts[1].trimmingCharacters(in: .whitespaces)) != nil {
                let body = parts[2...].joined(separator: separator)
                    .trimmingCharacters(in: .whitespaces)
                if !body.isEmpty { return makeLine(start: start, text: body) }
            }
        }
        let tokens = line.split(separator: " ", maxSplits: 2,
                                omittingEmptySubsequences: true)
        if tokens.count == 3,
           let start = Double(tokens[0]),
           Double(tokens[1]) != nil {
            let body = String(tokens[2]).trimmingCharacters(in: .whitespaces)
            if !body.isEmpty { return makeLine(start: start, text: body) }
        }
        return nil
    }

    private static func makeLine(start: Double, text: String) -> TimedLine? {
        let seconds = start > 86_400 ? start / 1000 : start
        if seconds < 0 || seconds > 86_400 { return nil }
        return TimedLine(start: seconds, text: text)
    }

    // MARK: Fallback

    private static func paragraphs(_ text: String) -> [TimedLine] {
        var blocks = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if blocks.count <= 1 {
            blocks = text.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return blocks.prefix(5000).map { TimedLine(start: 0, text: $0) }
    }

    /// Sorts by start, drops exact duplicates, and requires at
    /// least two lines (same bar as the probe parser).
    private static func normalized(_ lines: [TimedLine]) -> [TimedLine] {
        if lines.count < 2 { return [] }
        let sorted = lines.sorted { $0.start < $1.start }
        var unique: [TimedLine] = []
        for line in sorted {
            if let last = unique.last, last.start == line.start, last.text == line.text {
                continue
            }
            unique.append(line)
        }
        return unique.count >= 2 ? unique : []
    }
}
