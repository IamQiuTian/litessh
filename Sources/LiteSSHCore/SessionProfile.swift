import Foundation

/// A saved SSH connection. Passwords are never stored here: when
/// `savesPassword` is true the password lives in the macOS Keychain under the
/// profile's `id`.
public struct SessionProfile: Codable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var group: String
    public var host: String
    /// `nil` lets ssh decide (port 22 or the Port from ~/.ssh/config).
    public var port: Int?
    /// Empty lets ssh decide (local user name or the User from ~/.ssh/config).
    public var username: String
    public var identityFile: String
    public var savesPassword: Bool
    public var isFavorite: Bool
    /// Extra ssh options, written the way they would be typed in a shell,
    /// for example `-J bastion -L 8080:127.0.0.1:80`.
    public var extraArguments: String
    /// ServerAliveInterval in seconds, 0 disables keep-alive packets.
    public var keepAliveSeconds: Int

    public init(
        id: UUID = UUID(),
        name: String = "",
        group: String = "",
        host: String = "",
        port: Int? = nil,
        username: String = "",
        identityFile: String = "",
        savesPassword: Bool = false,
        extraArguments: String = "",
        keepAliveSeconds: Int = 30,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.host = host
        self.port = port
        self.username = username
        self.identityFile = identityFile
        self.savesPassword = savesPassword
        self.extraArguments = extraArguments
        self.keepAliveSeconds = keepAliveSeconds
        self.isFavorite = isFavorite
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, group, host, port, username, identityFile, savesPassword, extraArguments, keepAliveSeconds
        case isFavorite
    }

    /// Missing keys fall back to defaults so files written by older versions keep loading.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        host = try container.decode(String.self, forKey: .host)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        group = try container.decodeIfPresent(String.self, forKey: .group) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        identityFile = try container.decodeIfPresent(String.self, forKey: .identityFile) ?? ""
        savesPassword = try container.decodeIfPresent(Bool.self, forKey: .savesPassword) ?? false
        extraArguments = try container.decodeIfPresent(String.self, forKey: .extraArguments) ?? ""
        keepAliveSeconds = try container.decodeIfPresent(Int.self, forKey: .keepAliveSeconds) ?? 30
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
    }

    /// `user@host:port` with the parts ssh decides left out.
    public var displayTarget: String {
        var target = host.contains(":") && port != nil ? "[\(host)]" : host
        if !username.isEmpty {
            target = "\(username)@\(target)"
        }
        if let port {
            target += ":\(port)"
        }
        return target
    }

    public var displayName: String {
        name.isEmpty ? displayTarget : name
    }

    /// Returns a human readable problem, or nil when the profile can be connected.
    public func validationError() -> String? {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        if trimmedHost.isEmpty {
            return "主机不能为空"
        }
        if trimmedHost.hasPrefix("-") || trimmedHost.contains(" ") {
            return "主机名格式不正确"
        }
        if username.hasPrefix("-") || username.contains(" ") {
            return "用户名格式不正确"
        }
        if let port, !(1...65535).contains(port) {
            return "端口必须在 1-65535 之间"
        }
        if keepAliveSeconds < 0 {
            return "保活间隔不能为负数"
        }
        do {
            _ = try ShellWords.split(extraArguments)
        } catch {
            return "额外参数里的引号没有闭合"
        }
        return nil
    }
}
