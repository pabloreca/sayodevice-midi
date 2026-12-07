// The keypad's configuration channel (HID report 0x21) and the 0x7E command added by the
// MIDI firmware. See docs/protocol.md in the repository.
export const REPORT_ID = 0x21;
export const CMD_INFO = 0x00;
export const CMD_MIDI = 0x7e;
export const CMD_BROADCAST = 0xff;
export const KEYS = 16;
const ECHO = 0x80;

// 63 bytes, without the report ID. An empty payload means "read".
export function request(cmd, index, payload = []) {
  const p = new Uint8Array(64);
  const len = 4 + payload.length;
  p[0] = REPORT_ID; p[1] = ECHO;
  p[4] = len & 0xff; p[5] = len >> 8;
  p[6] = cmd; p[7] = index;
  p.set(payload, 8);
  let sum = 0;
  for (let i = 0; i < 4 + len + (len & 1); i += 2) sum += p[i] | (p[i + 1] << 8);
  p[2] = sum & 0xff; p[3] = (sum >> 8) & 0xff;
  return p.slice(1);
}

// data: the 63 bytes of a received 0x21 report.
export function parse(data) {
  if (data.length < 7) return null;
  const staLen = data[3] | (data[4] << 8);
  const len = staLen & 0x3ff;
  if (len < 4 || 3 + len > data.length) return null;
  return { echo: data[0], status: staLen >> 10, cmd: data[5], index: data[6], payload: data.slice(7, 3 + len) };
}

// Physical key presses and releases in a broadcast (cmd 0xFF) payload.
export function keyEvents(payload) {
  const out = [];
  for (let i = 0; i < payload.length;) {
    const type = payload[i];
    if (type === 0) break;
    const n = type < 0x80 ? 1 : type < 0xc0 ? 2 : type < 0xe0 ? 4 : Math.max(1, payload[i + 1] ?? 1);
    if (i + n >= payload.length) break;
    if (type === 0x10) out.push({ key: payload[i + 1], down: true });
    if (type === 0x11) out.push({ key: payload[i + 1], down: false });
    i += 1 + n;
  }
  return out;
}

const NOTES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
export const noteName = (n) => `${NOTES[n % 12]}${Math.floor(n / 12) - 2}`;   // 60 = C3

export class Keypad {
  constructor(device) {
    this.device = device;
    this.pending = null;
    this.onkey = () => {};
    device.addEventListener("inputreport", (e) => {
      if (e.reportId !== REPORT_ID) return;
      const r = parse(new Uint8Array(e.data.buffer, e.data.byteOffset, e.data.byteLength));
      if (!r) return;
      if (r.cmd === CMD_BROADCAST && r.echo === 0) {
        for (const ev of keyEvents(r.payload)) this.onkey(ev);
      } else if (this.pending && r.echo === ECHO && r.cmd === this.pending.cmd) {
        const p = this.pending;
        this.pending = null;
        clearTimeout(p.timer);
        p.resolve(r);
      }
    });
  }

  async ask(cmd, index, payload = []) {
    while (this.pending) await this.pending.promise.catch(() => {});
    const p = { cmd };
    p.promise = new Promise((resolve, reject) => { p.resolve = resolve; p.reject = reject; });
    p.timer = setTimeout(() => { this.pending = null; p.reject(new Error("The keypad is not responding")); }, 1500);
    this.pending = p;
    await this.device.sendReport(REPORT_ID, request(cmd, index, payload));
    return p.promise;
  }

  async version() {
    const r = await this.ask(CMD_INFO, 0);
    return r.payload[2] | (r.payload[3] << 8);
  }

  // null when the firmware has no MIDI command.
  async readKey(key) {
    const r = await this.ask(CMD_MIDI, key);
    if (r.status !== 0 || r.payload.length < 12) return null;
    return decode(r.payload);
  }

  async writeKey(key, m) {
    const r = await this.ask(CMD_MIDI, key, encode(m));
    if (r.status !== 0) throw new Error(`The keypad rejected the change (status ${r.status})`);
    return decode(r.payload);
  }
}

const hex = (b) => "#" + [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
const rgb = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));

export function decode(p) {
  return { type: p[0], channel: p[1] + 1, d1: p[2], d2: p[3], switch: !!(p[4] & 1), light: !!(p[4] & 2),
           off: hex(p.slice(5, 8)), on: hex(p.slice(8, 11)), active: !!p[11] };
}

export function encode(m) {
  return [m.type, m.channel - 1, m.d1, m.d2, (m.switch ? 1 : 0) | (m.light ? 2 : 0), ...rgb(m.off), ...rgb(m.on)];
}
