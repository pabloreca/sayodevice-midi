# Protocol notes

For the SayoDevice 4x4M_RGB. All multi-byte values are little-endian.

## Configuration channel

HID usage page 0xFF00, report ID 0x21, 64-byte reports including the ID. SayoDevice calls
this API v2.

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | report ID, 0x21 |
| 1 | 1 | echo: returned in the reply; third-party programs use 0x80 or above |
| 2 | 2 | checksum |
| 4 | 2 | bits 0-9: length; bits 10-15: status (0 in requests) |
| 6 | 1 | command |
| 7 | 1 | index |
| 8 | length - 4 | payload |

The length counts from offset 4, so a request with no payload has length 4. An empty
payload means "read".

The checksum is the 16-bit sum of the 16-bit words from offset 0 to offset `4 + length`
(rounded up to an even number), computed with the checksum field set to zero.

### Commands used here

| Command | Meaning |
|---|---|
| 0x00 | device information; payload bytes 2-3 are the firmware version |
| 0x0D | save to flash; payload `96 72` |
| 0x10 | read or write the configuration of the key at `index` |
| 0x7E | MIDI map (added by the patch) |
| 0xFF | broadcast from the keypad, echo 0 |

Status values seen: 0x10 no such index, 0x12 payload too short, 0x3F no such command.

A key configuration (0x10) is a 16-byte header (byte 0: valid, byte 1: key class) followed by
8-byte layers (byte 0: mode, bytes 4-7: values).

### Broadcasts

After it has received any request, the keypad announces events. The payload is a sequence of
`type, data` items, ending at the end of the payload or at type 0. The data length depends on
the type:

| Type | Data bytes |
|---|---|
| 0x01-0x7F | 1 |
| 0x80-0xBF | 2 |
| 0xC0-0xDF | 4 |
| 0xE0-0xFF | given by the first data byte |

Type 0x10 is a physical key pressed and 0x11 released; the data byte is the key number, 0-15.

## Command 0x7E

`index` is the key, 0-15.

With an empty payload it reads. With an 11-byte payload it stores the entry:

| Offset | Field |
|---|---|
| 0 | type: 0 nothing, 1 note, 2 control change, 3 program change |
| 1 | channel, 0-15 |
| 2 | note, controller or program number |
| 3 | velocity or controller value |
| 4 | flags: 1 switch (each press toggles), 2 own light |
| 5-7 | colour when off, R G B |
| 8-10 | colour when on, R G B |

The reply payload is the entry now in effect (11 bytes) followed by one byte: whether the key
is on.

On a write, out-of-range bits are masked and an unknown type becomes 0. If the key is on, it
is first turned off with its old meaning. A note with velocity 0 is sent with velocity 127.

### Stored map

At 0x77000 in DataFlash: the four bytes `MID2`, then 16 entries of 12 bytes (the 11 above and
one reserved). 196 bytes. Without the signature every key is a momentary note 60 + key,
channel 1, velocity 127, with the keypad's own light.

## USB-MIDI

The patch appends an Audio Control interface (2) and a MIDI Streaming interface (3) to the
vendor configuration descriptor, with one bulk IN endpoint, 0x84, of 64 bytes.

## Firmware image

The file is 49152 bytes (0xC000), encrypted as a whole with AES-256-CBC and a zero IV. The
key is in `firmware/build.py`. Decrypted, offset 0 is loaded at flash address 0x4000, behind
the bootloader.

A trailer starts at offset 0xBF80:

| Offset | Field |
|---|---|
| 0xBF80 | u32 load address, 0x4000 |
| 0xBF84 | u32 size of the firmware |
| 0xBFA0 | MD5 of the first `size` bytes |
| 0xBFB0 | u32 CRC32 of the first `size` bytes |

In the official 2307 image (file MD5 `e859929b268f7ec971029b5bcbcfa1c0`) the size is 0xA148.
The patch goes right after it, at flash address 0xE148, and the size, MD5 and CRC32 are
updated.

## Hook points in 2307

Each one replaces a single 4-byte instruction. Addresses are flash addresses.

| Address | Original bytes | Where | Change |
|---|---|---|---|
| 0x75CC | `93860187` | broadcast function | key events become MIDI packets |
| 0xBF7E | `93062002` | USB interrupt, IN token | handle endpoint 4 sent |
| 0xC4E8 | `23870702` | bus reset | endpoint 4 to NAK, queue emptied |
| 0xC57C | `2387e702` | USB init | same, and key state cleared |
| 0xC170 | `b7670700` | GET_DESCRIPTOR(configuration) | serve the extended descriptor |
| 0x8172 | `930740c0` | command dispatcher, unknown command | handle 0x7E |
| 0x942C | `ef30802e` | main loop, after the LED update | draw the keys with their own light |
| 0xC55A | `13070004` | USB init, `UEP4_1_MOD` | enable endpoint 4 IN |
| 0xCC06 | `93872783` | heap start | raised by 0x150 |
| 0x6F00 | `93858553` | startup, end of `.bss` | raised by 0x150, so the new RAM is zeroed |
