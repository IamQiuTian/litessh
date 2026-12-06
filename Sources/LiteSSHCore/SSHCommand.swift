import Foundation

/// Builds the argument list for the system OpenSSH client.
public enum SSHCommand {
    public static let executable = "/usr/bin/ssh"

    public static func arguments(for profile: SessionProfile, homeDirectory: String = NSHomeDirectory()) throws -> [String] {
        // "-e none" turns off the "~." escape character: a ZMODEM upload sends
        // arbitrary bytes through ssh's stdin and must not be able to trigger it.
        var arguments = ["-e", "none"]
        if profile.keepAliveSeconds > 0 {
            arguments += [
                "-o", "ServerAliveInterval=\(profile.keepAliveSeconds)",
                "-o", "ServerAliveCountMax=3",
            ]
        }
        if let port = profile.port {
            arguments += ["-p", String(port)]
        }
        let identityFile = profile.identityFile.trimmingCharacters(in: .whitespaces)
        if !identityFile.isEmpty {
            arguments += ["-i", expandTilde(identityFile, homeDirectory: homeDirectory)]
        }
        let username = profile.username.trimmingCharacters(in: .whitespaces)
        if !username.isEmpty {
            arguments += ["-l", username]
        }
        let extraArguments = try ShellWords.split(profile.extraArguments)
        arguments += extraArguments
        if !setsPreferredAuthentications(extraArguments) {
            // OpenSSH otherwise tries keyboard-interactive before password. Put
            // ordinary password authentication first so bastions that do not
            // require OTP for that method do not needlessly prompt for a code.
            arguments += [
                "-o", "PreferredAuthentications=gssapi-with-mic,hostbased,publickey,password,keyboard-interactive",
            ]
        }
        // "--" keeps a host name that starts with "-" from being read as an option.
        arguments += ["--", profile.host.trimmingCharacters(in: .whitespaces)]
        return arguments
    }

    private static func setsPreferredAuthentications(_ arguments: [String]) -> Bool {
        for (index, argument) in arguments.enumerated() {
            let lowercased = argument.lowercased()
            if lowercased.hasPrefix("-opreferredauthentications") {
                return true
            }
            guard argument == "-o", index + 1 < arguments.count else { continue }
            let option = arguments[index + 1].trimmingCharacters(in: .whitespaces).lowercased()
            let key = option.split { $0 == "=" || $0 == " " || $0 == "\t" }.first
            if key == "preferredauthentications" {
                return true
            }
        }
        return false
    }

    public static func expandTilde(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        if path == "~" {
            return homeDirectory
        }
        if path.hasPrefix("~/") {
            return homeDirectory + path.dropFirst()
        }
        return path
    }
}
