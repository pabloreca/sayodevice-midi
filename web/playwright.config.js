import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "e2e",
  use: { baseURL: "http://127.0.0.1:8377" },
  webServer: { command: "python3 -m http.server 8377 --bind 127.0.0.1", url: "http://127.0.0.1:8377", reuseExistingServer: true },
});
