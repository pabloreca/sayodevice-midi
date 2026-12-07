import { expect, test } from "@playwright/test";
import { installFakeKeypad } from "./fake-keypad.js";

const cap = (page, n) => page.locator(`.cap[data-key="${n}"]`);
const editor = (page) => page.locator("#editor");
const kind = (page, name) => editor(page).getByRole("radio", { name, exact: true });
const fakeMap = (page, n) => page.evaluate((k) => window.__fake.map[k], n);

async function connect(page, options) {
  await page.addInitScript(installFakeKeypad, options);
  await page.goto("/");
  await page.getByRole("button", { name: "Connect keypad" }).click();
}

test("shows what each key sends and edits the selected one", async ({ page }) => {
  await page.addInitScript(installFakeKeypad);
  await page.goto("/");
  await expect(page.locator("#status")).toHaveText("Connect the keypad to see what each key sends.");
  await expect(kind(page, "Note")).toBeDisabled();
  await page.getByRole("button", { name: "Connect keypad" }).click();
  await expect(page.locator("#status")).toHaveText("Connected, MIDI firmware 2307. Press a key on the keypad to edit it.");
  await expect(page.getByRole("button", { name: "Connect keypad" })).toBeHidden();

  // Unwritten map: notes 60..75 on channel 1.
  await expect(cap(page, 0).locator(".what")).toHaveText("C3");
  await expect(cap(page, 0).locator(".channel")).toHaveText("channel 1");
  await expect(cap(page, 15).locator(".what")).toHaveText("D#4");
  await expect(page.locator("#title")).toHaveText("Key 1");
  await expect(kind(page, "Note")).toBeChecked();
  await expect(editor(page).getByRole("radio", { name: "Momentary" })).toBeChecked();
  await expect(editor(page).getByRole("radio", { name: "Keypad effect" })).toBeChecked();
  await expect(page.locator("#colors")).toBeVisible();
  await expect(page.locator("#f-d1 small")).toHaveText("C3");

  await editor(page).locator("[name=d1]").fill("36");
  await editor(page).locator("[name=d1]").blur();
  await expect(page.locator("#saved")).toHaveText("Saved to the keypad");
  await expect(cap(page, 0).locator(".what")).toHaveText("C1");
  expect(await fakeMap(page, 0)).toEqual([1, 0, 36, 127, 0, 0, 0, 0, 0, 0, 0]);
});

test("a key can send a CC, momentary or latching", async ({ page }) => {
  await connect(page);
  await cap(page, 5).click();
  await expect(page.locator("#title")).toHaveText("Key 6");
  await expect(cap(page, 5)).toHaveAttribute("aria-pressed", "true");
  await expect(cap(page, 0)).toHaveAttribute("aria-pressed", "false");

  await kind(page, "CC").check();
  await expect(page.locator("#hint")).toHaveText("Sends the value when pressed and 0 when released.");
  await expect(page.locator("#f-d1 span")).toHaveText("CC number");
  await expect.poll(() => fakeMap(page, 5)).toEqual([2, 0, 65, 127, 0, 0, 0, 0, 0, 0, 0]);
  await expect(cap(page, 5).locator(".what")).toHaveText("CC 65");
  await expect(cap(page, 5)).toHaveAttribute("data-kind", "cc");

  await editor(page).locator("[name=d1]").fill("20");
  await editor(page).locator("[name=d1]").blur();
  await editor(page).locator("[name=d2]").fill("100");
  await editor(page).locator("[name=d2]").blur();
  await editor(page).locator("[name=channel]").selectOption("3");
  await editor(page).getByRole("radio", { name: "Toggle" }).check();
  await expect(page.locator("#hint")).toHaveText("One press sends the value, the next sends 0.");
  await expect.poll(() => fakeMap(page, 5)).toEqual([2, 2, 20, 100, 1, 0, 0, 0, 0, 0, 0]);
  await expect(cap(page, 5).locator(".what")).toHaveText("CC 20");
  await expect(cap(page, 5).locator(".channel")).toHaveText("channel 3");

  // The neighbour is untouched, and key 6 keeps what was saved.
  await cap(page, 6).click();
  await expect(kind(page, "Note")).toBeChecked();
  await expect(editor(page).getByRole("radio", { name: "Momentary" })).toBeChecked();
  await expect(page.locator("#saved")).toHaveText("");
  await cap(page, 5).click();
  await expect(editor(page).getByRole("radio", { name: "Toggle" })).toBeChecked();
  await expect(editor(page).locator("[name=d2]")).toHaveValue("100");

  await cap(page, 0).click();
  await editor(page).getByRole("radio", { name: "Toggle" }).check();
  await expect(page.locator("#hint")).toHaveText("One press turns the note on, the next turns it off.");
  await expect.poll(() => fakeMap(page, 0)).toEqual([1, 0, 60, 127, 1, 0, 0, 0, 0, 0, 0]);
});

test("the key light follows its state with the chosen colours", async ({ page }) => {
  await connect(page);
  await cap(page, 4).click();
  await editor(page).getByRole("radio", { name: "Toggle" }).check();
  await editor(page).getByRole("radio", { name: "Follows state" }).check();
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
  await editor(page).getByRole("radio", { name: "Momentary" }).check();
  await expect.poll(async () => (await fakeMap(page, 4))[4]).toBe(2);
  await page.evaluate(() => window.__fake.press(4, true));
  await expect(cap(page, 4)).toHaveAttribute("data-state", "on");
  await page.evaluate(() => window.__fake.press(4, false));
  await expect(cap(page, 4)).toHaveAttribute("data-state", "off");

  await editor(page).getByRole("radio", { name: "Keypad effect" }).check();
  await expect(page.locator("#colors")).toBeVisible();
  await expect.poll(led).toBe("");

  // Picking a colour is enough to turn the key's own light back on.
  await editor(page).locator("[name=on]").fill("#0040ff");
  await expect(editor(page).getByRole("radio", { name: "Follows state" })).toBeChecked();
  await expect.poll(async () => (await fakeMap(page, 4)).slice(4)).toEqual([2, 0x20, 0, 0, 0, 0x40, 0xff]);
});

test("program change, nothing, and out-of-range values", async ({ page }) => {
  await connect(page);
  await cap(page, 1).click();
  await kind(page, "Program").check();
  await expect(page.locator("#f-d2")).toBeHidden();
  await expect(cap(page, 1).locator(".what")).toHaveText("PC 61");
  await expect(page.locator("#behaviour")).toBeHidden();
  await expect.poll(async () => (await fakeMap(page, 1))[0]).toBe(3);

  await cap(page, 2).click();
  await kind(page, "Nothing").check();
  await expect(page.locator("#f-channel")).toBeHidden();
  await expect(page.locator("#f-d1")).toBeHidden();
  await expect(cap(page, 2).locator(".what")).toHaveText("—");
  await expect.poll(async () => (await fakeMap(page, 2))[0]).toBe(0);
  // Back to note must not leave velocity 0.
  await kind(page, "Note").check();
  await expect.poll(async () => (await fakeMap(page, 2)).slice(0, 4)).toEqual([1, 0, 62, 127]);

  await cap(page, 3).click();
  await editor(page).locator("[name=d1]").fill("500");
  await editor(page).locator("[name=d1]").blur();
  await expect(editor(page).locator("[name=d1]")).toHaveValue("127");
  await expect.poll(async () => (await fakeMap(page, 3))[2]).toBe(127);
});

test("pressing a physical key highlights and selects it", async ({ page }) => {
  await connect(page);
  await expect(page.locator("#status")).toContainText("Connected");
  const padBefore = await page.locator("#pad").boundingBox();
  const below = await cap(page, 14).boundingBox();
  await page.evaluate(() => { window.__fake.uptime(); window.__fake.press(10, true); });
  await expect(cap(page, 10)).toHaveClass(/down/);
  // A pressed key must not change the layout around it.
  expect(await page.locator("#pad").boundingBox()).toEqual(padBefore);
  expect(await cap(page, 14).boundingBox()).toEqual(below);
  await expect(page.locator(".cap.down")).toHaveCount(1);
  await expect(page.locator("#title")).toHaveText("Key 11");
  await expect(editor(page).locator("[name=d1]")).toHaveValue("70");
  await page.evaluate(() => window.__fake.press(10, false));
  await expect(page.locator(".cap.down")).toHaveCount(0);
  await expect(page.locator("#title")).toHaveText("Key 11");
});

test("says what is missing with the stock firmware", async ({ page }) => {
  await connect(page, { midi: false, version: 2250 });
  await expect(page.locator("#status")).toHaveText("This keypad runs stock firmware 2250, without MIDI. Flash the MIDI firmware first, then connect again.");
  await expect(kind(page, "CC")).toBeDisabled();
});

test("stays dark when the system is in light mode", async ({ page }) => {
  await page.emulateMedia({ colorScheme: "light" });
  await connect(page);
  expect(await page.evaluate(() => getComputedStyle(document.body).backgroundColor)).toBe("rgb(27, 31, 39)");
});
