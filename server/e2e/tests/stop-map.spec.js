// Stop form map and address search (#39), on desktop and phone. Nothing leaves
// the machine: map tiles get a plain sea-blue tile in the browser, and the
// server's searches go to a fake Nominatim on NOMINATIM_URL (run.sh sets it).
// By night the tiles turn dark and nothing else on the map does, with no new
// tile requests; with "reduce motion" the map neither zooms nor fades in
// animated (#162).
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, useLook, nightShot } = require('../support/shots');
const { expectNoGlare } = require('../support/night');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);
const PLACES = [
  { place_id: 1, display_name: 'Ilha Teste, Oceano Atlântico', lat: '-30.5000000', lon: '-20.2500000' },
  { place_id: 2, display_name: 'Boia Teste, Oceano Atlântico', lat: '-31.0000000', lon: '-21.0000000' },
];

let fakeNominatim;

test.beforeAll(async () => {
  if (!process.env.NOMINATIM_URL) throw new Error('NOMINATIM_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.NOMINATIM_URL);
  fakeNominatim = http.createServer((req, res) => {
    const query = new URL(req.url, url).searchParams.get('q') || '';
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify(query.toLowerCase().includes('teste') ? PLACES : []));
  });
  await new Promise((resolve) => fakeNominatim.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeNominatim.close(resolve));
});

// Tiles the map asked for, as "z/x/y", and how many requests that took.
let tiles;
let tileRequests;

test.beforeEach(async ({ page }) => {
  tiles = new Set();
  tileRequests = 0;
  await page.route('https://tile.openstreetmap.org/**', (route) => {
    tileRequests += 1;
    tiles.add(new URL(route.request().url()).pathname.replace(/^\/|\.png$/g, ''));
    return route.fulfill({ contentType: 'image/png', body: SEA_TILE });
  });
});

// The OSM tile that holds a point (slippy map tile names).
function tileOf(lat, lon, zoom) {
  const n = 2 ** zoom;
  const rad = (lat * Math.PI) / 180;
  const x = Math.floor(((lon + 180) / 360) * n);
  const y = Math.floor(((1 - Math.log(Math.tan(rad) + 1 / Math.cos(rad)) / Math.PI) / 2) * n);
  return `${zoom}/${x}/${y}`;
}

async function tripWithLeg(page, name) {
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', name);
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#add-day');
  const day = await page.locator('#days > li').first().getAttribute('data-id');
  await page.click(`#show-add-leg-${day}`);
  await page.fill(`#add-leg-${day} input[name="leg[name]"]`, 'Trecho 1');
  await page.locator(`#add-leg-${day}`).getByText('Salvar').click();
  await expect(page.locator(`#legs-${day} > li`)).toHaveCount(1);
  return page.locator(`#legs-${day} > li`).first().getAttribute('data-id');
}

test('places a stop by address search, by tapping the map and by typing', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const flip = flipbook(page, testInfo, 'stop-map');
  const leg = await tripWithLeg(page, `Viagem do mapa (${testInfo.project.name})`);

  await page.click(`#show-add-stop-${leg}`);
  const picker = `#picker-add-${leg}`;
  const coordinates = page.locator(`#add-stop-${leg} input[name="stop[coordinates]"]`);
  await expect(page.locator(`${picker}-map.leaflet-container`)).toBeVisible();
  await expect(page.locator(`${picker}-map .leaflet-control-attribution`)).toContainText('OpenStreetMap');
  // Zoom (Leaflet's .leaflet-proxy) and tiles animate unless the person asked for less motion (below).
  await expect(page.locator(`${picker}-map`)).toHaveClass(/leaflet-fade-anim/);
  await expect(page.locator(`${picker}-map .leaflet-proxy`)).toBeAttached();
  if (phone) {
    const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
    expect(width.scroll).toBeLessThanOrEqual(width.inner); // the map fits, no sideways scroll
    await expectFingerSized(page, picker);
  }
  if (!phone) {
    // On a laptop the map sits beside the form, so both fit on one screen.
    const map = await page.locator(`${picker}-map`).boundingBox();
    const form = await page.locator(`#add-stop-${leg}`).boundingBox();
    expect(form.x).toBeGreaterThanOrEqual(map.x + map.width);
    expect(form.y).toBeLessThan(map.y + map.height);
  }
  await page.locator(`${picker}-map`).scrollIntoViewIfNeeded();
  await flip.step('form-with-map');

  await page.fill(`${picker}-query`, 'lugar nenhum');
  await page.locator(`${picker}-search`).getByRole('button', { name: 'Buscar' }).click();
  await expect(page.locator(`${picker}-status`)).toContainText('Nenhum lugar encontrado');

  await page.fill(`${picker}-query`, 'Ilha Teste');
  await page.locator(`${picker}-search`).getByRole('button', { name: 'Buscar' }).click();
  await expect(page.locator(`${picker}-places button`)).toHaveCount(2);
  await flip.step('search-results');

  await page.locator(`${picker}-places`).getByText('Ilha Teste, Oceano Atlântico').click();
  await expect(coordinates).toHaveValue('-30.50000, -20.25000');
  await expect(page.locator(`${picker}-map .leaflet-marker-icon`)).toBeVisible();
  // The marker and the zoom buttons take a finger.
  if (phone) await expectFingerSized(page, `${picker}-map`);
  await page.locator(`${picker}-map`).scrollIntoViewIfNeeded();
  await flip.step('result-picked');

  // By night only the tiles turn dark, from the same tiles: none asked for
  // again (counted once the tap below, which does not move the map, is done).
  const map = page.locator(`${picker}-map`);
  await expect(map.locator('img.leaflet-tile:not(.leaflet-tile-loaded)')).toHaveCount(0);
  const asked = tileRequests;
  await useLook(page, 'night');
  await expect(map.locator('img.leaflet-tile').first()).toHaveCSS('filter', /invert/);
  for (const part of ['.leaflet-marker-icon', '.leaflet-control-zoom', '.leaflet-control-attribution']) {
    await expect(map.locator(part)).toHaveCSS('filter', 'none');
  }
  // The zoom buttons and the attribution are not white squares (#231).
  await expectNoGlare(page);

  const box = await map.boundingBox();
  const spot = { x: Math.round(box.width * 0.75), y: Math.round(box.height * 0.3) };
  if (phone) await map.tap({ position: spot });
  else await map.click({ position: spot });
  await expect(coordinates).not.toHaveValue('-30.50000, -20.25000');
  await expect(coordinates).toHaveValue(/^-?\d+\.\d{5}, -?\d+\.\d{5}$/);
  await flip.step('map-tapped-night');
  expect(tileRequests).toBe(asked);
  await useLook(page, 'day');
  await expect(map.locator('img.leaflet-tile').first()).toHaveCSS('filter', 'none');

  await page.fill(`#add-stop-${leg} input[name="stop[name]"]`, 'Ilha Teste');
  await page.locator(`#add-stop-${leg}`).getByText('Adicionar parada').click();
  await expect(page.locator(`#stops-${leg}`)).toContainText('Ilha Teste');
  const stop = await page.locator(`#stops-${leg} > li`).first().getAttribute('data-id');

  // Typing still works on its own and moves the marker; with "reduce motion"
  // the map does not animate the zoom or fade the tiles in.
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.locator(`#actions-stop-${stop}`).getByText('Editar').click();
  const editCoordinates = page.locator(`#edit-stop-${stop} input[name="stop[coordinates]"]`);
  await expect(page.locator(`#picker-edit-${stop}-map .leaflet-marker-icon`)).toBeVisible();
  await expect(page.locator(`#picker-edit-${stop}-map`)).not.toHaveClass(/leaflet-fade-anim/);
  await expect(page.locator(`#picker-edit-${stop}-map .leaflet-proxy`)).toHaveCount(0);
  expect(tiles.has(tileOf(-31, -21, 13))).toBe(false);
  await editCoordinates.fill('-31, -21');
  await expect.poll(() => tiles.has(tileOf(-31, -21, 13))).toBe(true);
  await page.locator(`#picker-edit-${stop}-map`).scrollIntoViewIfNeeded();
  await flip.step('typed-coordinates');
  await shot(page, testInfo, 'stop-map');
  await nightShot(page, testInfo, 'stop-map');

  await page.locator(`#edit-stop-${stop}`).getByText('Salvar').click();
  await expect(page.locator(`#stop-${stop} a[href*="mlat=-31.0"]`)).toBeVisible();
  await flip.step('saved');
});
