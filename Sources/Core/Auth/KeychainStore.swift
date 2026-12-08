import Foundation
import Security

enum KeychainStore {
    private static let service = "com.sny.aethermail.accounts"
    private static let accountsKey = "mail_accounts_v1"
    private static let activeAccountKey = "active_account_id_v1"

    static func loadAccounts() -> [MailAccount] {
        guard let data = readData(forKey: accountsKey) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([MailAccount].self, from: data)) ?? []
    }

    static func saveAccounts(_ accounts: [MailAccount]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(accounts) else { return }
        writeData(data, forKey: accountsKey)
    }

    static func loadActiveAccountId() -> UUID? {
        guard let data = readData(forKey: activeAccountKey),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        return UUID(uuidString: raw)
    }

    static func saveActiveAccountId(_ id: UUID?) {
        guard let id else {
            deleteValue(forKey: activeAccountKey)
            return
        }
        if let data = id.uuidString.data(using: .utf8) {
            writeData(data, forKey: activeAccountKey)
        }
    }

    private static func readData(forKey key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func writeData(_ data: Data, forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private static func deleteValue(forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
