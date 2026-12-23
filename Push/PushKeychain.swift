import Foundation
import Security

/// The notification keys in the Keychain, in a group the app and its notification extension share
/// (`keychain-access-groups` in both entitlements). Readable after the first unlock: most notifications arrive on a
/// locked phone, and with the default ("when unlocked") the extension couldn't open them. Never synchronized: a key
/// belongs to this device's subscriptions. As Ferry's PushKeychain, with Nightdrive's own group, its team read from
/// the Keychain (KeychainTeam).
struct PushKeychain: Sendable {
    static let groupName = "sh.nightdrive.app.shared"
    static var accessGroup: String? { KeychainTeam.prefix.map { $0 + groupName } }
    static let service = "sh.nightdrive.app.push"

    /// nil: the group isn't known (the Keychain locked since the restart), so neither are the keys
    private let group: String?

    init(accessGroup: String? = PushKeychain.accessGroup) { group = accessGroup }

    private var attributes: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: "keys",
         kSecAttrAccessGroup as String: group ?? "",     // never used without one (load, loadOrCreate)
         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
         kSecAttrSynchronizable as String: false]
    }

    func load() -> PushKeys? {
        guard group != nil else { return nil }
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(PushKeys.self, from: data)
    }

    func loadOrCreate() throws -> PushKeys {
        if let keys = load() { return keys }
        guard group != nil else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)) }
        let keys = PushKeys.generate()
        var item = attributes
        item[kSecValueData as String] = try JSONEncoder().encode(keys)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return keys
    }
}

/// The notifications' state (PushStore) in the Keychain: the app's own group, after the first unlock, this device only,
/// never synchronized (#4780). The places' state (LocationCenter) is kept the same way, under a service of its own.
struct PushStateKeychain: PushStateVault {
    static let account = "state"
    var service = PushKeychain.service

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: Self.account]
    }

    func load() -> Data? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func save(_ data: Data?) -> Bool {
        guard let data else { return false }
        let update = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(item as CFDictionary, update)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var add = item
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
