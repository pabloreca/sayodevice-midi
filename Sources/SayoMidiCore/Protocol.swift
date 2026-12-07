import Foundation

/// SayoDevice vendor channel ("API v2", report ID 0x21, 64-byte reports).
/// Layouts from the vendor's protocol spreadsheet and Rust library
/// (github.com/svr2kos2/sayo_rs, sayo_api_rs), checked against a real A2G2.
public enum Sayo {
    public static let reportID: UInt8 = 0x21
    public static let echo: UInt8 = 0x80          // >= 128: third-party program
    public static let cmdInfo: UInt8 = 0x00
    public static let cmdSave: UInt8 = 0x0D
    public static let saveMagic: [UInt8] = [0x96, 0x72]   // without it the keypad does not save
    public static let cmdKey: UInt8 = 0x10
    public static let cmdBroadcast: UInt8 = 0xFF

    /// A request; an empty payload means "read".
    public static func request(cmd: UInt8, index: UInt8, payload: [UInt8] = []) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 64)
        let len = UInt16(4 + payload.count)
        p[0] = reportID; p[1] = echo
        p[4] = UInt8(len & 0xFF); p[5] = UInt8(len >> 8)
        p[6] = cmd; p[7] = index
        p.replaceSubrange(8..<8 + payload.count, with: payload)
        var sum: UInt32 = 0
        let end = 4 + Int(len) + (Int(len) & 1)
        for i in stride(from: 0, to: end, by: 2) { sum += UInt32(p[i]) | UInt32(p[i + 1]) << 8 }
        p[2] = UInt8(sum & 0xFF); p[3] = UInt8((sum >> 8) & 0xFF)
        return p
    }

    public struct Reply: Equatable {
        public let echo: UInt8, status: UInt8, cmd: UInt8, index: UInt8
        public let payload: [UInt8]
    }

    public static func parse(_ b: [UInt8]) -> Reply? {
        guard b.count >= 8, b[0] == reportID else { return nil }
        let staLen = UInt16(b[4]) | UInt16(b[5]) << 8
        let len = Int(staLen & 0x3FF)
        guard len >= 4, 4 + len <= b.count else { return nil }
        return Reply(echo: b[1], status: UInt8(staLen >> 10), cmd: b[6], index: b[7], payload: Array(b[8..<4 + len]))
    }

    public struct KeyEvent: Equatable {
        public let key: Int, pressed: Bool
        public init(key: Int, pressed: Bool) { self.key = key; self.pressed = pressed }
    }

    /// Physical key presses/releases out of a broadcast payload (a run of `type, data…`).
    public static func keyEvents(broadcast payload: [UInt8]) -> [KeyEvent] {
        var out: [KeyEvent] = [], i = 0
        while i < payload.count {
            let type = payload[i]
            if type == 0 { break }
            let n: Int
            switch type {
            case ..<0x80: n = 1
            case 0x80..<0xC0: n = 2
            case 0xC0..<0xE0: n = 4
            default: n = i + 1 < payload.count ? max(1, Int(payload[i + 1])) : 1
            }
            guard i + n < payload.count else { break }
            if type == 0x10 { out.append(KeyEvent(key: Int(payload[i + 1]), pressed: true)) }
            if type == 0x11 { out.append(KeyEvent(key: Int(payload[i + 1]), pressed: false)) }
            i += 1 + n
        }
        return out
    }

    public struct KeyLayer: Equatable { public let mode: UInt8; public let values: [UInt8] }
    public struct KeyInfo: Equatable {
        public let valid: Bool, keyClass: UInt8
        public let layers: [KeyLayer]
    }

    public static func keyInfo(_ payload: [UInt8]) -> KeyInfo? {
        guard payload.count >= 16 else { return nil }
        var layers: [KeyLayer] = [], i = 16
        while i + 8 <= payload.count {
            layers.append(KeyLayer(mode: payload[i], values: Array(payload[i + 4..<i + 8])))
            i += 8
        }
        return KeyInfo(valid: payload[0] != 0, keyClass: payload[1], layers: layers)
    }

    public static func modeName(_ m: UInt8) -> String {
        switch m {
        case 0x00: return "default"
        case 0x01: return "keyboard"
        case 0x02: return "mouse"
        case 0x03: return "media"
        case 0x0F: return "gamepad"
        case 0x30: return "string"
        case 0x3F: return "device option"
        case 0x80: return "FN layer"
        default: return String(format: "mode 0x%02x", m)
        }
    }
}
