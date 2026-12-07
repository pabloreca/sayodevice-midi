// Host build of the patch logic (cc -DHOST_TEST): queueing, mapping, descriptor, command.
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../patch/midi.h"

u8 t_ep4_buf[64], t_ep4_tlen, t_ep4_ctrl, t_map[MAP_LEN], t_irq_en, *t_cfg_ptr;
u32 t_irq_log;
struct state t_state;
u8 t_led_state[KEYS * 16], t_led_cache[KEYS * 4], t_lights = 2;
u16 t_led_planes[24];
const u16 t_led_masks[KEYS] = {0x100, 0x200, 0x20, 0x40, 0x80, 0x400, 0x10, 0x1, 0x800, 0x1000, 0x4, 0x2, 0x2000, 0x4000, 0x8, 0x8000};
static int reinits, last_reinit = -1;
void t_led_reinit(u32 led) { reinits++; last_reinit = (int)led; memset(t_led_state + led * 16, 0x77, 16); }
// The colour a LED shows, read back from the bit-planes the way the hardware scans them.
static u32 shown(int led) {
    u32 rgb = 0;
    for (int ch = 0; ch < 3; ch++)
        for (int b = 0; b < 8; b++)
            if (t_led_planes[8 * ch + (7 - b)] & t_led_masks[led]) rgb |= 1u << (b + 8 * (2 - ch));
    return rgb;
}
static int stores;
int t_flash_store(u32 addr, const u8 *buf, u32 len) {
    assert(addr == 0x77000 && len == MAP_LEN);
    memcpy(t_map, buf, len);
    stores++;
    return 0;
}

static void key(int k, int down) { u8 b = (u8)k; on_bc(down ? 0x10 : 0x11, &b, 1); }
static void host_reads(void) { assert((t_ep4_ctrl & 3) == 0); on_in4(); }
static void expect(int n, const u8 *bytes) {
    assert(t_ep4_tlen == n);
    assert(!memcmp(t_ep4_buf, bytes, (size_t)n));
}

// A stored entry: type, channel, d1, d2, flags, off colour, on colour.
static void set(int k, u8 type, u8 ch, u8 d1, u8 d2, u8 flags, u32 off, u32 on) {
    u8 reply[64] = {0};
    u8 wr[4 + ENTRY_SET] = {4 + ENTRY_SET, 0, 0x7e, (u8)k, type, ch, d1, d2, flags,
                            (u8)(off >> 16), (u8)(off >> 8), (u8)off, (u8)(on >> 16), (u8)(on >> 8), (u8)on};
    assert(midi_cmd(wr, reply, 56) == 0 && reply[0] == 4 + ENTRY && reply[1] == 0);
}
static void idle(void) { assert(t_state.ep_free == 1 && t_state.count == 0); }

int main(void) {
    memset(t_map, 0xff, sizeof t_map);          // erased flash
    memset(&t_state, 0xa5, sizeof t_state);     // garbage RAM
    t_ep4_ctrl = 0x00;
    t_irq_en = 1;
    on_init();
    assert(t_ep4_ctrl == 0x02 && t_state.ep_free == 1 && t_state.count == 0 && t_state.active == 0);

    // Default map: key 3 = note 63, channel 1, held.
    key(3, 1);
    expect(4, (u8[]){0x09, 0x90, 63, 127});
    assert((t_ep4_ctrl & 3) == 0 && t_state.ep_free == 0 && t_irq_en == 1 && t_state.active == 1 << 3);
    // While the host has not read, events queue; then they go out together.
    key(3, 0); key(4, 1);
    assert(t_state.count == 2);
    host_reads();
    assert((t_ep4_ctrl & 0x40) == 0x40);        // toggled to DATA1
    expect(8, (u8[]){0x08, 0x80, 63, 0, 0x09, 0x90, 64, 127});
    host_reads();
    assert((t_ep4_ctrl & 0x43) == 0x02 && t_state.ep_free == 1);   // DATA0 again, NAK, idle
    key(4, 0); host_reads();

    // Ignored: other broadcast types, keys out of range, a repeated press without release.
    u8 b = 99; on_bc(0x10, &b, 1); on_bc(0x14, &b, 1); on_bc(0xc0, &b, 4);
    idle();
    key(7, 1); host_reads(); key(7, 1); idle(); key(7, 0); host_reads();

    // Nobody reading: the backlog is dropped instead of overflowing.
    for (int i = 0; i < 100; i++) key(i % 16, i & 1);
    assert(t_state.count <= QUEUE);
    on_init();
    idle();

    // Command 0x7E: read default, write, read back, persistence format.
    u8 reply[64] = {0};
    u8 rd[8] = {4, 0, 0x7e, 5};
    assert(midi_cmd(rd, reply, 56) == 0);
    assert(!memcmp(reply, (u8[]){16, 0, 0x7e, 5, T_NOTE, 0, 65, 127, 0, 0, 0, 0, 0, 0, 0, 0}, 16) && stores == 0);
    set(5, T_CC, 2, 20, 100, F_SWITCH | F_LIGHT, 0x100000, 0x00ff40);
    assert(stores == 1 && !memcmp(t_map, "MID2", 4));
    assert(!memcmp(t_map + 4 + 5 * ENTRY, (u8[]){T_CC, 2, 20, 100, 3, 0x10, 0, 0, 0, 0xff, 0x40, 0}, ENTRY));
    assert(t_map[4 + 4 * ENTRY + 2] == 64);     // the other keys keep their defaults
    u8 bad[8] = {4, 0, 0x7e, 16};
    midi_cmd(bad, reply, 56);
    assert(reply[0] == 4 && reply[1] == 0x40);  // status 0x10 in the high 6 bits
    u8 shortw[12] = {12, 0, 0x7e, 1, 1, 0, 60, 127, 0, 0, 0, 0};
    midi_cmd(shortw, reply, 56);
    assert(reply[1] == 0x48 && stores == 1);    // status 0x12, nothing stored
    u8 junk[4 + ENTRY_SET] = {4 + ENTRY_SET, 0, 0x7e, 6, 77, 0xff, 0xff, 0xff, 0xff, 1, 2, 3, 4, 5, 6};
    midi_cmd(junk, reply, 56);
    assert(!memcmp(reply + 4, (u8[]){T_OFF, 15, 127, 127, 3, 1, 2, 3, 4, 5, 6, 0}, 12));

    // Switch CC on key 5, channel 3: each press flips it, releases do nothing; the light follows.
    u8 rgb[3]; int ours;
    led_color(5, rgb, &ours); assert(ours && !memcmp(rgb, (u8[]){0x10, 0, 0}, 3));
    key(5, 1); expect(4, (u8[]){0x0b, 0xb2, 20, 100}); host_reads();
    led_color(5, rgb, &ours); assert(ours && !memcmp(rgb, (u8[]){0, 0xff, 0x40}, 3));
    midi_cmd((u8[]){4, 0, 0x7e, 5}, reply, 56); assert(reply[15] == 1);        // reads back as on
    key(5, 0); idle();
    key(5, 1); expect(4, (u8[]){0x0b, 0xb2, 20, 0}); host_reads();
    key(5, 0); idle();
    led_color(5, rgb, &ours); assert(ours && rgb[0] == 0x10);
    led_color(4, rgb, &ours); assert(!ours);                                    // vendor lights untouched

    // Switch note: press = on, next press = off.
    set(0, T_NOTE, 0, 36, 90, F_SWITCH, 0, 0);
    key(0, 1); expect(4, (u8[]){0x09, 0x90, 36, 90}); host_reads();
    key(0, 0); idle();
    key(0, 1); expect(4, (u8[]){0x08, 0x80, 36, 0}); host_reads();
    key(0, 0); idle();
    // Held CC, program change, and a key that only lights.
    set(1, T_CC, 0, 7, 90, 0, 0, 0);
    key(1, 1); expect(4, (u8[]){0x0b, 0xb0, 7, 90}); host_reads();
    key(1, 0); expect(4, (u8[]){0x0b, 0xb0, 7, 0}); host_reads();
    set(2, T_PROGRAM, 9, 42, 0, 0, 0, 0);
    key(2, 1); expect(4, (u8[]){0x0c, 0xc9, 42, 0}); host_reads();
    key(2, 0); idle();
    set(8, T_OFF, 0, 0, 0, F_SWITCH | F_LIGHT, 0x000001, 0x0000ff);
    key(8, 1); idle(); led_color(8, rgb, &ours); assert(ours && rgb[2] == 0xff);
    key(8, 0); key(8, 1); idle(); led_color(8, rgb, &ours); assert(rgb[2] == 1);

    // LEDs. Key 5: switch with own light (off 0x100000, on 0x00ff40); key 8: light only; the rest are the vendor's.
    memset(t_led_planes, 0, sizeof t_led_planes);
    t_led_planes[3] = 0xffff & ~t_led_masks[5];                    // other LEDs' bits must survive
    memset(t_led_state, 0x55, sizeof t_led_state);
    on_frame();
    assert(shown(5) == 0x100000 && shown(8) == 0x000001 && shown(4) == (1u << 20) && reinits == 0);
    assert(t_led_state[5 * 16 + 9] == 1 && t_led_state[5 * 16 + 4] == 0 && t_led_state[5 * 16 + 5] == 0);
    assert(t_led_state[5 * 16 + 0xb] == 0x10 && t_led_state[4 * 16 + 9] == 0x55);   // vendor LED state untouched
    assert(!memcmp(t_led_cache + 5 * 4, (u8[]){0x10, 0, 0, 1}, 4) && (t_state.lit == ((1 << 5) | (1 << 6) | (1 << 8))));
    key(5, 1); host_reads(); key(5, 0);
    on_frame();
    assert(shown(5) == 0x00ff40 && shown(8) == 0x000001 && shown(4) == (1u << 20));
    // The vendor blanks the LED behind our back (cache cleared): the next pass repaints it.
    for (int i = 0; i < 24; i++) t_led_planes[i] &= (u16)~t_led_masks[5];
    memset(t_led_cache + 5 * 4, 0, 4);
    on_frame();
    assert(shown(5) == 0x00ff40);
    // Lights switched off on the keypad: we do nothing.
    t_lights = 0; key(5, 1); host_reads(); key(5, 0); on_frame();
    assert(shown(5) == 0x00ff40);
    t_lights = 2; on_frame();
    assert(shown(5) == 0x100000);
    // Giving the light back to the vendor reloads its effect, once.
    set(5, T_CC, 2, 20, 100, F_SWITCH, 0, 0);
    on_frame(); on_frame();
    assert(reinits == 1 && last_reinit == 5 && t_led_state[5 * 16] == 0x77 && !(t_state.lit & (1 << 5)));

    // Re-mapping a key that is on turns it off with its old meaning first (no stuck notes).
    key(0, 1); host_reads();                                                    // note 36 latched on
    set(0, T_NOTE, 0, 40, 127, 0, 0, 0);
    expect(4, (u8[]){0x08, 0x80, 36, 0}); host_reads();
    assert((t_state.active & 1) == 0);

    // Configuration descriptor: vendor 66 bytes + MIDI, well formed.
    u8 vendor[66] = {9, 2, 66, 0, 2, 1, 0, 0xe0, 0x32};
    for (int i = 9; i < 66; i++) vendor[i] = (u8)i;
    t_cfg_ptr = vendor;
    u8 *c = build_cfg();
    assert(c == t_state.cfg && c[2] == 129 && c[3] == 0 && c[4] == 4 && !memcmp(c + 9, vendor + 9, 57));
    int off = 66, ifaces = 0, eps = 0;
    while (off < 129) {
        assert(c[off] >= 2);
        if (c[off + 1] == 4) { assert(c[off + 2] == 2 + ifaces); ifaces++; }
        if (c[off + 1] == 5) { assert(c[off + 2] == 0x84 && c[off + 3] == 2); eps++; }
        off += c[off];
    }
    assert(off == 129 && ifaces == 2 && eps == 1);
    assert(sizeof t_state.cfg >= 129 && vendor[2] == 66);           // vendor copy untouched
    vendor[2] = 200;
    assert(build_cfg() == vendor);                                  // unknown descriptor: left alone
    assert(sizeof(struct state) + 64 <= 0x150);
    puts("host tests ok");
    return 0;
}
