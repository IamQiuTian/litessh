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
        arguments += try ShellWords.split(profile.extraArguments)
        // "--" keeps a host name that starts with "-" from being read as an option.
        arguments += ["--", profile.host.trimmingCharacters(in: .whitespaces)]
        return arguments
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
