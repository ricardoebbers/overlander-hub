// Nearest help (#117): the owner places a contact like a stop (here by typing
// "lat, lon", which moves the map's marker) and marks it open 24 h; on the
// trip in progress, with the phone's position from just now, the contacts
// of a chosen type come nearest first with their straight-line distance, the
// 24 h mark and a tap-to-call link. On desktop and phone. Everything is made
// up (open ocean, fake phone numbers); map tiles get a plain sea-blue tile.
const path = require('path');
const { execFileSync } = require('child_process');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const serverDir = path.join(__dirname, '..', '..');
const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);
const PHONE = { lat: -31.0, lon: -21.0 };

function ingestToken(name, device) {
  const out = execFileSync('mix', ['overlander.ingest_token.create', name, device], { cwd: serverDir, encoding: 'utf8' });
  return out.trim().split('\n').pop().trim();
}

test('the owner finds the nearest help of a chosen type on the road', async ({ page, request }, testInfo) => {
  page.on('dialog', (d) => d.accept());
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ status: 200, contentType: 'image/png', body: SEA_TILE }),
  );
  const project = testInfo.project.name;
  const flip = flipbook(page, testInfo, 'trip-nearest-help');

  // A one-day trip on today's date, with contacts from an export: one placed
  // hospital far away, a placed garage and a vet without a place.
  const trip = {
    schema_version: '0.6.0',
    trip: {
      name: `Viagem com ajuda por perto (${project})`,
      departure_date: new Date().toISOString().slice(0, 10),
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        {
          index: 1,
          legs: [{ name: 'Trecho teste', stops: [{ name: 'Parada Teste', kind: 'rest', location: { lat: -30.5, lon: -20.25 } }] }],
        },
      ],
      contacts: [
        { name: 'Hospital Longe', category: 'hospital', phone: '+00 00 0000-0001', location: { lat: -30.5, lon: -20.25 } },
        { name: 'Oficina Teste', category: 'garage', phone: '+00 00 0000-0002', location: { lat: -31.2, lon: -21.1 } },
        { name: 'Veterinário Teste', category: 'vet', phone: '+00 00 0000-0003', city: 'Cidade Teste' },
      ],
    },
  };
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(trip));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  const tripUrl = page.url();

  // A hospital nearby, placed like a stop and open around the clock.
  await page.click('#show-add-contact');
  const form = page.locator('#add-contact');
  await form.locator('input[name="contact[name]"]').fill('Hospital Perto');
  await form.locator('select[name="contact[category]"]').selectOption('hospital');
  await form.locator('input[name="contact[phone]"]').fill('+00 00 0000-0000');
  await form.locator('input[name="contact[coordinates]"]').fill('-31.1, -21.0');
  await form.locator('input[type="checkbox"][name="contact[open_24h]"]').check();
  await expect(page.locator('#picker-add-contact-map .leaflet-marker-icon')).toBeVisible();
  await page.locator('#picker-add-contact').scrollIntoViewIfNeeded();
  await flip.step('contact-placed-on-the-map');
  await form.getByText('Salvar').click();
  const near = page.locator('#contact-list > li', { hasText: 'Hospital Perto' });
  await expect(near).toContainText('Aberto 24 h');

  // On the road: the phone is here now (newer than any other journey's point).
  await page.click('#start-trip');
  await expect(page.locator('#finish-trip')).toBeVisible();
  const token = ingestToken(`Celular da ajuda ${project}`, `iphone-help-${project}`);
  const response = await request.post('/api/overland', {
    headers: { Authorization: `Bearer ${token}` },
    data: {
      locations: [
        {
          type: 'Feature',
          geometry: { type: 'Point', coordinates: [PHONE.lon, PHONE.lat] },
          properties: { timestamp: new Date().toISOString(), battery_level: 0.8 },
        },
      ],
    },
  });
  expect(response.status()).toBe(200);
  await page.goto(tripUrl);
  await liveReady(page);

  const help = page.locator('#nearest-help');
  const names = page.locator('#contact-list > li .font-medium.flex-1');
  await expect(page.locator('#help-from')).toContainText('posição do celular de 1 min atrás');
  await expect(page.locator('#help-from')).toContainText('30 min');
  await expect(names).toHaveText(['Hospital Perto', 'Oficina Teste', 'Hospital Longe', 'Veterinário Teste']);
  await help.scrollIntoViewIfNeeded();
  await flip.step('every-contact-nearest-first');

  await help.locator('select[name="help[category]"]').selectOption('hospital');
  await expect(names).toHaveText(['Hospital Perto', 'Hospital Longe']);
  await expect(near).toContainText('11 km');
  await expect(near.locator('a[href="tel:+000000000000"]')).toBeVisible();
  await help.scrollIntoViewIfNeeded();
  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll
  await flip.step('nearest-hospital');
  await shot(page, testInfo, 'trip-nearest-help');

  // Leave no trip in progress for the journeys that run later.
  await page.click('#finish-trip');
  await expect(page.locator('#finish-trip')).toHaveCount(0);
});
