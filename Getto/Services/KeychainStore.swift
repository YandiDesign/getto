import Foundation
import Security

/// Penyimpanan rahasia (cookie, password, header sensitif) di Keychain.
/// File JSON antrean/settings sengaja tidak menyimpan nilai ini.
enum KeychainStore {
    private static let service = "com.getto.app"

    static func string(for key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        guard let value, !value.isEmpty else {
            SecItemDelete(base as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let updated = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if updated != errSecSuccess {
                Logger.log("Keychain: gagal update entri \(key) (status \(updated))")
            }
        } else if status != errSecSuccess {
            // Jangan diam: caller perlu tahu kredensial tidak tersimpan.
            Logger.log("Keychain: gagal simpan entri \(key) (status \(status))")
        }
    }

    // MARK: - Header sensitif per item antrean

    /// Cookie/Authorization milik satu unduhan tidak boleh ditulis ke
    /// queue.json. Disimpan di Keychain dengan kunci ber-UUID item.
    static func itemHeadersKey(_ id: UUID) -> String { "item.\(id.uuidString).headers" }

    static func setItemHeaders(_ headers: [String: String], for id: UUID) {
        setDictionary(headers, for: itemHeadersKey(id))
    }

    static func itemHeaders(for id: UUID) -> [String: String] {
        dictionary(for: itemHeadersKey(id))
    }

    static func deleteItemHeaders(for id: UUID) {
        set(nil, for: itemHeadersKey(id))
    }

    /// Kamus header sensitif disimpan sebagai JSON di satu entri Keychain.
    static func dictionary(for key: String) -> [String: String] {
        guard let raw = string(for: key), let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: String] else { return [:] }
        return dict
    }

    static func setDictionary(_ value: [String: String], for key: String) {
        guard !value.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: value),
              let raw = String(data: data, encoding: .utf8) else {
            set(nil, for: key)
            return
        }
        set(raw, for: key)
    }
}
