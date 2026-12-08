import Foundation
import Security

/// Read-only access to the old login Keychain entries, used once to migrate the API keys into
/// CredentialStore. Never written or deleted: both would trigger a password prompt.
enum Keychain {
    static let service = "RipRenamer"

    /// The stored value and whether the Keychain gave a definite answer (found, or no such entry).
    /// A cancelled or denied prompt is not definite: the caller must ask again next time.
    static func lookup(account: String) -> (value: String?, definite: Bool) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return (nil, status == errSecItemNotFound)
        }
        return (String(data: data, encoding: .utf8), true)
    }
}
