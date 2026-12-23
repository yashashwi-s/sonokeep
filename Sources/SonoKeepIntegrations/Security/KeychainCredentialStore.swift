import Foundation
import Security

/// Errors thrown by `KeychainCredentialStore` when persisting sensitive credentials.
public enum KeychainCredentialError: Error, LocalizedError, Sendable, Equatable {
    case invalidUTF8Value
    case keychainStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8Value:
            return String(localized: "Credential value could not be encoded as UTF-8.")
        case .keychainStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return String(localized: "Keychain error: \(message)")
            }
            return String(localized: "Keychain operation failed with status \(String(status)).")
        }
    }
}

/// Secure macOS Keychain storage for third-party API keys, tokens, and session secrets
/// scoped under service `"audio.sonokeep.credentials"`.
public enum KeychainCredentialStore {
    public static let serviceName = "audio.sonokeep.credentials"

    /// Saves or updates a secret credential for `key` in the login Keychain.
    public static func save(key: String, value: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainCredentialError.invalidUTF8Value
        }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]

        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainCredentialError.keychainStatus(addStatus)
            }
            return
        }

        throw KeychainCredentialError.keychainStatus(updateStatus)
    }

    /// Loads the stored secret credential for `key`, or `nil` if absent or unreadable.
    public static func load(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Deletes the stored secret credential for `key` if present.
    public static func delete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}
