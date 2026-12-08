import Foundation
import XCTest
@testable import LiteSSHCore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class SerialFileDescriptorWriterTests: XCTestCase {
    func testConcurrentLargeWritesAreCompleteAndOrdered() throws {
        var descriptors: [Int32] = [0, 0]
        #if canImport(Darwin)
        XCTAssertEqual(Darwin.pipe(&descriptors), 0)
        #else
        XCTAssertEqual(Glibc.pipe(&descriptors), 0)
        #endif
        let readDescriptor = descriptors[0]
        let writeDescriptor = descriptors[1]
        let readHandle = FileHandle(fileDescriptor: readDescriptor, closeOnDealloc: false)
        let finished = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var received = Data()

        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let chunk = readHandle.readData(ofLength: 4096)
                if chunk.isEmpty { break }
                lock.lock()
                received.append(chunk)
                lock.unlock()
            }
            finished.signal()
        }

        func bytes(seed: UInt8, count: Int) -> [UInt8] {
            (0..<count).map { UInt8(truncatingIfNeeded: ($0 &* 31 &+ Int(seed)) & 0xff) }
        }

        let first = bytes(seed: 17, count: 200_000)
        let second = bytes(seed: 91, count: 200_000)
        #if canImport(Darwin)
        let flags = Darwin.fcntl(writeDescriptor, F_GETFL)
        XCTAssertEqual(Darwin.fcntl(writeDescriptor, F_SETFL, flags | O_NONBLOCK), 0)
        #else
        let flags = Glibc.fcntl(writeDescriptor, F_GETFL)
        XCTAssertEqual(Glibc.fcntl(writeDescriptor, F_SETFL, flags | O_NONBLOCK), 0)
        #endif
        let writer = SerialFileDescriptorWriter(fileDescriptor: writeDescriptor)
        writer.writeAsync(first)
        writer.writeAsync(second)
        XCTAssertTrue(writer.writeBlocking([]))
        #if canImport(Darwin)
        Darwin.close(writeDescriptor)
        #else
        Glibc.close(writeDescriptor)
        #endif
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)

        lock.lock()
        let actual = received
        lock.unlock()
        XCTAssertEqual(actual, Data(first + second))
        #if canImport(Darwin)
        Darwin.close(readDescriptor)
        #else
        Glibc.close(readDescriptor)
        #endif
    }
}
