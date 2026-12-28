#if canImport(Security)
import Foundation
import Security

/// Shared by the app and its tunnel extension. Never leaves this iPhone, not even in a backup.
public struct Keychain: SecretStore {
    public init() {}

    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "PrivateIP", kSecAttrAccount: name, kSecUseDataProtectionKeychain: true]
    }

    public func get(_ name: String) -> Data? {
        var found: CFTypeRef?
        let search = query(name).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        return SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
    }

    public func set(_ name: String, _ value: Data?) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        // Readable after the first unlock, so the VPN can come back by itself while the iPhone is locked.
        let item = query(name).merging([kSecValueData: value, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        SecItemAdd(item as CFDictionary, nil)
    }
}
#endif
