// Restarting a stuck part of the car hub from /health (#82, ADR 0023). The e2e server has no
// hub, so a fake one plays it: support/hub.js opens the hub's real WebSocket uplink, sends
// readings with it and answers the server's `restart` pushes with `restart_reply`, as the hub
// does (hub/test/hub/restart_test.exs covers the real hub's side). The sources used here (motion
// sensor, cabin camera, outside cameras) are not on the dashboard's cards, so leaving them late
// does not change the reader journeys' band.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, statusShots } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');
const { ingestToken, hubUplink } = require('../support/hub');

const DEVICE = 'e2e-hub-restart';

// Mid-screen, so a flipbook frame shows it clear of the phone's bottom bar.
const center = (locator) => locator.evaluate((el) => el.scrollIntoView({ block: 'center' }));

test('a restart comes back, a name the hub does not run is refused, a gone hub is not asked @desktop-only', async ({
  page,
  baseURL,
}, testInfo) => {
  const flip = flipbook(page, testInfo, 'hub-restart');

  // A hub that sent the outside cameras' last reading two hours ago and is gone since.
  const gone = await hubUplink(baseURL, ingestToken('Hub que saiu', 'e2e-hub-gone'), 'e2e-hub-gone');
  await gone.send('dashcam', 'dashcam.status', { recording: true }, 2 * 3600);
  gone.close();

  // A connected hub whose motion sensor and cabin camera stopped sending. It runs a motion
  // sensor reader but no cabin camera one, as a hub without that driver would.
  const hub = await hubUplink(baseURL, ingestToken('Hub do reinício', DEVICE), DEVICE);
  hub.answerRestarts(({ target }) => (target === 'imu' ? 'ok' : 'unknown_source'));
  await hub.send('imu', 'imu.summary', { az: 1.0 }, 5 * 60);
  await hub.send('im4c', 'im4c.status', { recording: true }, 10 * 60);

  await page.goto('/health');
  await liveReady(page);

  const imu = page.locator('#tile-imu');
  await expect(imu).toHaveAttribute('data-level', 'red');
  await expect(imu.locator('#restart-imu')).toHaveText('Reiniciar no centro do carro');
  // A source that does not come through the hub has no button.
  await expect(page.locator('#restart-iphone')).toHaveCount(0);
  await center(imu);
  await flip.step('red-source-with-restart');

  await imu.locator('#restart-imu').click();
  await expect.poll(() => hub.restarts.map((r) => r.target)).toEqual(['imu']);
  const status = page.locator('#restart-status-imu');
  await expect(status).toHaveAttribute('data-outcome', 'restarted');
  await expect(status).toContainText('Reiniciado; aguardando leituras novas');
  await shot(page, testInfo, 'hub-restart-asked');
  await flip.step('restarted-waiting-for-readings');

  // A double click within the minute is one request.
  await imu.locator('#restart-imu').click();
  await expect(page.locator('#flash-error')).toContainText('há menos de um minuto');
  expect(hub.restarts).toHaveLength(1);
  await page.locator('#flash-error').click();
  await expect(page.locator('#flash-error')).toHaveCount(0);

  // The restarted reader sends again: the tile turns green and says it came back.
  await hub.send('imu', 'imu.summary', { az: 1.0 });
  await expect(imu).toHaveAttribute('data-level', 'green');
  await expect(status).toHaveAttribute('data-outcome', 'back');
  await expect(status).toContainText('Voltou depois do reinício');
  await expect(page.locator('#restart-imu')).toHaveCount(0);
  await shot(page, testInfo, 'hub-restart-back');
  await flip.step('came-back');
  await statusShots(page, testInfo, 'hub-restart-back');

  const cabin = page.locator('#tile-im4c');
  await cabin.locator('#restart-im4c').click();
  await expect(page.locator('#restart-status-im4c')).toHaveAttribute('data-outcome', 'unknown_source');
  await expect(page.locator('#restart-status-im4c')).toContainText('nada foi reiniciado');
  await center(cabin);
  await flip.step('unknown-source-refused');

  // Every request, who asked and the outcome, last on the page and closed until opened (#233).
  const log = page.locator('#restart-requests');
  await expect(log).toBeHidden();
  await page.locator('#health-admin summary').click();
  await expect(log.locator('li')).toHaveCount(2);
  await expect(log.locator('li').first()).toContainText('Câmera da cabine');
  await expect(log.locator('li').nth(1)).toContainText('Voltou depois do reinício');
  await center(log);
  await shot(page, testInfo, 'hub-restart-log');
  await flip.step('request-log');

  // The outside cameras' hub is not connected: nothing is sent and the page says so.
  await page.locator('#restart-dashcam').click();
  await expect(page.locator('#flash-error')).toContainText('não está conectado');
  await expect(page.locator('#restart-status-dashcam')).toHaveCount(0);
  await expect(log.locator('li')).toHaveCount(2);
  await center(page.locator('#tile-dashcam'));
  await flip.step('hub-not-connected');
  hub.close();
});

test('the restart button and its outcome fit the phone @phone-only', async ({ page, baseURL }, testInfo) => {
  const flip = flipbook(page, testInfo, 'hub-restart');
  const hub = await hubUplink(baseURL, ingestToken('Hub do reinício no celular', DEVICE), DEVICE);
  hub.answerRestarts(() => 'ok');
  await hub.send('dashcam', 'dashcam.status', { recording: true }, 2 * 3600);

  await page.goto('/health');
  await liveReady(page);
  const tile = page.locator('#tile-dashcam');
  await expect(tile).toHaveAttribute('data-level', 'red');
  await center(tile.locator('#restart-dashcam'));
  // Before any full-page shot: Chromium leaves the touch pointer off after taking one.
  await expectFingerSized(page, '#tile-dashcam');
  await flip.step('red-source-with-restart');

  await tile.locator('#restart-dashcam').tap();
  await expect.poll(() => hub.restarts.map((r) => r.target)).toEqual(['dashcam']);
  await expect(page.locator('#restart-status-dashcam')).toHaveAttribute('data-outcome', 'restarted');
  await flip.step('restarted-waiting-for-readings');

  await hub.send('dashcam', 'dashcam.status', { recording: true });
  await expect(page.locator('#restart-status-dashcam')).toHaveAttribute('data-outcome', 'back');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  await center(page.locator('#restart-status-dashcam'));
  await flip.step('came-back');
  await shot(page, testInfo, 'hub-restart-back');
  hub.close();
});
