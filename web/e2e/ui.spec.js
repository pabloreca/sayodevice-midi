import { expect, test } from "@playwright/test";
import { installFakeKeypad } from "./fake-keypad.js";

const cap = (page, n) => page.locator(`.cap[data-key="${n}"]`);
const editor = (page) => page.locator("#editor");
const kind = (page, name) => editor(page).getByRole("radio", { name, exact: true });
const fakeMap = (page, n) => page.evaluate((k) => window.__fake.map[k], n);

async function connect(page, options) {
  await page.addInitScript(installFakeKeypad, options);
  await page.goto("/");
  await page.getByRole("button", { name: "Conectar teclado" }).click();
}

test("shows what each key sends and edits the selected one", async ({ page }) => {
  await page.addInitScript(installFakeKeypad);
  await page.goto("/");
  await expect(page.locator("#status")).toHaveText("Conecta el teclado para ver qué manda cada tecla.");
  await expect(kind(page, "Nota")).toBeDisabled();
  await page.getByRole("button", { name: "Conectar teclado" }).click();
  await expect(page.locator("#status")).toHaveText("Conectado, firmware 2307 MIDI. Pulsa una tecla del teclado para editarla.");
  await expect(page.getByRole("button", { name: "Conectar teclado" })).toBeHidden();

  // Unwritten map: notes 60..75 on channel 1.
  await expect(cap(page, 0).locator(".what")).toHaveText("C3");
  await expect(cap(page, 0).locator(".channel")).toHaveText("canal 1");
  await expect(cap(page, 15).locator(".what")).toHaveText("D#4");
  await expect(page.locator("#title")).toHaveText("Tecla 1");
  await expect(kind(page, "Nota")).toBeChecked();
  await expect(editor(page).getByRole("radio", { name: "Pulsador" })).toBeChecked();
  await expect(editor(page).getByRole("radio", { name: "La del teclado" })).toBeChecked();
  await expect(page.locator("#colors")).toBeVisible();
  await expect(page.locator("#f-d1 small")).toHaveText("C3");

  await editor(page).locator("[name=d1]").fill("36");
  await editor(page).locator("[name=d1]").blur();
  await expect(page.locator("#saved")).toHaveText("Guardado en el teclado");
  await expect(cap(page, 0).locator(".what")).toHaveText("C1");
  expect(await fakeMap(page, 0)).toEqual([1, 0, 36, 127, 0, 0, 0, 0, 0, 0, 0]);
});

test("a key can send a CC, momentary or latching", async ({ page }) => {
  await connect(page);
  await cap(page, 5).click();
  await expect(page.locator("#title")).toHaveText("Tecla 6");
  await expect(cap(page, 5)).toHaveAttribute("aria-pressed", "true");
  await expect(cap(page, 0)).toHaveAttribute("aria-pressed", "false");

  await kind(page, "CC").check();
  await expect(page.locator("#hint")).toHaveText("Manda el valor al pulsar y 0 al soltar.");
  await expect(page.locator("#f-d1 span")).toHaveText("Número de CC");
  await expect.poll(() => fakeMap(page, 5)).toEqual([2, 0, 65, 127, 0, 0, 0, 0, 0, 0, 0]);
  await expect(cap(page, 5).locator(".what")).toHaveText("CC 65");
  await expect(cap(page, 5)).toHaveAttribute("data-kind", "cc");

  await editor(page).locator("[name=d1]").fill("20");
  await editor(page).locator("[name=d1]").blur();
  await editor(page).locator("[name=d2]").fill("100");
  await editor(page).locator("[name=d2]").blur();
  await editor(page).locator("[name=channel]").selectOption("3");
  await editor(page).getByRole("radio", { name: "Interruptor" }).check();
  await expect(page.locator("#hint")).toHaveText("Una pulsación manda el valor y la siguiente manda 0.");
  await expect.poll(() => fakeMap(page, 5)).toEqual([2, 2, 20, 100, 1, 0, 0, 0, 0, 0, 0]);
  await expect(cap(page, 5).locator(".what")).toHaveText("CC 20");
  await expect(cap(page, 5).locator(".channel")).toHaveText("canal 3");

  // The neighbour is untouched, and key 6 keeps what was saved.
  await cap(page, 6).click();
  await expect(kind(page, "Nota")).toBeChecked();
  await expect(editor(page).getByRole("radio", { name: "Pulsador" })).toBeChecked();
  await expect(page.locator("#saved")).toHaveText("");
  await cap(page, 5).click();
  await expect(editor(page).getByRole("radio", { name: "Interruptor" })).toBeChecked();
  await expect(editor(page).locator("[name=d2]")).toHaveValue("100");

  await cap(page, 0).click();
  await editor(page).getByRole("radio", { name: "Interruptor" }).check();
  await expect(page.locator("#hint")).toHaveText("Una pulsación enciende la nota y la siguiente la apaga.");
  await expect.poll(() => fakeMap(page, 0)).toEqual([1, 0, 60, 127, 1, 0, 0, 0, 0, 0, 0]);
});

test("the key light follows its state with the chosen colours", async ({ page }) => {
  await connect(page);
  await cap(page, 4).click();
  await editor(page).getByRole("radio", { name: "Interruptor" }).check();
  await editor(page).getByRole("radio", { name: "Según el estado" }).check();
  await expect(page.locator("#colors")).toBeVisible();
  // First time: dim when off, white when on.
  await expect.poll(() => fakeMap(page, 4)).toEqual([1, 0, 64, 127, 3, 0x10, 0x10, 0x10, 0xff, 0xff, 0xff]);
  await editor(page).locator("[name=on]").fill("#00ff40");
  await editor(page).locator("[name=off]").fill("#200000");
  await expect.poll(() => fakeMap(page, 4)).toEqual([1, 0, 64, 127, 3, 0x20, 0, 0, 0, 0xff, 0x40]);

  const led = () => cap(page, 4).evaluate((el) => el.style.getPropertyValue("--led"));
  expect(await led()).toBe("#200000");
  await expect(cap(page, 4)).toHaveAttribute("data-state", "off");
  // Latching: stays on after release, off on the next press.
  await page.evaluate(() => { window.__fake.press(4, true); window.__fake.press(4, false); });
  await expect(cap(page, 4)).toHaveAttribute("data-state", "on");
  expect(await led()).toBe("#00ff40");
  await page.evaluate(() => { window.__fake.press(4, true); window.__fake.press(4, false); });
  await expect(cap(page, 4)).toHaveAttribute("data-state", "off");
  expect(await led()).toBe("#200000");

  // Momentary: on only while held.
  await editor(page).getByRole("radio", { name: "Pulsador" }).check();
  await expect.poll(async () => (await fakeMap(page, 4))[4]).toBe(2);
  await page.evaluate(() => window.__fake.press(4, true));
  await expect(cap(page, 4)).toHaveAttribute("data-state", "on");
  await page.evaluate(() => window.__fake.press(4, false));
  await expect(cap(page, 4)).toHaveAttribute("data-state", "off");

  await editor(page).getByRole("radio", { name: "La del teclado" }).check();
  await expect(page.locator("#colors")).toBeVisible();
  await expect.poll(led).toBe("");

  // Picking a colour is enough to turn the key's own light back on.
  await editor(page).locator("[name=on]").fill("#0040ff");
  await expect(editor(page).getByRole("radio", { name: "Según el estado" })).toBeChecked();
  await expect.poll(async () => (await fakeMap(page, 4)).slice(4)).toEqual([2, 0x20, 0, 0, 0, 0x40, 0xff]);
});

test("program change, nothing, and out-of-range values", async ({ page }) => {
  await connect(page);
  await cap(page, 1).click();
  await kind(page, "Programa").check();
  await expect(page.locator("#f-d2")).toBeHidden();
  await expect(cap(page, 1).locator(".what")).toHaveText("PC 61");
  await expect(page.locator("#behaviour")).toBeHidden();
  await expect.poll(async () => (await fakeMap(page, 1))[0]).toBe(3);

  await cap(page, 2).click();
  await kind(page, "Nada").check();
  await expect(page.locator("#f-channel")).toBeHidden();
  await expect(page.locator("#f-d1")).toBeHidden();
  await expect(cap(page, 2).locator(".what")).toHaveText("—");
  await expect.poll(async () => (await fakeMap(page, 2))[0]).toBe(0);
  // Back to note must not leave velocity 0.
  await kind(page, "Nota").check();
  await expect.poll(async () => (await fakeMap(page, 2)).slice(0, 4)).toEqual([1, 0, 62, 127]);

  await cap(page, 3).click();
  await editor(page).locator("[name=d1]").fill("500");
  await editor(page).locator("[name=d1]").blur();
  await expect(editor(page).locator("[name=d1]")).toHaveValue("127");
  await expect.poll(async () => (await fakeMap(page, 3))[2]).toBe(127);
});

test("pressing a physical key highlights and selects it", async ({ page }) => {
  await connect(page);
  await expect(page.locator("#status")).toContainText("Conectado");
  await page.evaluate(() => { window.__fake.uptime(); window.__fake.press(10, true); });
  await expect(cap(page, 10)).toHaveClass(/down/);
  await expect(page.locator(".cap.down")).toHaveCount(1);
  await expect(page.locator("#title")).toHaveText("Tecla 11");
  await expect(editor(page).locator("[name=d1]")).toHaveValue("70");
  await page.evaluate(() => window.__fake.press(10, false));
  await expect(page.locator(".cap.down")).toHaveCount(0);
  await expect(page.locator("#title")).toHaveText("Tecla 11");
});

test("says what is missing with the stock firmware", async ({ page }) => {
  await connect(page, { midi: false, version: 2250 });
  await expect(page.locator("#status")).toHaveText("Este teclado lleva el firmware 2250 de fábrica, sin MIDI. Graba primero el firmware MIDI y vuelve a conectar.");
  await expect(kind(page, "CC")).toBeDisabled();
});

test("stays dark when the system is in light mode", async ({ page }) => {
  await page.emulateMedia({ colorScheme: "light" });
  await connect(page);
  expect(await page.evaluate(() => getComputedStyle(document.body).backgroundColor)).toBe("rgb(27, 31, 39)");
});
