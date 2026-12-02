import Foundation
import Security

// CONTRACT (owned by the "core-cookies" agent): keep every public signature unchanged.
// Generic-password items in the login keychain. Used for the manually pasted cookie header.

public enum KeychainStore {
    public static let service = "com.kevin77688.GeminiUsageBar"

    /// Stores `value` (UTF-8) for `account`, updating the existing item or adding a new one
    /// (`kSecAttrAccessibleAfterFirstUnlock`). Errors never contain the value.
    public static func save(_ value: String, account: String, service: String = KeychainStore.service) throws {
        let query = baseQuery(account: account, service: service)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                // Added concurrently between our update and add: update that item instead.
                status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else {
            throw UsageError.keychain("Couldn't save to the Keychain: \(describe(status)).")
        }
    }

    /// The stored value, or nil when there is no item (or it can't be read).
    public static func load(account: String, service: String = KeychainStore.service) -> String? {
        var query = baseQuery(account: account, service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether an item exists for `account`. Asks for attributes only (never the secret), so it does
    /// not trigger a Keychain access prompt even when the item's ACL no longer matches this binary
    /// (ad-hoc signed rebuilds).
    public static func exists(account: String, service: String = KeychainStore.service) -> Bool {
        var query = baseQuery(account: account, service: service)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Removes the item; succeeds silently when there is none.
    public static func delete(account: String, service: String = KeychainStore.service) {
        let query = baseQuery(account: account, service: service)
        // The file-based keychain may delete one match per call; stop at "not found" (or any error).
        var deleted = 0
        while deleted < 8, SecItemDelete(query as CFDictionary) == errSecSuccess {
            deleted += 1
        }
    }

    private static func baseQuery(account: String, service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func describe(_ status: OSStatus) -> String {
        let message = SecCopyErrorMessageString(status, nil) as String?
        return "\(message ?? "error") (\(status))"
    }
}
