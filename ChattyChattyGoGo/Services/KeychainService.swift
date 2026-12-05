import Foundation
import Security

/// Storage for the OpenCode Go API key.
///
/// The key never leaves the device and is stored in the keychain, not in the app's
/// preferences or in SwiftData.
enum KeychainService {
    private static let service = "pt.com.desousa.filipe.ChattyChattyGoGo"
    /// The previous bundle id's keychain entry. Kept as a read fallback so an
    /// existing install doesn't lose its key when upgrading to the new bundle id.
    private static let legacyService = "com.filipedesousa.ChattyChattyGoGo"
    private static let account = "opencode-go-api-key"

    enum KeychainError: LocalizedError {
        case unexpectedStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case .unexpectedStatus(let status):
                "Keychain error (status \(status))."
            }
        }
    }

    static func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete()
            return
        }
        let data = Data(trimmed.utf8)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var insert = query
            insert.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }
        throw KeychainError.unexpectedStatus(updateStatus)
    }

    static func read() -> String? {
        if let value = read(service: service) { return value }
        // Migrate a key stored under the previous (pre-rename) bundle id.
        // The legacy entry is deleted only once the new one is safely saved;
        // a failed migration keeps the old copy rather than losing the key.
        if let value = read(service: legacyService) {
            do {
                try save(value)
                delete(service: legacyService)
            } catch {
                // Keep the legacy entry; the value is still returned below.
            }
            return value
        }
        return nil
    }

    private static func read(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func delete() {
        delete(service: service)
        delete(service: legacyService)
    }
}
