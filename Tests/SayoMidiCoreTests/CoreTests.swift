import XCTest
@testable import SayoMidiCore

final class CoreTests: XCTestCase {
    func testBootKeyboard() {
        // LShift + F13
        let r = parseReport(hasReportIDs: false, bytes: [0x02, 0, 0x68, 0, 0, 0, 0, 0])
        XCTAssertEqual(r, ReportState(kind: .kbd, pressed: [0xE1, 0x68]))
    }

    func testBitmapKeyboard() {
        var b = [UInt8](repeating: 0, count: 30)
        b[0] = 1
        b[1 + 0x68 / 8] = 1 << (0x68 % 8)
        XCTAssertEqual(parseReport(hasReportIDs: true, bytes: b), ReportState(kind: .kbd, pressed: [0x68]))
    }

    func testGamepadMouseMedia() {
        XCTAssertEqual(parseReport(hasReportIDs: true, bytes: [9, 0b0000_0101, 0b0000_1000, 0, 0]),
                       ReportState(kind: .pad, pressed: [1, 3, 12]))
        XCTAssertEqual(parseReport(hasReportIDs: true, bytes: [3, 0b10, 0, 0, 0]), ReportState(kind: .mouse, pressed: [2]))
        XCTAssertEqual(parseReport(hasReportIDs: true, bytes: [4, 0xCD, 0x00]), ReportState(kind: .media, pressed: [0xCD]))
        XCTAssertEqual(parseReport(hasReportIDs: true, bytes: [4, 0, 0]), ReportState(kind: .media, pressed: []))
    }

    func testVendorReportsCarryNoKeys() {
        XCTAssertNil(parseReport(hasReportIDs: true, bytes: [0x21, 0, 0xf2, 0x24, 0x0b, 0, 0xff, 0]))
    }

    func testSameKeyOnTwoInterfacesIsOneEdge() {
        var t = EdgeTracker()
        XCTAssertEqual(t.update(channel: "a", sources: ["kbd:104"]).down, ["kbd:104"])
        XCTAssertEqual(t.update(channel: "b", sources: ["kbd:104"]).down, [])
        XCTAssertEqual(t.update(channel: "a", sources: []).up, [])
        XCTAssertEqual(t.update(channel: "b", sources: []).up, ["kbd:104"])
    }

    func testUnplugReleasesHeldKeys() {
        var t = EdgeTracker()
        _ = t.update(channel: "a", sources: ["pad:1", "pad:2"])
        XCTAssertEqual(t.drop(channel: "a"), ["pad:1", "pad:2"])
    }

    func testDescribeMIDI() {
        XCTAssertEqual(describe([0x91, 60, 127]), "note on  ch2 note 60 vel 127")
        XCTAssertEqual(describe([0x80, 60, 0]), "note off ch1 note 60")
        XCTAssertEqual(describe([0xB0, 20, 100]), "cc       ch1 cc 20 = 100")
        XCTAssertEqual(describe([0xCF, 7]), "program  ch16 7")
    }

    func testRequestMatchesWhatTheDeviceAccepted() {
        // Info request the real A2G2 answered (echo 3 there; same arithmetic).
        let r = Sayo.request(cmd: Sayo.cmdInfo, index: 0)
        XCTAssertEqual(Array(r.prefix(8)), [0x21, 0x80, 0x25, 0x80, 0x04, 0x00, 0x00, 0x00])
        XCTAssertEqual(r.count, 64)
        // Key 0 read, as the vendor client sends it but with our echo.
        XCTAssertEqual(Array(Sayo.request(cmd: Sayo.cmdKey, index: 0).prefix(8)), [0x21, 0x80, 0x35, 0x80, 0x04, 0x00, 0x10, 0x00])
    }

    func testBroadcastFromRealDevice() {
        // Captured: uptime (0xC0, 4 bytes) + CPU load (0x04, 1 byte); no keys.
        var raw: [UInt8] = [0x21, 0x00, 0xf2, 0x24, 0x0b, 0x00, 0xff, 0x00, 0xc0, 0x1f, 0x01, 0x00, 0x00, 0x04, 0x06]
        raw += [UInt8](repeating: 0, count: 64 - raw.count)
        let reply = Sayo.parse(raw)!
        XCTAssertEqual(reply.cmd, Sayo.cmdBroadcast)
        XCTAssertEqual(reply.status, 0)
        XCTAssertEqual(reply.payload, [0xc0, 0x1f, 0x01, 0x00, 0x00, 0x04, 0x06])
        XCTAssertEqual(Sayo.keyEvents(broadcast: reply.payload), [])
    }

    func testBroadcastKeyEvents() {
        let p: [UInt8] = [0xc0, 1, 0, 0, 0, 0x10, 2, 0x14, 0x68, 0x80, 5, 6, 0x11, 2, 0x00, 0x10, 9]
        XCTAssertEqual(Sayo.keyEvents(broadcast: p), [.init(key: 2, pressed: true), .init(key: 2, pressed: false)])
    }

    func testStatusInHighBits() {
        var raw: [UInt8] = [0x21, 0x80, 0, 0, 0x04, 0x40, 0x10, 0x07]   // status 0x10: no such index
        raw += [UInt8](repeating: 0, count: 56)
        XCTAssertEqual(Sayo.parse(raw)?.status, 0x10)
    }

    func testKeyInfoLayers() {
        var p = [UInt8](repeating: 0, count: 32)
        p[0] = 1; p[16] = 0x01; p[20] = 0x02; p[21] = 0x04; p[24] = 0x0F; p[28] = 128
        let k = Sayo.keyInfo(p)!
        XCTAssertTrue(k.valid)
        XCTAssertEqual(k.layers, [.init(mode: 1, values: [2, 4, 0, 0]), .init(mode: 0x0F, values: [128, 0, 0, 0])])
    }
}
