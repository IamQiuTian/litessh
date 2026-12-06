import XCTest
@testable import LiteSSHCore

final class ZmodemDetectorTests: XCTestCase {
    // What lrzsz prints when started on the remote side.
    let szStart = Array("rz\r**\u{18}B00000000000000\r\u{8A}\u{11}".utf8)
    let rzStart = Array("rz waiting to receive.**\u{18}B0100000023be50\r\u{8A}\u{11}".utf8)

    func testDetectsRemoteSzInOneChunk() {
        var detector = ZmodemDetector()
        let result = detector.scan(Array("$ sz a.txt\r\n".utf8) + szStart)
        XCTAssertEqual(result.passthrough, Array("$ sz a.txt\r\nrz\r".utf8))
        XCTAssertEqual(result.trigger?.direction, .remoteSends)
        XCTAssertEqual(result.trigger?.bytes, Array(szStart.dropFirst(3)))
    }

    func testDetectsRemoteRz() {
        var detector = ZmodemDetector()
        let result = detector.scan(rzStart)
        XCTAssertEqual(result.passthrough, Array("rz waiting to receive.".utf8))
        XCTAssertEqual(result.trigger?.direction, .remoteReceives)
    }

    func testHeaderSplitAtEveryPosition() {
        let stream = Array("hello ".utf8) + rzStart
        for cut in 1..<stream.count {
            var detector = ZmodemDetector()
            let first = detector.scan(stream[..<cut])
            if let trigger = first.trigger {
                // After a trigger the app routes the next chunks straight to the transfer.
                XCTAssertEqual(first.passthrough + trigger.bytes + Array(stream[cut...]), Array(stream), "cut at \(cut)")
                continue
            }
            let second = detector.scan(stream[cut...])
            let trigger = second.trigger
            XCTAssertEqual(trigger?.direction, .remoteReceives, "cut at \(cut)")
            let passthrough = first.passthrough + second.passthrough
            XCTAssertEqual(passthrough, Array("hello rz waiting to receive.".utf8), "cut at \(cut)")
            XCTAssertEqual(passthrough + (trigger?.bytes ?? []), stream, "cut at \(cut)")
        }
    }

    func testOrdinaryOutputPassesThrough() {
        var detector = ZmodemDetector()
        let text = Array("** bold ** and **\u{18}B02 not a start frame".utf8)
        let result = detector.scan(text)
        XCTAssertNil(result.trigger)
        XCTAssertEqual(result.passthrough, text)
    }

    func testHeldBytesAreReleasedWhenNoHeaderFollows() {
        var detector = ZmodemDetector()
        let first = detector.scan(Array("abc**".utf8))
        XCTAssertEqual(first.passthrough, Array("abc".utf8))
        let second = detector.scan(Array("x".utf8))
        XCTAssertEqual(second.passthrough, Array("**x".utf8))
        XCTAssertNil(second.trigger)
    }
}
