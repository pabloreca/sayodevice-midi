// Native USB-MIDI for the SayoDevice 4x4M_RGB (A2G2) vendor firmware.
// Everything here is added code living in the free space after the vendor image.
#pragma once
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;

#define KEYS 16
#define QUEUE 16                 // 16 packets = one full 64-byte transfer
#define BASE_CFG_MAX 72          // vendor configuration descriptor is 66 bytes
#define MIDI_DESC_LEN 63
#define MAP_MAGIC0 'M'
#define MAP_MAGIC1 'I'
#define MAP_MAGIC2 'D'
#define MAP_MAGIC3 '2'
#define ENTRY 12                 // bytes per key in the stored map
#define ENTRY_SET 11             // bytes a write carries (the 12th is reserved)
#define MAP_LEN (4 + KEYS * ENTRY)

// What a key does, 12 bytes per key:
//   [0] type  [1] channel 0-15  [2] note / CC / program  [3] velocity / CC value
//   [4] flags [5..7] light when off (R,G,B)  [8..10] light when on (R,G,B)  [11] reserved
enum { T_OFF = 0, T_NOTE = 1, T_CC = 2, T_PROGRAM = 3 };
enum {
    F_SWITCH = 1,                // each press flips the key on/off (otherwise: on while held)
    F_LIGHT = 2,                 // we set the key's LED from its on/off state (otherwise the vendor effect stays)
};

struct state {
    u8 cfg[BASE_CFG_MAX + MIDI_DESC_LEN + 1];   // configuration descriptor served to the host
    u8 q[QUEUE][4];                             // USB-MIDI packets waiting for the endpoint
    u8 count;
    u8 ep_free;
    u16 active;                                 // bit per key: on (held, or switched on)
    u16 lit;                                    // bit per key: we are setting its LED
};

#ifdef HOST_TEST
extern u8 t_ep4_buf[64], t_ep4_tlen, t_ep4_ctrl, t_map[MAP_LEN], t_irq_en, *t_cfg_ptr;
extern u32 t_irq_log;
extern struct state t_state;
int t_flash_store(u32 addr, const u8 *buf, u32 len);
#define EP4_BUF t_ep4_buf
#define UEP4_T_LEN t_ep4_tlen
#define UEP4_CTRL t_ep4_ctrl
#define S (&t_state)
#define MAP ((const u8 *)t_map)
#define VENDOR_CFG_PTR t_cfg_ptr
#define flash_store t_flash_store
#define usb_irq_off() (t_irq_log++, t_irq_en ? (t_irq_en = 0, 1) : 0)
#define usb_irq_on(was) do { if (was) t_irq_en = 1; } while (0)
extern u8 t_led_state[KEYS * 16], t_led_cache[KEYS * 4], t_lights;
extern u16 t_led_planes[24];
extern const u16 t_led_masks[KEYS];
void t_led_reinit(u32 led);
#define LED_STATE t_led_state
#define LED_PLANES t_led_planes
#define LED_CACHE t_led_cache
#define LED_MASKS t_led_masks
#define LIGHTS_ON (t_lights & 2)
#define led_reinit t_led_reinit
#define all_irq_off(save) ((void)(save))
#define all_irq_on(save) ((void)(save))
#else
// Addresses of the vendor firmware being patched come from build.py (-D...).
// RAM: the 0x150 bytes freed by moving the vendor heap start up.
#define EP4_BUF ((u8 *)EP4_BUF_ADDR)                 // EP4 IN buffer = UEP0_DMA + 64 (CH58x rule)
#define S ((struct state *)STATE_ADDR)
#define UEP4_T_LEN (*(volatile u8 *)0x40008030)
#define UEP4_CTRL (*(volatile u8 *)0x40008032)
#define MAP ((const u8 *)0x77000)                    // our own DataFlash page, memory mapped
#define MAP_ADDR 0x77000
#define VENDOR_CFG_PTR (VENDOR_CFG_EXPR)             // vendor configuration descriptor
#define flash_store ((int (*)(u32, const u8 *, u32))FLASH_STORE_ADDR)   // vendor "store if different" routine
#define PFIC_ISR0 (*(volatile u32 *)0xE000E000)      // interrupt enable status
#define PFIC_IENR0 (*(volatile u32 *)0xE000E100)
#define PFIC_IRER0 (*(volatile u32 *)0xE000E180)
#define USB_IRQ (1u << 22)
static inline u32 usb_irq_off(void) {
    u32 was = PFIC_ISR0 & USB_IRQ;
    PFIC_IRER0 = USB_IRQ;
    __asm__ volatile("nop\nnop");
    return was;
}
static inline void usb_irq_on(u32 was) { if (was) PFIC_IENR0 = USB_IRQ; }
// The vendor LED driver (a 16x3 matrix refreshed by a timer interrupt):
#define LED_STATE ((u8 *)LED_STATE_ADDR)             // 16 bytes per LED: [4] effect, [5] pace, [9] on, [0xb][0xd][0xf] R G B shown
#define LED_PLANES ((volatile u16 *)LED_PLANES_ADDR) // 24 bit-planes of pin masks: index 8*channel + (7 - bit)
#define LED_CACHE ((u8 *)LED_CACHE_ADDR)             // per LED: R, G, B, drawn
#define LED_MASKS ((const u16 *)LED_MASKS_ADDR)      // per LED: its pin mask
#define LIGHTS_ON (*(volatile u32 *)LED_FLAG_ADDR & 2)
#define led_reinit ((void (*)(u32))LED_REINIT_ADDR)  // vendor: reload one LED from its light config
#define PFIC_ISR1 (*(volatile u32 *)0xE000E004)
#define PFIC_IENR1 (*(volatile u32 *)0xE000E104)
#define PFIC_IRER1 (*(volatile u32 *)0xE000E184)
static inline void all_irq_off(u32 save[2]) {
    save[0] = PFIC_ISR0; save[1] = PFIC_ISR1;
    PFIC_IRER0 = 0xffffffff; PFIC_IRER1 = 0xffffffff;
    __asm__ volatile("nop\nnop");
}
static inline void all_irq_on(u32 save[2]) { PFIC_IENR0 = save[0]; PFIC_IENR1 = save[1]; }
#endif
#ifndef MAP_ADDR
#define MAP_ADDR 0x77000
#endif

void on_bc(u32 type, const u8 *data, u32 len);
void on_in4(void);
void on_rst(void);
void on_init(void);
void on_frame(void);
u8 *build_cfg(void);
u32 midi_cmd(const u8 *req, u8 *reply, u32 maxlen);
void map_get(u32 key, u8 out[ENTRY]);
void led_color(u32 key, u8 rgb[3], int *ours);
