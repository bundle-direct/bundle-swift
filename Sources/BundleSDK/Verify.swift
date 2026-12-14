import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Checks that a request came from Bundle (slash commands, interactivity, Events API, outgoing webhooks). Bundle signs as
/// Slack does, with its own header names:
///
///     X-Bundle-Request-Timestamp: <unix seconds>
///     X-Bundle-Signature: v0=<hex HMAC-SHA256(signing secret, "v0:" + timestamp + ":" + raw body)>
public enum RequestVerifier {
    public static let signatureHeader = "X-Bundle-Signature"
    public static let timestampHeader = "X-Bundle-Request-Timestamp"

    /// Throws `SignatureError` unless `body` is signed by `signingSecret` within `maxAge` seconds. `header` looks a
    /// header up by name (case-insensitively, as your framework does).
    public static func verify(signingSecret: String, body: Data, header: (String) -> String?, maxAge: TimeInterval = 300, now: Date = Date()) throws {
        guard let ts = header(timestampHeader) else { throw SignatureError(reason: "missing \(timestampHeader) header") }
        guard let sig = header(signatureHeader) else { throw SignatureError(reason: "missing \(signatureHeader) header") }
        guard let seconds = TimeInterval(ts) else { throw SignatureError(reason: "\(timestampHeader) is not a unix time") }
        guard abs(now.timeIntervalSince1970 - seconds) <= maxAge else { throw SignatureError(reason: "request timestamp is too old") }
        let want = "v0=" + hmacHex(signingSecret, Data("v0:\(ts):".utf8) + body)
        guard constantTimeEqual(Array(want.utf8), Array(sig.utf8)) else { throw SignatureError(reason: "signature mismatch") }
    }

    public static func isValid(signingSecret: String, body: Data, header: (String) -> String?, maxAge: TimeInterval = 300, now: Date = Date()) -> Bool {
        (try? verify(signingSecret: signingSecret, body: body, header: header, maxAge: maxAge, now: now)) != nil
    }

    /// The headers Bundle would send for `body`: for tests of your own endpoint.
    public static func sign(signingSecret: String, body: String, now: Date = Date()) -> [String: String] {
        let ts = String(Int(now.timeIntervalSince1970))
        return [timestampHeader: ts, signatureHeader: "v0=" + hmacHex(signingSecret, Data("v0:\(ts):\(body)".utf8))]
    }

    private static func hmacHex(_ secret: String, _ data: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: Data(secret.utf8))).map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        var diff = UInt8(a.count == b.count ? 0 : 1)
        for i in 0..<max(a.count, b.count) { diff |= (i < a.count ? a[i] : 0) ^ (i < b.count ? b[i] : 0) }
        return diff == 0
    }
}
