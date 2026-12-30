import Foundation
import Security

/// 识图密钥的 Keychain 读写：只走 `kSecClassGenericPassword`，
/// 保存在本机且首次解锁后可读，空字符串等价于删除。
final class KeychainStore {
    private let service: String

    init(service: String = "com.jimmy.ootd.vision") {
        self.service = service
    }

    func save(_ key: String, account: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete(account: account)
            return
        }
        delete(account: account)
        var query = base(account: account)
        query[kSecValueData as String] = Data(trimmed.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
            throw AppFailure.storage
        }
    }

    func load(account: String) -> String? {
        var query = base(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    func delete(account: String) {
        _ = SecItemDelete(base(account: account) as CFDictionary)
    }

    private func base(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
