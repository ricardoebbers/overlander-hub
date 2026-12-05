// The status band on /health follows the age of the car hub's last heartbeat (red, yellow, green),
// and the owner's expected state greys out the car's sources. Red, yellow and parked are also shot
// by night and as someone with deuteranopia sees them; on the phone every control is finger-sized.
// Heartbeats go through the hub's real WebSocket uplink; the phone gets one fresh point so
// only the hub decides the band. Tokens and the uplink come from support/hub.js.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, statusShots } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized, expectOnFirstScreen } = require('../support/targets');
const { ingestToken, hubUplink } = require('../support/hub');

test('the band turns red, yellow and green with the hub, and the hotel greys the car out @desktop-only', async ({
  page,
  request,
  baseURL,
}, testInfo) => {
  const phoneToken = ingestToken('Celular do painel', 'iphone-health');
  const hub = await hubUplink(baseURL, ingestToken('Hub do painel', 'e2e-hub'), 'e2e-hub');
  const flip = flipbook(page, testInfo, 'health-band');
  const band = page.locator('#health-band');
  const hubTile = page.locator('#tile-hub');

  const phonePoint = await request.post('/api/overland', {
    headers: { Authorization: `Bearer ${phoneToken}` },
    data: {
      locations: [
        {
          type: 'Feature',
          geometry: { type: 'Point', coordinates: [-20.25, -30.5] },
          properties: { timestamp: new Date().toISOString(), battery_level: 0.8, battery_state: 'unplugged' },
        },
      ],
    },
  });
  expect(phonePoint.status()).toBe(200);

  await page.goto('/health');
  await liveReady(page);

  // Silent for 2 h, the hub's limit is 90 s: stopped.
  await hub.heartbeatAgo(2 * 3600);
  await expect(band).toHaveAttribute('data-level', 'red');
  await expect(band).toContainText('Centro do carro');
  await expect(hubTile).toHaveAttribute('data-level', 'red');
  await expect(hubTile).toContainText('Parou de enviar');
  await expect(hubTile).toContainText('Confira a energia do centro');
  // Problem tiles come first, with their status in an icon and a word.
  await expect(page.locator('#health-tiles > li').first()).toHaveAttribute('data-level', 'red');
  await expect(hubTile.locator('.hero-x-circle-mini')).toBeVisible();
  await shot(page, testInfo, 'health-band-red');
  await flip.step('red-hub-stopped');
  await statusShots(page, testInfo, 'health-band-red');

  await hub.heartbeatAgo(3 * 60);
  await expect(band).toHaveAttribute('data-level', 'yellow');
  await expect(hubTile).toContainText('Mais atrasada que o normal');
  await expect(hubTile).toContainText('Atrasada');
  await shot(page, testInfo, 'health-band-yellow');
  await flip.step('yellow-hub-late');
  await statusShots(page, testInfo, 'health-band-yellow');

  await hub.heartbeatAgo(0);
  await expect(band).toHaveAttribute('data-level', 'green');
  await expect(hubTile).toHaveAttribute('data-level', 'green');
  await expect(hubTile).not.toContainText('Confira');
  await shot(page, testInfo, 'health-band-green');
  await flip.step('green-hub-reporting');
  hub.close();

  await page.getByRole('button', { name: 'No hotel' }).click();
  await expect(page.locator('#expected-hotel')).toHaveAttribute('aria-pressed', 'true');
  await expect(hubTile).toHaveAttribute('data-level', 'grey');
  await expect(hubTile).toContainText('Desligado no hotel');
  // Off sources share one row of outlined statuses under the live tiles.
  await expect(page.locator('#health-grey #tile-hub')).toBeVisible();
  await expect(band).toHaveAttribute('data-level', 'green');
  await shot(page, testInfo, 'health-band-hotel');
  await flip.step('hotel-car-sources-off');

  await page.getByRole('button', { name: 'Rodando' }).click();
  await expect(page.locator('#expected-driving')).toHaveAttribute('aria-pressed', 'true');
});

// The red and yellow states need a ticker that failed for a day, so the LiveView tests cover them;
// here the board shows that this server makes no backups, without a red that would cry wolf.
test('the database backup says it is not set up where it does not run', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'health-backup');
  const backup = page.locator('#backup');
  await page.goto('/health');
  await liveReady(page);

  if (process.env.E2E_IMAGE) {
    // The production image runs the ticker without a bucket: its attempt fails and says why.
    await expect(backup).toHaveAttribute('data-level', 'yellow');
    await expect(backup).toContainText('settings missing');
  } else {
    await expect(backup).toHaveAttribute('data-level', 'grey');
    await expect(backup).toContainText('não está configurado neste servidor');
  }
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  await shot(page, testInfo, 'health-backup');
  await flip.step('backup-state');
});

test('the band and the expected state fit the phone @phone-only', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'health-band');
  await page.goto('/health');
  await liveReady(page);
  await expect(page.locator('#health-band')).toHaveAttribute('data-level', /^(green|yellow|red|grey)$/);
  // At a glance (#233): the band and the worst tile, with its next step, are on
  // the first screen without scrolling, above the bar at the bottom.
  await expectOnFirstScreen(page, ['#health-band', '#health-tiles > li:first-child']);
  // Before any full-page shot: Chromium leaves the touch pointer off after taking one.
  await expectFingerSized(page);
  await flip.step('first-screen');

  await page.getByRole('button', { name: 'Estacionado' }).click();
  await expect(page.locator('#expected-parked')).toHaveAttribute('aria-pressed', 'true');
  await expect(page.locator('#tile-obd')).toContainText('Desligado com o carro estacionado');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  await shot(page, testInfo, 'health-band-parked');
  await flip.step('parked-obd-off');
  await statusShots(page, testInfo, 'health-band-parked');

  await page.getByRole('button', { name: 'Rodando' }).click();
  await expect(page.locator('#expected-driving')).toHaveAttribute('aria-pressed', 'true');
});
