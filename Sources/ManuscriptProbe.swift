import SwiftUI

// MARK: - Manuscript probe (batch 43, round 2 in batch 44)
//
// Round 1 on device (logged in): track/simple's draft stayed
// empty with no lyric field, POST /mobile/track/subtitle answered
// Tomcat 405 (path exists, POST unsupported), the full-query GET
// answered 400 signed and unsigned alike, the v1/v2 subtitle
// paths 404'd, and /mobile/track/<id> carried no manuscript.
// Round 2 (candidates i–r) varies the parameter shape, dumps the
// decrypted baseInfo play payload for a full field scan, tries
// the play/manuscript spellings, an iOS UA, and a uid parameter.
//
// Round 2 identified the endpoint (batch 46): the baseInfo
// dump's trackInfo carries `playAIDocUrl`, a signed audiopay
// CDN .txt — the official AI manuscript file. The subtitle
// paths all stayed 400. Candidate s now exercises the
// production path (ManuscriptService) and dumps the txt's
// real shape so the format can be confirmed from the report.
//
// The official client's synced AI manuscript （逐句高亮文稿） comes
// from an endpoint no third-party client has published yet.
// Anonymous probing from the dev machine found nothing: the known
// manuscript fields (trackInfo.lyric / draft) come back empty
// without an account, and the candidate subtitle routes only
// answer signed, logged-in requests. This probe therefore runs
// on-device: with the user's own logged-in session it tries each
// candidate endpoint once, records the raw status + body head,
// and best-effort parses any timed segments it finds. The report
// is exportable so the endpoint can be identified from evidence
// instead of guesses. Diagnostic only — playback is untouched,
// and every request goes through XmlyClient.probeRawRequest,
// which shares the normal whitelist and signing construction.

/// One timed manuscript line: start offset in seconds + text.
struct TimedLine: Equatable {
    let start: Double
    let text: String
}

/// The recorded outcome of one candidate endpoint.
struct ProbeResult: Identifiable {
    let id = UUID()
    let name: String
    let requestDescription: String
    let statusText: String
    let byteCount: Int
    let summary: String
    let keysText: String
    /// First 300 characters of the body, URL-scrubbed (row display).
    let headText: String
    /// First 2000 characters of the body, URL-scrubbed (detail/export).
    let rawHead: String
    let timedLines: [TimedLine]
}

@MainActor
@Observable
final class ManuscriptProbeRunner {
    private(set) var results: [ProbeResult] = []
    private(set) var isRunning = false
    private(set) var finished = false
    /// Timed lines from the first candidate that produced any.
    private(set) var timedLines: [TimedLine] = []
    private(set) var timedSourceName = ""

    private struct Candidate {
        let name: String
        let method: String
        let origin: String
        let path: String
        let query: [(String, String)]
        let data: [String: JSONValue]?
        let account: Bool
        let signed: Bool
        let form: Bool
        let note: String
        // Batch 44 (round 2) extensions, defaulted so the round-1
        // candidates above stay as written.
        /// Explicit User-Agent override (candidate q).
        var userAgent: String? = nil
        /// Append the recursive manuscript-key scan (candidates l/m).
        var deepScan: Bool = false
        /// Run the encrypted baseInfo exchange instead of a plain
        /// raw request (candidate l).
        var baseInfoDump: Bool = false
        /// When set, the candidate is not sent; the reason is
        /// recorded as its result (candidate r without a uid).
        var skipReason: String? = nil
        // Batch 46 extension.
        /// Fetch playAIDocUrl via baseInfo, download the AI
        /// manuscript txt and parse it (candidate s).
        var aiDoc: Bool = false
    }

    func run(track: Track, services: AppServices) async {
        if isRunning { return }
        isRunning = true
        finished = false
        results = []
        timedLines = []
        timedSourceName = ""
        let client: XmlyClient
        do {
            client = try services.makeClient()
        } catch {
            results.append(ProbeResult(
                name: "准备阶段",
                requestDescription: "创建网络客户端",
                statusText: "失败",
                byteCount: 0,
                summary: AppLog.scrubURLs(in: error.localizedDescription),
                keysText: "",
                headText: "",
                rawHead: "",
                timedLines: []))
            isRunning = false
            finished = true
            return
        }
        let candidates = Self.candidates(trackId: track.number,
                                         albumId: track.albumId,
                                         uid: services.accountStore.credentials?.uid ?? "")
        for candidate in candidates {
            let result = await Self.execute(candidate, trackId: track.number,
                                            client: client)
            results.append(result)
            if timedLines.isEmpty && !result.timedLines.isEmpty {
                timedLines = result.timedLines
                timedSourceName = result.name
            }
        }
        isRunning = false
        finished = true
    }

    private static func candidates(trackId: String, albumId: String,
                                   uid: String) -> [Candidate] {
        let subtitleQuery: [(String, String)] = [
            ("trackId", trackId),
            ("albumId", albumId),
            ("device", "android"),
        ]
        let subtitleForm: [String: JSONValue] = [
            "trackId": .string(trackId),
            "albumId": .string(albumId),
            "device": .string("android"),
        ]
        return [
            Candidate(name: "a 网页单集信息（登录）", method: "GET",
                      origin: XmlyClient.searchOrigin,
                      path: "/revision/track/simple",
                      query: [("trackId", trackId)], data: nil,
                      account: true, signed: false, form: false,
                      note: "带登录 Cookie，看 lyric/draft 是否给内容"),
            Candidate(name: "b 网页单集信息（匿名）", method: "GET",
                      origin: XmlyClient.searchOrigin,
                      path: "/revision/track/simple",
                      query: [("trackId", trackId)], data: nil,
                      account: false, signed: false, form: false,
                      note: "匿名对照（原版 fetchManuscript 的发法）"),
            Candidate(name: "c 字幕 POST（签名）", method: "POST",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: [], data: subtitleForm,
                      account: true, signed: true, form: true,
                      note: "表单 POST + x-tk 签名"),
            Candidate(name: "c2 字幕 POST（未签名）", method: "POST",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: [], data: subtitleForm,
                      account: true, signed: false, form: true,
                      note: "表单 POST，仅 Cookie"),
            Candidate(name: "d 字幕 GET（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: subtitleQuery, data: nil,
                      account: true, signed: true, form: false,
                      note: "GET + x-tk 签名"),
            Candidate(name: "e 字幕 v2 GET（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/v1/track/v2/subtitle",
                      query: subtitleQuery, data: nil,
                      account: true, signed: true, form: false,
                      note: "GET + x-tk 签名"),
            Candidate(name: "f 字幕 v1 GET（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/v1/track/subtitle",
                      query: subtitleQuery, data: nil,
                      account: true, signed: true, form: false,
                      note: "GET + x-tk 签名"),
            Candidate(name: "h 字幕 GET（未签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: subtitleQuery, data: nil,
                      account: true, signed: false, form: false,
                      note: "GET，仅 Cookie"),
            Candidate(name: "g 移动单集信息（匿名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/\(trackId)",
                      query: [("device", "android")], data: nil,
                      account: false, signed: false, form: false,
                      note: "匿名 _info 同路，找新字段"),
            // Batch 44 (round 2): round 1 on device found the
            // subtitle path exists but rejects POST (405) and the
            // full-query GET (400), and track/simple's draft stays
            // empty even logged in. Round 2 varies the parameter
            // shape, dumps the encrypted play-info payload, and
            // tries the remaining spellings.
            Candidate(name: "i 字幕 GET 仅 trackId（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: [("trackId", trackId)], data: nil,
                      account: true, signed: true, form: false,
                      note: "只带 trackId，排除多余参数致 400"),
            Candidate(name: "j 字幕 GET 路径式（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle/\(trackId)",
                      query: [], data: nil,
                      account: true, signed: true, form: false,
                      note: "trackId 在路径里"),
            Candidate(name: "k 字幕 GET device=ios（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: [("trackId", trackId), ("device", "ios")],
                      data: nil,
                      account: true, signed: true, form: false,
                      note: "device 换 ios"),
            Candidate(name: "l 播放信息转储（baseInfo）", method: "POST",
                      origin: XmlyClient.mobile,
                      path: "/fmobile-track/fmobile/track/v2/baseInfo",
                      query: [], data: nil,
                      account: true, signed: true, form: false,
                      note: "加密播放信息全字段扫描，看有无文稿字段",
                      deepScan: true, baseInfoDump: true),
            Candidate(name: "m 播放信息 v1（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/v1/track/play",
                      query: [("trackId", trackId), ("device", "android")],
                      data: nil,
                      account: true, signed: true, form: false,
                      note: "v1 播放接口，全字段扫描",
                      deepScan: true),
            Candidate(name: "n 网页字幕（登录）", method: "GET",
                      origin: XmlyClient.searchOrigin,
                      path: "/revision/track/subtitle",
                      query: [("trackId", trackId)], data: nil,
                      account: true, signed: false, form: false,
                      note: "网页源字幕路径，带登录 Cookie"),
            Candidate(name: "o 文稿 GET（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/manuscript",
                      query: [("trackId", trackId)], data: nil,
                      account: true, signed: true, form: false,
                      note: "manuscript 拼法"),
            Candidate(name: "p 文稿 v1 GET（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/v1/track/manuscript",
                      query: [("trackId", trackId)], data: nil,
                      account: true, signed: true, form: false,
                      note: "v1 manuscript 拼法"),
            Candidate(name: "q 字幕 GET iOS UA（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: subtitleQuery, data: nil,
                      account: true, signed: true, form: false,
                      note: "同 d 参数，UA 换 iOS 官方风格，排除按 UA 拒绝",
                      userAgent: "ting_9.5.1 (iPhone; iOS 26.0; Scale/3.00)"),
            Candidate(name: "r 字幕 GET 带 uid（签名）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/mobile/track/subtitle",
                      query: [("trackId", trackId), ("albumId", albumId),
                              ("uid", uid), ("device", "android")],
                      data: nil,
                      account: true, signed: true, form: false,
                      note: "参数里带当前账号 uid",
                      skipReason: uid.isEmpty ? "取不到当前账号 uid，未发送" : nil),
            // Batch 46: round 2 identified playAIDocUrl in the
            // baseInfo payload; this candidate exercises the
            // production path end to end and dumps the txt
            // shape (status, size, head, parse result) so the
            // real format can be confirmed from the report.
            Candidate(name: "s AI 文稿文件（playAIDocUrl）", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "/fmobile-track/fmobile/track/v2/baseInfo → playAIDocUrl",
                      query: [], data: nil,
                      account: true, signed: true, form: false,
                      note: "baseInfo 取 playAIDocUrl 后下载 txt 并解析（生产同路）",
                      aiDoc: true),
        ]
    }

    private static func execute(_ candidate: Candidate, trackId: String,
                                client: XmlyClient) async -> ProbeResult {
        let queryText = candidate.query
            .map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        var description = "\(candidate.method) \(candidate.path)"
        if !queryText.isEmpty { description += "?\(queryText)" }
        description += "（\(candidate.note)）"
        if let skipReason = candidate.skipReason {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "跳过",
                byteCount: 0,
                summary: skipReason,
                keysText: "",
                headText: "",
                rawHead: "",
                timedLines: [])
        }
        do {
            if candidate.aiDoc {
                return try await executeAIDoc(candidate, trackId: trackId,
                                              client: client,
                                              description: description)
            }
            let status: Int
            let body: String
            if candidate.baseInfoDump {
                // Batch 44: the encrypted baseInfo exchange, decrypted
                // back to raw text by the client (same construction
                // as trackInfo — see probeBaseInfoDump).
                let dump = try await client.probeBaseInfoDump(trackId: trackId)
                status = dump.status
                body = dump.body
            } else {
                let raw = try await client.probeRawRequest(
                    method: candidate.method, origin: candidate.origin,
                    path: candidate.path, query: candidate.query,
                    data: candidate.data, account: candidate.account,
                    signed: candidate.signed, form: candidate.form,
                    userAgent: candidate.userAgent)
                status = raw.status
                body = raw.body
            }
            var parsed = ManuscriptProbeParsing.parse(body: body)
            if candidate.deepScan {
                let scan = ManuscriptProbeParsing.deepScan(body: body)
                if !scan.isEmpty {
                    parsed.keysText = parsed.keysText.isEmpty
                        ? scan : parsed.keysText + " | 扫描：" + scan
                }
            }
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "HTTP \(status)",
                byteCount: body.utf8.count,
                summary: parsed.summary,
                keysText: parsed.keysText,
                headText: AppLog.scrubURLs(in: String(body.prefix(300))),
                rawHead: AppLog.scrubURLs(in: String(body.prefix(2000))),
                timedLines: parsed.timedLines)
        } catch let error as XmlyException {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "错误码 \(error.code)",
                byteCount: 0,
                summary: AppLog.scrubURLs(in: error.message),
                keysText: "",
                headText: "",
                rawHead: "",
                timedLines: [])
        } catch {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "网络错误",
                byteCount: 0,
                summary: AppLog.scrubURLs(in: error.localizedDescription),
                keysText: "",
                headText: "",
                rawHead: "",
                timedLines: [])
        }
    }

    /// Batch 46, candidate s: the production AI-manuscript
    /// path end to end — baseInfo playAIDocUrl (redacted to
    /// host + path + parameter names), CDN download, tolerant
    /// parse. Records the txt's real shape (status, bytes,
    /// head, line count, timed or not) so the format can be
    /// confirmed from the exported report.
    private static func executeAIDoc(_ candidate: Candidate, trackId: String,
                                     client: XmlyClient,
                                     description: String) async throws -> ProbeResult {
        guard let url = try await client.aiDocURL(trackId: trackId) else {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "无 playAIDocUrl",
                byteCount: 0,
                summary: "baseInfo 的 trackInfo 里没有 playAIDocUrl（这集无 AI 文稿，或登录态未生效）",
                keysText: "",
                headText: "",
                rawHead: "",
                timedLines: [])
        }
        let download = try await ManuscriptService.downloadText(from: url)
        let content = ManuscriptService.parse(download.text)
        var summary = "playAIDocUrl \(AppLog.redactURL(url))；解析：\(content.lines.count) 行，timed=\(content.timed)"
        if let first = content.lines.first {
            summary += "，首行 [\(timeText(first.start))] \(String(first.text.prefix(80)))"
        }
        return ProbeResult(
            name: candidate.name,
            requestDescription: description,
            statusText: "HTTP \(download.status)",
            byteCount: download.text.utf8.count,
            summary: summary,
            keysText: "",
            headText: AppLog.scrubURLs(in: String(download.text.prefix(300))),
            rawHead: AppLog.scrubURLs(in: content.rawHead),
            timedLines: content.timed ? content.lines : [])
    }

    /// Plain-text report for sharing: one section per candidate,
    /// with the scrubbed raw head so the endpoint shape can be
    /// identified off-device.
    func reportText(track: Track, loggedIn: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines: [String] = []
        lines.append("XMGO 文稿探针报告")
        lines.append("时间：\(formatter.string(from: Date()))")
        lines.append("曲目：\(track.album) · \(track.title)")
        lines.append("trackId：\(track.number) albumId：\(track.albumId)")
        lines.append("登录态：\(loggedIn ? "已登录" : "未登录")")
        lines.append("")
        for result in results {
            lines.append("== \(result.name) ==")
            lines.append("请求：\(result.requestDescription)")
            lines.append("状态：\(result.statusText)，响应 \(result.byteCount) 字节")
            if !result.summary.isEmpty {
                lines.append("摘要：\(result.summary)")
            }
            if !result.keysText.isEmpty {
                lines.append("字段：\(result.keysText)")
            }
            if !result.timedLines.isEmpty {
                lines.append("时间轴分段：\(result.timedLines.count) 段，首段 [\(Self.timeText(result.timedLines[0].start))] \(result.timedLines[0].text)")
            }
            if !result.rawHead.isEmpty {
                lines.append("响应头（2000 字）：")
                lines.append(result.rawHead)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Response parsing (best-effort, never fails the probe)

enum ManuscriptProbeParsing {
    struct Parsed {
        var summary: String
        var keysText: String
        var timedLines: [TimedLine]
    }

    private static let timeKeys = [
        "start", "begin", "time", "startTime", "beginTime",
        "start_time", "begin_time", "offset", "timestamp",
        "startMs", "beginMs", "start_ms", "begin_ms",
    ]
    private static let textKeys = [
        "text", "content", "sentence", "line", "lyric", "words", "word",
    ]
    private static let manuscriptKeys = [
        "lyric", "draft", "subtitle", "manuscript", "caption", "srt", "vtt",
    ]

    static func parse(body: String) -> Parsed {
        var summaryParts: [String] = []
        var keysParts: [String] = []
        var timed: [TimedLine] = []

        let decoded = try? JSONDecoder().decode(JSONValue.self,
                                                from: Data(body.utf8))
        if let decoded {
            if let top = decoded.objectValue {
                keysParts.append("顶层：\(top.keys.sorted().joined(separator: ", "))")
                let trackInfo = xmlyMap(xmlyMap(top["data"])["trackInfo"])
                if !trackInfo.isEmpty {
                    keysParts.append("trackInfo：\(trackInfo.keys.sorted().joined(separator: ", "))")
                }
            }
            var strings: [(field: String, value: String)] = []
            collectManuscriptStrings(decoded, depth: 0, into: &strings)
            for entry in strings {
                let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                summaryParts.append("\(entry.field) 长度 \(entry.value.count)")
                if !trimmed.isEmpty {
                    summaryParts.append("\(entry.field) 头：\(String(trimmed.prefix(120)))")
                }
                if timed.isEmpty {
                    timed = parseLRC(entry.value)
                }
            }
            if timed.isEmpty {
                var collected: [TimedLine] = []
                collectTimed(decoded, depth: 0, into: &collected)
                timed = normalized(collected)
            }
        } else {
            summaryParts.append("响应不是 JSON")
            timed = parseLRC(body)
        }
        if !timed.isEmpty {
            summaryParts.append("发现时间轴分段 \(timed.count) 段")
        }
        return Parsed(summary: summaryParts.joined(separator: "；"),
                      keysText: keysParts.joined(separator: " | "),
                      timedLines: timed)
    }

    /// Batch 44: recursive key scan for the play-info dumps
    /// (candidates l/m). Walks the whole payload and lists every
    /// field whose key mentions subtitle / lyric / draft / caption /
    /// text / manuscript, with its JSON path, type and — for
    /// strings — length plus a short preview. URL values are
    /// redacted to host + path (play URLs in these payloads carry
    /// signatures); other previews go through scrubURLs as well.
    /// Returns "" when nothing matches.
    static func deepScan(body: String) -> String {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self,
                                                      from: Data(body.utf8))
        else { return "深扫：响应不是 JSON" }
        var hits: [String] = []
        scanKeys(decoded, path: "", depth: 0, into: &hits)
        if hits.isEmpty { return "深扫：无文稿相关键名" }
        return "深扫命中 \(hits.count) 处：" + hits.joined(separator: "；")
    }

    private static let scanNeedles = [
        "subtitle", "lyric", "draft", "caption", "text", "manuscript",
    ]

    private static func scanKeys(_ value: JSONValue, path: String,
                                 depth: Int, into out: inout [String]) {
        if depth > 8 || out.count >= 40 { return }
        switch value {
        case .object(let map):
            for key in map.keys.sorted() {
                guard let child = map[key] else { continue }
                let childPath = path.isEmpty ? key : "\(path).\(key)"
                if scanNeedles.contains(where: { key.lowercased().contains($0) }) {
                    out.append("\(childPath) \(typeText(child))")
                }
                scanKeys(child, path: childPath, depth: depth + 1, into: &out)
            }
        case .array(let list):
            for (offset, child) in list.prefix(30).enumerated() {
                scanKeys(child, path: "\(path)[\(offset)]",
                         depth: depth + 1, into: &out)
            }
        case .null, .bool, .number, .string:
            return
        }
    }

    private static func typeText(_ value: JSONValue) -> String {
        switch value {
        case .null:
            return "null"
        case .bool(let flag):
            return "bool \(flag)"
        case .number(let number):
            return "number \(number)"
        case .string(let text):
            if text.hasPrefix("http"), let url = URL(string: text) {
                return "string 长度 \(text.count)，URL \(AppLog.redactURL(url))"
            }
            let preview = AppLog.scrubURLs(
                in: String(text.prefix(60)))
                .replacingOccurrences(of: "\n", with: " ")
            return "string 长度 \(text.count)，头：\(preview)"
        case .array(let list):
            return "array \(list.count) 项"
        case .object(let map):
            return "object \(map.count) 键"
        }
    }

    /// Recursively gathers string fields that look like manuscript
    /// carriers (lyric / draft / subtitle / ...), wherever they sit.
    private static func collectManuscriptStrings(
        _ value: JSONValue, depth: Int,
        into out: inout [(field: String, value: String)]
    ) {
        if depth > 6 || out.count >= 12 { return }
        switch value {
        case .object(let map):
            for (key, child) in map {
                if manuscriptKeys.contains(key), let text = child.stringValue {
                    out.append((field: key, value: text))
                }
                collectManuscriptStrings(child, depth: depth + 1, into: &out)
            }
        case .array(let list):
            for child in list.prefix(20) {
                collectManuscriptStrings(child, depth: depth + 1, into: &out)
            }
        case .null, .bool, .number, .string:
            return
        }
    }

    /// Recursively gathers objects that pair a numeric time field
    /// with a string text field — the shape timed subtitles take.
    private static func collectTimed(
        _ value: JSONValue, depth: Int, into out: inout [TimedLine]
    ) {
        if depth > 7 || out.count >= 5000 { return }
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
        }
        guard let rawStart = start, let lineText = text else { return nil }
        // Millisecond stamps are the common alternative unit.
        let seconds = rawStart > 100_000 ? rawStart / 1000 : rawStart
        if seconds < 0 || seconds > 86_400 { return nil }
        return TimedLine(start: seconds, text: lineText)
    }

    /// Sorts by start, drops exact duplicates, and requires at
    /// least two lines so a lone time+text object elsewhere in the
    /// payload is not mistaken for a subtitle track.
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

    /// LRC lines: one or more leading [mm:ss.xx] (or [hh:mm:ss])
    /// stamps followed by the lyric text.
    static func parseLRC(_ text: String) -> [TimedLine] {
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
        return normalized(lines)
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
}

// MARK: - Probe sheet

struct ManuscriptProbeView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var runner = ManuscriptProbeRunner()
    @State private var probedTrack: Track?
    @State private var exportURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("用当前登录态逐个试候选文稿接口，把每个接口的返回记录下来。结果可导出，凭它定性哪个接口能拿到官方的同步文稿。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Section("当前曲目") {
                    if let track = engine.currentTrack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.body.weight(.semibold))
                            Text("\(track.album) · trackId \(track.number)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("先播放一集，再回来探针。")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button {
                        startProbe()
                    } label: {
                        if runner.isRunning {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("探针运行中…")
                            }
                        } else {
                            Label("开始探针", systemImage: "text.magnifyingglass")
                        }
                    }
                    .disabled(engine.currentTrack == nil || runner.isRunning)
                    if !services.isLoggedIn {
                        Text("未登录：登录态候选会失败或按匿名跑，结果仅供参考。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if runner.finished, let exportURL {
                        ShareLink(item: exportURL) {
                            Label("导出探针报告", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if !runner.results.isEmpty {
                    Section("结果") {
                        ForEach(runner.results) { result in
                            ProbeResultRow(result: result)
                        }
                    }
                }
                if !runner.timedLines.isEmpty {
                    Section("同步文稿预览（来自 \(runner.timedSourceName)）") {
                        TimedLinesPreview(lines: runner.timedLines)
                    }
                }
            }
            .navigationTitle("文稿探针")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: runner.finished) { _, finished in
                if finished { exportURL = writeReport() }
            }
        }
        .xmgoAppearance()
    }

    private func startProbe() {
        guard let track = engine.currentTrack else { return }
        probedTrack = track
        exportURL = nil
        Task { await runner.run(track: track, services: services) }
    }

    private func writeReport() -> URL? {
        guard let track = probedTrack else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        let name = "xmgo-probe-\(formatter.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        do {
            try runner.reportText(track: track, loggedIn: services.isLoggedIn)
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}

private struct ProbeResultRow: View {
    let result: ProbeResult

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(result.requestDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !result.summary.isEmpty {
                    Text(result.summary)
                        .font(.caption)
                }
                if !result.keysText.isEmpty {
                    Text(result.keysText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !result.timedLines.isEmpty {
                    Text("时间轴分段 \(result.timedLines.count) 段，首段：\(result.timedLines[0].text)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
                if !result.rawHead.isEmpty {
                    Text(result.rawHead)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, 4)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(result.name)
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Text(result.statusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(result.statusText.hasPrefix("HTTP 200") ? .green : .orange)
                }
                if !result.headText.isEmpty {
                    Text(result.headText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }
}

/// Karaoke-style preview: highlights the line at the engine's
/// current position and seeks on tap. Reading engine.position in
/// this small subview keeps the tick-frequency re-render local,
/// the same pattern as the player page's progress section.
private struct TimedLinesPreview: View {
    let lines: [TimedLine]

    @Environment(PlayerEngine.self) private var engine

    private var currentIndex: Int {
        let position = engine.position
        var index = -1
        for (offset, line) in lines.enumerated() {
            if line.start <= position {
                index = offset
            } else {
                break
            }
        }
        return index
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                        Button {
                            engine.seek(to: line.start)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(ManuscriptProbeRunner.timeText(line.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                                Text(line.text)
                                    .font(.subheadline)
                                    .foregroundStyle(offset == currentIndex ? .primary : .secondary)
                                    .fontWeight(offset == currentIndex ? .semibold : .regular)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 6)
                            .background(
                                offset == currentIndex
                                    ? Color.accentColor.opacity(0.15)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(offset)
                    }
                }
            }
            .frame(height: 320)
            .onChange(of: currentIndex) { _, index in
                if index >= 0 {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
        }
    }
}
