import SwiftUI
import CommonCrypto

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
        // Batch 50 extension.
        /// Download the AIDoc txt, hex-decode it and try a
        /// battery of key derivations from the signed URL's
        /// own parameters (candidate t).
        var aiDocDecrypt: Bool = false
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
        let uid = services.accountStore.credentials?.uid ?? ""
        let candidates = Self.candidates(trackId: track.number,
                                         albumId: track.albumId,
                                         uid: uid)
        for candidate in candidates {
            let result = await Self.execute(candidate, trackId: track.number,
                                            albumId: track.albumId, uid: uid,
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
            // Batch 50: the downloaded txt is hex-encoded
            // ciphertext (device report 21:37, 0.6.12). The
            // known XmlyCrypto keys do not open it, so the key
            // likely derives from the signed URL's parameters
            // (buy_key / token / sign). This candidate tries
            // derivations x modes in-app, where the real
            // parameter values exist, and reports only the
            // winning derivation's name and the plaintext head
            // — never the parameter values themselves.
            Candidate(name: "t AI 文稿解密尝试", method: "GET",
                      origin: XmlyClient.mobile,
                      path: "playAIDocUrl → txt → 解密电池",
                      query: [], data: nil,
                      account: true, signed: true, form: false,
                      note: "用签名参数派生密钥逐个试解密，只报派生方式与明文头",
                      aiDocDecrypt: true),
        ]
    }

    private static func execute(_ candidate: Candidate, trackId: String,
                                albumId: String, uid: String,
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
            if candidate.aiDocDecrypt {
                return try await executeAIDocDecrypt(candidate, trackId: trackId,
                                                     albumId: albumId, uid: uid,
                                                     client: client,
                                                     description: description)
            }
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

    /// Batch 50, candidate t: the AIDoc txt is hex-encoded
    /// ciphertext. Tries key derivations from the signed
    /// URL's own parameters (the only key material the
    /// official client could use besides a hardcoded key)
    /// across AES/DES/3DES/RC4/XOR, scoring each attempt by
    /// how text-like the decrypted head is. Reports the best
    /// derivation by name only — parameter values never
    /// leave the device.
    private static func executeAIDocDecrypt(_ candidate: Candidate, trackId: String,
                                            albumId: String, uid: String,
                                            client: XmlyClient,
                                            description: String) async throws -> ProbeResult {
        guard let url = try await client.aiDocURL(trackId: trackId) else {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "无 playAIDocUrl",
                byteCount: 0,
                summary: "baseInfo 的 trackInfo 里没有 playAIDocUrl",
                keysText: "", headText: "", rawHead: "", timedLines: [])
        }
        let download = try await ManuscriptService.downloadText(from: url)
        let hex = download.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cipher = hexDecode(hex), cipher.count >= 64 else {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "HTTP \(download.status)",
                byteCount: download.text.utf8.count,
                summary: "txt 不是 hex 密文（长度 \(hex.count)），无需解密电池",
                keysText: "", headText: "", rawHead: "", timedLines: [])
        }
        let params = Dictionary(uniqueKeysWithValues:
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item in item.value.map { (item.name, $0) } })
        let keys = keyCandidates(params: params, trackId: trackId,
                                 albumId: albumId, uid: uid, url: url)
        let ivs = ivCandidates(params: params)
        let sample = Array(cipher.prefix(1024))
        var best: (name: String, score: Double, plain: [UInt8])?
        for (keyName, key) in keys {
            for attempt in decryptAttempts(sample: sample, key: key, ivs: ivs) {
                let score = textScore(attempt.plain)
                if best == nil || score > best!.score {
                    best = ("\(keyName) + \(attempt.mode)", score, attempt.plain)
                }
            }
        }
        guard let winner = best else {
            return ProbeResult(
                name: candidate.name,
                requestDescription: description,
                statusText: "HTTP \(download.status)",
                byteCount: cipher.count,
                summary: "解密电池无可用候选（参数：\(params.keys.sorted().joined(separator: ","))）",
                keysText: "", headText: "", rawHead: "", timedLines: [])
        }
        let head = String(decoding: winner.plain.prefix(600), as: UTF8.self)
        var summary = "最佳：\(winner.name)，文本分 \(String(format: "%.2f", winner.score))"
        var timed: [TimedLine] = []
        if winner.score > 0.9 {
            // Re-run the winning attempt on the full file and
            // feed the production parser.
            if let full = fullDecrypt(cipher: cipher, winnerName: winner.name,
                                      keys: keys, ivs: ivs) {
                let text = String(bytes: full, encoding: .utf8)
                    ?? String(bytes: full, encoding: .utf16LittleEndian)
                if let text {
                    let content = ManuscriptService.parse(text)
                    summary += "；全量解密解析：\(content.lines.count) 行，timed=\(content.timed)"
                    if content.timed { timed = content.lines }
                }
            }
        }
        return ProbeResult(
            name: candidate.name,
            requestDescription: description,
            statusText: "HTTP \(download.status)",
            byteCount: cipher.count,
            summary: summary,
            keysText: "参数名：\(params.keys.sorted().joined(separator: ","))",
            headText: AppLog.scrubURLs(in: String(head.prefix(300))),
            rawHead: AppLog.scrubURLs(in: head),
            timedLines: timed)
    }

    // Batch 52 (round 2 of the battery): round 1's best was
    // noise (0.55), so widen the net — sha1/sha256 and
    // base64-decoded derivations, uid/albumId material,
    // salted combinations, IV variants from the parameters,
    // XTEA (the 8-byte repeat alignment fits an 8-byte
    // block cipher), literal fallback keys, and UTF-16
    // plaintext scoring.
    private static func keyCandidates(params: [String: String], trackId: String,
                                      albumId: String, uid: String,
                                      url: URL) -> [(String, [UInt8])] {
        var out: [(String, [UInt8])] = []
        func add(_ name: String, _ bytes: [UInt8]) {
            if !bytes.isEmpty { out.append((name, bytes)) }
        }
        func addDigests(_ label: String, _ value: String) {
            let bytes = Array(value.utf8)
            add("md5(\(label))", md5(bytes))
            add("md5hex16(\(label))", Array(md5Hex(value).prefix(16).utf8))
            add("sha256(\(label))", sha256(bytes))
            add("sha256前16(\(label))", Array(sha256(bytes).prefix(16)))
            add("sha1前16(\(label))", Array(sha1(bytes).prefix(16)))
            add("\(label)原文前16", Array(bytes.prefix(16)))
            add("\(label)原文(RC4/XOR)", bytes)
            if let decoded = hexDecode(value), decoded.count >= 16 {
                add("hex(\(label))前16", Array(decoded.prefix(16)))
            }
            if let decoded = Data(base64Encoded: value), decoded.count >= 16 {
                add("b64(\(label))前16", Array(decoded.prefix(16)))
            }
        }
        for param in ["buy_key", "token", "sign", "timestamp", "duration"] {
            guard let value = params[param], !value.isEmpty else { continue }
            addDigests(param, value)
        }
        if let buy = params["buy_key"] {
            add("md5(buy_key+trackId)", md5(Array((buy + trackId).utf8)))
            add("md5(trackId+buy_key)", md5(Array((trackId + buy).utf8)))
            add("sha256前16(buy_key+trackId)", Array(sha256(Array((buy + trackId).utf8)).prefix(16)))
        }
        if let token = params["token"] {
            add("md5(token+trackId)", md5(Array((token + trackId).utf8)))
            add("md5(trackId+token)", md5(Array((trackId + token).utf8)))
        }
        if let sign = params["sign"] {
            add("md5(sign+trackId)", md5(Array((sign + trackId).utf8)))
            add("md5(trackId+sign)", md5(Array((trackId + sign).utf8)))
        }
        if let buy = params["buy_key"], let token = params["token"] {
            add("md5(buy_key+token)", md5(Array((buy + token).utf8)))
            add("md5(token+buy_key)", md5(Array((token + buy).utf8)))
        }
        if !uid.isEmpty {
            addDigests("uid", uid)
            add("md5(uid+trackId)", md5(Array((uid + trackId).utf8)))
            add("md5(trackId+uid)", md5(Array((trackId + uid).utf8)))
            if let buy = params["buy_key"] {
                add("md5(buy_key+uid)", md5(Array((buy + uid).utf8)))
                add("md5(uid+buy_key)", md5(Array((uid + buy).utf8)))
            }
        }
        add("md5(albumId+trackId)", md5(Array((albumId + trackId).utf8)))
        add("md5(trackId+albumId)", md5(Array((trackId + albumId).utf8)))
        for salt in ["ximalaya", "xmly", "aidoc", "ting"] {
            add("md5(\(salt)+trackId)", md5(Array((salt + trackId).utf8)))
            add("md5(trackId+\(salt))", md5(Array((trackId + salt).utf8)))
            if let buy = params["buy_key"] {
                add("md5(\(salt)+buy_key)", md5(Array((salt + buy).utf8)))
            }
        }
        add("md5(文件名)", md5(Array(url.lastPathComponent.utf8)))
        add("md5(文件名去扩展名)",
            md5(Array(url.deletingPathExtension().lastPathComponent.utf8)))
        add("md5(路径)", md5(Array(url.path.utf8)))
        add("md5(trackId)", md5(Array(trackId.utf8)))
        for literal in ["1234567812345678", "0123456789abcdef",
                        "ximalaya12345678", "xmly123456789012"] {
            add("字面量\(literal)", Array(literal.utf8))
        }
        return out
    }

    private static func ivCandidates(params: [String: String]) -> [(String, [UInt8])] {
        var out: [(String, [UInt8])] = [("IV0", [UInt8](repeating: 0, count: 16))]
        if let ts = params["timestamp"] {
            out.append(("IV=md5(timestamp)", md5(Array(ts.utf8))))
            var padded = Array(ts.utf8.prefix(16))
            while padded.count < 16 { padded.append(0) }
            out.append(("IV=timestamp补零", padded))
        }
        if let buy = params["buy_key"] {
            out.append(("IV=md5(buy_key)", md5(Array(buy.utf8))))
            out.append(("IV=buy_key前16", Array(buy.utf8.prefix(16))))
        }
        if let token = params["token"] {
            out.append(("IV=md5(token)", md5(Array(token.utf8))))
        }
        return out
    }

    private static func decryptAttempts(sample: [UInt8], key: [UInt8],
                                        ivs: [(String, [UInt8])])
        -> [(mode: String, plain: [UInt8])] {
        var out: [(String, [UInt8])] = []
        if key.count == 16 || key.count == 24 || key.count == 32 {
            if let p = ccCrypt(sample, algorithm: CCAlgorithm(kCCAlgorithmAES),
                               options: CCOptions(kCCOptionECBMode), key: key,
                               iv: [UInt8](repeating: 0, count: 16)) {
                out.append(("AES-ECB", p))
            }
            for (ivName, iv) in ivs where iv.count == 16 {
                if let p = ccCrypt(sample, algorithm: CCAlgorithm(kCCAlgorithmAES),
                                   options: 0, key: key, iv: iv) {
                    out.append(("AES-CBC/\(ivName)", p))
                }
            }
            if key.count == 16,
               let p = ccCrypt(sample, algorithm: CCAlgorithm(kCCAlgorithmAES),
                               options: 0, key: key, iv: key) {
                out.append(("AES-CBC/IV=key", p))
            }
            if sample.count > 16,
               let p = ccCrypt(Array(sample.dropFirst(16)),
                               algorithm: CCAlgorithm(kCCAlgorithmAES),
                               options: 0, key: key, iv: Array(sample.prefix(16))) {
                out.append(("AES-CBC/IV=首块", p))
            }
        }
        if key.count >= 8 {
            if let p = ccCrypt(sample, algorithm: CCAlgorithm(kCCAlgorithmDES),
                               options: CCOptions(kCCOptionECBMode),
                               key: Array(key.prefix(8)),
                               iv: [UInt8](repeating: 0, count: 8)) {
                out.append(("DES-ECB", p))
            }
            let key24 = Array((key + key).prefix(24))
            if let p = ccCrypt(sample, algorithm: CCAlgorithm(kCCAlgorithm3DES),
                               options: CCOptions(kCCOptionECBMode), key: key24,
                               iv: [UInt8](repeating: 0, count: 8)) {
                out.append(("3DES-ECB", p))
            }
        }
        if key.count == 16 {
            out.append(("XTEA-ECB", xteaDecrypt(sample, key: key)))
        }
        if let p = ccCrypt(sample, algorithm: CCAlgorithm(kCCAlgorithmRC4),
                           options: 0, key: key,
                           iv: [UInt8](repeating: 0, count: 16)) {
            out.append(("RC4", p))
        }
        if !key.isEmpty {
            let xored = sample.enumerated().map { $0.element ^ key[$0.offset % key.count] }
            out.append(("XOR", xored))
        }
        return out
    }

    /// XTEA decryption (64-bit blocks, 128-bit key, 32
    /// rounds, big-endian words) — the ciphertext's 8-byte
    /// repeat alignment fits an 8-byte block cipher.
    private static func xteaDecrypt(_ data: [UInt8], key: [UInt8]) -> [UInt8] {
        func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
            (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
        }
        let k = (0..<4).map { word(key, $0 * 4) }
        var out: [UInt8] = []
        var i = 0
        while i + 8 <= data.count {
            var v0 = word(data, i)
            var v1 = word(data, i + 4)
            var sum: UInt32 = 0xC6EF3720
            let delta: UInt32 = 0x9E3779B9
            for _ in 0..<32 {
                v1 &-= ((v0 << 4) ^ (v0 >> 5)) &+ v0 ^ (sum &+ k[Int((sum >> 11) & 3)])
                sum &-= delta
                v0 &-= ((v1 << 4) ^ (v1 >> 5)) &+ v1 ^ (sum &+ k[Int(sum & 3)])
            }
            for v in [v0, v1] {
                out.append(UInt8((v >> 24) & 0xFF))
                out.append(UInt8((v >> 16) & 0xFF))
                out.append(UInt8((v >> 8) & 0xFF))
                out.append(UInt8(v & 0xFF))
            }
            i += 8
        }
        return out
    }

    private static func fullDecrypt(cipher: [UInt8], winnerName: String,
                                    keys: [(String, [UInt8])],
                                    ivs: [(String, [UInt8])]) -> [UInt8]? {
        for (keyName, key) in keys {
            for attempt in decryptAttempts(sample: cipher, key: key, ivs: ivs)
            where "\(keyName) + \(attempt.mode)" == winnerName {
                return stripPKCS7(attempt.plain)
            }
        }
        return nil
    }

    private static func stripPKCS7(_ bytes: [UInt8]) -> [UInt8] {
        guard let last = bytes.last, last >= 1, last <= 16,
              bytes.count >= Int(last) else { return bytes }
        let pad = Int(last)
        if bytes.suffix(pad).allSatisfy({ $0 == last }) {
            return Array(bytes.dropLast(pad))
        }
        return bytes
    }

    /// 0...1: how much the bytes look like UTF-8 manuscript
    /// text (JSON punctuation, ASCII, CJK) versus binary noise.
    private static func textScore(_ bytes: [UInt8]) -> Double {
        guard !bytes.isEmpty else { return 0 }
        if bytes.count >= 2, bytes[0] == 0x1f, bytes[1] == 0x8b { return 1 }
        let sample = Array(bytes.prefix(512))
        let decoded = String(decoding: sample, as: UTF8.self)
        let replacements = decoded.unicodeScalars.filter { $0.value == 0xFFFD }.count
        let total = max(decoded.unicodeScalars.count, 1)
        let control = sample.filter { $0 < 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 }.count
        var score = 1 - Double(replacements) / Double(total) - Double(control) / Double(sample.count)
        if decoded.contains("{") || decoded.contains("[") { score += 0.05 }
        // UTF-16LE plaintext (batch 52): CJK-heavy decode
        // counts as text too.
        if sample.count >= 64,
           let utf16 = String(bytes: sample, encoding: .utf16LittleEndian) {
            let scalars = Array(utf16.unicodeScalars)
            if scalars.count > 32 {
                let cjk = scalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
                let ratio = Double(cjk) / Double(scalars.count)
                if ratio > 0.5 { score = max(score, 0.95) }
            }
        }
        return min(max(score, 0), 1)
    }

    private static func ccCrypt(_ data: [UInt8], algorithm: CCAlgorithm,
                                options: CCOptions, key: [UInt8],
                                iv: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: data.count + 32)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), algorithm, options,
                             key, key.count, iv, data, data.count,
                             &out, out.count, &moved)
        guard status == kCCSuccess else { return nil }
        return Array(out.prefix(moved))
    }

    private static func md5(_ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = CC_MD5(bytes, CC_LONG(bytes.count), &digest)
        return digest
    }

    private static func md5Hex(_ string: String) -> String {
        md5(Array(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(_ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return digest
    }

    private static func sha1(_ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        _ = CC_SHA1(bytes, CC_LONG(bytes.count), &digest)
        return digest
    }

    private static func hexDecode(_ hex: String) -> [UInt8]? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(byte)
            i += 2
        }
        return out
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
