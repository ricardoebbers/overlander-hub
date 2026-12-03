// Connection and flashes (#158). Losing the connection shows one line under
// the header that says so and that it is retrying, kept in view while the page
// scrolls, and gone on reconnect; a good connection shows nothing. A flash sits
// at the bottom of a phone, above the owner's navigation bar, and at the top
// right under the header on a laptop: it covers neither the navigation nor the
// page title, and closes with a finger.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, useLook } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

test('a lost connection is one line under the header', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const flip = flipbook(page, testInfo, 'connection');
  const bar = page.locator('#client-error');

  await page.goto('/health');
  await liveReady(page);
  await expect(bar).toBeHidden();
  await expect(page.locator('#server-error')).toBeHidden();
  await flip.step('online');

  // Chromium's offline mode fails new connections but leaves an open WebSocket
  // alone, so the socket is dropped as a lost network would drop it.
  await page.context().setOffline(true);
  await page.evaluate(() => window.liveSocket.getSocket().conn.close());
  await expect(bar).toBeVisible();
  await expect(bar).toHaveText(/Sem conexão com a internet\s+Tentando reconectar/);
  // Nothing else appears over the page.
  await expect(page.locator('#flash-group [role=alert]')).toHaveCount(0);

  // Right under the header, one line.
  const header = await page.locator('header').boundingBox();
  const box = await bar.boundingBox();
  expect(Math.round(box.y)).toBe(Math.round(header.y + header.height));
  expect(box.height).toBeLessThan(44);

  for (const look of phone ? ['day', 'night'] : ['day']) {
    await useLook(page, look);
    await shot(page, testInfo, `connection-offline-${look}`);
    await flip.step(`offline-${look}`);
  }
  await useLook(page, 'day');

  // Still in view at the end of the page, at the top of the window.
  const scrolled = await page.evaluate(() => {
    window.scrollTo(0, document.body.scrollHeight);
    return window.scrollY;
  });
  const end = await bar.boundingBox();
  expect(Math.round(end.y)).toBe(Math.max(0, Math.round(header.y + header.height - scrolled)));
  await flip.step('offline-scrolled');
  await page.evaluate(() => window.scrollTo(0, 0));

  await page.context().setOffline(false);
  await expect(bar).toBeHidden({ timeout: 30_000 });
  await liveReady(page);
  await shot(page, testInfo, 'connection-back-online');
  await flip.step('back-online');
});

test('a flash keeps clear of the navigation and the page title', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const flip = flipbook(page, testInfo, 'flash');
  const flash = page.locator('#flash-info');

  await page.goto('/account');
  await liveReady(page);
  const nameField = page.locator('#name-form input[name="account[name]"]');
  await nameField.fill(await nameField.inputValue());
  await page.locator('#name-form button').click();
  await expect(flash).toContainText('Nome atualizado.');
  // Shown once its entrance is over.
  await page.evaluate(() => Promise.all(document.getAnimations().map((a) => a.finished.catch(() => {}))));

  const box = await flash.boundingBox();
  // The title's words, not its full-width block.
  const title = await page.locator('main h1').first().evaluate((h) => {
    const range = document.createRange();
    range.selectNodeContents(h);
    const { x, y, width, height } = range.getBoundingClientRect();
    return { x, y, width, height };
  });
  const header = await page.locator('header').boundingBox();
  expect(overlaps(box, title)).toBe(false);
  expect(overlaps(box, header)).toBe(false);
  if (phone) {
    // At the bottom, above the bar.
    const nav = await page.locator('nav ul').boundingBox();
    expect(box.y + box.height).toBeLessThanOrEqual(nav.y);
    // Measured before any full-page shot (Chromium leaves the touch pointer off after one).
    await expectFingerSized(page);
  } else {
    // Top right, under the header.
    const width = await page.evaluate(() => window.innerWidth);
    expect(box.y).toBeLessThan(header.y + header.height + 40);
    expect(box.x + box.width).toBeGreaterThan(width - 40);
  }
  await shot(page, testInfo, 'flash-saved');
  await flip.step('saved');

  await flash.getByRole('button', { name: 'fechar' }).click();
  await expect(flash).toBeHidden();
  await flip.step('closed');
});

function overlaps(a, b) {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}
