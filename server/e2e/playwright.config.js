// Browser journeys; their screenshots and flipbooks are for checking a change locally.
// run.sh starts an isolated server and passes its URL and the owner invite.
const { defineConfig, devices } = require('@playwright/test');

const chromiumPath = process.env.PW_CHROMIUM_PATH; // only where browsers are preinstalled elsewhere

module.exports = defineConfig({
  testDir: './tests',
  globalSetup: require.resolve('./support/global-setup.js'),
  fullyParallel: false,
  workers: 1, // one shared database; journeys build on each other's data only through the UI
  retries: 0,
  reporter: [['list'], ['html', { open: 'never' }]],
  use: {
    baseURL: process.env.E2E_BASE_URL || 'http://localhost:4100',
    storageState: '.auth/owner.json',
    locale: 'pt-BR', // the default UI language; other languages get their own journeys
    video: 'on',
    screenshot: 'only-on-failure',
    trace: 'retain-on-failure',
    launchOptions: chromiumPath ? { executablePath: chromiumPath } : {},
  },
  projects: [
    {
      name: 'desktop',
      grepInvert: /@phone-only/,
      use: { browserName: 'chromium', viewport: { width: 1280, height: 860 } },
    },
    // Phone size and touch on Chromium: passkeys rely on Chromium's virtual authenticator.
    { name: 'phone', grepInvert: /@desktop-only/, use: { ...devices['iPhone 13'], browserName: 'chromium' } },
  ],
});
