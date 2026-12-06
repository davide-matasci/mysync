import Foundation
import MysyncCore
import Security

/// The session (token and master key) between runs. It is kept in the iOS
/// Keychain and nowhere else, readable on this device only.
///
/// The notes app and the vault share it: both name the same Keychain group
/// first in Mysync.entitlements, and an item saved without naming a group
/// goes to the first one. So signing in to one app signs the other in, and
/// signing out of one signs the other out.
enum Keychain {
    private static let group = "xyz.matasci.mysync.shared"

    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "xyz.matasci.mysync",
        kSecAttrAccount as String: "session",
    ]

    private struct Stored: Codable {
        var server, username, token, masterKey: String
    }

    static func load() -> SessionInfo? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let result = found as? [String: Any],
              let data = result[kSecValueData as String] as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data)
        else { return nil }
        let info = SessionInfo(server: stored.server, username: stored.username, token: stored.token, masterKey: stored.masterKey)
        // A session kept before the apps shared one is in this app's own
        // group, where the other app cannot see it: move it.
        if let kept = result[kSecAttrAccessGroup as String] as? String, !kept.hasSuffix(group) {
            try? save(info)
        }
        return info
    }

    static func save(_ info: SessionInfo) throws {
        let stored = Stored(server: info.server, username: info.username, token: info.token, masterKey: info.masterKey)
        var fresh = item
        fresh[kSecValueData as String] = try JSONEncoder().encode(stored)
        fresh[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        clear()
        let status = SecItemAdd(fresh as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "The sign-in could not be kept in the Keychain (\(status)).",
            ])
        }
    }

    /// Signing out: nothing of the session stays on the device, in either group.
    static func clear() {
        while SecItemDelete(item as CFDictionary) == errSecSuccess {}
    }
}
