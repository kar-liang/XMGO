import CommonCrypto
import CryptoKit
import Foundation

/// Errors mirroring the upstream XmlyException codes/messages used by
/// xmly_crypto.dart.
enum XmlyError: Error, CustomStringConvertible {
    case invalidEncoding
    case invalidPaidMedia
    case invalidID

    var code: String {
        switch self {
        case .invalidEncoding: return "invalid_encoding"
        case .invalidPaidMedia: return "invalid_paid_media"
        case .invalidID: return "invalid_id"
        }
    }

    var description: String {
        switch self {
        case .invalidEncoding:
            return "喜马拉雅播放协议解码失败，可能需要更新客户端协议"
        case .invalidPaidMedia:
            return "付费音频协议无效，可能需要更新客户端协议"
        case .invalidID:
            return "喜马拉雅 ID 必须是正整数或 xmly:正整数"
        }
    }
}

/// Line-by-line Swift port of the playback-relevant parts of upstream
/// `lib/api/xmly_crypto.dart` (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later).
///
/// Deliberately NOT ported:
/// - `activitySignature` — grep over upstream lib/ shows its only call site is
///   `XmlyClient._activity` (xmly_client.dart:1478), the free-quota system
///   this rewrite drops (the user listens with a paid membership account).
///
/// Deliberately ported even though it sits next to the quota code:
/// - `freshTicket` — grep shows it is the `x-tk` header built in
///   `XmlyClient._attempt` (xmly_client.dart:678) for *every* signed request,
///   including the baseInfo play-info request, so playback depends on it.
///
/// `xmlyIdentifier` lives in upstream `lib/models/xmly_models.dart`; it is
/// reproduced here because `paidMediaUrl` depends on it.
enum XmlyCrypto {
    // MARK: - Constants (verbatim from upstream)

    /// playKey: hex bf56792c145e706d1dd26c04feba6a8c
    static let playKey: [UInt8] = hexBytes("bf56792c145e706d1dd26c04feba6a8c")

    /// durationKey: ascii "jkq1hsksjxg4mf2y"
    static let durationKey: [UInt8] = Array("jkq1hsksjxg4mf2y".utf8)

    /// _paidFileKey: hex 6130516e6a54614139596963526a3748
    private static let paidFileKey: [UInt8] = hexBytes("6130516e6a54614139596963526a3748")

    /// _paidEpKey: ascii "MZe3GV3txvMOKb1p"
    private static let paidEpKey: [UInt8] = Array("MZe3GV3txvMOKb1p".utf8)

    /// _ticketMaterial (29 bytes, hex)
    private static let ticketMaterial: [UInt8] = hexBytes(
        "b0b1a8ac34e66efa95c7f4157cf8b6ba33dfc2075e41fb964f2e12dcaa")

    static func hexBytes(_ value: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(value.count / 2)
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            out.append(UInt8(value[index..<next], radix: 16) ?? 0)
            index = next
        }
        return out
    }

    // MARK: - AES-ECB (PKCS7) via CommonCrypto

    /// Raw AES-ECB with PKCS7 padding. CryptoKit has no ECB mode, so this goes
    /// through CCCrypt exactly like package:encrypt's AESMode.ecb + PKCS7.
    static func aesECB(_ data: [UInt8], key: [UInt8], encrypt: Bool) -> [UInt8]? {
        guard key.count == kCCKeySizeAES128 || key.count == kCCKeySizeAES192
                || key.count == kCCKeySizeAES256 else { return nil }
        let capacity = data.count + kCCBlockSizeAES128
        var out = [UInt8](repeating: 0, count: capacity)
        var outLength = 0
        let status = CCCrypt(
            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            key, key.count,
            nil,
            data, data.count,
            &out, capacity,
            &outLength)
        guard status == kCCSuccess else { return nil }
        return Array(out[..<outLength])
    }

    // MARK: - encrypt / decrypt (upstream: JSON map <-> wrapped base64url)

    /// Upstream encrypt() jsonEncode()s a map, AES-ECB encrypts the UTF-8
    /// bytes, base64url-encodes, wraps at 76 columns and appends a trailing
    /// newline. This port takes the already-encoded JSON string so the caller
    /// controls key order exactly as Dart's insertion-ordered maps do.
    static func encryptJSON(_ json: String, key: [UInt8]) throws -> String {
        let raw = Array(json.utf8)
        guard raw.count <= 2 * 1024 * 1024 else { throw XmlyError.invalidEncoding }
        guard let cipher = aesECB(raw, key: key, encrypt: true) else {
            throw XmlyError.invalidEncoding
        }
        let encoded = Data(cipher).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        var lines: [String] = []
        var index = encoded.startIndex
        while index < encoded.endIndex {
            let next = encoded.index(index, offsetBy: 76, limitedBy: encoded.endIndex)
                ?? encoded.endIndex
            lines.append(String(encoded[index..<next]))
            index = next
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Upstream decrypt(): strips CR/LF, validates the base64 alphabet,
    /// normalizes url-safe base64, AES-ECB decrypts and UTF-8 decodes
    /// (malformed UTF-8 is an error, matching allowMalformed: false).
    static func decrypt(_ value: String, key: [UInt8]) throws -> String {
        do {
            guard value.count <= 4 * 1024 * 1024 else { throw XmlyError.invalidEncoding }
            let text = value.replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            guard text.range(of: #"^[A-Za-z0-9+/_\-]*={0,2}$"#, options: .regularExpression) != nil
            else { throw XmlyError.invalidEncoding }
            guard let bytes = base64NormalizedDecode(text),
                  !bytes.isEmpty, bytes.count % 16 == 0,
                  let plain = aesECB(bytes, key: key, encrypt: false),
                  let decoded = String(bytes: plain, encoding: .utf8)
            else { throw XmlyError.invalidEncoding }
            return decoded
        } catch let error as XmlyError {
            throw error
        } catch {
            throw XmlyError.invalidEncoding
        }
    }

    /// Equivalent of Dart's base64.decode(base64.normalize(text)): converts
    /// the url-safe alphabet to the standard one and restores padding.
    static func base64NormalizedDecode(_ text: String) -> [UInt8]? {
        var standard = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while standard.count % 4 != 0 { standard += "=" }
        guard let data = Data(base64Encoded: standard) else { return nil }
        return Array(data)
    }

    // MARK: - paidMediaUrl

    struct PaidMediaMetadata {
        var fileId: String
        var ep: String
        var domain: String
        var apiVersion: String
        /// Whole seconds; upstream accepts any finite num equal to its
        /// integer value in 1...2147483647.
        var duration: Int
    }

    /// Reconstruct the official mobile paid-media URL; `uid` is the listening
    /// account, not the uploader uid in the paid metadata response.
    /// Ported clause-by-clause from upstream paidMediaUrl(), including all
    /// validation; any failure throws .invalidPaidMedia like upstream.
    static func paidMediaUrl(_ metadata: PaidMediaMetadata, uid: String) throws -> String {
        do {
            return try paidMediaUrlChecked(metadata, uid: uid)
        } catch {
            throw XmlyError.invalidPaidMedia
        }
    }

    private static func paidMediaUrlChecked(_ metadata: PaidMediaMetadata, uid: String) throws -> String {
        guard metadata.fileId.count <= 16384,
              metadata.ep.count <= 16384,
              metadata.domain.count <= 1024,
              metadata.apiVersion.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              metadata.duration > 0, metadata.duration <= 2_147_483_647
        else { throw XmlyError.invalidPaidMedia }

        guard let origin = URL(string: metadata.domain),
              let scheme = origin.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil,
              origin.query == nil, origin.fragment == nil,
              origin.path.isEmpty || origin.path == "/",
              origin.port == nil || origin.port == 80 || origin.port == 443
        else { throw XmlyError.invalidPaidMedia }

        let filename = try decrypt(metadata.fileId, key: paidFileKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard filename.range(of: #"^[A-Za-z0-9][A-Za-z0-9/_.-]*\.(?:m4a|mp3)$"#,
                             options: .regularExpression) != nil,
              !filename.components(separatedBy: "/").contains(where: {
                  $0.isEmpty || $0 == "." || $0 == ".."
              })
        else { throw XmlyError.invalidPaidMedia }

        guard metadata.ep.range(of: #"^[A-Za-z0-9+/_\-]*={0,2}$"#, options: .regularExpression) != nil,
              var epBytes = base64NormalizedDecode(metadata.ep), !epBytes.isEmpty
        else { throw XmlyError.invalidPaidMedia }

        // RC4 variant (KSA + PRGA, no drop) over the ep bytes.
        var state = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { state[i] = UInt8(i) }
        var j = 0
        for i in 0..<256 {
            j = (j + Int(state[i]) + Int(paidEpKey[i % paidEpKey.count])) & 255
            state.swapAt(i, j)
        }
        var i = 0
        j = 0
        for n in epBytes.indices {
            i = (i + 1) & 255
            j = (j + Int(state[i])) & 255
            state.swapAt(i, j)
            epBytes[n] ^= state[(Int(state[i]) + Int(state[j])) & 255]
        }

        guard let epText = String(bytes: epBytes, encoding: .utf8) else {
            throw XmlyError.invalidPaidMedia
        }
        let parts = epText.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "-")
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty }),
              parts[1].range(of: #"^[a-fA-F0-9]{32}$"#, options: .regularExpression) != nil,
              parts[3].range(of: #"^[0-9]{10,20}$"#, options: .regularExpression) != nil
        else { throw XmlyError.invalidPaidMedia }

        // Dart Uri.replace(path:queryParameters:).toString(): path characters
        // in the validated filename are all path-safe, query values go through
        // Dart's encodeQueryComponent. Parameter order matches upstream.
        let query: [(String, String)] = [
            ("buy_key", parts[0]),
            ("duration", String(metadata.duration)),
            ("sign", parts[1]),
            ("timestamp", parts[3]),
            ("token", parts[2]),
            ("uid", try xmlyIdentifier(uid)),
            ("is_charge", "true"),
        ]
        let queryString = query
            .map { "\(dartEncodeQueryComponent($0.0))=\(dartEncodeQueryComponent($0.1))" }
            .joined(separator: "&")
        let authority: String
        if let port = origin.port {
            authority = "\(scheme)://\(host):\(port)"
        } else {
            authority = "\(scheme)://\(host)"
        }
        return "\(authority)/download/\(metadata.apiVersion)/\(filename)?\(queryString)"
    }

    /// Dart's Uri.encodeQueryComponent: percent-encodes everything except
    /// letters, digits and `-_.!~*'()`, with space encoded as `+`.
    static func dartEncodeQueryComponent(_ value: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()".utf8)
        var out = ""
        for byte in value.utf8 {
            if byte == 0x20 {
                out += "+"
            } else if allowed.contains(byte) {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    // MARK: - freshTicket (x-tk header for signed requests)

    /// Ported from upstream freshTicket(). Non-deterministic by design
    /// (secure random UUID + wall clock), so correctness is structural:
    /// "TAC" + base64url(payload(36) + sha256(32) + suffix) without padding,
    /// where the digest covers payload + "TAC" + ticketMaterial + suffix and
    /// payload embeds md5("uid|deviceId"). Verified against the original Dart
    /// code in tools/crypto-harness (see Tests/crypto-vectors.json).
    static func freshTicket(uid: String, deviceId: String, attributes: String? = nil) -> String {
        let identity = md5Bytes(Array("\(uid)|\(deviceId)".utf8))
        var uuid = [UInt8](repeating: 0, count: 16)
        var generator = SystemRandomNumberGenerator()
        for index in uuid.indices { uuid[index] = UInt8.random(in: 0...255, using: &generator) }
        uuid[6] = (uuid[6] & 15) | 64
        uuid[8] = (uuid[8] & 63) | 128
        let seconds = Int(Date().timeIntervalSince1970)
        var payload: [UInt8] = [
            UInt8((seconds >> 24) & 255),
            UInt8((seconds >> 16) & 255),
            UInt8((seconds >> 8) & 255),
            UInt8(seconds & 255),
        ]
        payload += identity
        for i in 0..<16 { payload.append(uuid[i] ^ identity[i]) }
        let suffixText = "com.ximalaya.ting.lite!1.3.24!3.4.10.3!"
            + (attributes ?? "b=lite&s=lite_track_play_url&&u=\(uid)")
        let suffix = Array(suffixText.utf8)
        var digestInput = payload
        digestInput += Array("TAC".utf8)
        digestInput += ticketMaterial
        digestInput += suffix
        let digest = SHA256.hash(data: Data(digestInput))
        var body = payload
        body += Array(digest)
        body += suffix
        let encoded = Data(body).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "TAC" + encoded
    }

    // MARK: - Hash helpers

    static func md5Bytes(_ data: [UInt8]) -> [UInt8] {
        Array(Insecure.MD5.hash(data: Data(data)))
    }

    static func md5Hex(_ value: String) -> String {
        md5Bytes(Array(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Upstream xmlyIdentifier() from lib/models/xmly_models.dart: validates a
/// positive-integer ID (optionally "xmly:"-prefixed, up to 19 digits) and
/// returns the bare digits.
func xmlyIdentifier(_ value: String) throws -> String {
    guard let match = value.range(of: #"^(?:xmly:)?([1-9][0-9]{0,18})$"#,
                                  options: .regularExpression),
          match == value.startIndex..<value.endIndex
    else { throw XmlyError.invalidID }
    let stripped = value.hasPrefix("xmly:") ? String(value.dropFirst(5)) : value
    return stripped
}
