import Foundation

/// Which side of a ZMODEM transfer the remote host started.
public enum ZmodemDirection: Equatable {
    /// The remote ran `sz` (it sent ZRQINIT), so this Mac has to receive with `rz`.
    case remoteSends
    /// The remote ran `rz` (it sent ZRINIT), so this Mac has to send with `sz`.
    case remoteReceives
}

public struct ZmodemTrigger: Equatable {
    public var direction: ZmodemDirection
    /// The ZMODEM header and every byte after it in the same chunk. These
    /// belong to the transfer and must be handed to the local rz/sz.
    public var bytes: [UInt8]
}

public struct ZmodemScanResult: Equatable {
    /// Bytes that are normal terminal output.
    public var passthrough: [UInt8]
    public var trigger: ZmodemTrigger?
}

/// Watches the remote output for the hex header that `sz` or `rz` prints
/// when it starts: "**" ZDLE "B" followed by the frame type "00" (ZRQINIT)
/// or "01" (ZRINIT).
///
/// A header can be split across reads, so when a chunk ends with the start of
/// a header those bytes are held back until the next chunk decides.
public struct ZmodemDetector {
    static let headerPrefix: [UInt8] = [0x2A, 0x2A, 0x18, 0x42, 0x30] // "**", ZDLE, "B", "0"
    static let headerLength = 6
    static let zrqinitType: UInt8 = 0x30 // "0" -> frame type 00
    static let zrinitType: UInt8 = 0x31 // "1" -> frame type 01

    /// Sent to the remote to abort a transfer: eight CAN bytes then
    /// backspaces to erase them from a terminal that is not in a transfer.
    public static let cancelSequence: [UInt8] = Array(repeating: 0x18, count: 8) + Array(repeating: 0x08, count: 10)

    private var held: [UInt8] = []

    public init() {}

    public mutating func scan<Bytes: Sequence>(_ chunk: Bytes) -> ZmodemScanResult where Bytes.Element == UInt8 {
        var data = held
        data.append(contentsOf: chunk)
        held = []

        var index = 0
        while let start = data[index...].firstIndex(of: 0x2A) {
            switch Self.match(data, at: start) {
            case .full(let direction):
                return ZmodemScanResult(
                    passthrough: Array(data[..<start]),
                    trigger: ZmodemTrigger(direction: direction, bytes: Array(data[start...]))
                )
            case .partial:
                held = Array(data[start...])
                return ZmodemScanResult(passthrough: Array(data[..<start]), trigger: nil)
            case .none:
                index = start + 1
            }
        }
        return ZmodemScanResult(passthrough: data, trigger: nil)
    }

    private enum Match {
        case none
        case partial
        case full(ZmodemDirection)
    }

    private static func match(_ data: [UInt8], at start: Int) -> Match {
        let available = data.count - start
        let prefixCount = min(available, headerPrefix.count)
        for offset in 0..<prefixCount where data[start + offset] != headerPrefix[offset] {
            return .none
        }
        if available < headerLength {
            return .partial
        }
        switch data[start + headerPrefix.count] {
        case zrqinitType:
            return .full(.remoteSends)
        case zrinitType:
            return .full(.remoteReceives)
        default:
            return .none
        }
    }
}
