import Foundation
import SailCore
import Security

/// One generic password per exact endpoint. API keys never enter a codable preferences object.
/// Keychain interactions can require a system prompt, so do not perform them on the UI thread.
actor Secrets {
    private let service = "net.voxsail.mac.model"
    private func query(_ scope: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: scope,
            kSecAttrSynchronizable as String: false,
        ]
    }
    func get(_ scope: String) throws -> String {
        var row = query(scope)
        row[kSecReturnData as String] = true
        row[kSecMatchLimit as String] = kSecMatchLimitOne
        var data: CFTypeRef?
        let status = SecItemCopyMatching(row as CFDictionary, &data)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let bytes = data as? Data, let key = String(data: bytes, encoding: .utf8) else {
            throw statusError(status)
        }
        return key
    }
    func set(_ key: String, for scope: String) throws {
        guard !key.isEmpty else { throw SailError("没有可保存的密钥。") }
        var row = query(scope)
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(row as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            row[kSecAttrLabel as String] = "声帆 · " + scope
            row[kSecValueData as String] = Data(key.utf8)
            status = SecItemAdd(row as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw statusError(status) }
    }
    func remove(_ scope: String) throws {
        let status = SecItemDelete(query(scope) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw statusError(status) }
    }
    private func statusError(_ status: OSStatus) -> SailError {
        SailError("钥匙串操作没有完成（\(status)）。请确认钥匙串已解锁，并允许此应用访问。")
    }
}
