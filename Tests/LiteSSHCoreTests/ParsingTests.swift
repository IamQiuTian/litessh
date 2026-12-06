import Foundation
import XCTest
@testable import LiteSSHCore

final class ShellWordsTests: XCTestCase {
    func testSplitsQuotesAndEscapes() throws {
        XCTAssertEqual(try ShellWords.split(""), [])
        XCTAssertEqual(try ShellWords.split("  -J  bastion "), ["-J", "bastion"])
        XCTAssertEqual(try ShellWords.split("-o 'ProxyCommand=nc %h %p'"), ["-o", "ProxyCommand=nc %h %p"])
        XCTAssertEqual(try ShellWords.split("-o \"A=b c\" x\\ y ''"), ["-o", "A=b c", "x y", ""])
        XCTAssertThrowsError(try ShellWords.split("-o 'open"))
    }
}

final class QuickConnectTests: XCTestCase {
    func testHostForms() throws {
        var profile = try QuickConnect.parse("example.com")
        XCTAssertEqual(profile.host, "example.com")
        XCTAssertNil(profile.port)
        XCTAssertEqual(profile.username, "")
        XCTAssertEqual(profile.keepAliveSeconds, 30)

        profile = try QuickConnect.parse("root@10.0.0.5:2222")
        XCTAssertEqual(profile.username, "root")
        XCTAssertEqual(profile.host, "10.0.0.5")
        XCTAssertEqual(profile.port, 2222)
        XCTAssertEqual(profile.name, "root@10.0.0.5:2222")

        profile = try QuickConnect.parse("admin@[fe80::1]:22")
        XCTAssertEqual(profile.host, "fe80::1")
        XCTAssertEqual(profile.port, 22)
        XCTAssertEqual(profile.displayTarget, "admin@[fe80::1]:22")

        profile = try QuickConnect.parse("fe80::1")
        XCTAssertEqual(profile.host, "fe80::1")
        XCTAssertNil(profile.port)
    }

    func testPastedCommandLine() throws {
        let profile = try QuickConnect.parse("ssh -p 2222 -o 'ProxyCommand=nc %h %p' deploy@web1")
        XCTAssertEqual(profile.host, "web1")
        XCTAssertEqual(profile.username, "deploy")
        XCTAssertEqual(try ShellWords.split(profile.extraArguments), ["-p", "2222", "-o", "ProxyCommand=nc %h %p"])
    }

    func testErrors() {
        XCTAssertThrowsError(try QuickConnect.parse("   ")) { XCTAssertEqual($0 as? QuickConnect.ParseError, .empty) }
        XCTAssertThrowsError(try QuickConnect.parse("host:99999")) { XCTAssertEqual($0 as? QuickConnect.ParseError, .invalidPort) }
        XCTAssertThrowsError(try QuickConnect.parse("user@")) { XCTAssertEqual($0 as? QuickConnect.ParseError, .empty) }
    }
}

final class SSHCommandTests: XCTestCase {
    func testFullProfile() throws {
        let profile = SessionProfile(
            host: "db.internal", port: 2200, username: "ops", identityFile: "~/.ssh/id_ed25519",
            extraArguments: "-J bastion", keepAliveSeconds: 15
        )
        XCTAssertEqual(try SSHCommand.arguments(for: profile, homeDirectory: "/Users/me"), [
            "-e", "none",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-p", "2200",
            "-i", "/Users/me/.ssh/id_ed25519",
            "-l", "ops",
            "-J", "bastion",
            "-o", "PreferredAuthentications=gssapi-with-mic,hostbased,publickey,password,keyboard-interactive",
            "--", "db.internal",
        ])
    }

    func testMinimalProfilePrefersPasswordBeforeKeyboardInteractive() throws {
        let profile = SessionProfile(host: "myalias", keepAliveSeconds: 0)
        XCTAssertEqual(try SSHCommand.arguments(for: profile), [
            "-e", "none",
            "-o", "PreferredAuthentications=gssapi-with-mic,hostbased,publickey,password,keyboard-interactive",
            "--", "myalias",
        ])
    }

    func testExplicitAuthenticationOrderIsNotOverridden() throws {
        let profile = SessionProfile(
            host: "myalias",
            extraArguments: "-o PreferredAuthentications=keyboard-interactive,password",
            keepAliveSeconds: 0
        )
        let arguments = try SSHCommand.arguments(for: profile)
        XCTAssertEqual(arguments.filter { $0.contains("PreferredAuthentications") }, [
            "PreferredAuthentications=keyboard-interactive,password",
        ])
    }

    func testValidation() {
        XCTAssertNil(SessionProfile(host: "a").validationError())
        XCTAssertNotNil(SessionProfile(host: "").validationError())
        XCTAssertNotNil(SessionProfile(host: "-oProxyCommand=x").validationError())
        XCTAssertNotNil(SessionProfile(host: "a", port: 0).validationError())
        XCTAssertNotNil(SessionProfile(host: "a", extraArguments: "-o 'x").validationError())
    }
}

final class SessionStorageTests: XCTestCase {
    func testOlderFileWithMissingKeysStillLoads() throws {
        let json = #"{"version":1,"sessions":[{"host":"old.example.com","name":"old"}]}"#
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("litessh-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)
        let sessions = try SessionStore(fileURL: url).load()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].host, "old.example.com")
        XCTAssertEqual(sessions[0].keepAliveSeconds, 30)
        XCTAssertFalse(sessions[0].savesPassword)
        XCTAssertFalse(sessions[0].isFavorite)
    }

    func testRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("litessh-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(fileURL: directory.appendingPathComponent("sessions.json"))
        XCTAssertEqual(try store.load(), [])
        let sessions = [
            SessionProfile(name: "a", group: "prod", host: "h", port: 22, username: "u",
                           savesPassword: true, isFavorite: true),
        ]
        try store.save(sessions)
        XCTAssertEqual(try store.load(), sessions)
    }
}

final class PasswordPromptDetectorTests: XCTestCase {
    func testDetectsOpenSSHAndKeyboardInteractivePasswordPrompts() {
        var detector = PasswordPromptDetector()
        XCTAssertTrue(detector.scan(Array("(ops@bastion) Password: ".utf8)[...]))

        detector.reset()
        XCTAssertTrue(detector.scan(Array("ops@bastion's password:".utf8)[...]))

        detector.reset()
        XCTAssertTrue(detector.scan(Array("Password for ops: ".utf8)[...]))
    }

    func testDoesNotDetectPassphraseOrVerificationPrompts() {
        var detector = PasswordPromptDetector()
        XCTAssertFalse(detector.scan(Array("Enter passphrase for key '/Users/me/.ssh/id_ed25519':".utf8)[...]))
        XCTAssertFalse(detector.scan(Array("(ops@bastion) Verification code: ".utf8)[...]))
    }

    func testDetectsPromptSplitAcrossOutputChunks() {
        var detector = PasswordPromptDetector()
        XCTAssertFalse(detector.scan(Array("(ops@bastion) Pass".utf8)[...]))
        XCTAssertTrue(detector.scan(Array("word: ".utf8)[...]))
    }
}

final class SSHConfigTests: XCTestCase {
    func testParsesConcreteHostsAndIncludes() {
        let text = """
        # comment
        Include config.d/*
        Host web1 web2 *.corp !bad
          HostName 10.0.0.1
        host=db
        Match host foo
        Host *
          ServerAliveInterval 30
        """
        let parsed = SSHConfig.parse(text)
        XCTAssertEqual(parsed.hosts, ["web1", "web2", "db"])
        XCTAssertEqual(parsed.includes, ["config.d/*"])
    }

    func testLoadsIncludedFiles() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("litessh-home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let configDirectory = home.appendingPathComponent(".ssh/config.d")
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try "Include config.d/*\nHost main\n".write(to: home.appendingPathComponent(".ssh/config"), atomically: true, encoding: .utf8)
        try "Host extra main\n".write(to: configDirectory.appendingPathComponent("work"), atomically: true, encoding: .utf8)
        XCTAssertEqual(SSHConfig.loadHosts(homeDirectory: home.path), ["main", "extra"])
    }
}
