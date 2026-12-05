// Each night's stays and the help around it (#204), on desktop and phone, on
// a trip built by hand: a day ending at a stop, two travellers (a person and
// a pet). The night offers a Booking.com and an Airbnb search with its town,
// dates and travellers (checked, never opened), and a lookup on OpenStreetMap
// through a fake Overpass API on OVERPASS_URL (run.sh sets it), which is down
// for the first request, so the page says so; the owner looks up again, ticks
// a stay and a vet, adds them, and they show as a candidate and on the trip
// map's layers; a lookup run again marks them as already on the trip. Map
// tiles are a plain sea-blue tile. Everything is made up (open ocean).
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);

// South of the night's place by these degrees of latitude (0.01° is about
// 1.1 km). Each project ends its night at its own place, so the server's
// Overpass cache never answers for the other.
const PLACES = [
  { type: 'node', id: 1, south: 0.001, tags: { tourism: 'guest_house', name: 'Pousada Teste Noite', pets: 'yes' } },
  { type: 'way', id: 2, south: 0.01, tags: { tourism: 'hotel', name: 'Hotel Teste Noite' } },
  { type: 'node', id: 3, south: 0.002, tags: { shop: 'supermarket', name: 'Mercado Teste Noite' } },
  { type: 'node', id: 4, south: 0.02, tags: { amenity: 'veterinary', name: 'Vet Teste Noite', phone: '+00 1234', opening_hours: '24/7' } },
  { type: 'way', id: 5, south: 0.03, tags: { amenity: 'hospital', name: 'Hospital Teste Noite' } },
  { type: 'node', id: 6, south: 0.005, tags: { amenity: 'charging_station', operator: 'Rede Teste' } },
];

// As Overpass sends them: a node with its point, a way with its centre.
function elements(query) {
  const [, lat, lon] = query.match(/around:\d+,([-0-9.]+),([-0-9.]+)\)/).map(Number);
  return PLACES.map(({ type, id, south, tags }) => {
    const at = { lat: lat - south, lon };
    return type === 'node' ? { type, id, ...at, tags } : { type, id, center: at, tags };
  });
}

let fakeOverpass;
let overpassDown;

test.beforeAll(async () => {
  if (!process.env.OVERPASS_URL) throw new Error('OVERPASS_URL is not set; run the suite through e2e/run.sh');
  fakeOverpass = http.createServer((req, res) => {
    let body = '';
    req.on('data', (chunk) => (body += chunk));
    req.on('end', () => {
      res.setHeader('content-type', 'application/json');
      if (overpassDown) {
        overpassDown = false;
        res.statusCode = 504;
        return res.end('{}');
      }
      const query = new URLSearchParams(body).get('data') || '';
      res.end(JSON.stringify({ version: 0.6, elements: elements(query) }));
    });
  });
  await new Promise((resolve) => fakeOverpass.listen(Number(new URL(process.env.OVERPASS_URL).port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeOverpass.close(resolve));
});

test.beforeEach(async ({ page }) => {
  overpassDown = true;
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ contentType: 'image/png', body: SEA_TILE }),
  );
});

test('a night lists where to stay and the help around it', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'night-lookup');
  const phone = testInfo.project.name === 'phone';

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem noites (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2030-06-01');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);

  for (const [type, name] of [['person', 'Pessoa Teste'], ['pet', 'Pet Teste']]) {
    await page.click('#show-add-traveller');
    const form = page.locator('#add-traveller');
    await form.locator('select[name="traveller[type]"]').selectOption(type);
    await form.locator('input[name="traveller[name]"]').fill(name);
    await form.getByText('Salvar').click();
    await expect(page.locator('#traveller-list > li', { hasText: name })).toBeVisible();
  }

  await page.click('#add-day');
  const day = await page.locator('#days > li').first().getAttribute('data-id');

  // Before the day has a place to end at, the night says what it needs.
  await expect(page.locator(`#night-none-${day}`)).toBeVisible();

  await page.click(`#show-add-day-stop-${day}`);
  const stopForm = page.locator(`#add-stop-day-${day}`);
  await stopForm.locator('input[name="stop[coordinates]"]').fill(phone ? '-32.5, -25.5' : '-31.5, -25.5');
  await stopForm.locator('input[name="stop[name]"]').fill('Vila Teste Noite');
  await stopForm.getByRole('button', { name: 'Adicionar parada' }).click();
  await expect(page.locator(`#legs-${day} > li`).first()).toContainText('Vila Teste Noite');

  // The booking sites' searches carry the town, the night's dates and the travellers.
  const night = page.locator(`#night-${day}`);
  const booking = page.locator(`#night-booking-${day}`);
  const airbnb = page.locator(`#night-airbnb-${day}`);
  await expect(booking).toHaveAttribute(
    'href',
    'https://www.booking.com/searchresults.html?ss=Vila+Teste+Noite&checkin=2030-06-01&checkout=2030-06-02&group_adults=1&nflt=hotelfacility%3D4',
  );
  await expect(airbnb).toHaveAttribute(
    'href',
    'https://www.airbnb.com/s/Vila%20Teste%20Noite/homes?checkin=2030-06-01&checkout=2030-06-02&adults=1&pets=1',
  );
  await expect(booking).toHaveAttribute('target', '_blank');
  await expect(night).toContainText('01/06/2030');
  await night.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, `#night-${day}`);
  await flip.step('night-searches');

  // Overpass does not answer the first time: the owner is told, nothing is stored.
  const lookUp = page.locator(`#night-look-up-${day}`);
  await lookUp.click();
  await expect(page.locator(`#night-error-${day}`)).toContainText('não respondeu');
  await flip.step('overpass-down');

  await lookUp.click();
  const found = page.locator(`#night-found-${day}`);
  await expect(found).toBeVisible();
  await expect(page.locator(`#night-error-${day}`)).toHaveCount(0);
  await expect(page.locator(`#found-${day}-node-1`)).toContainText('Pousada Teste Noite');
  await expect(page.locator(`#found-${day}-node-1`)).toContainText('aceita pets');
  await expect(page.locator(`#found-${day}-node-1`)).toContainText('1 supermercado a até 1 km');
  await expect(page.locator(`#found-${day}-node-4`)).toContainText('Veterinário: Vet Teste Noite');
  await expect(page.locator(`#found-${day}-node-4`)).toContainText('Aberto 24 h');
  await expect(page.locator(`#found-${day}-node-6`)).toContainText('Carregador: Rede Teste');
  await found.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, `#night-found-${day}`);
  await flip.step('found');

  // Only what is ticked is added.
  await page.locator(`#found-${day}-node-1 input[type=checkbox]`).check();
  await page.locator(`#found-${day}-node-4 input[type=checkbox]`).check();
  await flip.step('ticked');
  await page.click(`#night-add-${day}`);
  await expect(page.locator(`#night-added-${day}`)).toHaveText('2 lugares adicionados à viagem.');
  await expect(page.locator(`p#found-${day}-node-1`)).toContainText('já está na viagem');
  await expect(page.locator(`label#found-${day}-way-2`)).toBeVisible();
  await flip.step('added');

  const candidates = page.locator(`#candidates-day-${day} li[id^="candidate-"]`);
  await expect(candidates).toHaveCount(1);
  await expect(candidates.first()).toContainText('Pousada Teste Noite');
  await expect(candidates.first()).toContainText('Aceita pets, conforme marcado no OpenStreetMap');
  await expect(page.locator('#contacts')).toContainText('Vet Teste Noite');

  // They show on the trip map's layers.
  await expect(page.locator('#trip-map-layer-vet')).toContainText('(1)');
  await expect(page.locator('#trip-map-layer-supermarket')).toContainText('(1)');
  await page.locator('#trip-map-layer-vet input').check();
  await page.locator('#trip-map').scrollIntoViewIfNeeded();
  await flip.step('on-the-map-layers');

  // A lookup run again marks what is there and adds nothing twice.
  await lookUp.click();
  // Only the earlier list says what was added: once that is gone, the list
  // below is the new lookup's, not the one about to be replaced.
  await expect(page.locator(`#night-added-${day}`)).toHaveCount(0);
  await expect(page.locator(`p#found-${day}-node-4`)).toContainText('já está na viagem');
  await found.scrollIntoViewIfNeeded();
  await flip.step('looked-up-again');
  await shot(page, testInfo, 'night-lookup');
});
