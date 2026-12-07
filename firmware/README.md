# Firmware patch

The official 2307 firmware for the 4x4M_RGB with a USB-MIDI interface added.

## Build

```sh
python3 -I build.py
```

`build.py` downloads the official image into `.cache/`, decrypts it, checks that it can
reproduce the vendor file bit for bit, compiles `patch/`, places it in the free space after
the vendor code, redirects the hook points, then reseals and encrypts the image. The
addresses for each vendor version are in `VERSIONS`; only 2307 is there.

## Tests

```sh
mkdir -p out
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -DHOST_TEST -o out/host_test test/host_test.c patch/midi.c && out/host_test
uv run --with unicorn python test/emu_test.py
```

- `test/host_test.c` compiles the patch logic for the host: queue, key map, momentary and
  switch modes, LEDs, the 0x7E command and the USB descriptor.
- `test/emu_test.py` runs the vendor code, original and patched, in a RISC-V emulator and
  compares them: startup, USB init, USB interrupt, bus reset, chunked GET_DESCRIPTOR, the
  command dispatcher, that a key produces its MIDI packet, and that the patch draws an LED
  exactly as the vendor routine does.

Neither test can check the hardware: whether endpoint 4 behaves as WCH's headers say, or
which LED lines are physically red, green and blue.

## How it works

The patch code runs in place from flash. It takes 0x150 bytes of RAM by moving the start of
the vendor heap, for the endpoint buffer and its own state.

The key map lives in its own DataFlash page at 0x77000 and is written with the vendor's
"store if different" routine.

The LEDs are a 16x3 matrix refreshed by a timer interrupt from 24 bit-planes. For keys with
their own light the patch writes the bit-planes and also the vendor's per-LED state, so that
the vendor's own redraws repeat the same colour.

Hook points, the image format and the configuration command are described in
[../docs/protocol.md](../docs/protocol.md).
