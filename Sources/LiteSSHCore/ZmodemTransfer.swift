import Foundation

/// Speaks ZMODEM directly with the remote rz/sz process. Bytes from the
/// remote are queued with `receiveFromRemote(_:)`; protocol bytes for the
/// remote must be fully written by `onSendToRemote` before it returns.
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
        public var message: String = ""
    }

    private struct TransferState {
        var progress = Progress()
        var cancelled = false
        var finished = false
        var saveError: String?
        var writeFailed = false
    }

    public let mode: Mode

    public var progress: Progress {
        lock.lock()
        defer { lock.unlock() }
        return state.progress
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.cancelled
    }

    public var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.finished
    }

    public var downloadSaveError: String? {
        lock.lock()
        defer { lock.unlock() }
        return state.saveError
    }

    /// Bytes the local ZMODEM endpoint wants to send to the remote. Called synchronously on the
    /// protocol worker; the transport must write all bytes before returning so final handshake
    /// bytes cannot still be queued when the transfer is marked finished.
    public var onSendToRemote: (([UInt8]) -> Bool)?
    /// Terminal output that arrived after the final ZMODEM handshake.
    public var onTrailingRemoteBytes: (([UInt8]) -> Void)?
    /// Called on `callbackQueue` whenever byte counts or the status line change.
    public var onProgress: ((Progress) -> Void)?
    /// Called once on `callbackQueue` after the transfer ends.
    public var onFinish: ((Int32) -> Void)?

    private let input = ZmodemInput()
    private let callbackQueue: DispatchQueue
    private let waitsForDownloadDestination: Bool
    private let lock = NSLock()
    private let destinationCondition = NSCondition()
    private var state = TransferState()
    private var finalDownloadDestination: URL?
    private var downloadDirectory: URL?
    private var worker: Thread?
    private lazy var wire = ZmodemWire(input: input) { [weak self] bytes in
        self?.emit(bytes)
    }

    public init(mode: Mode, callbackQueue: DispatchQueue = .main, waitsForDownloadDestination: Bool = false) {
        self.mode = mode
        self.callbackQueue = callbackQueue
        self.waitsForDownloadDestination = waitsForDownloadDestination
    }

    deinit {
        input.close()
        discardDownloadDirectory()
    }

    /// Starts the transfer worker and feeds it the bytes that arrived since the ZMODEM header was seen.
    public func start(initialRemoteBytes: [UInt8]) throws {
        if case .receive(let destination) = mode {
            let staging = destination.appendingPathComponent(".litessh-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            downloadDirectory = staging
        }
        input.append(initialRemoteBytes)
        let worker = Thread { [weak self] in
            self?.run()
        }
        worker.name = "LiteSSH ZMODEM"
        worker.qualityOfService = .userInitiated
        self.worker = worker
        worker.start()
    }

    /// Queues remote output for the protocol worker. Thread-safe.
    public func receiveFromRemote(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        if isFinished {
            if !isCancelled {
                onTrailingRemoteBytes?(bytes)
            }
            return
        }
        lock.lock()
        state.progress.bytesFromRemote += bytes.count
        let current = state.progress
        lock.unlock()
        if !input.append(bytes) {
            if !isCancelled {
                onTrailingRemoteBytes?(bytes)
            }
            return
        }
        onProgress?(current)
    }

    /// Supplies the final directory for a download that was started before the user chose one.
    /// The worker may already be receiving into a temporary staging directory; completion waits
    /// for this value so slow directory selection does not make the remote sender time out.
    public func setDownloadDestination(_ url: URL) {
        destinationCondition.lock()
        finalDownloadDestination = url
        destinationCondition.broadcast()
        destinationCondition.unlock()
    }

    private func resolvedDownloadDestination(fallback: URL) -> URL {
        destinationCondition.lock()
        while waitsForDownloadDestination && finalDownloadDestination == nil && !isCancelled {
            destinationCondition.wait(until: Date().addingTimeInterval(0.25))
        }
        let destination = finalDownloadDestination ?? fallback
        destinationCondition.unlock()
        return destination
    }

    /// Stops the transfer and tells the remote to abort. Thread-safe.
    public func cancel() {
        lock.lock()
        guard !state.finished, !state.cancelled else {
            lock.unlock()
            return
        }
        state.cancelled = true
        lock.unlock()
        input.close()
        emit(ZmodemDetector.cancelSequence)
    }

    private func run() {
        var status: Int32 = 1
        do {
            switch mode {
            case .receive:
                try receiveFiles()
            case .send(let files):
                try sendFiles(files)
            }
            try throwIfCancelled()
            status = 0
        } catch {
            status = 1
        }
        finish(status: status)
    }

    private func emit(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        guard onSendToRemote?(bytes) == true else {
            lock.lock()
            state.writeFailed = true
            lock.unlock()
            input.close()
            return
        }
        lock.lock()
        state.progress.bytesToRemote += bytes.count
        let current = state.progress
        lock.unlock()
        callbackQueue.async { [weak self] in
            self?.onProgress?(current)
        }
    }

    private func setMessage(_ message: String) {
        lock.lock()
        state.progress.message = message
        let current = state.progress
        lock.unlock()
        callbackQueue.async { [weak self] in
            self?.onProgress?(current)
        }
    }

    private func throwIfCancelled() throws {
        lock.lock()
        let failed = state.writeFailed
        lock.unlock()
        if failed { throw ZmodemError.closed }
        if isCancelled { throw ZmodemError.cancelled }
    }

    // MARK: - Receive (remote sz -> local files)

    private final class ReceivedFile {
        let finalName: String
        let temporaryURL: URL
        let handle: FileHandle
        var expectedSize: UInt64?
        var count: UInt32 = 0

        init(finalName: String, temporaryURL: URL, handle: FileHandle, expectedSize: UInt64?) {
            self.finalName = finalName
            self.temporaryURL = temporaryURL
            self.handle = handle
            self.expectedSize = expectedSize
        }

        func close() {
            try? handle.close()
        }
    }

    private func receiveFiles() throws {
        var current: ReceivedFile?
        defer {
            if let current {
                current.close()
                try? FileManager.default.removeItem(at: current.temporaryURL)
            }
        }

        sendReceiverInit()
        while true {
            try throwIfCancelled()
            let frame = try wire.readFrame()
            switch frame.type {
            case ZmodemConstants.zrqinit:
                sendReceiverInit()

            case ZmodemConstants.zfile:
                let packet = try wire.readSubpacket(header: frame.header)
                guard packet.end == ZmodemConstants.zcrcw || packet.end == ZmodemConstants.zcrcq else {
                    wire.sendFrame(ZmodemConstants.znak)
                    continue
                }
                do {
                    current = try openReceivedFile(packet.data)
                    setMessage(current?.finalName ?? "")
                    wire.sendCountedFrame(ZmodemConstants.zrpos, count: 0)
                } catch {
                    wire.sendFrame(ZmodemConstants.zskip)
                    throw error
                }

            case ZmodemConstants.zdata:
                guard let file = current else {
                    _ = try discardDataFrame(header: frame.header)
                    wire.sendCountedFrame(ZmodemConstants.zrpos, count: 0)
                    continue
                }
                if frame.count != file.count {
                    _ = try discardDataFrame(header: frame.header)
                    wire.sendCountedFrame(ZmodemConstants.zrpos, count: file.count)
                    continue
                }
                try receiveData(header: frame.header, into: file)

            case ZmodemConstants.zeof:
                guard let file = current else { continue }
                if frame.count == file.count {
                    file.close()
                    current = nil
                    setMessage("\(file.finalName) · \(ByteCountFormatter.string(fromByteCount: Int64(file.count), countStyle: .binary))")
                    sendReceiverInit()
                } else {
                    wire.sendCountedFrame(ZmodemConstants.zrpos, count: file.count)
                }

            case ZmodemConstants.zfin:
                if current != nil {
                    throw ZmodemError.remoteAborted
                }
                wire.sendCountedFrame(ZmodemConstants.zfin, count: 0)
                consumeOverAndOut()
                return

            case ZmodemConstants.znak:
                wire.sendCountedFrame(ZmodemConstants.zrpos, count: current?.count ?? 0)

            case ZmodemConstants.zcan, ZmodemConstants.zabort, ZmodemConstants.zferr:
                throw ZmodemError.remoteAborted

            default:
                continue
            }
        }
    }

    private func sendReceiverInit() {
        wire.sendFrame(ZmodemConstants.zrinit, flags: [0, 0, 0, ZmodemConstants.canfc32 | ZmodemConstants.canfdx | ZmodemConstants.canovio])
    }

    private func openReceivedFile(_ packet: [UInt8]) throws -> ReceivedFile {
        guard let zero = packet.firstIndex(of: 0), zero > packet.startIndex else {
            throw ZmodemError.unsafeFileName
        }
        let rawName = String(decoding: packet[..<zero], as: UTF8.self)
        let separators = CharacterSet(charactersIn: "/\\")
        let name = rawName.components(separatedBy: separators).last?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty, name != ".", name != ".." else {
            throw ZmodemError.unsafeFileName
        }

        var expectedSize: UInt64?
        let metadataStart = packet.index(after: zero)
        if metadataStart < packet.endIndex {
            let metadataEnd = packet[metadataStart...].firstIndex(of: 0) ?? packet.endIndex
            let metadata = String(decoding: packet[metadataStart..<metadataEnd], as: UTF8.self)
            if let first = metadata.split(separator: " ").first {
                expectedSize = UInt64(first)
            }
        }

        guard let staging = downloadDirectory else {
            throw ZmodemError.badFrame
        }
        var target = staging.appendingPathComponent(name)
        var suffix = 1
        while FileManager.default.fileExists(atPath: target.path) {
            let base = target.deletingPathExtension().lastPathComponent
            let ext = target.pathExtension
            target = staging.appendingPathComponent(ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)")
            suffix += 1
        }
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ZmodemError.badFrame
        }
        let handle = try FileHandle(forWritingTo: target)
        return ReceivedFile(finalName: name, temporaryURL: target, handle: handle, expectedSize: expectedSize)
    }

    private func receiveData(header: UInt8, into file: ReceivedFile) throws {
        while true {
            try throwIfCancelled()
            let packet = try wire.readSubpacket(header: header)
            if !packet.data.isEmpty {
                try file.handle.write(contentsOf: Data(packet.data))
                file.count &+= UInt32(truncatingIfNeeded: packet.data.count)
                if packet.data.count >= 8192 || file.count % 65_536 < UInt32(packet.data.count) {
                    setMessage("\(file.finalName) · \(ByteCountFormatter.string(fromByteCount: Int64(file.count), countStyle: .binary))")
                }
            }
            switch packet.end {
            case ZmodemConstants.zcrcw:
                wire.sendCountedFrame(ZmodemConstants.zack, count: file.count)
                return
            case ZmodemConstants.zcrce:
                return
            case ZmodemConstants.zcrcq:
                wire.sendCountedFrame(ZmodemConstants.zack, count: file.count)
            default:
                continue
            }
        }
    }

    private func discardDataFrame(header: UInt8) throws -> UInt32 {
        var discarded: UInt32 = 0
        while true {
            let packet = try wire.readSubpacket(header: header)
            discarded &+= UInt32(truncatingIfNeeded: packet.data.count)
            if packet.end == ZmodemConstants.zcrce || packet.end == ZmodemConstants.zcrcw {
                return discarded
            }
        }
    }

    private func consumeOverAndOut() {
        var sawFirst = false
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            guard let byte = try? input.readByte(timeout: max(0.01, deadline.timeIntervalSinceNow)) else { return }
            if byte == 0x4f {
                if sawFirst { return }
                sawFirst = true
            } else if byte != 0 {
                sawFirst = false
            }
        }
    }

    // MARK: - Send (local files -> remote rz)

    private enum SendFileResult {
        case sent
        case skipped
    }

    private func sendFiles(_ files: [URL]) throws {
        guard !files.isEmpty else { throw ZmodemError.badFrame }
        var receiverFlags: UInt8 = 0
        var receiverBufferLength = 0
        while true {
            try throwIfCancelled()
            let frame = try wire.readFrame()
            if frame.type == ZmodemConstants.zrinit {
                receiverFlags = frame.flags[3]
                receiverBufferLength = Int(frame.flags[0]) | Int(frame.flags[1]) << 8
                break
            }
            wire.sendFrame(ZmodemConstants.zrqinit)
        }
        let useCRC32 = (receiverFlags & ZmodemConstants.canfc32) != 0
        let subpacketSize = receiverBufferLength == 0 ? 1024 : min(8192, receiverBufferLength)

        for file in files {
            try throwIfCancelled()
            _ = try sendFile(file, useCRC32: useCRC32, subpacketSize: subpacketSize)
        }

        try sayGoodbye()
    }

    private func sendFile(_ file: URL, useCRC32: Bool, subpacketSize: Int) throws -> SendFileResult {
        let name = file.lastPathComponent
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let size = (attributes[.size] as? NSNumber)?.uint64Value else {
            throw ZmodemError.badFrame
        }
        let mtime = (attributes[.modificationDate] as? Date).map { UInt32($0.timeIntervalSince1970) } ?? 0
        let posixMode = (attributes[.posixPermissions] as? NSNumber)?.uint32Value ?? 0
        let metadata = "\(size) \(String(mtime, radix: 8)) \(String(posixMode, radix: 8)) 0 0 0"
        let packet = Array(name.utf8) + [0] + Array(metadata.utf8) + [0]

        metadataLoop: while true {
            try throwIfCancelled()
            setMessage(name)
            wire.sendFrame(ZmodemConstants.zfile, flags: [0, 0, 0, ZmodemConstants.zcbin], binary32: useCRC32)
            wire.sendSubpacket(packet, end: ZmodemConstants.zcrcw, crc32: useCRC32)

            while true {
                let frame = try wire.readFrame()
                switch frame.type {
                case ZmodemConstants.zrpos:
                    return try sendFileData(file, size: size, initialOffset: frame.count, useCRC32: useCRC32, subpacketSize: subpacketSize)
                case ZmodemConstants.zskip:
                    return .skipped
                case ZmodemConstants.zrinit:
                    // rz often retries ZRINIT while the user is still choosing files. Those
                    // duplicate headers may already be queued here; they are not a negative
                    // answer to the ZFILE we just sent.
                    continue
                case ZmodemConstants.znak:
                    continue metadataLoop
                case ZmodemConstants.zcrc:
                    sendFileCRC(file, requestedLength: frame.count)
                    continue
                case ZmodemConstants.zcan, ZmodemConstants.zabort, ZmodemConstants.zfin, ZmodemConstants.zferr:
                    throw ZmodemError.remoteAborted
                default:
                    continue
                }
            }
        }
    }

    private func sendFileCRC(_ file: URL, requestedLength: UInt32) {
        var crc: UInt32 = 0xffff_ffff
        if let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            let fileSize = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.uint64Value ?? 0
            var remaining = requestedLength == 0 ? fileSize : UInt64(requestedLength)
            while remaining > 0 {
                let data = handle.readData(ofLength: Int(min(remaining, 65_536)))
                guard !data.isEmpty else { break }
                remaining -= UInt64(data.count)
                for byte in data {
                    crc = ZmodemCRC.update32(crc, byte: byte)
                }
            }
        }
        wire.sendCountedFrame(ZmodemConstants.zcrc, count: crc ^ 0xffff_ffff)
    }

    private func sendFileData(_ file: URL, size: UInt64, initialOffset: UInt32, useCRC32: Bool, subpacketSize: Int) throws -> SendFileResult {
        var offset = initialOffset
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        dataLoop: while true {
            try throwIfCancelled()
            handle.seek(toFileOffset: UInt64(offset))
            wire.sendCountedFrame(ZmodemConstants.zdata, count: offset, binary32: useCRC32)
            var bytesSinceAck = 0
            var endedDataFrame = false

            while UInt64(offset) < size {
                try throwIfCancelled()
                let wanted = min(subpacketSize, Int(size - UInt64(offset)))
                let data = handle.readData(ofLength: wanted)
                if data.isEmpty {
                    throw ZmodemError.badFrame
                }
                let bytes = [UInt8](data)
                offset &+= UInt32(truncatingIfNeeded: bytes.count)
                bytesSinceAck += bytes.count
                let atEOF = UInt64(offset) >= size
                let end: UInt8
                if atEOF {
                    end = ZmodemConstants.zcrce
                } else if bytesSinceAck >= 1_048_576 {
                    end = ZmodemConstants.zcrcq
                } else {
                    end = ZmodemConstants.zcrcg
                }
                wire.sendSubpacket(bytes, end: end, crc32: useCRC32)
                if atEOF {
                    endedDataFrame = true
                }
                if UInt64(offset) % 131_072 < UInt64(bytes.count) {
                    setMessage("\(file.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: Int64(offset), countStyle: .binary))")
                }

                if end == ZmodemConstants.zcrcq {
                    switch try waitForDataAck(expected: offset) {
                    case .continue:
                        bytesSinceAck = 0
                    case .resume(let position):
                        offset = position
                        continue dataLoop
                    case .skip:
                        return .skipped
                    }
                }
            }

            if UInt64(offset) >= size {
                if !endedDataFrame {
                    wire.sendSubpacket([], end: ZmodemConstants.zcrce, crc32: useCRC32)
                }
                while true {
                    try throwIfCancelled()
                    wire.sendCountedFrame(ZmodemConstants.zeof, count: offset, binary32: useCRC32)
                    let frame = try wire.readFrame()
                    switch frame.type {
                    case ZmodemConstants.zrinit:
                        setMessage("\(file.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .binary))")
                        return .sent
                    case ZmodemConstants.zrpos:
                        offset = frame.count
                        continue dataLoop
                    case ZmodemConstants.zskip:
                        return .skipped
                    case ZmodemConstants.zack:
                        continue
                    case ZmodemConstants.zcan, ZmodemConstants.zabort, ZmodemConstants.zfin, ZmodemConstants.zferr:
                        throw ZmodemError.remoteAborted
                    default:
                        continue
                    }
                }
            }
        }
    }

    private enum DataAck {
        case `continue`
        case resume(UInt32)
        case skip
    }

    private func waitForDataAck(expected: UInt32) throws -> DataAck {
        while true {
            let frame = try wire.readFrame()
            switch frame.type {
            case ZmodemConstants.zack:
                if frame.count == expected { return .continue }
            case ZmodemConstants.zrpos:
                if frame.count == expected { return .continue }
                return .resume(frame.count)
            case ZmodemConstants.zskip:
                return .skip
            case ZmodemConstants.zrinit:
                throw ZmodemError.remoteAborted
            case ZmodemConstants.zcan, ZmodemConstants.zabort, ZmodemConstants.zfin, ZmodemConstants.zferr:
                throw ZmodemError.remoteAborted
            default:
                continue
            }
        }
    }

    private func sayGoodbye() throws {
        while true {
            try throwIfCancelled()
            wire.sendCountedFrame(ZmodemConstants.zfin, count: 0)
            let frame = try wire.readFrame()
            switch frame.type {
            case ZmodemConstants.zfin:
                emit([0x4f, 0x4f])
                return
            case ZmodemConstants.zcan, ZmodemConstants.zabort:
                throw ZmodemError.remoteAborted
            default:
                continue
            }
        }
    }

    // MARK: - Completion

    private func finish(status: Int32) {
        var result = status
        if status == 0, !isCancelled,
           case .receive(let fallback) = mode, let staging = downloadDirectory {
            let destination = resolvedDownloadDestination(fallback: fallback)
            do {
                try saveDownloads(from: staging, to: destination)
            } catch {
                lock.lock()
                state.saveError = error.localizedDescription
                lock.unlock()
                result = 1
            }
        }
        lock.lock()
        guard !state.finished else {
            lock.unlock()
            return
        }
        state.finished = true
        lock.unlock()
        let trailing = input.closeAndDrain()
        discardDownloadDirectory()
        callbackQueue.async { [weak self] in
            guard let self else { return }
            if !trailing.isEmpty {
                self.onTrailingRemoteBytes?(trailing)
            }
            self.onFinish?(result)
        }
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
