import Foundation

/// Parses the quick connect field: `host`, `user@host`, `user@host:port`,
/// `user@[ipv6]:port`, or a pasted ssh command line such as
/// `ssh -p 2222 -J bastion root@10.0.0.5`.
public enum QuickConnect {
    public enum ParseError: Error, Equatable {
        case empty
        case invalidPort
        case unterminatedQuote
    }

    public static func parse(_ input: String) throws -> SessionProfile {
        let words: [String]
        do {
            words = try ShellWords.split(input)
        } catch {
            throw ParseError.unterminatedQuote
        }
        var remaining = words
        if remaining.first == "ssh" {
            remaining.removeFirst()
        }
        guard let target = remaining.popLast() else {
            throw ParseError.empty
        }

        var profile = SessionProfile()
        var hostPart = target
        if let at = target.lastIndex(of: "@") {
            profile.username = String(target[..<at])
            hostPart = String(target[target.index(after: at)...])
        }

        if hostPart.hasPrefix("["), let close = hostPart.firstIndex(of: "]") {
            profile.host = String(hostPart[hostPart.index(after: hostPart.startIndex)..<close])
            let rest = hostPart[hostPart.index(after: close)...]
            if rest.hasPrefix(":") {
                profile.port = try parsePort(String(rest.dropFirst()))
            }
        } else if hostPart.filter({ $0 == ":" }).count == 1, let colon = hostPart.firstIndex(of: ":") {
            profile.host = String(hostPart[..<colon])
            profile.port = try parsePort(String(hostPart[hostPart.index(after: colon)...]))
        } else {
            // A bare IPv6 address has several colons and no port.
            profile.host = hostPart
        }

        if profile.host.isEmpty {
            throw ParseError.empty
        }
        profile.extraArguments = remaining.map(quoteIfNeeded).joined(separator: " ")
        profile.name = profile.displayTarget
        return profile
    }

    private static func parsePort(_ text: String) throws -> Int {
        guard let port = Int(text), (1...65535).contains(port) else {
            throw ParseError.invalidPort
        }
        return port
    }

    /// Quotes a word so `ShellWords.split` gives it back unchanged.
    static func quoteIfNeeded(_ word: String) -> String {
        let needsQuoting = word.isEmpty || word.contains { $0.isWhitespace || "'\"\\".contains($0) }
        if !needsQuoting {
            return word
        }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
