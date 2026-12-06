import Foundation

/// Saves the session list as JSON (~/Library/Application Support/LiteSSH/sessions.json in the app).
public struct SessionStore {
    private struct FileContents: Codable {
        var version: Int
        var sessions: [SessionProfile]
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Returns an empty list when the file does not exist yet.
    public func load() throws -> [SessionProfile] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(FileContents.self, from: data).sessions
    }

    public func save(_ sessions: [SessionProfile]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(FileContents(version: 1, sessions: sessions))
        try data.write(to: fileURL, options: .atomic)
    }
}
