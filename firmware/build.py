#!/usr/bin/env python3
"""Builds the A2G2 firmware with native USB-MIDI: vendor image + patch -> flashable .bin.

Usage: python3 -I build.py     (vendor 2307 -> out/app_4x4M_RGB_2307_midi.bin)

The vendor image is downloaded from sayodevice.com into .cache/ on first use.
Needs clang, ld.lld, the llvm binutils and openssl.
"""
import hashlib, pathlib, shutil, struct, subprocess, sys, urllib.request, zlib

HERE = pathlib.Path(__file__).resolve().parent
CACHE = HERE / ".cache"
# AES-256-CBC, zero IV. Key for the CH57x/CH58x SayoDevice bootloaders, published by k-o-n-t-o-r
# in a comment on khang06's gist: https://gist.github.com/khang06/6186543b560548370ce7cc08cad7f710
KEY = "eca14af2774adfdd06fe8bda8a8358421e2a2ce5df0c2629b45facb8c8911d54"
LOAD = 0x4000            # flash address of image offset 0
TRAILER = 0xBF80         # u32 load, u32 size, ..., md5 @ +0x20, crc32 @ +0x30
RAM_TAKEN = 0x150        # RAM we take between the vendor .bss and its heap

# Everything that depends on the vendor build. Sites are (flash address, original bytes).
VERSIONS = {
    2307: dict(   # beta channel, 2025-12-25
        url="https://sayodevice.com/firmware/beta/4/firmware/app_4x4M_RGB.bin",
        md5_enc="e859929b268f7ec971029b5bcbcfa1c0", size=0xA148, gp=0x20003708,
        highcode_len=0x2E90, data=(0xA07C, 0x20002E90, 0xCC),
        bc=(0x75CC, "93860187"), bc_replay="addi a3, gp, -0x790",
        usb_in=(0xBF7E, "93062002"), irq_ack=0xBEFE,
        rst=(0xC4E8, "23870702"), init=(0xC57C, "2387e702"),
        cfg=(0xC170, "b7670700"), cfg_expr="((u8 *)0x76000)",
        cmd=(0x8172, "930740c0"), cmd_done=0x8258,
        ep4_mod=(0xC55A, "13070004"), heap=(0xCC06, "93872783", 0x20005434), bss_end=(0x6F00, "93858553"),
        flash_store=0xBD30, ep0_buf=0x200053F4,
        # LEDs: main loop calls an empty function right after the vendor LED update; we take that call.
        frame=(0x942C, "ef30802e"),
        led=dict(state=0x20003094, planes=0x20003194, cache=0x200031C4, masks=0xD1BC, flag=0x20002FF4,
                 reinit=0x20000D66, commit=0x20000638, commit_index=0x20002F6C, commit_entry=0x20002F70),
        fn=dict(usb_init=0xC526, usb_irq=0xBEAE, command=0x8142, sbrk=0xCBF2),
        ram=dict(bc_buf=0x20003204, bc_count=0x20002F78, ep2_free=0x20002F0D),
    ),
}
DEFAULT = 2307


def tool(name: str) -> str:
    # Homebrew keeps llvm and lld off PATH.
    for prefix in ("/opt/homebrew/opt", "/usr/local/opt"):
        for formula in ("llvm", "lld"):
            path = pathlib.Path(prefix, formula, "bin", name)
            if path.exists():
                return str(path)
    return shutil.which(name) or sys.exit(f"{name} not found: install llvm and lld")


def vendor_image(version: int) -> bytes:
    """The official encrypted image, from the cache or from sayodevice.com."""
    v = VERSIONS[version]
    cached = CACHE / f"app_4x4M_RGB_{version}.enc.bin"
    if cached.exists() and hashlib.md5(cached.read_bytes()).hexdigest() == v["md5_enc"]:
        return cached.read_bytes()
    print("downloading", v["url"])
    request = urllib.request.Request(v["url"], headers={"User-Agent": "sayodevice-midi-build"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            data = response.read()
    except OSError as error:
        sys.exit(f"cannot download the vendor firmware from {v['url']}: {error}")
    md5 = hashlib.md5(data).hexdigest()
    if md5 != v["md5_enc"]:
        sys.exit(f"the file at {v['url']} is not firmware {version}: MD5 {md5}, expected {v['md5_enc']}.\n"
                 "SayoDevice has probably published another version. The patch only fits that exact image.")
    CACHE.mkdir(exist_ok=True)
    cached.write_bytes(data)
    return data


def addrs(v: dict) -> dict:
    ep4 = v["ep0_buf"] + 64
    assert ep4 == v["heap"][2], "EP4 buffer must be the RAM right after the vendor .bss"
    return dict(ep4_buf=ep4, state=ep4 + 64, heap=ep4 + RAM_TAKEN, patch=LOAD + v["size"])


def addi_imm(word_hex: str, delta: int) -> bytes:
    """An addi instruction with its 12-bit immediate raised by delta."""
    w = struct.unpack("<I", bytes.fromhex(word_hex))[0]
    imm = w >> 20
    imm -= (imm & 0x800) << 1
    imm += delta
    assert -0x800 <= imm <= 0x7FF and w & 0x707F == 0x13
    return struct.pack("<I", (w & 0xFFFFF) | (imm & 0xFFF) << 20)


def aes(data: bytes, decrypt: bool) -> bytes:
    cmd = ["openssl", "enc", "-d" if decrypt else "-e", "-aes-256-cbc", "-nopad", "-K", KEY, "-iv", "0" * 32]
    return subprocess.run(cmd, input=data, capture_output=True, check=True).stdout


def jal(frm: int, to: int, rd: int = 0) -> bytes:
    off = to - frm
    assert off % 2 == 0 and -(1 << 20) <= off < (1 << 20), hex(off)
    imm = off & 0x1FFFFF
    word = ((imm >> 20) & 1) << 31 | ((imm >> 1) & 0x3FF) << 21 | ((imm >> 11) & 1) << 20 | ((imm >> 12) & 0xFF) << 12 | rd << 7 | 0x6F
    return struct.pack("<I", word)


def seal(image: bytearray, size: int) -> None:
    struct.pack_into("<II", image, TRAILER, LOAD, size)
    image[TRAILER + 0x20:TRAILER + 0x30] = hashlib.md5(image[:size]).digest()
    struct.pack_into("<I", image, TRAILER + 0x30, zlib.crc32(image[:size]))


def build_patch(out: pathlib.Path, v: dict) -> tuple[bytes, dict[str, int]]:
    A = addrs(v)
    flags = ["--target=riscv32-unknown-elf", "-march=rv32imac", "-mabi=ilp32", "-Os", "-ffreestanding", "-fno-pic",
             "-mno-relax", "-msmall-data-limit=0", "-fno-jump-tables", "-Wall", "-Wextra", "-Werror",
             f"-DEP4_BUF_ADDR={A['ep4_buf']:#x}", f"-DSTATE_ADDR={A['state']:#x}", f"-DFLASH_STORE_ADDR={v['flash_store']:#x}",
             f"-DVENDOR_CFG_EXPR={v['cfg_expr']}", f"-DBC_REPLAY={v['bc_replay']}",
             f"-DLED_STATE_ADDR={v['led']['state']:#x}", f"-DLED_PLANES_ADDR={v['led']['planes']:#x}",
             f"-DLED_CACHE_ADDR={v['led']['cache']:#x}", f"-DLED_MASKS_ADDR={v['led']['masks']:#x}",
             f"-DLED_FLAG_ADDR={v['led']['flag']:#x}", f"-DLED_REINIT_ADDR={v['led']['reinit']:#x}"]
    objs = []
    for src in ["patch/hooks.S", "patch/midi.c"]:
        obj = out / (pathlib.Path(src).stem + ".o")
        subprocess.run([tool("clang"), *flags, "-c", HERE / src, "-o", obj], check=True)
        objs.append(obj)
    resume = dict(v_bc_resume=v["bc"][0] + 4, v_in_resume=v["usb_in"][0] + 4, v_irq_ack=v["irq_ack"],
                  v_rst_resume=v["rst"][0] + 4, v_init_resume=v["init"][0] + 4, v_cfg_resume=v["cfg"][0] + 4,
                  v_cmd_nosuch=v["cmd"][0] + 4, v_cmd_done=v["cmd_done"], PATCH_FLASH=A["patch"])
    elf = out / "patch.elf"
    subprocess.run([tool("ld.lld"), "-T", HERE / "patch/link.ld", "--no-relax", "-e", "hook_bc",
                    *[f"--defsym={k}={x:#x}" for k, x in resume.items()], "-o", elf, *objs], check=True)
    binf = out / "patch.bin"
    subprocess.run([tool("llvm-objcopy"), "-O", "binary", "-j", ".text", elf, binf], check=True)
    sizes = subprocess.run([tool("llvm-size"), "-A", elf], capture_output=True, text=True, check=True).stdout
    for line in sizes.splitlines():
        parts = line.split()
        if parts and parts[0] in (".data", ".bss") and int(parts[1]) != 0:
            sys.exit(f"patch must not have {parts[0]} (found {parts[1]} bytes): it has no startup code")
    syms = {}
    for line in subprocess.run([tool("llvm-nm"), elf], capture_output=True, text=True, check=True).stdout.splitlines():
        addr, _, name = line.split()
        syms[name] = int(addr, 16)
    return binf.read_bytes(), syms


def build(version: int = DEFAULT) -> pathlib.Path:
    v = VERSIONS[version]
    A = addrs(v)
    out = HERE / "out"
    out.mkdir(exist_ok=True)
    enc = vendor_image(version)
    image = bytearray(aes(enc, decrypt=True))
    load, size = struct.unpack_from("<II", image, TRAILER)
    assert (load, size) == (LOAD, v["size"])
    assert hashlib.md5(image[:size]).digest() == bytes(image[TRAILER + 0x20:TRAILER + 0x30])
    assert zlib.crc32(image[:size]) == struct.unpack_from("<I", image, TRAILER + 0x30)[0]
    # Our sealing and encryption reproduce the vendor file bit for bit.
    check = bytearray(image)
    seal(check, size)
    assert check == image and aes(bytes(check), decrypt=False) == enc, "cannot reproduce the vendor image"
    assert not any(image[size:TRAILER]), "free area is not empty"
    (out / f"vendor_{version}.dec.bin").write_bytes(image)

    patch, syms = build_patch(out, v)
    assert syms["hook_bc"] == A["patch"]
    new_size = size + len(patch)
    new_size += -new_size % 4
    assert new_size <= TRAILER, "patch too big"
    image[size:size + len(patch)] = patch

    def site(entry, new: bytes) -> None:
        flash, old = entry[0], entry[1]
        o = flash - LOAD
        assert image[o:o + 4] == bytes.fromhex(old), f"unexpected bytes at {flash:#x}: {image[o:o+4].hex()}"
        image[o:o + 4] = new

    for name, hook in [("bc", "hook_bc"), ("usb_in", "hook_in"), ("rst", "hook_rst"), ("init", "hook_init"),
                       ("cfg", "hook_cfg"), ("cmd", "hook_cmd")]:
        site(v[name], jal(v[name][0], syms[hook]))
    site(v["frame"], jal(v["frame"][0], syms["on_frame"], rd=1))  # main loop: the call went to an empty function
    site(v["ep4_mod"], bytes.fromhex("13074004"))                 # UEP4_1_MOD = 0x44: enable EP4 IN
    site(v["heap"], addi_imm(v["heap"][1], RAM_TAKEN))            # vendor heap starts after our RAM
    site(v["bss_end"], addi_imm(v["bss_end"][1], RAM_TAKEN))      # startup also zeroes our RAM

    seal(image, new_size)
    dec = out / f"app_4x4M_RGB_{version}_midi.dec.bin"
    final = out / f"app_4x4M_RGB_{version}_midi.bin"
    dec.write_bytes(image)
    final.write_bytes(aes(bytes(image), decrypt=False))
    assert aes(final.read_bytes(), decrypt=True) == image
    print(f"{version}: patch {len(patch)} bytes at flash {A['patch']:#x}; image size {size:#x} -> {new_size:#x} (limit {TRAILER:#x})")
    print("   md5", hashlib.md5(image[:new_size]).hexdigest(), "->", final)
    return final


def main() -> None:
    for version in ([int(a) for a in sys.argv[1:]] or [DEFAULT]):
        build(version)


if __name__ == "__main__":
    main()
