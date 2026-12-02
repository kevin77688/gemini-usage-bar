import CommonCrypto
import Foundation
import Security

/// Chromium's macOS cookie encryption ("v10"): AES-128-CBC with a key derived from the
/// "<Browser> Safe Storage" Keychain password. Decrypted values are secrets — never log them.
enum ChromiumCookieCrypto {
    private static let salt = Array("saltysalt".utf8)
    private static let iterations: UInt32 = 1003
    private static let keyLength = kCCKeySizeAES128
    private static let initializationVector = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
    private static let versionPrefix = Data("v10".utf8)
    /// Since cookie DB version 24 the plaintext starts with SHA-256(host_key).
    static let domainHashLength = 32

    /// PBKDF2-HMAC-SHA1(password, "saltysalt", 1003 iterations) → 16-byte AES key.
    static func deriveKey(password: Data) -> Data? {
        guard !password.isEmpty else { return nil }
        let length = keyLength
        var key = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBytes { raw -> Int32 in
            let passwordBytes = raw.bindMemory(to: CChar.self)
            return CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passwordBytes.baseAddress, passwordBytes.count,
                salt, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                iterations,
                &key, length
            )
        }
        return status == Int32(kCCSuccess) ? Data(key) : nil
    }

    /// AES-128-CBC decrypt with Chromium's fixed IV (16 × 0x20) and PKCS#7 padding.
    static func decryptAES128CBC(_ ciphertext: Data, key: Data) -> Data? {
        guard !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0, key.count == keyLength else { return nil }
        let capacity = ciphertext.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var produced = 0
        let status = key.withUnsafeBytes { keyBytes in
            ciphertext.withUnsafeBytes { cipherBytes in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding),
                    keyBytes.baseAddress, keyBytes.count,
                    initializationVector,
                    cipherBytes.baseAddress, cipherBytes.count,
                    &output, capacity,
                    &produced
                )
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else { return nil }
        return Data(output.prefix(produced))
    }

    /// Plain value of an `encrypted_value` blob, or nil when it is not "v10" data or fails to decrypt.
    static func decryptCookieValue(_ blob: Data, key: Data, databaseVersion: Int) -> String? {
        guard blob.count > versionPrefix.count, blob.prefix(versionPrefix.count) == versionPrefix else { return nil }
        guard var plaintext = decryptAES128CBC(Data(blob.dropFirst(versionPrefix.count)), key: key) else { return nil }
        if databaseVersion >= 24 {
            guard plaintext.count >= domainHashLength else { return nil }
            plaintext = Data(plaintext.dropFirst(domainHashLength))
        }
        return String(data: plaintext, encoding: .utf8)
    }
}

/// Reads "<Browser> Safe Storage" from the login Keychain (may show the macOS access prompt).
enum ChromiumSafeStorage {
    static func password(for browser: ChromiumBrowser) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: browser.safeStorageService,
            kSecAttrAccount as String: browser.safeStorageAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            throw keychainError(status: status, browser: browser)
        }
        guard let data = result as? Data, !data.isEmpty else {
            throw UsageError.keychain(accessHint(browser))
        }
        return data
    }

    static func keychainError(status: OSStatus, browser: ChromiumBrowser) -> UsageError {
        let item = "“\(browser.safeStorageService)”"
        let name = browser.kind.displayName
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            return .keychain(
                "Keychain access to \(item) was denied. Allow GeminiUsageBar to access \(item) in the Keychain prompt (choose “Always Allow”) to read \(name) cookies, or sign in another way."
            )
        case errSecItemNotFound:
            return .keychain("No \(item) item was found in the Keychain. Open \(name) once so it can create it, then try again.")
        case errSecInteractionNotAllowed:
            return .keychain("The Keychain is locked. Unlock it, then allow GeminiUsageBar to access \(item) in the Keychain prompt.")
        default:
            return .keychain(accessHint(browser, detail: "Keychain error \(status)"))
        }
    }

    static func accessHint(_ browser: ChromiumBrowser, detail: String? = nil) -> String {
        let suffix = detail.map { " (\($0))" } ?? ""
        return "Allow GeminiUsageBar to access “\(browser.safeStorageService)” in the Keychain prompt to read \(browser.kind.displayName) cookies\(suffix)."
    }
}

/// Derived AES keys per browser, cached in memory only so a refresh does not ask the Keychain
/// (and possibly the user) again. Thread-safe.
final class ChromiumKeyStore: @unchecked Sendable {
    typealias PasswordProvider = @Sendable (ChromiumBrowser) throws -> Data

    /// Process-wide store backed by the real Keychain.
    static let shared = ChromiumKeyStore { try ChromiumSafeStorage.password(for: $0) }

    private let provider: PasswordProvider
    /// Held while the Keychain is read, so concurrent readers share one Keychain prompt.
    private let fetchLock = NSLock()
    /// Guards `keys` and `generation`; never held while the Keychain is read, so forgetting keys
    /// never waits for a pending Keychain prompt.
    private let stateLock = NSLock()
    private var keys: [BrowserKind: Data] = [:]
    /// Bumped whenever keys are forgotten: a read that was pending meanwhile isn't cached.
    private var generation = 0

    init(provider: @escaping PasswordProvider) {
        self.provider = provider
    }

    /// The AES key for `browser`; fetches the Safe Storage password on first use.
    func key(for browser: ChromiumBrowser) throws -> Data {
        if let key = stateLock.withLock({ keys[browser.kind] }) { return key }
        fetchLock.lock()
        defer { fetchLock.unlock() }
        // Another reader may have fetched it while this one waited.
        let (cached, startGeneration) = stateLock.withLock { (keys[browser.kind], generation) }
        if let cached { return cached }
        let password: Data
        do {
            password = try provider(browser)
        } catch let error as UsageError {
            throw error
        } catch {
            throw UsageError.keychain(ChromiumSafeStorage.accessHint(browser))
        }
        guard let key = ChromiumCookieCrypto.deriveKey(password: password) else {
            throw UsageError.keychain(ChromiumSafeStorage.accessHint(browser))
        }
        stateLock.withLock {
            if generation == startGeneration {
                keys[browser.kind] = key
            }
        }
        return key
    }

    /// Forgets the cached key (e.g. after it failed to decrypt anything).
    func invalidate(_ kind: BrowserKind) {
        stateLock.withLock {
            keys[kind] = nil
            generation &+= 1
        }
    }

    /// Forgets every cached key (e.g. on sign-out). Never blocks on a pending Keychain read.
    func invalidateAll() {
        stateLock.withLock {
            keys.removeAll()
            generation &+= 1
        }
    }
}

extension BrowserCookieImporter {
    /// Drops the browser Safe Storage keys cached in memory (sign-out): the next import of
    /// Chromium cookies reads the Keychain again. Cheap; never waits for a Keychain prompt.
    public static func forgetCachedKeys() {
        ChromiumKeyStore.shared.invalidateAll()
    }
}
