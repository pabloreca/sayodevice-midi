import Foundation

/// What a HID input report says is currently held down, as source names:
/// `kbd:<usage>`, `pad:<button>`, `mouse:<button>`, `media:<usage>`.
/// Returns nil for reports that carry no button state (vendor channel, unknown IDs).
///
/// Layouts come from the A2G2's own report descriptors (firmware 2250):
///  - interface 0: boot keyboard, 8 bytes, no report ID
///  - interface 1: ID 1 = keyboard bitmap (usages 0x00...0xE7), ID 3 = mouse,
///    ID 4 = consumer (one 16-bit usage), ID 9 = gamepad (12 buttons)
public enum ReportKind: String { case kbd, pad, mouse, media }

public struct ReportState: Equatable {
    public let kind: ReportKind
    public let pressed: Set<Int>
    public init(kind: ReportKind, pressed: Set<Int>) { self.kind = kind; self.pressed = pressed }
}

public func parseReport(hasReportIDs: Bool, bytes: [UInt8]) -> ReportState? {
    if !hasReportIDs {
        guard bytes.count >= 8 else { return nil }
        var s = Set<Int>()
        for bit in 0..<8 where bytes[0] & (1 << bit) != 0 { s.insert(0xE0 + bit) }
        for b in bytes[2..<8] where b > 3 { s.insert(Int(b)) }   // 1...3 are error codes
        return ReportState(kind: .kbd, pressed: s)
    }
    guard let id = bytes.first else { return nil }
    let body = Array(bytes.dropFirst())
    func bits(_ count: Int, base: Int) -> Set<Int> {
        var s = Set<Int>()
        for i in 0..<count where i / 8 < body.count && body[i / 8] & (1 << (i % 8)) != 0 { s.insert(base + i) }
        return s
    }
    switch id {
    case 1:
        var s = bits(0xE8, base: 0)
        s.subtract([0, 1, 2, 3])
        return ReportState(kind: .kbd, pressed: s)
    case 3: return ReportState(kind: .mouse, pressed: bits(8, base: 1))
    case 4:
        guard body.count >= 2 else { return nil }
        let u = Int(body[0]) | Int(body[1]) << 8
        return ReportState(kind: .media, pressed: u == 0 ? [] : [u])
    case 9: return ReportState(kind: .pad, pressed: bits(12, base: 1))
    default: return nil
    }
}

/// Merges the state of several interfaces (the same key can show up on the boot
/// keyboard and on the bitmap keyboard) into press/release edges.
public struct EdgeTracker {
    private var held: [String: Set<String>] = [:]   // source -> channels holding it
    private var last: [String: Set<String>] = [:]   // channel -> sources
    public init() {}

    /// `channel` identifies who reports (interface + report kind).
    public mutating func update(channel: String, sources: Set<String>) -> (down: [String], up: [String]) {
        let before = last[channel] ?? []
        last[channel] = sources
        var down: [String] = [], up: [String] = []
        for s in sources.subtracting(before).sorted() {
            if held[s, default: []].isEmpty { down.append(s) }
            held[s, default: []].insert(channel)
        }
        for s in before.subtracting(sources).sorted() {
            held[s]?.remove(channel)
            if held[s]?.isEmpty ?? true { held[s] = nil; up.append(s) }
        }
        return (down, up)
    }

    /// Everything a channel was holding is released (device unplugged).
    public mutating func drop(channel: String) -> [String] { update(channel: channel, sources: []).up }
}

public func usageName(_ u: Int) -> String? {
    switch u {
    case 0x04...0x1D: return String(UnicodeScalar(UInt8(0x61 + u - 0x04)))
    case 0x1E...0x26: return String(u - 0x1D)
    case 0x27: return "0"
    case 0x28: return "Enter"
    case 0x29: return "Esc"
    case 0x2C: return "Space"
    case 0x3A...0x45: return "F\(u - 0x39)"
    case 0x68...0x73: return "F\(u - 0x68 + 13)"
    case 0xE0...0xE7: return ["LCtrl", "LShift", "LAlt", "LCmd", "RCtrl", "RShift", "RAlt", "RCmd"][u - 0xE0]
    default: return nil
    }
}
