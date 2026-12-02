import Foundation

// CONTRACT (owned by the "core-cookies" agent): keep every public signature unchanged.
// Generic-password items in the login keychain. Used for the manually pasted cookie header.

public enum KeychainStore {
    public static let service = "com.kevin77688.GeminiUsageBar"

    public static func save(_ value: String, account: String, service: String = KeychainStore.service) throws {
        throw UsageError.keychain("KeychainStore.save not implemented")
    }

    public static func load(account: String, service: String = KeychainStore.service) -> String? {
        nil
    }

    public static func delete(account: String, service: String = KeychainStore.service) {}
}
