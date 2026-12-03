// The whole trip on one map (#114), in the trip editor: every day's stops and
// stays joined in order, each day's end numbered, border crossings and stays
// told apart by shape, with a legend in words. A day picked in the list (its
// card's button) is zoomed to; a day tapped on the map brings its card into
// view; what has no place yet is listed under the map, and the map follows an
// edit without a reload. Roads come from a fake OSRM on OSRM_URL (run.sh sets
// it). On desktop and phone. Everything is made up (open ocean); map tiles get
// a plain sea-blue tile in the browser. Shot by night too, and a day's end is
// picked by a tap beside its number, within the marker's 44 px target (#162).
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

let fakeOsrm;

// Any leg's road: its stops, with a bend between each two.
test.beforeAll(async () => {
  if (!process.env.OSRM_URL) throw new Error('OSRM_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.OSRM_URL);
  fakeOsrm = http.createServer((req, res) => {
    res.setHeader('content-type', 'application/json');
    const points = new URL(req.url, 'http://fake').pathname.split('/').pop().split(';');
    const stops = points.map((p) => p.split(',').map(Number));
    const coordinates = stops.flatMap(([lon, lat], i) =>
      i === 0 ? [[lon, lat]] : [[(lon + stops[i - 1][0]) / 2 + 0.15, (lat + stops[i - 1][1]) / 2 - 0.1], [lon, lat]],
    );
    const route = { geometry: { type: 'LineString', coordinates }, distance: 150000.0, duration: 7200.0 };
    res.end(JSON.stringify({ code: 'Ok', routes: [route] }));
  });
  await new Promise((resolve) => fakeOsrm.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeOsrm.close(resolve));
});

const at = (lat, lon) => ({ lat, lon });

const sampleTrip = (name) => ({
  schema_version: '0.3.0',
  trip: {
    name,
    departure_date: '2026-05-10',
    time_zone: 'Etc/UTC',
    state: 'planned',
    days: [
      {
        index: 1,
        title: 'Saída',
        legs: [
          {
            name: 'Trecho 1',
            stops: [
              { name: 'Ponto de partida', kind: 'start', location: at(-30.0, -20.0) },
              { name: 'Posto Teste', kind: 'fuel', location: at(-30.4, -20.6) },
            ],
          },
        ],
        lodging: { name: 'Pousada Teste', location: at(-30.6, -20.9) },
      },
      {
        index: 2,
        title: 'Fronteira',
        is_border_day: true,
        legs: [
          {
            name: 'Trecho 2',
            stops: [
              { name: 'Saída da pousada', kind: 'start', location: at(-30.6, -20.9) },
              { name: 'Fronteira Teste', kind: 'border', location: at(-31.0, -21.5) },
              { name: 'Parada Teste', kind: 'rest', location: at(-31.3, -22.1) },
              { name: 'Fronteira de volta', kind: 'border', location: at(-31.35, -22.2) },
            ],
          },
        ],
        lodging: { name: 'Hotel Teste', location: at(-31.4, -22.3) },
      },
      {
        index: 3,
        title: 'Estrada',
        legs: [
          {
            name: 'Trecho 3',
            stops: [
              { name: 'Saída do hotel', kind: 'start', location: at(-31.4, -22.3) },
              { name: 'Mirante Teste', kind: 'sight', location: at(-31.9, -22.8) },
            ],
          },
          { name: 'Trecho sem paradas', stops: [] },
        ],
      },
      { index: 4, title: 'Descanso', legs: [] },
    ],
  },
});

// Segments of the longest line drawn: roads have bends, straight lines none.
const longestLine = (page) =>
  page
    .locator('#trip-map-canvas path.leaflet-interactive')
    .evaluateAll((paths) => Math.max(0, ...paths.map((p) => (p.getAttribute('d').match(/L/g) || []).length)));

// Each line's and dot's path; one clipped away entirely is "M0 0".
const drawnPaths = (page) =>
  page.locator('#trip-map-canvas path.leaflet-interactive').evaluateAll((paths) => paths.map((p) => p.getAttribute('d')));

// The zoom level the map shows: the highest of its tiles ("z/x/y.png").
const tileZoom = (page) =>
  page
    .locator('#trip-map-canvas img.leaflet-tile')
    .evaluateAll((tiles) => Math.max(0, ...tiles.map((t) => Number(new URL(t.src).pathname.split('/')[1]))));

test('the owner sees the whole trip on one map, day by day', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ status: 200, contentType: 'image/png', body: SEA_TILE }),
  );
  const flip = flipbook(page, testInfo, 'trip-map');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(sampleTrip(`Viagem no mapa (${testInfo.project.name})`)));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);

  const days = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  const [, border, road, rest] = days;
  const map = page.locator('#trip-map-canvas');

  // The whole trip: three days drawn, each day's end numbered (squares at
  // stays, a circle where day 3 ends without one), the border a diamond.
  await expect(map).toHaveClass(/leaflet-container/);
  const ends = map.locator('.leaflet-marker-icon > .font-bold');
  await expect(ends).toHaveText(['1', '2', '3']);
  await expect(ends.nth(0)).toHaveClass(/rounded-sm/);
  await expect(ends.nth(1)).toHaveClass(/rounded-sm/);
  await expect(ends.nth(2)).toHaveClass(/rounded-full/);
  // Every crossing its own diamond (day 2 crosses twice).
  await expect(map.locator('.leaflet-marker-icon > .rotate-45')).toHaveCount(2);
  // Roads arrive in the background; the map follows without a reload.
  await expect.poll(() => longestLine(page), { timeout: 30_000 }).toBeGreaterThanOrEqual(3);
  await expect(page.locator('#trip-map-legend')).toContainText('Losango: passagem de fronteira');
  await expect(page.locator('#trip-map-all')).toHaveAttribute('aria-pressed', 'true');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  if (phone) await expectFingerSized(page, '#trip-map');
  await page.locator('#trip-map').scrollIntoViewIfNeeded();
  await flip.step('whole-trip');
  await shot(page, testInfo, 'trip-map');
  await nightShot(page, testInfo, 'trip-map');

  // A day tapped on the map, the whole trip in view: its card comes into view.
  const zoomWhole = await tileZoom(page);
  const three = ends.filter({ hasText: '3' });
  // Above the 24 px circle, still within the marker's 44 px target.
  await three.scrollIntoViewIfNeeded();
  const end = await three.boundingBox();
  const beside = { x: end.x + end.width / 2, y: end.y - 8 };
  // The marker's target is what is there, not the day's line.
  expect(await page.evaluate(({ x, y }) => document.elementFromPoint(x, y).className, beside)).toContain('leaflet-marker-icon');
  if (phone) await page.touchscreen.tap(beside.x, beside.y);
  else await page.mouse.click(beside.x, beside.y);
  await expect(page.locator(`#show-on-map-${road}`)).toHaveAttribute('aria-pressed', 'true');
  await expect(map).toHaveAttribute('data-selected', road);
  await expect(page.locator(`#day-${road} h2`)).toBeInViewport();
  await flip.step('day-from-map');

  // A day picked in the list: the map comes into view, zoomed to it.
  const showBorder = page.locator(`#show-on-map-${border}`);
  if (phone) {
    const box = await showBorder.boundingBox();
    expect(box.height).toBeGreaterThanOrEqual(43.5);
    expect(box.width).toBeGreaterThanOrEqual(43.5);
  }
  await showBorder.click();
  await expect(showBorder).toHaveAttribute('aria-pressed', 'true');
  await expect(map).toHaveAttribute('data-selected', border);
  await expect(map).toBeInViewport();
  await expect(page.locator('#trip-map-all')).toHaveAttribute('aria-pressed', 'false');
  await expect.poll(() => tileZoom(page)).toBeGreaterThan(zoomWhole);
  for (const diamond of await map.locator('.leaflet-marker-icon > .rotate-45').all()) await expect(diamond).toBeInViewport();
  await flip.step('day-from-list');

  // What has no place yet is listed, not dropped: the leg without stops and the rest day.
  const missing = page.locator('#trip-map-missing');
  await expect(missing.locator('li')).toHaveText([
    'Dia 3 · ter 12/05 · Trecho sem paradas: ainda sem paradas',
    'Dia 4 · qua 13/05: ainda sem parada nem hospedagem',
  ]);
  await expect(page.locator(`#show-on-map-${rest}`)).toHaveCount(0);
  // "Whole trip" zooms back out to every day.
  await page.click('#trip-map-all');
  await expect(page.locator('#trip-map-all')).toHaveAttribute('aria-pressed', 'true');
  for (const n of ['1', '2', '3']) await expect(ends.filter({ hasText: n })).toBeInViewport();
  await missing.scrollIntoViewIfNeeded();
  await flip.step('not-on-the-map');

  // A stay for the rest day: off the list and onto the map, no reload.
  await page.click(`#show-add-lodging-${rest}`);
  await page.fill(`#add-lodging-${rest} input[name="lodging[name]"]`, 'Pousada do descanso');
  await page.fill(`#add-lodging-${rest} input[name="lodging[coordinates]"]`, '-32.1, -23.0');
  await page.locator(`#add-lodging-${rest}`).getByText('Salvar').click();
  await expect(page.locator(`#add-lodging-${rest}`)).toHaveCount(0);
  await expect(missing.locator('li')).toHaveText(['Dia 3 · ter 12/05 · Trecho sem paradas: ainda sem paradas']);
  await expect(ends).toHaveText(['1', '2', '3', '4']);
  // Every line drawn in full: roads and the joins, day 4's to its new stay too.
  await expect.poll(() => longestLine(page)).toBeGreaterThanOrEqual(3);
  expect(await drawnPaths(page)).not.toContain('M0 0');
  await page.locator('#trip-map').scrollIntoViewIfNeeded();
  await flip.step('map-follows-edit');
});
