import Foundation

enum ZmodemConstants {
    static let zpad: UInt8 = 0x2a
    static let zdle: UInt8 = 0x18
    static let zbin: UInt8 = 0x41
    static let zhex: UInt8 = 0x42
    static let zbin32: UInt8 = 0x43

    static let zrqinit: UInt8 = 0
    static let zrinit: UInt8 = 1
    static let zack: UInt8 = 3
    static let zfile: UInt8 = 4
    static let zskip: UInt8 = 5
    static let znak: UInt8 = 6
    static let zabort: UInt8 = 7
    static let zfin: UInt8 = 8
    static let zrpos: UInt8 = 9
    static let zdata: UInt8 = 10
    static let zeof: UInt8 = 11
    static let zferr: UInt8 = 12
    static let zcrc: UInt8 = 13
    static let zcan: UInt8 = 16

    static let zcrce: UInt8 = 0x68
    static let zcrcg: UInt8 = 0x69
    static let zcrcq: UInt8 = 0x6a
    static let zcrcw: UInt8 = 0x6b

    static let xon: UInt8 = 0x11
    static let xoff: UInt8 = 0x13
    static let canfdx: UInt8 = 0x01
    static let canovio: UInt8 = 0x02
    static let canfc32: UInt8 = 0x20
    static let zcbin: UInt8 = 1
}

enum ZmodemError: Error, Equatable {
    case closed
    case timeout
    case badFrame
    case badCRC
    case badSubpacket
    case cancelled
    case remoteAborted
    case unsafeFileName
    case unexpectedFrame(UInt8)
}

struct ZmodemFrame: Equatable {
    var header: UInt8
    var type: UInt8
    var flags: [UInt8]

    var count: UInt32 {
        UInt32(flags[0]) | UInt32(flags[1]) << 8 | UInt32(flags[2]) << 16 | UInt32(flags[3]) << 24
    }

    static func countBytes(_ count: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: count),
            UInt8(truncatingIfNeeded: count >> 8),
            UInt8(truncatingIfNeeded: count >> 16),
            UInt8(truncatingIfNeeded: count >> 24),
        ]
    }
}

enum ZmodemCRC {
    private static let crc16Table: [UInt16] = (0...255).map { value in
        var crc = UInt16(value) << 8
        for _ in 0..<8 {
            crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
        }
        return crc
    }

    private static let crc32Table: [UInt32] = (0...255).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
        }
        return crc
    }

    private static func update16(_ byte: UInt8, _ crc: UInt16) -> UInt16 {
        crc16Table[Int((crc >> 8) & 0xff)] ^ (crc << 8) ^ UInt16(byte)
    }

    static func crc16Bytes(_ bytes: [UInt8]) -> [UInt8] {
        var crc: UInt16 = 0
        for byte in bytes {
            crc = update16(byte, crc)
        }
        crc = update16(0, update16(0, crc))
        return [UInt8(truncatingIfNeeded: crc >> 8), UInt8(truncatingIfNeeded: crc)]
    }

    static func update32(_ crc: UInt32, byte: UInt8) -> UInt32 {
        crc32Table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes {
            crc = update32(crc, byte: byte)
        }
        return crc ^ 0xffff_ffff
    }

    static func crc32Bytes(_ bytes: [UInt8]) -> [UInt8] {
        let crc = crc32(bytes)
        return [
            UInt8(truncatingIfNeeded: crc),
            UInt8(truncatingIfNeeded: crc >> 8),
            UInt8(truncatingIfNeeded: crc >> 16),
            UInt8(truncatingIfNeeded: crc >> 24),
        ]
    }
}

enum ZmodemEncoding {
    static func escape(_ bytes: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + bytes.count / 8)
        for byte in bytes {
            if byte == 0xff {
                output += [ZmodemConstants.zdle, 0x6d]
            } else if byte == 0x7f {
                output += [ZmodemConstants.zdle, 0x6c]
            } else if byte == ZmodemConstants.zdle || (byte & 0x60) == 0 {
                output += [ZmodemConstants.zdle, byte ^ 0x40]
            } else {
                output.append(byte)
            }
        }
        return output
    }

    static func unescape(_ byte: UInt8) -> UInt8 {
        switch byte {
        case 0x6d:
            return 0xff
        case 0x6c:
            return 0x7f
        default:
            return (byte & 0x60) != 0 ? byte ^ 0x40 : byte
        }
    }

    static func frame(type: UInt8, flags: [UInt8], binary32: Bool) -> [UInt8] {
        if binary32 {
            let payload = [type] + flags
            let crc = ZmodemCRC.crc32Bytes(payload)
            return [ZmodemConstants.zpad, ZmodemConstants.zdle, ZmodemConstants.zbin32] + escape(payload + crc)
        }
        if type == ZmodemConstants.zfile || type == ZmodemConstants.zdata || type == ZmodemConstants.zeof {
            let payload = [type] + flags
            let crc = ZmodemCRC.crc16Bytes(payload)
            return [ZmodemConstants.zpad, ZmodemConstants.zdle, ZmodemConstants.zbin] + escape(payload + crc)
        }
        let payload = [type & 0x7f] + flags
        let crc = ZmodemCRC.crc16Bytes(payload)
        let hex = (payload + crc).map { String(format: "%02x", $0) }.joined()
        var output = [ZmodemConstants.zpad, ZmodemConstants.zpad, ZmodemConstants.zdle, ZmodemConstants.zhex]
        output += Array(hex.utf8)
        output += [0x0d, 0x0a]
        if type != ZmodemConstants.zack && type != ZmodemConstants.zfin {
            output.append(ZmodemConstants.xon)
        }
        return output
    }

    static func dataSubpacket(_ data: [UInt8], end: UInt8, crc32: Bool) -> [UInt8] {
        let crcInput = data + [end]
        let crc = crc32 ? ZmodemCRC.crc32Bytes(crcInput) : ZmodemCRC.crc16Bytes(crcInput)
        return escape(data) + [ZmodemConstants.zdle, end] + escape(crc)
    }
}

final class ZmodemInput {
    private let condition = NSCondition()
    private var buffer: [UInt8] = []
    private var offset = 0
    private var closed = false

    @discardableResult
    func append(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return true }
        condition.lock()
        let accepted = !closed
        if accepted {
            buffer.append(contentsOf: bytes)
            condition.signal()
        }
        condition.unlock()
        return accepted
    }

    func close() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    func closeAndDrain() -> [UInt8] {
        condition.lock()
        closed = true
        let remaining = offset < buffer.count ? Array(buffer[offset...]) : []
        buffer.removeAll(keepingCapacity: false)
        offset = 0
        condition.broadcast()
        condition.unlock()
        return remaining
    }

    func readByte(timeout: TimeInterval? = nil) throws -> UInt8 {
        condition.lock()
        defer { condition.unlock() }
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while offset >= buffer.count {
            if closed { throw ZmodemError.closed }
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 || !condition.wait(until: deadline) {
                    throw ZmodemError.timeout
                }
            } else {
                condition.wait()
            }
        }
        let byte = buffer[offset]
        offset += 1
        if offset > 65_536, offset * 2 > buffer.count {
            buffer.removeFirst(offset)
            offset = 0
        }
        return byte
    }
}

final class ZmodemWire {
    let input: ZmodemInput
    let send: ([UInt8]) -> Void

    init(input: ZmodemInput, send: @escaping ([UInt8]) -> Void) {
        self.input = input
        self.send = send
    }

    func readFrame() throws -> ZmodemFrame {
        try scanToHeader()
        let header = try input.readByte()
        switch header {
        case ZmodemConstants.zhex:
            let encoded = try readPlainBytes(14)
            guard let decoded = hexDecode(encoded), decoded.count == 7 else {
                throw ZmodemError.badFrame
            }
            let payload = Array(decoded[..<5])
            guard ZmodemCRC.crc16Bytes(payload) == Array(decoded[5...]) else {
                throw ZmodemError.badCRC
            }
            return ZmodemFrame(header: header, type: payload[0], flags: Array(payload[1...]))
        case ZmodemConstants.zbin, ZmodemConstants.zbin32:
            let crcLength = header == ZmodemConstants.zbin32 ? 4 : 2
            let decoded = try readEscapedBytes(5 + crcLength)
            let payload = Array(decoded[..<5])
            let received = Array(decoded[5...])
            let expected = header == ZmodemConstants.zbin32 ? ZmodemCRC.crc32Bytes(payload) : ZmodemCRC.crc16Bytes(payload)
            guard received == expected else {
                throw ZmodemError.badCRC
            }
            return ZmodemFrame(header: header, type: payload[0], flags: Array(payload[1...]))
        default:
            throw ZmodemError.badFrame
        }
    }

    private func scanToHeader() throws {
        var stars = 0
        while true {
            let byte = try input.readByte()
            if byte == ZmodemConstants.zpad {
                stars = min(stars + 1, 2)
            } else if byte == ZmodemConstants.zdle, stars > 0 {
                return
            } else {
                stars = 0
            }
        }
    }

    private func readPlainBytes(_ count: Int) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(count)
        for _ in 0..<count {
            output.append(try input.readByte())
        }
        return output
    }

    private func hexDecode(_ bytes: [UInt8]) -> [UInt8]? {
        func value(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39:
                return byte - 0x30
            case 0x61...0x66:
                return byte - 0x61 + 10
            case 0x41...0x46:
                return byte - 0x41 + 10
            default:
                return nil
            }
        }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count / 2)
        for index in stride(from: 0, to: bytes.count, by: 2) {
            guard index + 1 < bytes.count, let high = value(bytes[index]), let low = value(bytes[index + 1]) else {
                return nil
            }
            output.append(high << 4 | low)
        }
        return output
    }

    private func readEscapedBytes(_ count: Int) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(count)
        while output.count < count {
            let byte = try input.readByte()
            if byte == ZmodemConstants.zdle {
                let escaped = try input.readByte()
                if [ZmodemConstants.zcrce, ZmodemConstants.zcrcg, ZmodemConstants.zcrcq, ZmodemConstants.zcrcw].contains(escaped) {
                    throw ZmodemError.badFrame
                }
                output.append(ZmodemEncoding.unescape(escaped))
            } else if byte == ZmodemConstants.xon || byte == ZmodemConstants.xoff ||
                byte == (ZmodemConstants.xon | 0x80) || byte == (ZmodemConstants.xoff | 0x80) {
                continue
            } else {
                output.append(byte)
            }
        }
        return output
    }

    func readSubpacket(header: UInt8) throws -> (data: [UInt8], end: UInt8) {
        var data: [UInt8] = []
        while true {
            if data.count > 1_048_576 {
                throw ZmodemError.badSubpacket
            }
            let byte = try input.readByte()
            if byte != ZmodemConstants.zdle {
                if byte == ZmodemConstants.xon || byte == ZmodemConstants.xoff ||
                    byte == (ZmodemConstants.xon | 0x80) || byte == (ZmodemConstants.xoff | 0x80) {
                    continue
                }
                data.append(byte)
                continue
            }
            var escaped = try input.readByte()
            while escaped == ZmodemConstants.xon || escaped == ZmodemConstants.xoff ||
                escaped == (ZmodemConstants.xon | 0x80) || escaped == (ZmodemConstants.xoff | 0x80) {
                escaped = try input.readByte()
            }
            guard [ZmodemConstants.zcrce, ZmodemConstants.zcrcg, ZmodemConstants.zcrcq, ZmodemConstants.zcrcw].contains(escaped) else {
                data.append(ZmodemEncoding.unescape(escaped))
                continue
            }

            let crcLength = header == ZmodemConstants.zbin32 ? 4 : 2
            let received = try readEscapedBytes(crcLength)
            let crcInput = data + [escaped]
            let expected = header == ZmodemConstants.zbin32 ? ZmodemCRC.crc32Bytes(crcInput) : ZmodemCRC.crc16Bytes(crcInput)
            guard received == expected else {
                throw ZmodemError.badCRC
            }
            return (data, escaped)
        }
    }

    func sendFrame(_ type: UInt8, flags: [UInt8] = [0, 0, 0, 0], binary32: Bool = false) {
        send(ZmodemEncoding.frame(type: type, flags: flags, binary32: binary32))
    }

    func sendCountedFrame(_ type: UInt8, count: UInt32, binary32: Bool = false) {
        sendFrame(type, flags: ZmodemFrame.countBytes(count), binary32: binary32)
    }

    func sendSubpacket(_ data: [UInt8], end: UInt8, crc32: Bool) {
        send(ZmodemEncoding.dataSubpacket(data, end: end, crc32: crc32))
    }
}
