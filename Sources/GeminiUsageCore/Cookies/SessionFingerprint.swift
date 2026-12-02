import CommonCrypto
import Foundation

extension CookieHeaderBuilder {
    /// Session cookies that identify the signed-in Google session, most specific first.
    static let sessionFingerprintCookieNames = ["SID", "__Secure-1PSID", "__Secure-3PSID"]

    /// A short one-way tag of the Google session in `header`, so two headers can be compared
    /// ("same session?") without keeping the cookie: the first 8 bytes, hex-encoded, of the
    /// SHA-256 of the `SID` value, else of `__Secure-1PSID`, else of `__Secure-3PSID`. Nil when
    /// none of them has a value. Still derived from a secret: keep it in memory only, never log
    /// or persist it.
    public static func sessionFingerprint(_ header: String) -> String? {
        let pairs = CookieText.pairs(in: normalizePastedHeader(header))
        for name in sessionFingerprintCookieNames {
            let value = pairs.lazy
                .filter { $0.name == name }
                .map { CookieText.stripQuotes($0.value) }
                .first { !$0.isEmpty }
            if let value {
                return digestPrefix(of: value)
            }
        }
        return nil
    }

    private static func digestPrefix(of value: String) -> String {
        let bytes = Array(value.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
