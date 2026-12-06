import Foundation

/// Detects the password prompt emitted by OpenSSH immediately before it waits
/// for input. The detector intentionally does not match key passphrases or
/// verification-code prompts: those must remain visible and interactive in the
/// terminal so multi-factor bastion authentication can continue normally.
public struct PasswordPromptDetector {
    private var tail = ""

    public init() {}

    public mutating func scan(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard !bytes.isEmpty else { return false }
        tail += String(decoding: bytes, as: UTF8.self)
        if tail.count > 512 {
            tail.removeFirst(tail.count - 512)
        }
        let prompt = tail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pattern = #"(?:password|密码)(?:\s+for\s+[^\r\n:：]+)?\s*[:：]\s*$"#
        return prompt.range(of: pattern, options: .regularExpression) != nil
    }

    public mutating func reset() {
        tail = ""
    }
}
