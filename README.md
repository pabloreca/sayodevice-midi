# sayodevice-midi

Native USB-MIDI for the SayoDevice A2G2 macro keypad: a binary patch for the official
firmware, and a web page to choose what each key sends.

## Read this before flashing

- This is an unofficial project, not affiliated with or supported by SayoDevice.
- It has been tried on one keypad only: a 4x4M_RGB running firmware 2307.
- If a modified firmware fails to bring up USB, this model has no documented recovery
  mode. You would have to open it and use WCH's ISP through the chip's BOOT pin, and
  nobody has checked that the board exposes it.

You flash it at your own risk.

## What it does

With the patched firmware the keypad shows up as a MIDI input next to its usual
keyboard interfaces, with no software on the computer. For each of the 16 keys you can set:

- a note, a control change, a program change, or nothing, with its channel and values;
- momentary (on while held) or switch (each press toggles);
- the LED left to the keypad's own effect, or one colour for off and another for on.

The settings are stored in the keypad. Until you change them the keys send notes 60 to 75
on channel 1.

## Supported hardware and firmware

| | |
|---|---|
| Keypad | SayoDevice A2G2 (model `4x4M_RGB`, model code 39, USB `8089:0004`, WCH CH58x) |
| Base firmware | official 2307, nightly/beta channel, shown as 1.4.3 |

Nothing else is supported. The patch depends on exact addresses in that one image.

## Build

No vendor firmware is distributed here. The build downloads the official image from
sayodevice.com, checks its MD5 and patches it. If SayoDevice publishes a new file at that
address, the build stops with an error. The resulting image contains vendor code, so do not
redistribute it.

You need Python 3, `openssl`, and clang, lld and the LLVM binutils
(`brew install llvm lld` on macOS).

```sh
python3 -I firmware/build.py
```

The image to flash is `firmware/out/app_4x4M_RGB_2307_midi.bin`.

## Flash

In Chrome, on [sayodevice.com](https://sayodevice.com):

1. Open Settings and turn on Dev Mode.
2. Click the upload icon on the device card, then Request Device.
3. Opening that screen puts the keypad into bootloader mode by itself.
4. Click Upload firmware and select the built file.
5. Choose the `[Local]` entry in the drop-down and click Upgrade Firmware.

## Configure

Open <https://pabloreca.github.io/sayodevice-midi/> in Chrome or Edge and click
"Conectar teclado". The interface is in Spanish. Pressing a key on the keypad selects it,
and every change is written to the keypad immediately.

To run the page locally:

```sh
cd web && python3 -m http.server 8377 --bind 127.0.0.1
```

## Go back to the official firmware

Use the same upgrade screen and pick an official version from the drop-down instead of the
`[Local]` entry. This needs the patched firmware's USB to be working.

## Status and limitations

Checked on hardware (2026-12-07): the patched firmware flashes, the keypad enumerates with a
MIDI interface, notes arrive on macOS, and the web page reads the key map.

Not yet confirmed on hardware:

- the colour order of the LEDs;
- switch mode;
- that settings written from the page persist;
- control change and program change messages;
- Windows and Linux;
- going back to the official firmware from the patched one.

Limitations:

- Keys still type whatever they are assigned as a keyboard, in addition to sending MIDI.
  On macOS, F14 and F15 change the screen brightness. `sayodevice-midi keys --silence`
  (below) empties the main layer.
- MIDI goes out only. The keypad does not receive MIDI.
- On macOS, Brave needs the Input Monitoring permission to use WebHID.

## Diagnostic tool

A small macOS command line program:

```sh
swift build -c release
.build/release/sayodevice-midi keys              # what each key is set to type
.build/release/sayodevice-midi keys --silence    # writes: empties the main layer of every key
.build/release/sayodevice-midi monitor           # name of each key as you press it
.build/release/sayodevice-midi listen --port A2G2
```

`keys --silence` keeps no copy of what it erases. Save the output of `keys` first.

## Development

- [firmware/README.md](firmware/README.md): how the patch works and how to test it.
- [docs/protocol.md](docs/protocol.md): configuration protocol, image format, hook points.

```sh
cd web && pnpm install && pnpm exec playwright install chromium && pnpm test
swift test    # needs Xcode
```

CI runs the firmware tests and the web tests. The Swift tests are not run in CI.

## Credits

- [sayo_rs](https://github.com/svr2kos2/sayo_rs) and
  [sayo_api_rs](https://github.com/svr2kos2/sayo_api_rs) by svr2kos2: the configuration
  protocol.
- [khang06's SayoDevice notes](https://gist.github.com/khang06/6186543b560548370ce7cc08cad7f710):
  the firmware image format. The CH57x/CH58x key was posted there by k-o-n-t-o-r.
- WCH's CH58x headers: USB and interrupt controller registers.

## License

MIT, for the code in this repository. The SayoDevice firmware belongs to its authors.
