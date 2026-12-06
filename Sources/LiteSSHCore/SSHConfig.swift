import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Reads the concrete host aliases from ~/.ssh/config (including files pulled
/// in with `Include`) so they can be listed next to the saved sessions.
public enum SSHConfig {
    /// Host aliases declared in one config file, in order, without patterns.
    /// `Include` arguments are returned separately so the caller can resolve them.
    public static func parse(_ text: String) -> (hosts: [String], includes: [String]) {
        var hosts: [String] = []
        var includes: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            guard let (keyword, value) = splitKeyword(line) else {
                continue
            }
            let words = (try? ShellWords.split(value)) ?? value.split(separator: " ").map(String.init)
            switch keyword.lowercased() {
            case "host":
                for pattern in words where isConcreteHost(pattern) {
                    hosts.append(pattern)
                }
            case "include":
                includes += words
            default:
                break
            }
        }
        return (hosts, includes)
    }

    /// Loads ~/.ssh/config and its includes and returns unique host aliases.
    public static func loadHosts(homeDirectory: String = NSHomeDirectory()) -> [String] {
        let sshDirectory = homeDirectory + "/.ssh"
        var seenFiles = Set<String>()
        var seenHosts = Set<String>()
        var result: [String] = []

        func load(_ path: String, depth: Int) {
            guard depth < 8, !seenFiles.contains(path),
                  let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                return
            }
            seenFiles.insert(path)
            let parsed = parse(text)
            for host in parsed.hosts where !seenHosts.contains(host) {
                seenHosts.insert(host)
                result.append(host)
            }
            for include in parsed.includes {
                var pattern = SSHCommand.expandTilde(include, homeDirectory: homeDirectory)
                if !pattern.hasPrefix("/") {
                    pattern = sshDirectory + "/" + pattern
                }
                for file in expandGlob(pattern) {
                    load(file, depth: depth + 1)
                }
            }
        }

        load(sshDirectory + "/config", depth: 0)
        return result
    }

    private static func splitKeyword(_ line: String) -> (String, String)? {
        guard let separator = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else {
            return nil
        }
        let keyword = String(line[..<separator])
        var value = line[separator...].drop(while: { $0 == " " || $0 == "\t" })
        if value.hasPrefix("=") {
            value = value.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        }
        return (keyword, String(value))
    }

    private static func isConcreteHost(_ pattern: String) -> Bool {
        !pattern.isEmpty && !pattern.contains(where: { "*?!".contains($0) })
    }

    private static func expandGlob(_ pattern: String) -> [String] {
        var globResult = glob_t()
        defer { globfree(&globResult) }
        guard glob(pattern, 0, nil, &globResult) == 0 else {
            return []
        }
        var paths: [String] = []
        for index in 0..<Int(globResult.gl_pathc) {
            if let cPath = globResult.gl_pathv[index] {
                paths.append(String(cString: cPath))
            }
        }
        return paths
    }
}
