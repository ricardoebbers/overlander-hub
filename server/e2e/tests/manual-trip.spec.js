// Building a trip by hand (#205), on desktop and phone: stops go straight on a
// day, one after another, from an address search result, a map tap or typed
// "lat, lon", each named from the place (and renamable before it is added);
// the form stays open for the next one. Each leg says what became of its
// road: being looked up, not reached (with "Try again now") or found, and the
// trip map draws it once found. Nothing leaves the machine: map tiles get a
// plain sea-blue tile in the browser, searches and place names come from a
// fake Nominatim on NOMINATIM_URL and roads from a fake OSRM on OSRM_URL
// (run.sh sets both), which answers 503 while `osrmDown` is set. Everything is
// made up (open ocean).
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);
const PLACES = [{ place_id: 1, display_name: 'Ilha Teste, Oceano Atlântico', lat: '-30.5000000', lon: '-20.2500000' }];
// Any point has this name, as Nominatim's /reverse sends it.
const NAMED = { place_id: 2, display_name: 'Farol Teste, Oceano Atlântico', lat: '-30.6', lon: '-20.4' };

let fakeNominatim;
let fakeOsrm;
let osrmDown = false;

const listen = (server, url) => new Promise((resolve) => server.listen(Number(new URL(url).port), '127.0.0.1', resolve));

test.beforeAll(async () => {
  for (const env of ['NOMINATIM_URL', 'OSRM_URL']) {
    if (!process.env[env]) throw new Error(`${env} is not set; run the suite through e2e/run.sh`);
  }
  fakeNominatim = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://fake');
    res.setHeader('content-type', 'application/json');
    if (url.pathname.endsWith('/reverse')) return res.end(JSON.stringify(NAMED));
    res.end(JSON.stringify((url.searchParams.get('q') || '').toLowerCase().includes('teste') ? PLACES : []));
  });
  // Any leg's road: its stops, with a bend between each two; 123.4 km in 2 h 30 min.
  fakeOsrm = http.createServer((req, res) => {
    res.setHeader('content-type', 'application/json');
    if (osrmDown) {
      res.statusCode = 503;
      return res.end('busy');
    }
    const stops = new URL(req.url, 'http://fake').pathname.split('/').pop().split(';').map((p) => p.split(',').map(Number));
    const coordinates = stops.flatMap(([lon, lat], i) =>
      i === 0 ? [[lon, lat]] : [[(lon + stops[i - 1][0]) / 2 + 0.15, (lat + stops[i - 1][1]) / 2 - 0.1], [lon, lat]],
    );
    const route = { geometry: { type: 'LineString', coordinates }, distance: 123400.0, duration: 9000.0 };
    res.end(JSON.stringify({ code: 'Ok', routes: [route] }));
  });
  await listen(fakeNominatim, process.env.NOMINATIM_URL);
  await listen(fakeOsrm, process.env.OSRM_URL);
});

test.afterAll(async () => {
  await Promise.all([fakeNominatim, fakeOsrm].map((server) => new Promise((resolve) => server.close(resolve))));
});

test.beforeEach(async ({ page }) => {
  osrmDown = false;
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ contentType: 'image/png', body: SEA_TILE }),
  );
});

// The trip map's lines, as the page hands them to its hook.
const tripLines = async (page) =>
  JSON.parse(await page.locator('#trip-map-canvas').getAttribute('data-map')).flatMap((day) => day.lines);

test('builds a day stop by stop and shows what became of its road', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const flip = flipbook(page, testInfo, 'manual-trip');
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem à mão (${testInfo.project.name})`);
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#add-day');
  const day = await page.locator('#days > li').first().getAttribute('data-id');

  // A day without legs takes a stop straight away.
  await page.click(`#show-add-day-stop-${day}`);
  const picker = `#picker-add-day-${day}`;
  const form = page.locator(`#add-stop-day-${day}`);
  const name = form.locator('input[name="stop[name]"]');
  const coordinates = form.locator('input[name="stop[coordinates]"]');
  const add = form.getByRole('button', { name: 'Adicionar parada' });
  const map = page.locator(`${picker}-map`);
  await expect(page.locator(`${picker}-map.leaflet-container`)).toBeVisible();
  if (phone) await expectFingerSized(page, `#day-${day}`);
  await flip.step('day-stop-form');

  // 1. From a search result: its name comes with it.
  // Its own words: the server's search cache outlives each journey.
  await page.fill(`${picker}-query`, 'ilha do teste à mão');
  await page.locator(`${picker}-search`).getByRole('button', { name: 'Buscar' }).click();
  await page.locator(`${picker}-places`).getByText('Ilha Teste, Oceano Atlântico').click();
  await expect(coordinates).toHaveValue('-30.50000, -20.25000');
  await expect(name).toHaveValue('Ilha Teste, Oceano Atlântico');
  await form.scrollIntoViewIfNeeded();
  await flip.step('result-picked-named');
  await add.click();

  const leg = page.locator(`#legs-${day} > li`).first();
  await expect(leg).toContainText('Ilha Teste, Oceano Atlântico');
  const legId = await leg.getAttribute('data-id');
  const road = page.locator(`#leg-road-${legId}`);
  await expect(page.locator(`#add-stop-day-${day}-added`)).toContainText('Ilha Teste, Oceano Atlântico adicionada');
  await expect(road).toHaveText('Adicione mais uma parada para achar a estrada.');
  // Open and empty for the next stop, the new stop on its map.
  await expect(name).toHaveValue('');
  await expect(coordinates).toHaveValue('');
  await expect(map.locator('.leaflet-marker-icon')).toHaveCount(0);
  await expect(map.locator('path.leaflet-interactive')).toHaveCount(1);
  await flip.step('first-stop-added');

  // 2. From a map tap, while the road service is down: the place's name is
  // looked up, and the owner may still change it.
  osrmDown = true;
  const box = await map.boundingBox();
  const spot = { x: Math.round(box.width * 0.7), y: Math.round(box.height * 0.7) };
  if (phone) await map.tap({ position: spot });
  else await map.click({ position: spot });
  await expect(coordinates).toHaveValue(/^-?\d+\.\d{5}, -?\d+\.\d{5}$/);
  await expect(name).toHaveValue('Farol Teste, Oceano Atlântico');
  await name.fill('Farol do teste');
  await flip.step('map-tapped-named');
  await add.click();
  await expect(leg).toContainText('Farol do teste');

  // The road could not be asked for: the leg says so and offers to try again.
  await expect(road).toContainText('Não foi possível falar com o serviço de rotas', { timeout: 30_000 });
  // Its own "not reached" look, not the clock that means late (#230).
  await expect(road.locator('.hero-signal-slash-mini')).toBeVisible();
  await expect(road.locator('.hero-clock-mini')).toHaveCount(0);
  const retry = page.locator(`#retry-route-${legId}`);
  await expect(retry).toBeVisible();
  if (phone) await expectFingerSized(page, `#leg-${legId}`);
  await leg.scrollIntoViewIfNeeded();
  await shot(page, testInfo, 'road-not-reached');
  await nightShot(page, testInfo, 'road-not-reached');
  await flip.step('road-not-reached');

  // Back up: tried again at once, then found; the trip map draws the road.
  osrmDown = false;
  await retry.click();
  await expect(road).toHaveText('123 km · 2 h 30 min pela estrada', { timeout: 30_000 });
  await expect(retry).toHaveCount(0);
  await expect.poll(async () => (await tripLines(page)).some((line) => line.length > 2)).toBe(true);
  await leg.scrollIntoViewIfNeeded();
  await flip.step('road-found');
  await page.locator('#trip-map-canvas').scrollIntoViewIfNeeded();
  await flip.step('trip-map-road');

  // 3. Typed "lat, lon": named once the owner leaves the field.
  await coordinates.fill('-31.2, -21.1');
  await coordinates.press('Tab');
  await expect(name).toHaveValue('Farol Teste, Oceano Atlântico');
  await form.scrollIntoViewIfNeeded();
  await flip.step('typed-named');
  await add.click();
  await expect(page.locator(`#stops-${legId} > li`)).toHaveCount(3);
  // The road for three stops is looked up and found again.
  await expect(road).toHaveText('123 km · 2 h 30 min pela estrada', { timeout: 30_000 });
  await expect(page.locator(`#add-stop-day-${day}-added`)).toContainText('Farol Teste, Oceano Atlântico adicionada');
  await shot(page, testInfo, 'manual-trip');
  await flip.step('three-stops');

  await form.getByRole('button', { name: 'Fechar' }).click();
  await expect(form).toHaveCount(0);
  await expect(leg).toContainText('Dia 1');
  await flip.step('closed');
});
