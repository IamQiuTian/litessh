import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Serializes blocking writes to a file descriptor and completes partial writes.
public final class SerialFileDescriptorWriter {
    private let fileDescriptor: Int32
    private let isOpen: () -> Bool
    private let queue = DispatchQueue(label: "LiteSSH.SerialFileDescriptorWriter", qos: .userInitiated)

    public init(fileDescriptor: Int32, isOpen: @escaping () -> Bool = { true }) {
        self.fileDescriptor = fileDescriptor
        self.isOpen = isOpen
    }

    public func writeAsync(_ bytes: [UInt8]) {
        queue.async { [self] in
            _ = writeAll(bytes)
        }
    }

    @discardableResult
    public func writeBlocking(_ bytes: [UInt8]) -> Bool {
        queue.sync { [self] in
            writeAll(bytes)
        }
    }

    private func waitWritable() -> Bool {
        var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLOUT), revents: 0)
        while true {
            #if canImport(Darwin)
            let result = Darwin.poll(&descriptor, 1, 100)
            #else
            let result = Glibc.poll(&descriptor, 1, 100)
            #endif
            if result > 0 {
                if descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 {
                    return false
                }
                return true
            }
            if result == 0 {
                guard isOpen() else { return false }
                continue
            }
            if result == -1 && errno == EINTR {
                continue
            }
            return false
        }
    }

    private func writeAll(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return true }
        guard isOpen() else { return false }
        return bytes.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return false }
            var offset = 0
            while offset < buffer.count {
                #if canImport(Darwin)
                let result = Darwin.write(fileDescriptor, baseAddress.advanced(by: offset), buffer.count - offset)
                #else
                let result = Glibc.write(fileDescriptor, baseAddress.advanced(by: offset), buffer.count - offset)
                #endif
                if result > 0 {
                    offset += result
                } else if result == -1 && errno == EINTR {
                    continue
                } else if result == -1 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    guard waitWritable() else { return false }
                } else {
                    return false
                }
            }
            return true
        }
    }
}
