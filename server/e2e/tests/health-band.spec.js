// The status band on /health follows the age of the phone's last point (grey, red, yellow, green),
// and the owner's expected state greys out the car's sources.
// Sends with run.sh's phone token, so it must run before ingest-tokens.spec.js revokes it
// (files run in name order on one worker).
const fs = require('fs');
const path = require('path');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const [point] = JSON.parse(
  fs.readFileSync(path.join(__dirname, '..', '..', '..', 'contracts', 'examples', 'overland', 'batch.json'), 'utf8'),
).locations;

// One phone point taken `secondsAgo` before now.
const sendPointAgo = async (request, secondsAgo) => {
  const timestamp = new Date(Date.now() - secondsAgo * 1000).toISOString();
  const res = await request.post('/api/overland', {
    headers: { Authorization: `Bearer ${process.env.E2E_INGEST_TOKEN}` },
    data: { locations: [{ ...point, properties: { ...point.properties, timestamp } }] },
  });
  expect(res.status()).toBe(200);
};

test('the band turns red, yellow and green with the phone, and the hotel greys the car out @desktop-only', async ({
  page,
  request,
}, testInfo) => {
  const flip = flipbook(page, testInfo, 'health-band');
  const band = page.locator('#health-band');
  const phone = page.locator('#tile-iphone');

  await page.goto('/health');
  await liveReady(page);
  await expect(band).toHaveAttribute('data-level', 'grey');
  await expect(band).toContainText('Nenhuma fonte está enviando');
  await flip.step('grey-nothing-sent-yet');

  // Silent for 2 h, the phone's limit is 5 min: stopped.
  await sendPointAgo(request, 2 * 3600);
  await expect(band).toHaveAttribute('data-level', 'red');
  await expect(band).toContainText('Celular');
  await expect(phone).toHaveAttribute('data-level', 'red');
  await expect(phone).toContainText('Parou de enviar');
  await expect(phone).toContainText('Abra o Overland no celular');
  await shot(page, testInfo, 'health-band-red');
  await flip.step('red-phone-stopped');

  await sendPointAgo(request, 10 * 60);
  await expect(band).toHaveAttribute('data-level', 'yellow');
  await expect(phone).toContainText('Mais atrasada que o normal');
  await shot(page, testInfo, 'health-band-yellow');
  await flip.step('yellow-phone-late');

  await sendPointAgo(request, 1);
  await expect(band).toHaveAttribute('data-level', 'green');
  await expect(phone).toHaveAttribute('data-level', 'green');
  await expect(phone).not.toContainText('Abra o Overland');
  await shot(page, testInfo, 'health-band-green');
  await flip.step('green-phone-reporting');

  await page.getByRole('button', { name: 'No hotel' }).click();
  await expect(page.locator('#expected-hotel')).toHaveAttribute('aria-pressed', 'true');
  await expect(page.locator('#tile-obd')).toContainText('Desligado no hotel');
  await expect(page.locator('#tile-hub')).toHaveAttribute('data-level', 'grey');
  await expect(band).toHaveAttribute('data-level', 'green');
  await shot(page, testInfo, 'health-band-hotel');
  await flip.step('hotel-car-sources-off');

  await page.getByRole('button', { name: 'Rodando' }).click();
  await expect(page.locator('#expected-driving')).toHaveAttribute('aria-pressed', 'true');
});

test('the band and the expected state fit the phone @phone-only', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'health-band');
  await page.goto('/health');
  await liveReady(page);
  await expect(page.locator('#health-band')).toHaveAttribute('data-level', /^(green|yellow|red|grey)$/);
  await flip.step('band');

  await page.getByRole('button', { name: 'Estacionado' }).click();
  await expect(page.locator('#expected-parked')).toHaveAttribute('aria-pressed', 'true');
  await expect(page.locator('#tile-obd')).toContainText('Desligado com o carro estacionado');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  await shot(page, testInfo, 'health-band-parked');
  await flip.step('parked-obd-off');

  await page.getByRole('button', { name: 'Rodando' }).click();
  await expect(page.locator('#expected-driving')).toHaveAttribute('aria-pressed', 'true');
});
