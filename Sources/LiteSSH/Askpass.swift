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

enum Askpass {
    private static let accountKey = "LITESSH_ASKPASS_ACCOUNT"
    private static let promptKey = "LITESSH_ASKPASS_PASSWORD_PROMPT"

    static func configure(_ environment: inout [String: String], for profile: SessionProfile) {
        guard let executable = Bundle.main.executableURL else { return }
        environment["SSH_ASKPASS"] = executable.path
        environment["SSH_ASKPASS_REQUIRE"] = "prefer"
        environment["DISPLAY"] = environment["DISPLAY"] ?? "LiteSSH"
        environment[accountKey] = PasswordStore.account(for: profile)
        let user = profile.username.trimmingCharacters(in: .whitespaces)
        let host = profile.host.trimmingCharacters(in: .whitespaces)
        if !user.isEmpty {
            environment[promptKey] = "\(user)@\(host)'s password:"
        }
    }

    @MainActor
    static func runIfRequested() -> Int32? {
        let environment = ProcessInfo.processInfo.environment
        guard let account = environment[accountKey], CommandLine.arguments.count == 2 else { return nil }
        let prompt = CommandLine.arguments[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = environment["SSH_ASKPASS_PROMPT"]
        if mode == "none" { return 1 }
        let isConfirmation = mode == "confirm" || prompt.contains("(yes/no")
        let saved = !isConfirmation && prompt == environment[promptKey] ? try? PasswordStore.read(account) : nil
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = isConfirmation ? "SSH 主机确认" : "SSH 身份验证"
        alert.informativeText = prompt
        alert.addButton(withTitle: isConfirmation ? "确认" : (saved == nil ? "继续" : "使用已保存的密码"))
        alert.addButton(withTitle: "取消")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        if !isConfirmation && saved == nil {
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return 1 }
        print(isConfirmation ? "yes" : saved ?? field.stringValue)
        return 0
    }
}
