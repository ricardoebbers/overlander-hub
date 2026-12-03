// The dashboard (#11) as a reader who sees the trip at city level and 30 min
// behind: the owner starts a trip, the phone sends an older and a newer point,
// the owner invites "Pessoa Teste" and sets that profile. The reader gets the
// older point's city-level cell, never an exact or live coordinate; the owner
// gets the newest point exactly. Both, and the owner's trip editor, draw the
// leg along the road (#145) that a fake OSRM on OSRM_URL (run.sh sets it)
// returns, unsnapped even for the city-level reader. On desktop and phone.
// Everything is made up (open ocean); map tiles get a plain sea-blue tile in
// the browser.
const http = require('node:http');
const path = require('path');
const { execFileSync } = require('child_process');
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const serverDir = path.join(__dirname, '..', '..');
const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);

const EARLIER = { lat: -31.2345, lon: -21.6789 }; // 35 min ago: what the reader may see, as a cell
const LATEST = { lat: -30.5123, lon: -20.2468 }; // now: exact for the owner, a cell for a live city reader
const STOP = { lat: -30.4321, lon: -20.1234 };
const EXACT = ['31.2345', '21.6789', '30.5123', '20.2468', '30.4321', '20.1234'];
// What the fake OSRM answers for any leg: a winding line between the two stops.
const ROAD = [
  [-30.43, -20.12],
  [-30.6, -20.55],
  [-30.75, -20.4],
  [-30.95, -20.95],
  [-31.2, -21.2],
  [-31.3, -21.75],
  [-31.63, -22.17],
];

let fakeOsrm;

test.beforeAll(async () => {
  if (!process.env.OSRM_URL) throw new Error('OSRM_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.OSRM_URL);
  fakeOsrm = http.createServer((req, res) => {
    res.setHeader('content-type', 'application/json');
    const coordinates = ROAD.map(([lat, lon]) => [lon, lat]);
    res.end(JSON.stringify({ code: 'Ok', routes: [{ geometry: { type: 'LineString', coordinates } }] }));
  });
  await new Promise((resolve) => fakeOsrm.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeOsrm.close(resolve));
});

function ingestToken(name, device) {
  const out = execFileSync('mix', ['overlander.ingest_token.create', name, device], { cwd: serverDir, encoding: 'utf8' });
  return out.trim().split('\n').pop().trim();
}

async function sendPoint(request, token, { lat, lon }, minutesAgo) {
  const response = await request.post('/api/overland', {
    headers: { Authorization: `Bearer ${token}` },
    data: {
      locations: [
        {
          type: 'Feature',
          geometry: { type: 'Point', coordinates: [lon, lat] },
          properties: {
            timestamp: new Date(Date.now() - minutesAgo * 60_000).toISOString(),
            battery_level: 0.77,
            battery_state: 'unplugged',
          },
        },
      ],
    },
  });
  expect(response.status()).toBe(200);
}

const seaTiles = (target) =>
  target.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ status: 200, contentType: 'image/png', body: SEA_TILE }),
  );

const mapData = async (page) => JSON.parse(await page.locator('#dashboard-map').getAttribute('data-map'));

// Segments of the longest line a map drew: a road, not a straight line.
const drawnSegments = (map) =>
  map.locator('path.leaflet-interactive').evaluateAll((paths) =>
    Math.max(0, ...paths.map((p) => (p.getAttribute('d').match(/L/g) || []).length)),
  );

test('a city-level reader never gets the exact position, and 30 min behind not the latest or a trip just started', async ({
  page,
  browser,
  request,
}, testInfo) => {
  page.on('dialog', (d) => d.accept());
  await seaTiles(page);
  const project = testInfo.project.name;
  const tripName = `Viagem do painel (${project})`;
  const readerName = `Pessoa Teste ${project}`;
  const flip = flipbook(page, testInfo, 'reader-dashboard-owner');

  // A one-day trip whose day is the day the reader's view falls on, started now.
  const departure = new Date(Date.now() - 30 * 60_000).toISOString().slice(0, 10);
  const trip = {
    schema_version: '0.3.0',
    trip: {
      name: tripName,
      departure_date: departure,
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        {
          index: 1,
          title: 'Dia teste',
          legs: [
            {
              name: 'Trecho teste',
              stops: [
                { name: 'Posto Teste', kind: 'fuel', location: STOP },
                { name: 'Parada Teste', kind: 'rest', location: { lat: -31.63, lon: -22.17 } },
              ],
            },
          ],
        },
      ],
    },
  };
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(trip));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);

  // The road arrives in the background; the editor's stop map draws it.
  const leg = await page.locator('[id^="legs-"] > li').first().getAttribute('data-id');
  await expect
    .poll(async () => {
      await page.reload();
      await liveReady(page);
      await page.click(`#show-add-stop-${leg}`);
      return JSON.parse(await page.locator(`#picker-add-${leg}-map`).getAttribute('data-route')).lines;
    })
    .toEqual([ROAD]);
  const editorMap = page.locator(`#picker-add-${leg}-map`);
  await expect.poll(() => drawnSegments(editorMap)).toBeGreaterThanOrEqual(ROAD.length - 1);
  await editorMap.scrollIntoViewIfNeeded();
  await flip.step('editor-road');
  await page.locator(`#add-stop-${leg}`).getByText('Cancelar').click();

  await page.click('#start-trip');
  await expect(page.locator('#finish-trip')).toBeVisible();
  const tripUrl = page.url();
  await flip.step('trip-started');

  const token = ingestToken(`Celular do painel ${project}`, `iphone-dash-${project}`);
  await sendPoint(request, token, EARLIER, 35);
  await sendPoint(request, token, LATEST, 0);

  // The owner invites the reader, who joins on their own device.
  await page.goto('/people');
  await liveReady(page);
  await page.selectOption('#invite-form select[name="invite[template]"]', 'custom');
  await page.fill('#invite-form input[name="invite[name_hint]"]', readerName);
  await page.click('#invite-form button');
  const link = (await page.textContent('#new-link code')).trim();

  const { baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale } = testInfo.project.use;
  const readerContext = await browser.newContext({
    baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale,
    storageState: { cookies: [], origins: [] },
    recordVideo: { dir: testInfo.outputPath('reader-video'), size: viewport },
  });
  await seaTiles(readerContext);
  const reader = await readerContext.newPage();
  await addVirtualAuthenticator(readerContext, reader);
  await reader.goto(link);
  await liveReady(reader);
  await reader.click('#invite-button');
  await expect(reader.locator('#dashboard-band')).toBeVisible();

  // City level, 30 min behind.
  await page.reload();
  await liveReady(page);
  const person = page.locator('#people > li', { hasText: readerName });
  await person.getByRole('button', { name: 'Perfil' }).click();
  await page.selectOption('#profile-form select[name="profile[location_precision]"]', 'city');
  await page.selectOption('#profile-form select[name="profile[location_delay]"]', '30min');
  await flip.step('reader-profile');
  await page.click('#profile-form button.btn-primary');
  await expect(person).toContainText('só cidade');
  await expect(person).toContainText('com 30 min de atraso');
  await flip.step('reader-profile-saved');

  // The reader's open screen reconnects with the new profile. The trip started
  // a moment ago, after the moment their view is at: they do not see it yet.
  const readerFlip = flipbook(reader, testInfo, 'reader-dashboard');
  await reader.goto('/');
  await liveReady(reader);
  await expect(reader.locator('#dashboard-band')).not.toContainText(tripName);
  await expect(reader.locator('#dashboard-view')).toContainText('30 min atrás');
  await expect(reader.locator('#dashboard-view')).toContainText('nível de cidade');
  // The earlier point's cell, not the latest point.
  expect(await mapData(reader)).toEqual({
    precision: 'city',
    position: { lat: -31.25, lon: -21.65 },
    stops: [],
    lines: [],
  });
  await expect(reader.locator('#card-iphone')).toContainText('35 min');
  let html = await reader.content();
  for (const value of EXACT) expect(html, `${value} reached the reader`).not.toContain(value);
  await readerFlip.step('reader-30min-behind');

  // Live but still city level: the trip and its legs, the stops as cells
  // without their names, the latest point as a cell.
  await person.getByRole('button', { name: 'Perfil' }).click();
  await page.selectOption('#profile-form select[name="profile[location_delay]"]', 'live');
  await page.click('#profile-form button.btn-primary');
  await expect(person).toContainText('só cidade');
  await expect(person).not.toContainText('com 30 min de atraso');
  await reader.goto('/');
  await liveReady(reader);
  await expect(reader.locator('#dashboard-band')).toContainText(tripName);
  await expect(reader.locator('#dashboard-band')).toContainText('Dia 1');
  await expect(reader.locator('#dashboard-view')).toContainText('nível de cidade');
  // The latest point's cell; the route's stops as cells too, without their
  // names; the road as the plan has it.
  expect(await mapData(reader)).toEqual({
    precision: 'city',
    position: { lat: -30.55, lon: -20.25 },
    stops: [
      [-30.45, -20.15],
      [-31.65, -22.15],
    ],
    lines: [ROAD],
  });
  await expect.poll(() => drawnSegments(reader.locator('#dashboard-map'))).toBeGreaterThanOrEqual(ROAD.length - 1);
  await expect(reader.locator('#dashboard-route')).toContainText('Trecho teste');
  await expect(reader.locator('#dashboard-route')).not.toContainText('Posto Teste');
  html = await reader.content();
  for (const value of EXACT) expect(html, `${value} reached the reader`).not.toContain(value);
  const overflow = await reader.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  await shot(reader, testInfo, 'reader-dashboard');
  await readerFlip.step('reader-map');
  await reader.locator('#dashboard-cards').scrollIntoViewIfNeeded();
  await readerFlip.step('reader-cards');

  // The owner sees the newest point, exactly, and the stop names.
  await page.goto('/');
  await liveReady(page);
  await expect(page.locator('#dashboard-view')).toContainText('Ao vivo');
  await expect(page.locator('#dashboard-route')).toContainText('Posto Teste');
  await expect.poll(async () => (await mapData(page)).position).toEqual(LATEST);
  expect((await mapData(page)).lines).toEqual([ROAD]);
  await expect(page.locator('#dashboard-map .leaflet-marker-icon')).toHaveCount(1);
  await expect.poll(() => drawnSegments(page.locator('#dashboard-map'))).toBeGreaterThanOrEqual(ROAD.length - 1);
  await shot(page, testInfo, 'owner-dashboard');
  await flip.step('owner-dashboard');

  await readerContext.close();

  // Leave no trip in progress for the journeys after this one.
  await page.goto(tripUrl);
  await liveReady(page);
  await page.click('#finish-trip');
  await expect(page.locator('#finish-trip')).toHaveCount(0);
});
