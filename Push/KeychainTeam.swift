import Foundation
import Security

/// The team's prefix of the app's keychain groups ("ABCDE12345."), for the group the app and its extension share. Read
/// from the Keychain, which puts an item without a group in the app's first one (`$(AppIdentifierPrefix)…` in the
/// entitlements), rather than written in the code (#4780): the team is the signing's to say.
enum KeychainTeam {
    static let service = "sh.nightdrive.app.team"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: String?

    /// nil when the Keychain can't be read (before the first unlock after a restart): asked again next time
    static var prefix: String? {
        lock.lock()
        defer { lock.unlock() }
        if let known { return known }
        known = probe()
        return known
    }

    /// The prefix of a group name: up to its first dot, the dot included
    static func prefix(ofGroup group: String) -> String? {
        guard let dot = group.firstIndex(of: "."), dot != group.startIndex else { return nil }
        return String(group[...dot])
    }

    /// An empty item of its own, made once (this device only), whose group says the team
    private static func probe() -> String? {
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: "team"]
        var query = item
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound {
            var add = item
            add[kSecReturnAttributes as String] = true
            add[kSecValueData as String] = Data()
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecAttrSynchronizable as String] = false
            status = SecItemAdd(add as CFDictionary, &out)
        }
        guard status == errSecSuccess, let attributes = out as? [String: Any],
              let group = attributes[kSecAttrAccessGroup as String] as? String else { return nil }
        return prefix(ofGroup: group)
    }
}
