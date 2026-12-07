import Foundation

/// A MIDI 1.0 channel message as a line of text.
public func describe(_ m: [UInt8]) -> String {
    let ch = Int(m[0] & 0x0F) + 1
    switch m[0] & 0xF0 {
    case 0x90: return "note on  ch\(ch) note \(m[1]) vel \(m[2])"
    case 0x80: return "note off ch\(ch) note \(m[1])"
    case 0xB0: return "cc       ch\(ch) cc \(m[1]) = \(m[2])"
    case 0xC0: return "program  ch\(ch) \(m[1])"
    default: return m.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}
