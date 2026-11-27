import Foundation
import Security

/// Minimal SecItem wrapper for token storage.
struct KeychainStore {
    let service: String

    init(service: String = "org.antoninus.birdcount.cloud") {
        self.service = service
    }

    func string(for account: String) -> String? {
        guard let data = data(for: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String, for account: String) {
        set(Data(value.utf8), for: account)
    }

    func data(for account: String) -> Data? {
        read(account).data
    }

    /// Read with the raw status, for callers that must tell "no such item"
    /// (errSecItemNotFound) apart from "locked before first unlock"
    /// (errSecInteractionNotAllowed).
    func read(_ account: String) -> (data: Data?, status: OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status == errSecSuccess ? result as? Data : nil, status)
    }

    /// Whether data protected until first unlock (this Keychain's items, and
    /// UserDefaults) is readable. Probes a marker item of the same class:
    /// before first unlock after a reboot the read fails with
    /// errSecInteractionNotAllowed instead of returning data.
    static func isProtectedDataAvailable() -> Bool {
        let probe = KeychainStore(service: "org.antoninus.birdcount.probe")
        let account = "protected-data-probe"
        switch probe.read(account).status {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            probe.set(Data([1]), for: account)
            return probe.read(account).status == errSecSuccess
        default:
            return false
        }
    }

    func set(_ value: Data, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: value]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = value
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
