import { defineConfig } from '@playwright/test';

// Chromium executable resolution, in order:
//  1. PLAYWRIGHT_LAUNCH_OPTIONS_EXECUTABLE_PATH — set by shell.nix
//     to the exact Nix-built Chromium, so NixOS never depends on
//     Playwright's downloaded binaries or their revision numbers.
//  2. PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH — the pre-existing
//     override used by the real-Brain specs' own test.use() blocks.
//  3. Playwright's managed browser (CI installs it).
const executablePath =
    process.env.PLAYWRIGHT_LAUNCH_OPTIONS_EXECUTABLE_PATH ||
    process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH ||
    undefined;

export default defineConfig({
    webServer: {
        command: 'npm run build && npm run preview',
        port: 4173
    },

    use: {
        launchOptions: executablePath ? { executablePath } : {}
    },

    testDir: 'tests',
    testMatch: /(.+\.)?(test|spec)\.[jt]s/
});
