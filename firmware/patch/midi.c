#include "midi.h"

// Audio Control + MIDI Streaming interfaces (USB MIDI 1.0), one bulk IN endpoint 0x84.
static const u8 midi_desc[MIDI_DESC_LEN] = {
    9, 0x04, 2, 0, 0, 0x01, 0x01, 0, 0,              // interface 2: Audio / Control
    9, 0x24, 0x01, 0x00, 0x01, 9, 0, 1, 3,           // AC header: 1 streaming interface, number 3
    9, 0x04, 3, 0, 1, 0x01, 0x03, 0, 0,              // interface 3: Audio / MIDI Streaming, 1 endpoint
    7, 0x24, 0x01, 0x00, 0x01, 7 + 6 + 9, 0,         // MS header
    6, 0x24, 0x02, 0x02, 1, 0,                       // MIDI IN jack, external, id 1
    9, 0x24, 0x03, 0x01, 2, 1, 1, 1, 0,              // MIDI OUT jack, embedded, id 2, fed by jack 1
    9, 0x05, 0x84, 0x02, 64, 0, 0, 0, 0,             // endpoint 4 IN, bulk, 64 bytes
    5, 0x25, 0x01, 1, 2,                             // MS endpoint: 1 embedded jack, id 2
};

static void copy(u8 *dst, const u8 *src, u32 n) {
    for (u32 i = 0; i < n; i++) ((volatile u8 *)dst)[i] = src[i];
}

static int map_valid(void) {
    return MAP[0] == MAP_MAGIC0 && MAP[1] == MAP_MAGIC1 && MAP[2] == MAP_MAGIC2 && MAP[3] == MAP_MAGIC3;
}

// What a key does; until a map is stored: notes 60..75, channel 1, velocity 127, held, vendor lights.
void map_get(u32 key, u8 out[ENTRY]) {
    if (map_valid()) {
        copy(out, MAP + 4 + key * ENTRY, ENTRY);
    } else {
        for (u32 i = 0; i < ENTRY; i++) out[i] = 0;
        out[0] = T_NOTE; out[2] = (u8)(60 + key); out[3] = 127;
    }
}

// Called with the USB interrupt masked, or from it.
static void pump(void) {
    struct state *s = S;
    if (!s->ep_free || !s->count) return;
    u32 n = (u32)s->count * 4;
    copy(EP4_BUF, &s->q[0][0], n);
    s->count = 0;
    s->ep_free = 0;
    UEP4_T_LEN = (u8)n;
    UEP4_CTRL = UEP4_CTRL & 0xfc;                    // T_RES = ACK: send on the next IN
}

static void send(u8 cin, u8 status, u8 d1, u8 d2) {
    struct state *s = S;
    u32 was = usb_irq_off();
    if (s->count >= QUEUE) s->count = 0;             // nobody is reading: drop the stale backlog
    u8 *p = s->q[s->count++];
    p[0] = cin; p[1] = status; p[2] = d1; p[3] = d2;
    pump();
    usb_irq_on(was);
}

static void emit(const u8 *m, int on) {
    u8 ch = m[1] & 0x0f, d1 = m[2] & 0x7f, d2 = m[3] & 0x7f;
    switch (m[0]) {
    case T_NOTE:
        if (on) send(0x09, 0x90 | ch, d1, d2 ? d2 : 127);
        else send(0x08, 0x80 | ch, d1, 0);
        break;
    case T_CC:
        send(0x0b, 0xb0 | ch, d1, on ? d2 : 0);
        break;
    case T_PROGRAM:
        if (on) send(0x0c, 0xc0 | ch, d1, 0);
        break;
    default:
        break;
    }
}

// Hook on the vendor "broadcast" function: type 0x10 = physical key down, 0x11 = up, data[0] = key.
void on_bc(u32 type, const u8 *data, u32 len) {
    if ((type != 0x10 && type != 0x11) || len < 1) return;
    u32 key = data[0];
    if (key >= KEYS) return;
    int down = type == 0x10;
    u8 m[ENTRY];
    map_get(key, m);
    struct state *s = S;
    u16 bit = (u16)(1u << key);
    int was = (s->active & bit) != 0, now;
    if (m[4] & F_SWITCH) {
        if (!down) return;                           // a switch only reacts to presses
        now = !was;
    } else {
        now = down;
    }
    if (now == was) return;
    s->active = now ? (s->active | bit) : (s->active & (u16)~bit);
    emit(m, now);
}

// The colour our map wants for a key's LED right now; *ours = 0 leaves the vendor effect alone.
void led_color(u32 key, u8 rgb[3], int *ours) {
    u8 m[ENTRY];
    map_get(key, m);
    *ours = (m[4] & F_LIGHT) != 0;
    const u8 *c = (S->active >> key) & 1 ? m + 8 : m + 5;
    rgb[0] = c[0]; rgb[1] = c[1]; rgb[2] = c[2];
}

// Main loop, every millisecond, right after the vendor has updated its LEDs: keys whose light
// is ours show their on/off colour; a key we stop lighting goes back to its vendor effect.
void on_frame(void) {
    struct state *s = S;
    if (!LIGHTS_ON) return;                          // lights switched off on the keypad
    for (u32 key = 0; key < KEYS; key++) {
        u16 bit = (u16)(1u << key);
        u8 rgb[3];
        int ours;
        led_color(key, rgb, &ours);
        if (!ours) {
            if (s->lit & bit) {
                s->lit &= (u16)~bit;
                u32 save[2];
                all_irq_off(save);                   // the vendor routine uses globals its interrupts also use
                led_reinit(key);
                all_irq_on(save);
            }
            continue;
        }
        s->lit |= bit;
        // Tell the vendor's own bookkeeping, so whenever it redraws this LED it draws our colour.
        u8 *e = LED_STATE + key * 16;
        e[4] = 0; e[5] = 0; e[9] = 1;
        e[0xb] = rgb[0]; e[0xd] = rgb[1]; e[0xf] = rgb[2];
        u8 *c = LED_CACHE + key * 4;
        if (c[3] && c[0] == rgb[0] && c[1] == rgb[1] && c[2] == rgb[2]) continue;   // already showing it
        u16 mask = LED_MASKS[key];
        for (u32 ch = 0; ch < 3; ch++) {
            for (u32 b = 0; b < 8; b++) {
                volatile u16 *plane = &LED_PLANES[8 * ch + (7 - b)];
                if ((rgb[ch] >> b) & 1) *plane = *plane | mask;
                else *plane = *plane & (u16)~mask;
            }
        }
        c[0] = rgb[0]; c[1] = rgb[1]; c[2] = rgb[2]; c[3] = 1;
    }
}

// USB interrupt: the host took the EP4 packet.
void on_in4(void) {
    UEP4_CTRL = UEP4_CTRL ^ 0x40;                    // flip DATA0/DATA1, as the vendor code does by hand
    UEP4_CTRL = (UEP4_CTRL & 0xfc) | 0x02;           // T_RES = NAK
    S->ep_free = 1;
    pump();
}

void on_rst(void) {
    UEP4_CTRL = 0x02;                                // NAK, DATA0
    S->count = 0;
    S->ep_free = 1;
}

// Hook at the end of the vendor USB init.
void on_init(void) {
    S->active = 0;
    S->lit = 0;
    on_rst();
}

// GET_DESCRIPTOR(configuration): the vendor descriptor plus the MIDI interfaces.
u8 *build_cfg(void) {
    u8 *src = VENDOR_CFG_PTR;
    u32 n = src[2];
    if (src[3] != 0 || n < 9 || n > BASE_CFG_MAX) return src;   // not what we know: leave it alone
    u8 *dst = S->cfg;
    copy(dst, src, n);
    copy(dst + n, midi_desc, MIDI_DESC_LEN);
    dst[2] = (u8)(n + MIDI_DESC_LEN);                // wTotalLength (stays below 256)
    dst[3] = 0;
    dst[4] = 4;                                      // bNumInterfaces
    return dst;
}

// Vendor channel command 0x7E, index = key: empty payload reads the key's entry, an 11-byte
// payload stores it. The reply is the entry now in effect (11 bytes) + 1 byte: is the key on.
u32 midi_cmd(const u8 *req, u8 *reply, u32 maxlen) {
    (void)maxlen;
    u32 len = (req[0] | (u32)req[1] << 8) & 0x3ff;
    u32 key = req[3];
    reply[2] = req[2];
    reply[3] = (u8)key;
    if (key >= KEYS) { reply[0] = 4; reply[1] = 0x10 << 2; return 0; }        // status 0x10: no such index
    if (len > 4) {
        if (len < 4 + ENTRY_SET) { reply[0] = 4; reply[1] = 0x12 << 2; return 0; }   // status 0x12: too short
        u8 page[MAP_LEN];
        page[0] = MAP_MAGIC0; page[1] = MAP_MAGIC1; page[2] = MAP_MAGIC2; page[3] = MAP_MAGIC3;
        for (u32 k = 0; k < KEYS; k++) map_get(k, page + 4 + k * ENTRY);
        u8 *e = page + 4 + key * ENTRY;
        u16 bit = (u16)(1u << key);
        if (S->active & bit) {                       // a key that is on goes off with its old meaning
            S->active &= (u16)~bit;
            emit(e, 0);
        }
        copy(e, req + 4, ENTRY_SET);
        e[1] &= 0x0f; e[2] &= 0x7f; e[3] &= 0x7f; e[4] &= F_SWITCH | F_LIGHT; e[11] = 0;
        if (e[0] > T_PROGRAM) e[0] = T_OFF;
        flash_store(MAP_ADDR, page, MAP_LEN);
    }
    map_get(key, reply + 4);
    reply[4 + ENTRY_SET] = (S->active >> key) & 1;
    reply[0] = 4 + ENTRY; reply[1] = 0;
    return 0;
}

#ifndef HOST_TEST
// The compiler may turn loops into these.
void *memcpy(void *d, const void *s, unsigned int n) { copy(d, s, n); return d; }
void *memset(void *d, int c, unsigned int n) { for (u32 i = 0; i < n; i++) ((volatile u8 *)d)[i] = (u8)c; return d; }
#endif
