import Foundation

/// Track manuscript service + renderer model (batch 7). Port of upstream
/// `XmlyClient.fetchManuscript` (xmly_client.dart) and the core behaviour
/// of `lib/pages/manuscript_reader.dart`.
///
/// Upstream fetches the official manuscript from the public web endpoint
/// `GET /revision/track/simple` (account: false — public web reads must
/// not carry the mobile account credentials): `data.trackInfo`, prefer
/// `lyric`, fall back to `draft`, both empty means no manuscript. The
/// endpoint was already whitelisted for XmlyAnchor.trackAnchor in the
/// previous batch, so this file adds no whitelist entries.
///
/// Rendering choice: upstream renders HTML manuscripts in a locked-down
/// WebView and plain text as selectable text. Here the HTML is instead
/// reduced to native blocks by `HTMLManuscriptParser` (hand-written,
/// regex-based): block tags become paragraph breaks, tags are stripped,
/// entities decoded, and `<img>` tags from the manuscript hosts become
/// image blocks in document order. Rationale: NSAttributedString's HTML
/// importer is slow, must run on the main thread, and gives no control
/// over styling or image policy; the hand parser is deterministic,
/// testable, and keeps the player's white-on-ambient typography. The
/// image host allowlist mirrors upstream's reader policy (https only,
/// xmcdn.com / ximalaya.com and subdomains, no userinfo, port 443).

// MARK: - Document model

enum ManuscriptBlock: Equatable {
    case paragraph(String)
    case image(URL)
}

struct ManuscriptDocument: Equatable {
    var blocks: [ManuscriptBlock] = []

    var isEmpty: Bool { blocks.isEmpty }
}

// MARK: - Service

final class XmlyManuscript {
    private let client: XmlyClient

    /// Per-instance memory cache (upstream caches per client too);
    /// a stored nil means "fetched, this track has no manuscript".
    private var cache: [String: ManuscriptDocument?] = [:]

    init(client: XmlyClient) {
        self.client = client
    }

    private func protocolError(_ message: String) -> XmlyException {
        XmlyException(code: "protocol", message: message, definitive: true)
    }

    /// Upstream `fetchManuscript`: the parsed manuscript document, or
    /// nil when the track has no official manuscript.
    func manuscript(trackId: String) async throws -> ManuscriptDocument? {
        let id = try xmlyIdentifier(trackId)
        if let cached = cache[id] { return cached }
        let response = try await client.request(
            method: "GET", origin: XmlyClient.searchOrigin,
            path: "/revision/track/simple",
            query: [("trackId", id)], account: false, signed: false)
        guard let data = response["data"]?.objectValue else {
            throw protocolError("文稿响应格式无效")
        }
        let track = xmlyMap(data["trackInfo"])
        if track["trackId"] != nil || track["id"] != nil {
            let found = xmlyText(track["trackId"] ?? track["id"])
            guard found == id else { throw protocolError("文稿响应格式无效") }
        }
        let lyric = track["lyric"]
        let draft = track["draft"]
        for value in [lyric, draft] {
            if let value, !value.isNull, value.stringValue == nil {
                throw protocolError("文稿内容格式无效")
            }
        }
        let raw = [lyric?.stringValue, draft?.stringValue]
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var document: ManuscriptDocument?
        if let raw {
            let parsed = HTMLManuscriptParser.parse(raw)
            document = parsed.isEmpty ? nil : parsed
        }
        cache.updateValue(document, forKey: id)
        return document
    }
}

// MARK: - HTML -> blocks parser

enum HTMLManuscriptParser {
    private static let imagePrefix = "\u{1}IMG"
    private static let imageSuffix = "\u{2}"

    private static let scriptStyleRegex = try! NSRegularExpression(
        pattern: #"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#)
    private static let blockBreakRegex = try! NSRegularExpression(
        pattern: #"(?i)(<br\b[^>]*>|<hr\b[^>]*>|</(p|div|li|ul|ol|h[1-6]|tr|table|section|article|blockquote|pre)\s*>)"#)
    private static let tagRegex = try! NSRegularExpression(
        pattern: #"<[^>]*>"#)
    private static let imgTagRegex = try! NSRegularExpression(
        pattern: #"(?i)<img\b[^>]*>"#)
    private static let imgSrcRegex = try! NSRegularExpression(
        pattern: #"(?i)\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
    private static let numericEntityRegex = try! NSRegularExpression(
        pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#)
    private static let spaceRunRegex = try! NSRegularExpression(
        pattern: #"[ \t\u{00A0}\u{3000}]+"#)

    static func parse(_ raw: String) -> ManuscriptDocument {
        var text = replacing(scriptStyleRegex, in: raw, with: "")
        var imageUrls: [URL] = []
        text = extractImages(from: text, into: &imageUrls)
        text = replacing(blockBreakRegex, in: text, with: "\n")
        text = replacing(tagRegex, in: text, with: "")
        text = decodeEntities(text)

        var document = ManuscriptDocument()
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix(imagePrefix), trimmed.hasSuffix(imageSuffix),
               let index = Int(trimmed.dropFirst(imagePrefix.count)
                                .dropLast(imageSuffix.count)),
               imageUrls.indices.contains(index) {
                document.blocks.append(.image(imageUrls[index]))
            } else {
                let collapsed = replacing(spaceRunRegex, in: trimmed, with: " ")
                if !collapsed.isEmpty {
                    document.blocks.append(.paragraph(collapsed))
                }
            }
        }
        return document
    }

    // MARK: Images

    /// Replaces every allowed `<img>` tag with a sentinel line holding
    /// its index in `urls`; disallowed images are dropped silently.
    private static func extractImages(from text: String,
                                      into urls: inout [URL]) -> String {
        let ns = text as NSString
        var result = ""
        var cursor = 0
        let matches = imgTagRegex.matches(
            in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            result += ns.substring(with: NSRange(
                location: cursor, length: match.range.location - cursor))
            let tag = ns.substring(with: match.range)
            if let url = imageSource(in: tag) {
                urls.append(url)
                result += "\n\(imagePrefix)\(urls.count - 1)\(imageSuffix)\n"
            }
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    /// Upstream reader's image policy: https, no userinfo, port 443,
    /// host xmcdn.com / ximalaya.com or a subdomain of either.
    private static func imageSource(in tag: String) -> URL? {
        let ns = tag as NSString
        guard let match = imgSrcRegex.firstMatch(
            in: tag, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        var source = ""
        for group in 1...3 where match.range(at: group).location != NSNotFound {
            source = ns.substring(with: match.range(at: group))
            break
        }
        source = decodeEntities(source)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: source),
              url.scheme == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host else { return nil }
        return (host == "xmcdn.com" || host.hasSuffix(".xmcdn.com")
                || host == "ximalaya.com" || host.hasSuffix(".ximalaya.com"))
            ? url : nil
    }

    // MARK: Entities

    private static func decodeEntities(_ text: String) -> String {
        var result = decodeNumericEntities(text)
        // Named entities; `&amp;` is decoded last so an escaped
        // "&amp;lt;" stays the literal text "&lt;".
        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&ensp;", " "), ("&emsp;", " "),
            ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&apos;", "'"),
            ("&hellip;", "…"), ("&mdash;", "—"), ("&ndash;", "–"),
            ("&lsquo;", "‘"), ("&rsquo;", "’"),
            ("&ldquo;", "“"), ("&rdquo;", "”"),
            ("&amp;", "&"),
        ]
        for (entity, replacement) in named {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    private static func decodeNumericEntities(_ text: String) -> String {
        let ns = text as NSString
        let matches = numericEntityRegex.matches(
            in: text, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            result += ns.substring(with: NSRange(
                location: cursor, length: match.range.location - cursor))
            let body = ns.substring(with: match.range(at: 1))
            let value: UInt32?
            if body.hasPrefix("x") || body.hasPrefix("X") {
                value = UInt32(body.dropFirst(), radix: 16)
            } else {
                value = UInt32(body, radix: 10)
            }
            if let value, let scalar = UnicodeScalar(value) {
                result += String(scalar)
            } else {
                result += ns.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    // MARK: Helpers

    private static func replacing(_ regex: NSRegularExpression,
                                  in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: template)
    }
}
