// A fake A2G2 behind navigator.hid, speaking the vendor channel like the MIDI firmware does
// (same rules as firmware/patch/midi.c). `midi: false` behaves like the stock firmware.
export function installFakeKeypad({ midi = true, version = 2307 } = {}) {
  const map = Array.from({ length: 16 }, (_, k) => [1, 0, 60 + k, 127, 0, 0, 0, 0, 0, 0, 0]);
  let active = 0;
  const listeners = [];
  const log = [];
  const send = (bytes) => {
    const data = new Uint8Array(63);
    data.set(bytes);
    for (const fn of listeners) fn({ reportId: 0x21, data: new DataView(data.buffer) });
  };
  const reply = (echo, status, cmd, index, payload) => {
    const len = 4 + payload.length;
    send([echo, 0, 0, len & 0xff, (len >> 8) | (status << 2), cmd, index, ...payload]);
  };
  const device = {
    vendorId: 0x8089, productId: 4, opened: false, productName: "A2G2",
    collections: [{ usagePage: 0xff00, usage: 1 }],
    async open() { this.opened = true; },
    addEventListener(type, fn) { if (type === "inputreport") listeners.push(fn); },
    async sendReport(id, data) {
      const p = new Uint8Array(64);
      p[0] = id; p.set(new Uint8Array(data.buffer ?? data), 1);
      const len = (p[4] | (p[5] << 8)) & 0x3ff;
      let sum = 0;
      for (let i = 0; i < 4 + len + (len & 1); i += 2) if (i !== 2) sum += p[i] | (p[i + 1] << 8);
      if ((sum & 0xffff) !== (p[2] | (p[3] << 8))) return reply(0, 0x3c, 0xff, 0, []);   // checksum error
      const cmd = p[6], index = p[7], payload = [...p.slice(8, 4 + len)];
      log.push({ cmd, index, payload });
      queueMicrotask(() => {
        if (cmd === 0x00) return reply(p[1], 0, cmd, index, [0x27, 0, version & 0xff, version >> 8, 0, 0, 0, 0]);
        if (cmd === 0x7e && midi) {
          if (index >= 16) return reply(p[1], 0x10, cmd, index, []);
          if (payload.length > 0) {
            if (payload.length < 11) return reply(p[1], 0x12, cmd, index, []);
            const e = payload.slice(0, 11);
            e[0] = e[0] > 3 ? 0 : e[0]; e[1] &= 0x0f; e[2] &= 0x7f; e[3] &= 0x7f; e[4] &= 3;
            map[index] = e;
            active &= ~(1 << index);
          }
          return reply(p[1], 0, cmd, index, [...map[index], (active >> index) & 1]);
        }
        return reply(p[1], 0x3f, cmd, 0, []);   // no such command
      });
    },
  };
  Object.defineProperty(navigator, "hid", { configurable: true, value: {
    async getDevices() { return window.__fake.granted ? [device] : []; },
    async requestDevice() { window.__fake.granted = true; return [device]; },
  } });
  window.__fake = {
    granted: false, map, log,
    press(key, down) {
      const bit = 1 << key;
      if (map[key][4] & 1) { if (down) active ^= bit; } else active = down ? active | bit : active & ~bit;
      send([0, 0, 0, 6, 0, 0xff, 0, down ? 0x10 : 0x11, key]);
    },
    setActive(key) { active |= 1 << key; },
    uptime() { send([0, 0, 0, 11, 0, 0xff, 0, 0xc0, 1, 2, 0, 0, 0x04, 6]); },
  };
}
