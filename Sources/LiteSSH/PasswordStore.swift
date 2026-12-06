import AppKit
import LiteSSHCore
import Security

enum PasswordStore {
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.litessh.app.ssh-password",
            kSecAttrAccount as String: account,
        ]
    }

    static func account(for profile: SessionProfile) -> String {
        "\(profile.id.uuidString):\(profile.displayTarget)"
    }

    static func read(_ account: String) throws -> String? {
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return (found as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func write(_ password: String?, to account: String) throws {
        var search = query(account)
        guard let password else {
            let status = SecItemDelete(search as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let data = Data(password.utf8)
        let status = SecItemUpdate(search as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            search[kSecValueData as String] = data
            try check(SecItemAdd(search as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "钥匙串错误 \(status)"
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: message])
    }
}

