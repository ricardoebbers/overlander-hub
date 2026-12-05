// The dashboard (#11) as a reader: the owner starts a trip, the phone sends an
// older and a newer point, the owner invites "Pessoa Teste" as a friend. The
// reader, like the owner, sees the newest point exactly, the trip at once and
// the stops by name (#153). Both, and the owner's trip editor, draw the leg
// along the road (#145) that a fake OSRM on OSRM_URL (run.sh sets it)
// returns. On desktop and phone. The phone's card is fresh (the band's
// colours are health-band.spec.js's, see below); the page is shot by night
// and with deuteranopia, and on the phone every control is finger-sized.
// Everything is made up (open ocean); map tiles get a plain sea-blue tile in
// the browser.
const http = require('node:http');
const path = require('path');
const { execFileSync } = require('child_process');
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot, statusShots } = require('../support/shots');
const { expectFingerSized, expectOnFirstScreen } = require('../support/targets');
const { flipbook } = require('../support/flipbook');
const { hubUplink } = require('../support/hub');

const serverDir = path.join(__dirname, '..', '..');
const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);

const EARLIER = { lat: -31.2345, lon: -21.6789 }; // 35 min ago
const LATEST = { lat: -30.5123, lon: -20.2468 }; // now
const STOP = { lat: -30.4321, lon: -20.1234 };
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
    const route = { geometry: { type: 'LineString', coordinates }, distance: 98765.4, duration: 5400.0 };
    res.end(JSON.stringify({ code: 'Ok', routes: [route] }));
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

test('a reader sees the dashboard live and exact, as the owner does', async ({
  page,
  browser,
  request,
}, testInfo) => {
  page.on('dialog', (d) => d.accept());
  await seaTiles(page);
  const project = testInfo.project.name;
  const phone = project === 'phone';
  const tripName = `Viagem do painel (${project})`;
  const readerName = `Pessoa Teste ${project}`;
  const flip = flipbook(page, testInfo, 'reader-dashboard-owner');

  // A one-day trip whose day is today, started now.
  const departure = new Date().toISOString().slice(0, 10);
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
  await page.locator(`#add-stop-${leg}`).getByText('Fechar').click();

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
  await page.selectOption('#invite-form select[name="invite[template]"]', 'amigo');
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

  // The people page offers no delay or precision to pick.
  await page.reload();
  await liveReady(page);
  const person = page.locator('#people > li', { hasText: readerName });
  await person.getByRole('button', { name: 'Perfil' }).click();
  await expect(page.locator('#profile-form select')).toHaveCount(0);
  await flip.step('reader-profile');
  await page.locator('#profile-editor').getByRole('button', { name: 'Cancelar' }).click();

  // The reader sees the trip just started, the newest point exactly, the
  // stops by name and the road.
  const readerFlip = flipbook(reader, testInfo, 'reader-dashboard');
  await reader.goto('/');
  await liveReady(reader);
  await expect(reader.locator('#dashboard-trip')).toContainText(tripName);
  await expect(reader.locator('#dashboard-trip')).toContainText('Dia 1');
  expect(await mapData(reader)).toEqual({
    position: LATEST,
    stops: [
      [STOP.lat, STOP.lon],
      [-31.63, -22.17],
    ],
    lines: [ROAD],
  });
  await expect(reader.locator('#dashboard-map .leaflet-marker-icon')).toHaveCount(1);
  await expect.poll(() => drawnSegments(reader.locator('#dashboard-map'))).toBeGreaterThanOrEqual(ROAD.length - 1);
  await expect(reader.locator('#dashboard-route')).toContainText('Trecho teste');
  await expect(reader.locator('#dashboard-route')).toContainText('Posto Teste');
  // Against the layout width: a wider page makes the phone zoom out, which grows innerWidth.
  const overflow = await reader.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  // The phone this journey fed is fresh. The other cards belong to journeys
  // sharing this database (alerts, health band, hub restart), whose readings
  // age on their own clock, so the band's overall colour is theirs to say;
  // health-band.spec.js covers the band's colours.
  await expect(reader.locator('#card-iphone')).toHaveAttribute('data-level', 'green');
  // At a glance (#233): on a phone the band and every card are on the first
  // screen; the map follows, short enough to scroll the page past it.
  if (phone) {
    await expectOnFirstScreen(reader, ['#dashboard-band', '#dashboard-cards > li']);
    expect((await reader.locator('#dashboard-map').boundingBox()).height).toBeLessThanOrEqual(viewport.height / 2);
  }
  await readerFlip.step('reader-first-screen');
  // The map's zoom buttons and marker included.
  if (phone) await expectFingerSized(reader);
  await shot(reader, testInfo, 'reader-dashboard');
  await statusShots(reader, testInfo, 'reader-dashboard');
  await reader.locator('#dashboard-map').scrollIntoViewIfNeeded();
  await readerFlip.step('reader-map');

  // Every tile with a figure, the tallest a tile gets: the car, the internet
  // and the power station report too (the phone already does). No fuel or
  // charge low enough to tick or raise anything for the journeys after.
  if (phone) {
    const device = `dash-hub-${project}`;
    const hub = await hubUplink(testInfo.project.use.baseURL, ingestToken(`Hub do painel ${project}`, device), device);
    await hub.send('obd', 'obd.snapshot', { speed_kmh: 87 });
    await hub.send('starlink', 'starlink.status', { online: true, latency_ms: 48.5 });
    await hub.send('bluetti', 'bluetti.status', { soc_pct: 85, input_w: 0, output_w: 50 });
    hub.close();
  }

  // The owner sees the newest point, exactly, and the stop names.
  await page.goto('/');
  await liveReady(page);
  await expect(page.locator('#dashboard-route')).toContainText('Posto Teste');
  await expect.poll(async () => (await mapData(page)).position).toEqual(LATEST);
  expect((await mapData(page)).lines).toEqual([ROAD]);
  await expect(page.locator('#dashboard-map .leaflet-marker-icon')).toHaveCount(1);
  await expect.poll(() => drawnSegments(page.locator('#dashboard-map'))).toBeGreaterThanOrEqual(ROAD.length - 1);
  // The owner's phone has the bar at the bottom: the band and the cards, each
  // with its figure, still fit above it.
  if (phone) {
    await expect(page.locator('#dashboard-cards > li[data-status="fresh"]')).toHaveCount(4);
    await expectOnFirstScreen(page, ['#dashboard-band', '#dashboard-cards > li']);
  }
  await flip.step('owner-first-screen');
  await shot(page, testInfo, 'owner-dashboard');
  await statusShots(page, testInfo, 'owner-dashboard');

  await readerContext.close();

  // Leave no trip in progress for the journeys after this one.
  await page.goto(tripUrl);
  await liveReady(page);
  await page.click('#finish-trip');
  await expect(page.locator('#finish-trip')).toHaveCount(0);
});
