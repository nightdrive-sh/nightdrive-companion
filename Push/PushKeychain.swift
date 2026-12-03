import Foundation
import Security

/// The notification keys in the Keychain, in a group the app and its notification extension share
/// (`keychain-access-groups` in both entitlements). Readable after the first unlock: most notifications arrive on a
/// locked phone, and with the default ("when unlocked") the extension couldn't open them. Never synchronized: a key
/// belongs to this device's subscriptions. As Ferry's PushKeychain, with Nightdrive's own group.
struct PushKeychain: Sendable {
    static let accessGroup = "279G2UNHPN.sh.nightdrive.app.shared"
    static let service = "sh.nightdrive.app.push"

    private let group: String

    init(accessGroup: String = PushKeychain.accessGroup) { group = accessGroup }

    private var attributes: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: "keys",
         kSecAttrAccessGroup as String: group,
         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
         kSecAttrSynchronizable as String: false]
    }

    func load() -> PushKeys? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(PushKeys.self, from: data)
    }

    func loadOrCreate() throws -> PushKeys {
        if let keys = load() { return keys }
        let keys = PushKeys.generate()
        var item = attributes
        item[kSecValueData as String] = try JSONEncoder().encode(keys)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return keys
    }
}
