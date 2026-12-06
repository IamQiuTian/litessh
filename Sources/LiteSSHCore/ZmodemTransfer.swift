import Foundation

/// Finds the lrzsz programs. Homebrew installs them as `rz`/`sz`, some
/// distributions as `lrz`/`lsz`.
public enum Lrzsz {
    public static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]

    public static func receiveExecutable(searchDirectories: [String] = searchDirectories) -> URL? {
        find(names: ["rz", "lrz"], in: searchDirectories)
    }

    public static func sendExecutable(searchDirectories: [String] = searchDirectories) -> URL? {
        find(names: ["sz", "lsz"], in: searchDirectories)
    }

    private static func find(names: [String], in directories: [String]) -> URL? {
        for directory in directories {
            for name in names {
                let path = directory + "/" + name
                if FileManager.default.isExecutableFile(atPath: path) {
                    return URL(fileURLWithPath: path)
                }
            }
        }
        return nil
    }
}

/// Runs a local lrzsz process and bridges it with the remote side of the
/// terminal: bytes from the remote go to its stdin, its stdout goes back to
/// the remote. The caller owns the ssh connection and does the actual I/O
/// through `receiveFromRemote(_:)` and `onSendToRemote`.
///
/// The caller must ignore SIGPIPE (the app does at launch) because the local
/// process can exit while remote bytes are still being written to it.
public final class ZmodemTransfer {
    public enum Mode: Equatable {
        /// Remote ran `sz`: receive files into this directory.
        case receive(into: URL)
        /// Remote ran `rz`: send these files.
        case send(files: [URL])
    }

    public struct Progress: Equatable {
        public var bytesFromRemote: Int = 0
        public var bytesToRemote: Int = 0
        /// Last status line lrzsz printed on stderr.
        public var message: String = ""
    }

    public let mode: Mode
    public private(set) var progress = Progress()
    public private(set) var isCancelled = false
    public private(set) var isFinished = false
    public private(set) var downloadSaveError: String?

    /// Bytes the local rz/sz wants to send to the remote. Called on `callbackQueue`.
    public var onSendToRemote: (([UInt8]) -> Void)?
    /// Terminal output received after the final ZMODEM handshake.
    public var onTrailingRemoteBytes: (([UInt8]) -> Void)?
    /// Called on `callbackQueue` whenever byte counts or the status line change.
    public var onProgress: ((Progress) -> Void)?
    /// Called once on `callbackQueue` with the exit status of rz/sz after all its output was delivered.
    public var onFinish: ((Int32) -> Void)?

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let writeQueue = DispatchQueue(label: "LiteSSH.zmodem.stdin")
    private let callbackQueue: DispatchQueue
    private var downloadDirectory: URL?
    private var stderrText = ""
    // lrzsz answers ZFIN with a zero-position hex ZFIN header.
    private static let finishHeader: [UInt8] = [0x2a, 0x2a, 0x18, 0x42] + Array("0800000000022d".utf8) + [0x0d]
    private var finishHeaderMatch = 0
    private enum TransferEnd {
        case transferring, waitingForOO, sawFirstO, finished
    }
    private var transferEnd = TransferEnd.transferring

    public init(mode: Mode, executable: URL, callbackQueue: DispatchQueue = .main) {
        self.mode = mode
        self.callbackQueue = callbackQueue
        process.executableURL = executable
        process.arguments = Self.arguments(for: mode)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    deinit {
        discardDownloadDirectory()
    }

    /// -b binary, -e escape all control characters (safe through ssh and
    /// terminal line disciplines), -E rename instead of overwriting existing
    /// files, -vv print progress on stderr.
    public static func arguments(for mode: Mode) -> [String] {
        switch mode {
        case .receive:
            return ["-b", "-e", "-E", "-R", "-vv"]
        case .send(let files):
            return ["-b", "-e", "-vv", "--"] + files.map(\.path)
        }
    }

    /// Starts rz/sz and feeds it the bytes that arrived since the ZMODEM header was seen.
    public func start(initialRemoteBytes: [UInt8]) throws {
        if case .receive(let destination) = mode {
            // Some rz versions reject existing files with -R even when -E is set.
            // Receive in an empty private directory, then move files into place.
            let staging = destination.appendingPathComponent(".litessh-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            downloadDirectory = staging
            process.currentDirectoryURL = staging
        }
        do {
            try process.run()
        } catch {
            discardDownloadDirectory()
            throw error
        }

        // Each pipe has one reader. In particular, stdout's EOF is delivered
        // after its last protocol bytes even if the subprocess exited first.
        let stdout = stdoutPipe.fileHandleForReading
        let stderr = stderrPipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self, process, callbackQueue] in
            while case let data = stdout.availableData, !data.isEmpty {
                callbackQueue.async { [weak self] in self?.handleStdout(data) }
            }
            process.waitUntilExit()
            let status = process.terminationStatus
            callbackQueue.async { [weak self] in self?.finish(status: status) }
        }
        DispatchQueue.global(qos: .utility).async { [weak self, callbackQueue] in
            while case let data = stderr.availableData, !data.isEmpty {
                callbackQueue.async { [weak self] in self?.handleStderr(data) }
            }
        }
        receiveFromRemote(initialRemoteBytes)
    }

    /// Forwards remote output to rz/sz. Must be called on `callbackQueue`.
    public func receiveFromRemote(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, !isFinished, !isCancelled else {
            return
        }
        progress.bytesFromRemote += bytes.count
        onProgress?(progress)
        switch (mode, transferEnd) {
        case (_, .finished):
            onTrailingRemoteBytes?(bytes)
        case (.receive, .waitingForOO), (.receive, .sawFirstO):
            receiveDownloadEnd(bytes[...])
        case (.send, .transferring):
            // Only look for ZFIN in the receiver's replies to avoid scanning
            // the outgoing file data for the final OO.
            if matchesFinishHeader(bytes) { transferEnd = .waitingForOO }
            writeToLocal(bytes)
        default:
            writeToLocal(bytes)
        }
    }

    private func writeToLocal(_ bytes: [UInt8]) {
        let handle = stdinPipe.fileHandleForWriting
        let data = Data(bytes)
        writeQueue.async {
            // Fails with EPIPE once rz/sz has exited; the remaining bytes are not needed then.
            try? handle.write(contentsOf: data)
        }
    }

    /// Stops rz/sz and tells the remote to abort. Must be called on `callbackQueue`.
    public func cancel() {
        guard !isFinished, !isCancelled else {
            return
        }
        isCancelled = true
        if process.isRunning {
            process.terminate()
            // Some lrzsz builds continue waiting on stdin after SIGTERM.
            callbackQueue.asyncAfter(deadline: .now() + .seconds(1)) { [process] in
                guard process.isRunning else { return }
                kill(process.processIdentifier, SIGKILL)
            }
        }
        onSendToRemote?(ZmodemDetector.cancelSequence)
    }

    private func handleStdout(_ data: Data) {
        progress.bytesToRemote += data.count
        if !isCancelled {
            let bytes = [UInt8](data)
            switch (mode, transferEnd) {
            case (.receive, .transferring):
                if matchesFinishHeader(bytes) { waitForDownloadOO() }
            case (.send, .waitingForOO), (.send, .sawFirstO):
                observeUploadOO(bytes)
            default:
                break
            }
            // Set the handshake state before sending OO. The remote shell can
            // resume as soon as it receives it, before local stdout closes.
            onSendToRemote?(bytes)
        }
        onProgress?(progress)
    }

    private func matchesFinishHeader(_ bytes: [UInt8]) -> Bool {
        for byte in bytes {
            if byte == Self.finishHeader[finishHeaderMatch] {
                finishHeaderMatch += 1
            } else {
                finishHeaderMatch = byte == Self.finishHeader[0] ? 1 : 0
            }
            if finishHeaderMatch == Self.finishHeader.count { return true }
        }
        return false
    }

    private func waitForDownloadOO() {
        transferEnd = .waitingForOO
        callbackQueue.asyncAfter(deadline: .now() + .seconds(1)) { [weak self] in
            guard let self, !self.isFinished, !self.isCancelled,
                  self.transferEnd != .finished else { return }
            // Older sz builds can lose their final OO while resetting the
            // remote PTY. A matching local ZFIN means all payloads passed CRC.
            self.completeDownloadHandshake()
        }
    }

    private func observeUploadOO(_ bytes: [UInt8]) {
        for byte in bytes {
            if byte == 0x4f, transferEnd == .sawFirstO {
                transferEnd = .finished
                return
            }
            transferEnd = byte == 0x4f ? .sawFirstO : .waitingForOO
        }
    }

    private func receiveDownloadEnd(_ bytes: ArraySlice<UInt8>) {
        var remaining = bytes
        if transferEnd == .waitingForOO, remaining.first == 0x4f {
            transferEnd = .sawFirstO
            remaining.removeFirst()
        }
        guard let next = remaining.first else { return }
        if transferEnd == .sawFirstO {
            if next == 0x4f {
                remaining.removeFirst()
            } else {
                onTrailingRemoteBytes?([0x4f])
            }
        }
        completeDownloadHandshake()
        if !remaining.isEmpty {
            onTrailingRemoteBytes?(Array(remaining))
        }
    }

    private func completeDownloadHandshake() {
        transferEnd = .finished
        writeToLocal([0x4f, 0x4f])
    }

    private func handleStderr(_ data: Data) {
        guard !isFinished else { return }
        stderrText += String(decoding: data, as: UTF8.self)
        // lrzsz redraws its progress line with "\r"; keep only the newest line.
        let lines = stderrText.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
        if let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            progress.message = String(last.trimmingCharacters(in: .whitespaces).prefix(160))
            onProgress?(progress)
        }
        if stderrText.count > 4096 {
            stderrText = String(stderrText.suffix(512))
        }
    }

    private func finish(status: Int32) {
        isFinished = true
        let handle = stdinPipe.fileHandleForWriting
        writeQueue.async {
            try? handle.close()
        }
        var result = status
        if status == 0, !isCancelled,
           case .receive(let destination) = mode, let staging = downloadDirectory {
            do {
                try saveDownloads(from: staging, to: destination)
            } catch {
                downloadSaveError = error.localizedDescription
                result = 1
            }
        }
        discardDownloadDirectory()
        onFinish?(result)
    }

    private func discardDownloadDirectory() {
        guard let staging = downloadDirectory else { return }
        try? FileManager.default.removeItem(at: staging)
        downloadDirectory = nil
    }

    private func saveDownloads(from staging: URL, to destination: URL) throws {
        let manager = FileManager.default
        let files = try manager.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            var name = file.lastPathComponent
            var suffix = 1
            while true {
                do {
                    try manager.moveItem(at: file, to: destination.appendingPathComponent(name))
                    break
                } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                    error.code == NSFileWriteFileExistsError {
                    name = "\(file.deletingPathExtension().lastPathComponent) (\(suffix))"
                    if !file.pathExtension.isEmpty { name += ".\(file.pathExtension)" }
                    suffix += 1
                }
            }
        }
    }
}
