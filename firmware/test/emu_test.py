"""Runs the real vendor code (original and patched image) in a RISC-V emulator and checks
that the hooks do their job and leave the vendor behaviour intact.

Usage: uv run --with unicorn python test/emu_test.py [version]
"""
import pathlib, struct, sys
from unicorn import Uc, UC_ARCH_RISCV, UC_MODE_RISCV32, UC_HOOK_CODE
from unicorn.riscv_const import *

HERE = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))
import build

VERSION = int(sys.argv[1]) if len(sys.argv) > 1 else build.DEFAULT
V = build.VERSIONS[VERSION]
A = build.addrs(V)
build.build(VERSION)
ORIG = (HERE / f"out/vendor_{VERSION}.dec.bin").read_bytes()
NEW = (HERE / f"out/app_4x4M_RGB_{VERSION}_midi.dec.bin").read_bytes()
STOP = 0x00070F00          # return address used to end a call
GP, SP = V["gp"], 0x20007F00
FN, RAM = V["fn"], V["ram"]
REGS = {n: globals()[f"UC_RISCV_REG_{n.upper()}"] for n in
        "ra sp gp a0 a1 a2 a3 a4 a5 a6 a7 t0 t1 t2 t3 t4 t5 t6 s0 s1 s2 s3 s4 s5 s6 s7 s8 s9 s10 s11".split()}


class Fw:
    def __init__(self, image: bytes):
        self.image = image
        mu = self.mu = Uc(UC_ARCH_RISCV, UC_MODE_RISCV32)
        mu.mem_map(0x00000000, 0x80000)        # flash (code + data flash)
        mu.mem_map(0x20000000, 0x8000)         # RAM
        mu.mem_map(0x40000000, 0x10000)        # peripherals, as plain memory
        mu.mem_map(0xE000E000, 0x1000)         # PFIC
        mu.mem_write(0, b"\xff" * 0x80000)
        mu.mem_write(0x4000, image)
        mu.mem_write(0x20000000, image[4:4 + V["highcode_len"]])           # "highcode" copy, as the startup does
        src, dst, n = V["data"]
        mu.mem_write(dst, image[src:src + n])                              # .data
        cfg = ORIG.find(bytes([9, 2, 0x42, 0, 2, 1, 0]))
        mu.mem_write(0x76000, ORIG[cfg:cfg + 66])                          # vendor configuration descriptor block
        mu.mem_write(0xE000E000, struct.pack("<I", 1 << 22))               # USB interrupt enabled
        self.stores = []
        mu.hook_add(UC_HOOK_CODE, self._flash_store, begin=V["flash_store"], end=V["flash_store"])

    def _flash_store(self, mu, addr, size, _):
        a0, a1, a2, ra = (mu.reg_read(REGS[r]) for r in ("a0", "a1", "a2", "ra"))
        mu.mem_write(a0, bytes(mu.mem_read(a1, a2)))
        self.stores.append((a0, a2))
        mu.reg_write(UC_RISCV_REG_PC, ra)

    def call(self, addr, **regs):
        mu = self.mu
        for r in REGS.values(): mu.reg_write(r, 0xDEAD0000)
        mu.reg_write(REGS["gp"], GP); mu.reg_write(REGS["sp"], SP); mu.reg_write(REGS["ra"], STOP)
        saved = {f"s{i}": 0x5A5A0000 + i for i in range(12)}
        for k, v in {**saved, **regs}.items(): mu.reg_write(REGS[k], v)
        mu.emu_start(addr, STOP, count=200000)
        assert mu.reg_read(UC_RISCV_REG_PC) == STOP, f"did not return (pc={mu.reg_read(UC_RISCV_REG_PC):#x})"
        assert mu.reg_read(REGS["sp"]) == SP and mu.reg_read(REGS["gp"]) == GP
        for k, v in saved.items(): assert mu.reg_read(REGS[k]) == v, f"{k} not preserved"
        return mu.reg_read(REGS["a0"])

    def r(self, addr, n=1): return bytes(self.mu.mem_read(addr, n))
    def w(self, addr, data): self.mu.mem_write(addr, bytes(data))


def both(fn):
    return fn(Fw(ORIG)), fn(Fw(NEW))


EP4_BUF, EP4_TLEN, EP4_CTRL, STATE = A["ep4_buf"], 0x40008030, 0x40008032, A["state"]
EP0_BUF, BC = V["ep0_buf"], V["bc"][0]
CFG = ORIG[ORIG.find(bytes([9, 2, 0x42, 0, 2, 1, 0])):][:66]
ok = []

# 1. USB init: identical except that EP4 IN is enabled and parked on NAK.
def t_init(fw):
    fw.call(FN["usb_init"])
    return fw
o, n = both(t_init)
ro, rn = bytearray(o.r(0x40008000, 0x40)), bytearray(n.r(0x40008000, 0x40))
assert ro[0x0C] == 0x40 and rn[0x0C] == 0x44 and rn[0x32] == 0x02
rn[0x0C] = ro[0x0C]; rn[0x32] = ro[0x32]
assert ro == rn and o.r(0xE000E000, 0x400) == n.r(0xE000E000, 0x400)
ok.append("usb init")

# 2. Key down/up through the vendor broadcast function: same broadcast, plus a MIDI packet.
def t_key(fw):
    fw.call(FN["usb_init"])
    fw.w(0x20006000, [10])
    fw.call(BC, a0=0x10, a1=0x20006000, a2=1)
    return fw
o, n = both(t_key)
assert o.r(RAM["bc_buf"], 0x38) == n.r(RAM["bc_buf"], 0x38) and o.r(RAM["bc_count"]) == n.r(RAM["bc_count"]) == b"\x02"
assert n.r(RAM["bc_buf"], 2) == bytes([0x10, 10])
assert n.r(EP4_BUF, 4) == bytes([0x09, 0x90, 70, 127]) and n.r(EP4_TLEN) == b"\x04" and n.r(EP4_CTRL)[0] & 3 == 0
assert n.r(0xE000E100, 4) == struct.pack("<I", 1 << 22)        # USB interrupt re-enabled
ok.append("key down -> note on")

# 3. USB interrupt, IN token on EP4: toggle, NAK, next queued packet goes out. EP2 path unchanged.
n.w(0x20006000, [10]); n.call(BC, a0=0x11, a1=0x20006000, a2=1)      # release while busy: queued
n.w(0x20006000, [0]);  n.call(BC, a0=0x10, a1=0x20006000, a2=1)
n.w(0x40008006, [0x02]); n.w(0x40008007, [0x24])
n.call(FN["usb_irq"])
assert n.r(EP4_BUF, 8) == bytes([0x08, 0x80, 70, 0, 0x09, 0x90, 60, 127]) and n.r(EP4_TLEN) == b"\x08"
assert n.r(EP4_CTRL)[0] == 0x40                                           # DATA1, ACK
n.call(FN["usb_irq"])
assert n.r(EP4_CTRL)[0] == 0x02                                           # DATA0, NAK: idle
ok.append("EP4 IN complete")
def t_ep2(fw):
    fw.call(FN["usb_init"])
    fw.w(RAM["ep2_free"], [0]); fw.w(0x40008006, [0x02]); fw.w(0x40008007, [0x22])
    fw.call(FN["usb_irq"])
    return fw.r(RAM["ep2_free"]), fw.r(0x4000802A), fw.r(0x40008020, 0x20)
a, b = both(t_ep2)
assert a[:2] == b[:2] and a[0] == b"\x01"
ok.append("EP2 IN complete unchanged")

# 4. Bus reset.
n.w(EP4_CTRL, [0x40]); n.w(0x40008006, [0x01]); n.w(0x40008007, [0x00])
n.call(FN["usb_irq"])
assert n.r(EP4_CTRL) == b"\x02" and n.r(0x4000802E) == b"\x00"
ok.append("bus reset")

# 5. GET_DESCRIPTOR(configuration) through the vendor control-transfer code, chunk by chunk.
def t_cfg(fw):
    fw.call(FN["usb_init"])
    fw.w(EP0_BUF, bytes([0x80, 0x06, 0x00, 0x02, 0x00, 0x00, 0xFF, 0x00]))
    fw.w(0x40008006, [0x02]); fw.w(0x40008007, [0xB0]); fw.w(0x40008008, [8])
    fw.call(FN["usb_irq"])
    out = b""
    for _ in range(6):
        ln = fw.r(0x40008020)[0]
        out += fw.r(EP0_BUF, ln)
        if ln < 64: break
        fw.w(0x40008007, [0x20])
        fw.call(FN["usb_irq"])
    return out
a, b = both(t_cfg)
assert a == CFG, a.hex()
assert len(b) == 129 and b[2:5] == bytes([129, 0, 4]) and b[9:66] == a[9:] and b[66:68] == bytes([9, 4])
off, kinds = 0, []
while off < len(b):
    kinds.append(b[off + 1]); off += b[off]
assert off == 129 and kinds.count(4) == 4 and kinds.count(5) == 4
ok.append("configuration descriptor (129 bytes, 4 interfaces)")
def t_hid(fw):    # HID descriptor of interface 1 still comes from the vendor block
    fw.call(FN["usb_init"])
    fw.w(EP0_BUF, bytes([0x81, 0x06, 0x00, 0x21, 0x01, 0x00, 0x09, 0x00]))
    fw.w(0x40008006, [0x02]); fw.w(0x40008007, [0xB0]); fw.w(0x40008008, [8])
    fw.call(FN["usb_irq"])
    return fw.r(EP0_BUF, fw.r(0x40008020)[0])
a, b = both(t_hid)
assert a == b and len(a) == 9 and a[1] == 0x21
ok.append("HID descriptor unchanged")

# 6. Vendor command dispatcher: existing commands identical, unknown ones still refused, 0x7E works.
def cmd(fw, req):
    fw.w(0x20006100, bytes(req) + bytes(64 - len(req))); fw.w(0x20006200, bytes(64))
    ret = fw.call(FN["command"], a0=0x20006100, a1=0x20006200, a2=56)
    return ret, fw.r(0x20006200, 60)
for req in ([4, 0, 0x00, 0], [4, 0, 0x10, 3], [4, 0, 0x55, 0], [4, 0, 0x23, 0], [4, 0, 0x7F, 1], [4, 0, 0x02, 0]):
    a, b = both(lambda fw: cmd(fw, req))
    assert a == b, (req, a, b)
assert cmd(Fw(ORIG), [4, 0, 0x7E, 5])[1][:3] == bytes([0x04, 0xFC, 0x7E])     # original: no such command
fw = Fw(NEW); fw.call(FN["usb_init"])
default5 = [1, 0, 65, 127, 0, 0, 0, 0, 0, 0, 0, 0]
assert cmd(fw, [4, 0, 0x7E, 5]) == (0, bytes([16, 0, 0x7E, 5] + default5) + bytes(44)) and not fw.stores
entry = [2, 9, 20, 100, 3, 0x10, 0, 0, 0, 0xFF, 0x40]             # CC 20 = 100 on channel 10, switch, own light
ret, rep = cmd(fw, [15, 0, 0x7E, 5] + entry)
assert ret == 0 and rep[:16] == bytes([16, 0, 0x7E, 5] + entry + [0]) and fw.stores == [(0x77000, 196)]
assert fw.r(0x77000, 4) == b"MID2" and fw.r(0x77004 + 12 * 5, 12) == bytes(entry + [0])
assert fw.r(0x77004 + 12 * 4, 4) == bytes([1, 0, 64, 127])
assert cmd(fw, [4, 0, 0x7E, 16])[1][:4] == bytes([4, 0x40, 0x7E, 16])
assert cmd(fw, [12, 0, 0x7E, 5] + entry[:8])[1][:4] == bytes([4, 0x48, 0x7E, 5]) and len(fw.stores) == 1
fw.w(0x20006000, [5]); fw.call(BC, a0=0x10, a1=0x20006000, a2=1)
assert fw.r(EP4_BUF, 4) == bytes([0x0B, 0xB9, 20, 100])
fw.w(0x40008006, [0x02]); fw.w(0x40008007, [0x24]); fw.call(FN["usb_irq"])
fw.call(BC, a0=0x11, a1=0x20006000, a2=1)                           # release: a switch stays on
assert fw.r(EP4_CTRL)[0] & 3 == 2 and cmd(fw, [4, 0, 0x7E, 5])[1][15] == 1
fw.call(BC, a0=0x10, a1=0x20006000, a2=1)
assert fw.r(EP4_BUF, 4) == bytes([0x0B, 0xB9, 20, 0]) and cmd(fw, [4, 0, 0x7E, 5])[1][15] == 0
ok.append("command 0x7E read/write, stored map used, switch mode")

# 7. Heap: first vendor _sbrk now starts above our RAM; startup zeroes it.
fw = Fw(NEW)
assert fw.call(FN["sbrk"], a0=24) == A["heap"] and Fw(ORIG).call(FN["sbrk"], a0=24) == A["ep4_buf"]
assert STATE + 0x110 <= A["heap"]
ok.append("heap moved")

# 8. Startup code up to the end of the RAM clearing: our RAM is zeroed, nothing beyond it is touched.
def t_boot(image):
    fw = Fw(image)
    fw.w(0x20000000, b"\xAA" * 0x7000)
    entry = build.LOAD + 4 + V["highcode_len"]
    fw.mu.emu_start(entry, V["bss_end"][0] + 0x12, count=400000)
    assert fw.mu.reg_read(UC_RISCV_REG_PC) == V["bss_end"][0] + 0x12 and fw.mu.reg_read(REGS["gp"]) == GP
    return fw
o, n = t_boot(ORIG), t_boot(NEW)
assert o.r(0x20000000, A["ep4_buf"] - 0x20000000) == n.r(0x20000000, A["ep4_buf"] - 0x20000000)
assert n.r(A["ep4_buf"], build.RAM_TAKEN) == bytes(build.RAM_TAKEN) and n.r(A["heap"], 16) == b"\xAA" * 16
assert o.r(A["ep4_buf"], 16) == b"\xAA" * 16
ok.append("startup clears our RAM")

# 9. LEDs: the main loop's call after the vendor LED update now runs our code, which draws a key's
#    colour exactly as the vendor's own "commit" routine would, and hands the LED back on request.
L = V["led"]
def frame(fw):
    mu = fw.mu
    for r in REGS.values(): mu.reg_write(r, 0xDEAD0000)
    mu.reg_write(REGS["gp"], GP); mu.reg_write(REGS["sp"], SP)
    saved = {f"s{i}": 0x5A5A0000 + i for i in range(12)}
    for k, v in saved.items(): mu.reg_write(REGS[k], v)
    mu.emu_start(V["frame"][0], V["frame"][0] + 4, count=200000)
    assert mu.reg_read(UC_RISCV_REG_PC) == V["frame"][0] + 4 and mu.reg_read(REGS["sp"]) == SP
    for k, v in saved.items(): assert mu.reg_read(REGS[k]) == v, f"{k} not preserved"
o = Fw(ORIG); before = o.r(0x20000000, 0x8000); frame(o)
assert o.r(0x20000000, 0x7F00) == before[:0x7F00]                  # original: that call does nothing
LED, RGB = 3, [0x12, 0x34, 0x56]
e = L["state"] + 16 * LED
o.w(e + 9, [1]); o.w(e + 0xB, [RGB[0]]); o.w(e + 0xD, [RGB[1]]); o.w(e + 0xF, [RGB[2]])
o.w(L["commit_index"], [LED]); o.w(L["commit_entry"], struct.pack("<I", e))
o.call(L["commit"])
want_planes, want_cache = o.r(L["planes"], 48), o.r(L["cache"] + 4 * LED, 4)
assert any(want_planes) and want_cache[:3] == bytes(RGB)

fw = Fw(NEW); fw.call(FN["usb_init"])
cmd(fw, [15, 0, 0x7E, LED, 1, 0, 60, 127, 3] + RGB + [0xFF, 0xFF, 0xFF])       # switch, own light, off colour = RGB
frame(fw)
assert fw.r(L["planes"], 48) == bytes(48)                                      # lights flag off: untouched
fw.w(L["flag"], struct.pack("<I", 2))
frame(fw)
assert fw.r(L["planes"], 48) == want_planes, "bit-planes differ from the vendor's own drawing"
assert fw.r(L["cache"] + 4 * LED, 3) == want_cache[:3] and fw.r(L["cache"] + 4 * LED + 3)[0] != 0
assert fw.r(L["state"], 16 * LED) == bytes(16 * LED)                           # other LEDs' state untouched
fw.w(L["commit_index"], [LED]); fw.w(L["commit_entry"], struct.pack("<I", e))
fw.call(L["commit"])                                                           # vendor redraws it: same colour
assert fw.r(L["planes"], 48) == want_planes
fw.w(0x20006000, [LED]); fw.call(BC, a0=0x10, a1=0x20006000, a2=1)             # switch on -> white
frame(fw)
masks = struct.unpack("<16H", ORIG[L["masks"] - 0x4000:][:32])
planes = struct.unpack("<24H", fw.r(L["planes"], 48))
assert all(p == masks[LED] for p in planes)
cmd(fw, [15, 0, 0x7E, LED, 1, 0, 60, 127, 0] + [0] * 6)                        # light back to the vendor
frame(fw)
assert fw.r(L["state"] + 16 * LED + 5)[0] != 0, "vendor reinit did not run"
assert fw.r(0xE000E100, 4) == struct.pack("<I", 1 << 22)                       # interrupts restored
snap = fw.r(L["state"], 256); frame(fw); assert fw.r(L["state"], 256) == snap  # and we leave it alone after
ok.append("LEDs: same drawing as the vendor, kept on redraw, handed back")

for line in ok: print(f"ok   {VERSION}: {line}")
