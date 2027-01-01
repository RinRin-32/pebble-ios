import Foundation
import Security

/// Address and login for the share sheet, which is a program of its own and
/// cannot see the web view's cookies. It is in the keychain of this device,
/// readable only by this app's own parts and while the phone is unlocked, and
/// only while "Share sheet" is switched on.
struct SharedLogin: Codable, Equatable, Sendable {
    let address: String
    let cookie: String

    // Without an access group the keychain takes the first one of the
    // entitlements: the shared one. So no team id is needed here.
    private static var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "pebble share sheet",
            kSecUseDataProtectionKeychain: true,
        ]
    }

    @discardableResult func save() -> Bool {
        Self.delete()
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let new = Self.item.merging([
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]) { $1 }
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }

    static func read() -> SharedLogin? {
        var found: CFTypeRef?
        let query = item.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data
        else { return nil }
        return try? JSONDecoder().decode(SharedLogin.self, from: data)
    }

    static func delete() { SecItemDelete(item as CFDictionary) }
}
