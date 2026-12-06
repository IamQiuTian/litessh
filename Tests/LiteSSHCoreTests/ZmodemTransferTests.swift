import Foundation
import XCTest
@testable import LiteSSHCore

/// Plays the part of the terminal: reads a "remote" process's output, looks
/// for a ZMODEM start with `ZmodemDetector`, then bridges the remote with a
/// local rz/sz through `ZmodemTransfer`, the same way the app does with ssh.
private final class TerminalBridge {
    let queue = DispatchQueue(label: "LiteSSH.tests.bridge")
    let remote: Process
    let remoteInput = Pipe()
    let remoteOutput = Pipe()
    let modeFor: (ZmodemDirection) -> ZmodemTransfer.Mode
    let executableFor: (ZmodemDirection) -> URL
    var detector = ZmodemDetector()
    var transfer: ZmodemTransfer?
    var terminalText: [UInt8] = []
    var transferStatus: Int32?
    var lastProgress = ZmodemTransfer.Progress()
    let transferDone = DispatchSemaphore(value: 0)
    let remoteDone = DispatchSemaphore(value: 0)

    init(remote: Process, modeFor: @escaping (ZmodemDirection) -> ZmodemTransfer.Mode, executableFor: @escaping (ZmodemDirection) -> URL) {
        self.remote = remote
        self.modeFor = modeFor
        self.executableFor = executableFor
        remote.standardInput = remoteInput
        remote.standardOutput = remoteOutput
        remote.standardError = FileHandle.standardError
    }

    func run() throws {
        try remote.run()
        let stdout = remoteOutput.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self, remote, queue, remoteDone] in
            while case let data = stdout.availableData, !data.isEmpty {
                queue.async { [weak self] in self?.handleRemoteOutput([UInt8](data)) }
            }
            remote.waitUntilExit()
            remoteDone.signal()
        }
    }

    private func handleRemoteOutput(_ bytes: [UInt8]) {
        if let transfer, !transfer.isFinished {
            transfer.receiveFromRemote(bytes)
            return
        }
        let result = detector.scan(bytes)
        terminalText += result.passthrough
        guard let trigger = result.trigger else {
            return
        }
        let transfer = ZmodemTransfer(mode: modeFor(trigger.direction), executable: executableFor(trigger.direction), callbackQueue: queue)
        let input = remoteInput.fileHandleForWriting
        transfer.onSendToRemote = { bytes in try? input.write(contentsOf: Data(bytes)) }
        transfer.onTrailingRemoteBytes = { [weak self] bytes in self?.terminalText += bytes }
        transfer.onProgress = { [weak self] progress in self?.lastProgress = progress }
        transfer.onFinish = { [weak self] status in
            self?.transferStatus = status
            self?.detector = ZmodemDetector()
            self?.transferDone.signal()
        }
        self.transfer = transfer
        do {
            try transfer.start(initialRemoteBytes: trigger.bytes)
        } catch {
            XCTFail("could not start local lrzsz: \(error)")
        }
    }
}

final class ZmodemTransferTests: XCTestCase {
    var workDirectory: URL!

    override func setUpWithError() throws {
        signal(SIGPIPE, SIG_IGN)
        guard Lrzsz.receiveExecutable() != nil, Lrzsz.sendExecutable() != nil else {
            throw XCTSkip("lrzsz is not installed")
        }
        workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("litessh-zmodem-\(UUID())")
        try FileManager.default.createDirectory(at: workDirectory.appendingPathComponent("remote"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workDirectory.appendingPathComponent("local"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    /// Random bytes plus every byte value, so escaping of control characters is exercised.
    private func makeTestFile(at url: URL, size: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        var generator = SystemRandomNumberGenerator()
        bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                var word = generator.next()
                let count = min(8, buffer.count - offset)
                withUnsafeBytes(of: &word) { wordBytes in
                    buffer.baseAddress!.advanced(by: offset).copyMemory(from: wordBytes.baseAddress!, byteCount: count)
                }
                offset += count
            }
        }
        bytes += Array(0...255)
        bytes += Array("\r~.\n~.**\u{18}B00".utf8)
        let data = Data(bytes)
        try data.write(to: url)
        return data
    }

    private func lrzszProcess(_ executable: URL, arguments: [String], directory: URL) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        return process
    }

    private func runBridge(_ bridge: TerminalBridge, timeout: TimeInterval = 15) throws {
        try bridge.run()
        guard bridge.transferDone.wait(timeout: .now() + timeout) == .success,
              bridge.remoteDone.wait(timeout: .now() + timeout) == .success else {
            bridge.queue.sync { bridge.transfer?.cancel() }
            if bridge.remote.isRunning { bridge.remote.terminate() }
            throw NSError(domain: "ZmodemTransferTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Transfer timed out. Remote output: \(String(decoding: bridge.terminalText, as: UTF8.self)). Local status: \(bridge.lastProgress.message)",
            ])
        }
    }

    func testDownloadFromRemoteSz() throws {
        let remoteDirectory = workDirectory.appendingPathComponent("remote")
        let localDirectory = workDirectory.appendingPathComponent("local")
        let original = try makeTestFile(at: remoteDirectory.appendingPathComponent("report.bin"), size: 3_000_000)
        // A file with the same name already exists locally and must be preserved.
        try Data("keep me".utf8).write(to: localDirectory.appendingPathComponent("report.bin"))

        let remote = lrzszProcess(Lrzsz.sendExecutable()!, arguments: ["report.bin"], directory: remoteDirectory)
        let bridge = TerminalBridge(
            remote: remote,
            modeFor: { direction in
                XCTAssertEqual(direction, .remoteSends)
                return .receive(into: localDirectory)
            },
            executableFor: { _ in Lrzsz.receiveExecutable()! }
        )
        try runBridge(bridge)

        XCTAssertEqual(bridge.transferStatus, 0)
        XCTAssertEqual(remote.terminationStatus, 0)
        XCTAssertEqual(try Data(contentsOf: localDirectory.appendingPathComponent("report.bin")), Data("keep me".utf8))
        let received = try FileManager.default.contentsOfDirectory(atPath: localDirectory.path).filter { $0 != "report.bin" }
        let renamed = try XCTUnwrap(received.first)
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(try Data(contentsOf: localDirectory.appendingPathComponent(renamed)), original)
        XCTAssertGreaterThan(bridge.lastProgress.bytesFromRemote, original.count)
    }

    func testUploadToRemoteRz() throws {
        let remoteDirectory = workDirectory.appendingPathComponent("remote")
        let localDirectory = workDirectory.appendingPathComponent("local")
        let first = try makeTestFile(at: localDirectory.appendingPathComponent("a.bin"), size: 1_500_000)
        let second = try makeTestFile(at: localDirectory.appendingPathComponent("名字 with space.txt"), size: 1000)

        let remote = lrzszProcess(Lrzsz.receiveExecutable()!, arguments: ["-b", "-E"], directory: remoteDirectory)
        let bridge = TerminalBridge(
            remote: remote,
            modeFor: { direction in
                XCTAssertEqual(direction, .remoteReceives)
                return .send(files: [localDirectory.appendingPathComponent("a.bin"), localDirectory.appendingPathComponent("名字 with space.txt")])
            },
            executableFor: { _ in Lrzsz.sendExecutable()! }
        )
        try runBridge(bridge)

        XCTAssertEqual(bridge.transferStatus, 0)
        XCTAssertEqual(remote.terminationStatus, 0)
        XCTAssertEqual(try Data(contentsOf: remoteDirectory.appendingPathComponent("a.bin")), first)
        XCTAssertEqual(try Data(contentsOf: remoteDirectory.appendingPathComponent("名字 with space.txt")), second)
    }

    /// Full path through a real ssh connection with a remote pty, like the app.
    /// Set LITESSH_E2E_SSH_TARGET to a loopback test account with lrzsz installed.
    /// The account must share the test's temporary filesystem.
    func testThroughRealSSH() throws {
        guard let target = ProcessInfo.processInfo.environment["LITESSH_E2E_SSH_TARGET"] else {
            throw XCTSkip("LITESSH_E2E_SSH_TARGET not set")
        }
        let remoteDirectory = workDirectory.appendingPathComponent("remote")
        let localDirectory = workDirectory.appendingPathComponent("local")
        let original = try makeTestFile(at: remoteDirectory.appendingPathComponent("down.bin"), size: 2_000_000)
        let upload = try makeTestFile(at: localDirectory.appendingPathComponent("up.bin"), size: 2_000_000)

        func sshProcess(remoteCommand: String) throws -> Process {
            var profile = try QuickConnect.parse(target)
            profile.extraArguments += " -tt -o BatchMode=yes"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: SSHCommand.executable)
            let path = #"export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin"; "#
            process.arguments = try SSHCommand.arguments(for: profile) + [path + remoteCommand]
            return process
        }

        // Keep the remote PTY open briefly after the protocol ends, as an
        // interactive shell would. Immediate PTY teardown can lose the tail.
        let keepPTY = "; result=$?; sleep 1; exit \"$result\""
        let download = TerminalBridge(
            remote: try sshProcess(remoteCommand: "cd '\(remoteDirectory.path)' && sz down.bin" + keepPTY),
            modeFor: { _ in .receive(into: localDirectory) },
            executableFor: { _ in Lrzsz.receiveExecutable()! }
        )
        try runBridge(download)
        XCTAssertEqual(download.transferStatus, 0)
        XCTAssertEqual(try Data(contentsOf: localDirectory.appendingPathComponent("down.bin")), original)

        // Keep sz's stdout open just after its final OO so the remote prompt
        // arrives while the transfer is still attached to the terminal.
        let delayedSender = workDirectory.appendingPathComponent("delayed-sz")
        let sender = try XCTUnwrap(Lrzsz.sendExecutable())
        let wrapper = """
        #!/bin/sh
        "\(sender.path)" "$@"
        result=$?
        sleep 2
        exit "$result"
        """
        try wrapper.write(to: delayedSender, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: delayedSender.path)
        let prompt = "OPEN_PROMPT_AFTER_RZ> "
        let uploadBridge = TerminalBridge(
            remote: try sshProcess(remoteCommand:
                "cd '\(remoteDirectory.path)' && rz -E; result=$?; printf '\\n%s' '\(prompt)'; sleep 1; exit \"$result\""
            ),
            modeFor: { _ in .send(files: [localDirectory.appendingPathComponent("up.bin")]) },
            executableFor: { _ in delayedSender }
        )
        try runBridge(uploadBridge)
        XCTAssertEqual(uploadBridge.transferStatus, 0)
        XCTAssertEqual(uploadBridge.remote.terminationStatus, 0)
        XCTAssertEqual(try Data(contentsOf: remoteDirectory.appendingPathComponent("up.bin")), upload)
        let terminal = uploadBridge.queue.sync { String(decoding: uploadBridge.terminalText, as: UTF8.self) }
        XCTAssertTrue(terminal.contains(prompt), "Remote prompt missing from terminal: \(terminal.debugDescription)")
    }

    func testCancelStopsLocalProcessAndAbortsRemote() throws {
        let remoteDirectory = workDirectory.appendingPathComponent("remote")
        let localDirectory = workDirectory.appendingPathComponent("local")
        let source = remoteDirectory.appendingPathComponent("big.bin")
        try Data(repeating: 0x41, count: 16_000_000).write(to: source)

        let remote = lrzszProcess(Lrzsz.sendExecutable()!, arguments: ["big.bin"], directory: remoteDirectory)
        let bridge = TerminalBridge(
            remote: remote,
            modeFor: { _ in .receive(into: localDirectory) },
            executableFor: { _ in Lrzsz.receiveExecutable()! }
        )
        try bridge.run()
        // Cancel once some data has moved.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let moved = bridge.queue.sync { bridge.lastProgress.bytesFromRemote }
            if moved > 200_000 {
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        bridge.queue.sync { bridge.transfer?.cancel() }
        guard bridge.transferDone.wait(timeout: .now() + 5) == .success else {
            return XCTFail("local process did not stop after cancellation")
        }
        guard bridge.remoteDone.wait(timeout: .now() + 15) == .success else {
            remote.terminate()
            return XCTFail("remote process did not stop after cancellation")
        }
        XCTAssertNotEqual(bridge.transferStatus, 0)
        XCTAssertTrue(bridge.queue.sync { bridge.transfer?.isCancelled ?? false })
        XCTAssertNotEqual(remote.terminationStatus, 0)
    }
}
