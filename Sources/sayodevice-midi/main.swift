import CoreMIDI
import Foundation
import IOKit.hid
import SayoMidiCore

setvbuf(stdout, nil, _IOLBF, 0)

let vendorID = 0x8089, productID = 0x0004
let usage = """
sayodevice-midi: diagnostics for the SayoDevice A2G2 keypad

  sayodevice-midi keys [--silence]
      Reads what each key is set to type.
      --silence WRITES to the keypad: it empties the main layer of every key
      and saves, so the keys stop typing. No copy is kept: note down the
      output of "keys" first.
  sayodevice-midi monitor [--raw]
      Prints the name of every key you press. --raw also prints the keypad's
      broadcasts.
  sayodevice-midi listen [--port NAME]
      Prints the MIDI messages arriving on one port, or on all of them.
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data(("sayodevice-midi: " + msg + "\n").utf8))
    exit(1)
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "help" : args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...i + 1)
    return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func noMoreArguments() {
    if let extra = args.first { fail("unknown argument \(extra) (see sayodevice-midi help)") }
}

// MARK: - MIDI

func listen(port wanted: String?) -> Never {
    func check(_ status: OSStatus, _ what: String) {
        if status != noErr { fail("\(what) failed (CoreMIDI \(status))") }
    }
    func name(_ obj: MIDIObjectRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }
    var client = MIDIClientRef(), input = MIDIPortRef()
    check(MIDIClientCreateWithBlock("sayodevice-midi" as CFString, &client, nil), "MIDI client")
    check(MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &input) { list, _ in
        for packet in list.unsafeSequence() {
            let w = packet.pointee.words.0
            guard w >> 28 == 0x2 else { continue }
            let status = UInt8((w >> 16) & 0xFF), d1 = UInt8((w >> 8) & 0xFF), d2 = UInt8(w & 0xFF)
            print(describe(status & 0xF0 == 0xC0 ? [status, d1] : [status, d1, d2]))
        }
    }, "MIDI input")
    var connected: [String] = []
    for i in 0..<MIDIGetNumberOfSources() {
        let source = MIDIGetSource(i), sourceName = name(source)
        if wanted == nil || sourceName == wanted {
            MIDIPortConnectSource(input, source, nil)
            connected.append(sourceName)
        }
    }
    if connected.isEmpty { fail(wanted.map { "no MIDI port named \"\($0)\"" } ?? "no MIDI ports") }
    print("listening to: " + connected.joined(separator: ", "))
    CFRunLoopRun()
    exit(0)
}

// MARK: - Vendor channel

func vendorSend(_ hid: IOHIDDevice, _ packet: [UInt8]) -> IOReturn {
    IOHIDDeviceSetReport(hid, kIOHIDReportTypeOutput, CFIndex(Sayo.reportID), packet, packet.count)
}

func keys(silence: Bool) -> Never {
    let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: productID,
                                      kIOHIDPrimaryUsagePageKey: 0xFF00] as CFDictionary)
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
    guard let hid = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first else { fail("A2G2 not connected") }
    guard IOHIDDeviceOpen(hid, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { fail("cannot open the A2G2") }

    final class Box { var reply: Sayo.Reply?; var want: (UInt8, UInt8) = (0, 0) }
    let box = Box()
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    IOHIDDeviceRegisterInputReportCallback(hid, buf, 64, { ctx, _, _, _, _, bytes, length in
        let box = Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue()
        guard let r = Sayo.parse(Array(UnsafeBufferPointer(start: bytes, count: length))),
              r.echo == Sayo.echo, r.cmd == box.want.0, r.index == box.want.1 else { return }
        box.reply = r
    }, Unmanaged.passUnretained(box).toOpaque())

    func ask(_ cmd: UInt8, _ index: UInt8, _ payload: [UInt8] = [], timeout: TimeInterval = 1) -> Sayo.Reply? {
        box.reply = nil; box.want = (cmd, index)
        guard vendorSend(hid, Sayo.request(cmd: cmd, index: index, payload: payload)) == kIOReturnSuccess else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while box.reply == nil && Date() < deadline { CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.01, true) }
        return box.reply
    }

    var silenced = 0
    for index in 0..<64 {
        guard var r = ask(Sayo.cmdKey, UInt8(index)) else { fail("key \(index): no answer") }
        guard r.status <= 1, Sayo.keyInfo(r.payload) != nil else { break }
        if silence, r.payload.count >= 24 {
            // Layer 0 (mode + values) all zero is what the keypad itself uses for an empty slot.
            var payload = r.payload
            for i in 16..<24 { payload[i] = 0 }
            guard let w = ask(Sayo.cmdKey, UInt8(index), payload), w.status <= 1 else { fail("key \(index): the keypad refused the change") }
            guard let again = ask(Sayo.cmdKey, UInt8(index)) else { fail("key \(index): no answer") }
            r = again
            silenced += 1
        }
        guard let k = Sayo.keyInfo(r.payload) else { break }
        let layers = k.layers.enumerated().map { i, l in
            "L\(i) \(Sayo.modeName(l.mode)) [" + l.values.map { String(format: "%02x", $0) }.joined(separator: " ") + "]"
        }
        print("key:\(index)  valid=\(k.valid) class=\(k.keyClass)  " + layers.joined(separator: "  "))
    }
    if silence {
        guard let saved = ask(Sayo.cmdSave, 0, Sayo.saveMagic, timeout: 3), saved.status == 0 else { fail("the keypad did not confirm the save") }
        print("layer 0 of \(silenced) keys cleared and saved")
    }
    exit(0)
}

// MARK: - Monitor

final class Device {
    let id: String
    let hasReportIDs: Bool
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    var channels: Set<String> = []
    var physical: Set<String> = []
    init(id: String, hasReportIDs: Bool) { self.id = id; self.hasReportIDs = hasReportIDs }
}

var devices: [IOHIDDevice: Device] = [:]
var tracker = EdgeTracker()
var raw = false
/// Matched but not opened yet: macOS has not been told to let this program read keyboards.
var waiting: Set<IOHIDDevice> = []
var askedAccess = false

func label(_ source: String) -> String {
    let parts = source.split(separator: ":")
    if parts.count == 2, parts[0] == "kbd", let u = Int(parts[1]), let n = usageName(u) { return "\(source) (\(n))" }
    return source
}

func show(down: [String], up: [String]) {
    for s in down { print("pressed   \(label(s))") }
    for s in up { print("released  \(label(s))") }
}

func report(_ dev: Device, _ bytes: [UInt8]) {
    if dev.hasReportIDs, bytes.first == Sayo.reportID {
        // Vendor channel: the keypad announces every physical key by number,
        // whatever that key is set to type.
        guard let r = Sayo.parse(bytes), r.cmd == Sayo.cmdBroadcast else { return }
        if raw { print("raw " + r.payload.map { String(format: "%02x", $0) }.joined(separator: " ")) }
        let channel = "\(dev.id)/key"
        dev.channels.insert(channel)
        for e in Sayo.keyEvents(broadcast: r.payload) {
            if e.pressed { dev.physical.insert("key:\(e.key)") } else { dev.physical.remove("key:\(e.key)") }
            let edges = tracker.update(channel: channel, sources: dev.physical)
            show(down: edges.down, up: edges.up)
        }
        return
    }
    guard let state = parseReport(hasReportIDs: dev.hasReportIDs, bytes: bytes) else { return }
    let channel = "\(dev.id)/\(state.kind.rawValue)"
    dev.channels.insert(channel)
    let edges = tracker.update(channel: channel, sources: Set(state.pressed.map { "\(state.kind.rawValue):\($0)" }))
    show(down: edges.down, up: edges.up)
}

func open(_ hid: IOHIDDevice) {
    let page = IOHIDDeviceGetProperty(hid, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
    let location = IOHIDDeviceGetProperty(hid, kIOHIDLocationIDKey as CFString) as? Int ?? 0
    let dev = Device(id: "\(location)-\(page)", hasReportIDs: page == 0xFF00)
    let result = IOHIDDeviceOpen(hid, IOOptionBits(kIOHIDOptionsTypeNone))
    guard result == kIOReturnSuccess else {
        if waiting.insert(hid).inserted {
            print("macOS does not allow reading the keypad yet (\(String(UInt32(bitPattern: result), radix: 16))). "
                + "Allow it in System Settings → Privacy & Security → Input Monitoring.")
        }
        if !askedAccess {   // shows the system prompt and adds the program to that list
            askedAccess = true
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        return
    }
    waiting.remove(hid)
    devices[hid] = dev
    print("A2G2 connected (\(dev.hasReportIDs ? "interface 1" : "interface 0"))")
    IOHIDDeviceRegisterInputReportCallback(hid, dev.buffer, 64, { ctx, _, _, _, _, bytes, length in
        let dev = Unmanaged<Device>.fromOpaque(ctx!).takeUnretainedValue()
        report(dev, Array(UnsafeBufferPointer(start: bytes, count: length)))
    }, Unmanaged.passUnretained(dev).toOpaque())
    // Any request makes the keypad start announcing its keys on the vendor channel.
    if dev.hasReportIDs { _ = vendorSend(hid, Sayo.request(cmd: Sayo.cmdInfo, index: 0)) }
}

func monitor() -> Never {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: productID] as CFDictionary)
    IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, hid in open(hid) }, nil)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, hid in
        waiting.remove(hid)
        guard let dev = devices.removeValue(forKey: hid) else { return }
        for ch in dev.channels { show(down: [], up: tracker.drop(channel: ch)) }
        print("A2G2 disconnected")
    }, nil)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

    let retry = DispatchSource.makeTimerSource(queue: .main)
    retry.schedule(deadline: .now() + 3, repeating: 3)
    retry.setEventHandler { for hid in waiting { open(hid) } }
    retry.resume()

    print("press the keys of the A2G2 (Ctrl+C to quit)")
    CFRunLoopRun()
    exit(0)
}

// MARK: - Commands

switch command {
case "keys":
    let silence = flag("--silence")
    noMoreArguments()
    keys(silence: silence)
case "monitor":
    raw = flag("--raw")
    noMoreArguments()
    monitor()
case "listen":
    let port = option("--port")
    noMoreArguments()
    listen(port: port)
case "help", "--help", "-h":
    print(usage)
default:
    fail("unknown command \(command) (see sayodevice-midi help)")
}
