import Foundation
import MysyncCore
import Security

/// The session (token and master key) between runs. It is kept in the iOS
/// Keychain and nowhere else, readable on this device only.
enum Keychain {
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
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data)
        else { return nil }
        return SessionInfo(server: stored.server, username: stored.username, token: stored.token, masterKey: stored.masterKey)
    }

    static func save(_ info: SessionInfo) throws {
        let stored = Stored(server: info.server, username: info.username, token: info.token, masterKey: info.masterKey)
        var fresh = item
        fresh[kSecValueData as String] = try JSONEncoder().encode(stored)
        fresh[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(item as CFDictionary)
        let status = SecItemAdd(fresh as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "The sign-in could not be kept in the Keychain (\(status)).",
            ])
        }
    }

    /// Signing out: nothing of the session stays on the device.
    static func clear() {
        SecItemDelete(item as CFDictionary)
    }
}
