import Foundation
import XCTest
import LiteSSHCore
import SwiftTerm

import Darwin

final class LocalProcessWriteTests: XCTestCase {
    private final class Delegate: LocalProcessDelegate {
        let lock = NSLock()
        var received = Data()

        func processTerminated(_ source: LocalProcess, exitCode: Int32?) {}

        func dataReceived(slice: ArraySlice<UInt8>) {
            lock.lock()
            received.append(contentsOf: slice)
            lock.unlock()
        }

        func getWindowSize() -> winsize {
            winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 600)
        }

        var receivedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return received.count
        }

        var receivedCopy: Data {
            lock.lock()
            defer { lock.unlock() }
            return received
        }
    }

    func testSerialWriterDeliversLargeBinaryPayloadThroughLocalProcessPTY() throws {
        let queue = DispatchQueue(label: "LiteSSH.tests.local-process")
        let delegate = Delegate()
        let process = LocalProcess(delegate: delegate, dispatchQueue: queue)
        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "stty raw -echo; cat"],
            environment: ["TERM=xterm-256color"],
            currentDirectory: nil
        )
        defer { process.terminate() }
        XCTAssertTrue(process.running)

        let writer = SerialFileDescriptorWriter(fileDescriptor: process.childfd)
        var payload = [UInt8]()
        payload.reserveCapacity(393_216)
        while payload.count < 393_216 {
            payload.append(contentsOf: 0...255)
        }
        for offset in stride(from: 0, to: payload.count, by: 1024) {
            XCTAssertTrue(writer.writeBlocking(Array(payload[offset..<min(offset + 1024, payload.count)])))
        }

        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, delegate.receivedCount < payload.count {
            Thread.sleep(forTimeInterval: 0.02)
        }
        let received = delegate.receivedCopy
        XCTAssertEqual(received.count, payload.count)
        XCTAssertEqual(received, Data(payload))
    }
}
