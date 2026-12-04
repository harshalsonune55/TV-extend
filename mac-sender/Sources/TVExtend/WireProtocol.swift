import Foundation

/// Wire format shared with the Google TV receiver (see Protocol.kt).
///
/// Every message:  [type: UInt8][payloadLength: UInt32 big-endian][payload]
///
///   Mac -> TV
///     HELLO (0x01)  payload: width UInt16, height UInt16, fps UInt8
///     FRAME (0x02)  payload: flags UInt8 (bit0 = keyframe), ptsMicros UInt64, H.264 Annex-B bytes
///   TV -> Mac
///     KEYFRAME_REQUEST (0x10)  empty payload
enum WireProtocol {
    static let serviceType = "_tvextend._tcp"
    static let defaultPort: UInt16 = 47800

    static let typeHello: UInt8 = 0x01
    static let typeFrame: UInt8 = 0x02
    static let typeKeyframeRequest: UInt8 = 0x10

    static let headerSize = 5

    static func hello(width: Int, height: Int, fps: Int) -> Data {
        var payload = Data()
        payload.appendBE(UInt16(width))
        payload.appendBE(UInt16(height))
        payload.append(UInt8(fps))
        return message(type: typeHello, payload: payload)
    }

    static func frame(_ annexB: Data, isKeyframe: Bool, ptsMicros: UInt64) -> Data {
        var out = Data(capacity: headerSize + 9 + annexB.count)
        out.append(typeFrame)
        out.appendBE(UInt32(9 + annexB.count))
        out.append(isKeyframe ? 1 : 0)
        out.appendBE(ptsMicros)
        out.append(annexB)
        return out
    }

    private static func message(type: UInt8, payload: Data) -> Data {
        var out = Data(capacity: headerSize + payload.count)
        out.append(type)
        out.appendBE(UInt32(payload.count))
        out.append(payload)
        return out
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}
