// Planning a trip from an origin and a destination (#203), on desktop and
// phone: the owner places the origin by address search and the destination by
// typing "lat, lon", sets the departure and the limits, and plans. The road
// comes from a fake OSRM on OSRM_URL, which offers two routes (the fastest,
// with no good road, and one an hour slower on BR-000 and a motorway) and is
// down for the first request, so the page names it and plans again on
// "Try again", and from its table, which puts every town 2 km and 3 minutes
// off the road (#210); the towns, their lodgings and where the road runs on
// dual carriageways (#208) come from a fake Overpass API on OVERPASS_URL, and the address search from a fake Nominatim on NOMINATIM_URL
// (run.sh sets all three). The owner forces a town with too few lodgings,
// then saves, and the editor opens with the days. A second journey asks for
// more lodgings than any town has, so the planner looks at the villages on
// that stretch (#209) and proposes a night in one. Made-up places in open
// ocean along latitude -30; map tiles are a plain sea-blue tile.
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

// Five towns a degree apart just off the road, with 5, 1, 4, 6 and 2 lodgings.
const TOWNS = [
  { id: 101, name: 'Vila Teste A', lat: -30.01, lon: -21.0, lodgings: 5 },
  { id: 102, name: 'Vila Teste B', lat: -30.01, lon: -22.0, lodgings: 1 },
  { id: 103, name: 'Vila Teste C', lat: -30.01, lon: -23.0, lodgings: 4 },
  { id: 104, name: 'Vila Teste D', lat: -30.01, lon: -24.0, lodgings: 6 },
  { id: 105, name: 'Vila Teste E', lat: -30.01, lon: -25.0, lodgings: 2 },
];

// A village 300 km from the origin with 8 lodgings, asked for only where no
// town fits a day (#209).
const VILLAGES = [{ id: 201, name: 'Aldeia Teste', lat: -30.02, lon: -23.0, lodgings: 8 }];

// Google's encoded polyline (precision 5) of [lat, lon] points, as OSRM sends it.
function polyline(points) {
  let out = '';
  let previous = [0, 0];
  for (const point of points) {
    const scaled = point.map((v) => Math.round(v * 1e5));
    for (const i of [0, 1]) {
      let value = scaled[i] - previous[i];
      value = value < 0 ? ~(value << 1) : value << 1;
      while (value >= 0x20) {
        out += String.fromCharCode((0x20 | (value & 0x1f)) + 63);
        value >>= 5;
      }
      out += String.fromCharCode(value + 63);
    }
    previous = scaled;
  }
  return out;
}

// The road from the origin to the destination along latitude -30, a degree
// (100 km) per step.
function route(from, to, secondsPerDegree, step) {
  const degrees = Math.round(Math.abs(to - from));
  const points = [];
  for (let i = 0; i <= degrees * 2; i++) points.push([-30.0, from - i / 2]);
  const steps = [];
  for (let i = 1; i <= degrees; i++) steps.push({ distance: 100000, duration: secondsPerDegree, ...step(i) });
  return {
    geometry: polyline(points),
    distance: degrees * 100000,
    duration: degrees * secondsPerDegree,
    legs: [{ steps: steps.map(({ ref, classes, ...rest }) => ({ ...rest, ...(ref ? { ref } : {}), intersections: [{ classes }] })) }],
  };
}

let fakes = [];
let osrmDown;

function serve(envName, handler) {
  if (!process.env[envName]) throw new Error(`${envName} is not set; run the suite through e2e/run.sh`);
  const url = new URL(process.env[envName]);
  const server = http.createServer(handler);
  fakes.push(server);
  return new Promise((resolve) => server.listen(Number(url.port), '127.0.0.1', resolve));
}

test.beforeAll(async () => {
  await serve('OSRM_URL', (req, res) => {
    res.setHeader('content-type', 'application/json');
    // The drives between the road and the towns (#210): 2 km and 3 minutes
    // between any two points of the table.
    if (req.url.startsWith('/table/')) {
      const count = new URL(req.url, 'http://fake').pathname.split('/').pop().split(';').length;
      const matrix = (figure) =>
        Array.from({ length: count }, (_, i) => Array.from({ length: count }, (_, j) => (i === j ? 0 : figure)));
      res.end(JSON.stringify({ code: 'Ok', distances: matrix(2000), durations: matrix(180) }));
      return;
    }
    // A leg's road job left over from another journey may ask too: only the
    // plan's request (with alternatives) is answered, and only it finds OSRM down.
    if (!req.url.includes('alternatives=')) {
      res.statusCode = 503;
      res.end('{}');
      return;
    }
    if (osrmDown) {
      osrmDown = false;
      res.statusCode = 503;
      res.end('{}');
      return;
    }
    const path = new URL(req.url, 'http://fake').pathname;
    const coordinates = path.split('/').pop().split(';').map((p) => p.split(',').map(Number));
    const [from, to] = [coordinates[0][0], coordinates[coordinates.length - 1][0]];
    const fastest = route(from, to, 6600, () => ({ ref: 'XX-1', classes: [] }));
    const better = route(from, to, 7200, (i) => ({ ref: i <= 3 ? 'BR-000' : undefined, classes: i === 4 ? ['motorway'] : [] }));
    res.end(JSON.stringify({ code: 'Ok', routes: [fastest, better], waypoints: [] }));
  });

  await serve('OVERPASS_URL', (req, res) => {
    let body = '';
    req.on('data', (chunk) => (body += chunk));
    req.on('end', () => {
      const query = new URLSearchParams(body).get('data') || '';
      res.setHeader('content-type', 'application/json');
      let elements;
      if (query.includes('highway')) {
        // Dual carriageways from longitude -23 (town C) on (#208); each point
        // is in two `around:`, one per kind of road.
        const points = [...query.matchAll(/around:\d+,[-0-9.]+,([-0-9.]+)\)/g)].filter((_, i) => i % 2 === 0);
        elements = points.map(([, lon]) => {
          const total = Number(lon) <= -23 ? '1' : '0';
          return { type: 'count', id: 0, tags: { nodes: '0', ways: total, relations: '0', total } };
        });
      } else if (query.includes('out count')) {
        elements = [...query.matchAll(/around:\d+,([-0-9.]+),([-0-9.]+)\)/g)].map(([, lat, lon]) => {
          const town = [...TOWNS, ...VILLAGES].find((t) => t.lat === Number(lat) && t.lon === Number(lon));
          const total = String(town ? town.lodgings : 0);
          return { type: 'count', id: 0, tags: { nodes: total, ways: '0', relations: '0', total } };
        });
      } else if (query.includes('village')) {
        elements = VILLAGES.map((t) => ({ type: 'node', id: t.id, lat: t.lat, lon: t.lon, tags: { name: t.name, place: 'village' } }));
      } else {
        elements = TOWNS.map((t) => ({ type: 'node', id: t.id, lat: t.lat, lon: t.lon, tags: { name: t.name, place: 'town' } }));
      }
      res.end(JSON.stringify({ version: 0.6, elements }));
    });
  });

  await serve('NOMINATIM_URL', (req, res) => {
    const query = new URL(req.url, 'http://fake').searchParams.get('q') || '';
    res.setHeader('content-type', 'application/json');
    const places = query.toLowerCase().includes('porto teste')
      ? [{ place_id: 1, display_name: 'Porto Teste, Oceano Atlântico', lat: '-30.0000000', lon: '-20.0000000' }]
      : [];
    res.end(JSON.stringify(places));
  });
});

test.afterAll(async () => {
  await Promise.all(fakes.map((server) => new Promise((resolve) => server.close(resolve))));
  fakes = [];
});

test.beforeEach(async ({ page }) => {
  osrmDown = true;
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ contentType: 'image/png', body: SEA_TILE }),
  );
});

test('the owner plans a trip from an origin and a destination, forces a town and saves it', async ({
  page,
}, testInfo) => {
  const flip = flipbook(page, testInfo, 'trip-plan');
  const phone = testInfo.project.name === 'phone';
  const name = `Viagem planejada (${testInfo.project.name})`;

  await page.goto('/trips');
  await liveReady(page);
  await page.click('#plan-trip-link');
  await expect(page).toHaveURL(/\/trips\/plan$/);
  await liveReady(page);
  await expect(page.locator('#plan-point-origin-name')).toHaveText('ainda não marcada');
  await flip.step('empty');

  // The origin by address search.
  await page.locator('#plan-point-origin').getByRole('button', { name: 'Marcar Origem' }).click();
  const picker = '#plan-picker-origin';
  await expect(page.locator(`${picker}-map.leaflet-container`)).toBeVisible();
  await page.fill(`${picker}-query`, 'Porto Teste');
  await page.locator(`${picker}-search`).getByRole('button', { name: 'Buscar' }).click();
  await page.locator(`${picker}-places`).getByText('Porto Teste, Oceano Atlântico').click();
  const form = page.locator('#plan-point-form');
  await expect(form.locator('input[name="overnight_place[coordinates]"]')).toHaveValue('-30.00000, -20.00000');
  await form.locator('input[name="overnight_place[name]"]').fill('Porto Teste');
  if (phone) await expectFingerSized(page, '#plan-route');
  await flip.step('origin-searched');
  await form.getByText('Salvar').click();
  await expect(page.locator('#plan-point-origin-name')).toHaveText('Porto Teste');

  // The destination by typing its coordinates.
  await page.locator('#plan-point-destination').getByRole('button', { name: 'Marcar Destino' }).click();
  await form.locator('input[name="overnight_place[name]"]').fill('Cais Teste');
  await form.locator('input[name="overnight_place[coordinates]"]').fill('-30.0, -26.0');
  await form.getByText('Salvar').click();
  await expect(page.locator('#plan-point-destination-name')).toHaveText('Cais Teste');

  // The trip, its limits and the lodging rule.
  const plan = page.locator('#plan-form');
  await plan.locator('input[name="plan[name]"]').fill(name);
  await plan.locator('input[name="plan[departure_date]"]').fill('2030-03-20');
  await plan.locator('select[name="plan[time_zone]"]').selectOption('Etc/UTC');
  await plan.locator('input[name="plan[limits][max_drive_minutes]"]').fill('6:10');
  await plan.locator('input[name="plan[min_lodgings]"]').fill('3');
  await plan.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, '#plan-form');
  await flip.step('form-filled');

  // OSRM is down at first: the page says which service and offers to try again.
  await page.click('#plan-submit');
  await expect(page.locator('#plan-failed')).toContainText('O serviço de estradas (OSRM) não respondeu');
  await page.locator('#plan-failed').scrollIntoViewIfNeeded();
  await flip.step('osrm-down');
  await shot(page, testInfo, 'trip-plan-osrm-down');

  await page.click('#plan-retry');
  await expect(page.locator('#split-day-1')).toContainText('Porto Teste → Vila Teste C', { timeout: 30_000 });
  await expect(page.locator('#split-day-2')).toContainText('Vila Teste C → Cais Teste');
  // 300 km of road, then 2 km off it into the town (#210).
  await expect(page.locator('#split-figures-1')).toContainText('6 h 03 min');
  await expect(page.locator('#split-figures-1')).toContainText('302 km');
  await expect(page.locator('#plan-road-figures')).toHaveText(
    'A estrada: 600 km · 12 h 00 min ao volante · cerca de 67% em autoestradas, rodovias com pedágio ou federais (estimativa)',
  );
  await expect(page.locator('#plan-road-choice')).toContainText('1 h 00 min a mais');
  await expect(page.locator('#split-note-1')).toContainText('100%');
  // How much runs on dual carriageways, from OpenStreetMap (#208).
  await expect(page.locator('#plan-road-dual')).toHaveText('54% em pista dupla, segundo o OpenStreetMap');
  await expect(page.locator('#split-note-1')).toContainText('8% em pista dupla, segundo o OpenStreetMap');
  await expect(page.locator('#split-note-2')).toContainText('100% em pista dupla');
  await expect(page.locator('#trip-map-canvas.leaflet-container')).toBeVisible();
  await page.locator('#plan-proposal').scrollIntoViewIfNeeded();
  await flip.step('proposal');
  await shot(page, testInfo, 'trip-plan-proposal');

  // A town with one lodging, forced as a night: three days.
  await page.locator('#plan-towns summary').click();
  await expect(page.locator('#plan-town-state-102')).toHaveText('Poucas hospedagens');
  await page.locator('#plan-town-102').getByRole('button', { name: 'Dormir em Vila Teste B' }).click();
  await expect(page.locator('#plan-town-state-102')).toHaveText('Noite do dia 1');
  // The list stays open for the next choice.
  await expect(page.locator('#plan-town-102')).toBeVisible();
  await expect(page.locator('#split-day-1')).toContainText('Porto Teste → Vila Teste B');
  await expect(page.locator('#split-day-3')).toContainText('Cais Teste');
  if (phone) await expectFingerSized(page, '#plan-towns');
  await page.locator('#plan-towns').scrollIntoViewIfNeeded();
  await flip.step('town-forced');
  await shot(page, testInfo, 'trip-plan-town-forced');

  // Saved: the editor opens with the three days and their legs.
  await page.click('#plan-save-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await expect(page.locator('#days > li')).toHaveCount(3);
  await expect(page.locator('#split-places > li')).toHaveCount(4);
  await expect(page.locator('#split-same')).toBeVisible();
  await page.locator('#days').scrollIntoViewIfNeeded();
  await flip.step('saved');
  await shot(page, testInfo, 'trip-plan-saved');
});

test('where no town has enough lodgings for a day, a village along that stretch is a night', async ({
  page,
}, testInfo) => {
  const flip = flipbook(page, testInfo, 'trip-plan-village');
  osrmDown = false;

  await page.goto('/trips/plan');
  await liveReady(page);

  // Both points by typing their coordinates.
  const form = page.locator('#plan-point-form');
  for (const [key, label, name, coordinates] of [
    ['origin', 'Origem', 'Porto Teste', '-30.0, -20.0'],
    ['destination', 'Destino', 'Cais Teste', '-30.0, -26.0'],
  ]) {
    await page.locator(`#plan-point-${key}`).getByRole('button', { name: `Marcar ${label}` }).click();
    await form.locator('input[name="overnight_place[name]"]').fill(name);
    await form.locator('input[name="overnight_place[coordinates]"]').fill(coordinates);
    await form.getByText('Salvar').click();
    await expect(page.locator(`#plan-point-${key}-name`)).toHaveText(name);
  }

  // No town has 7 lodgings: twelve hours do not fit in a day.
  const plan = page.locator('#plan-form');
  await plan.locator('input[name="plan[name]"]').fill(`Viagem por povoados (${testInfo.project.name})`);
  await plan.locator('input[name="plan[departure_date]"]').fill('2030-03-20');
  await plan.locator('select[name="plan[time_zone]"]').selectOption('Etc/UTC');
  await plan.locator('input[name="plan[limits][max_drive_minutes]"]').fill('6:10');
  await plan.locator('input[name="plan[min_lodgings]"]').fill('7');
  await flip.step('form-filled');

  // The planner looks at the villages along that stretch and sleeps in one.
  await page.click('#plan-submit');
  await expect(page.locator('#split-day-1')).toContainText('Porto Teste → Aldeia Teste', { timeout: 30_000 });
  await expect(page.locator('#split-day-2')).toContainText('Aldeia Teste → Cais Teste');
  await page.locator('#plan-proposal').scrollIntoViewIfNeeded();
  await flip.step('village-night');

  // In the list like a town, marked as a village.
  await page.locator('#plan-towns summary').click();
  await expect(page.locator('#plan-town-201')).toContainText('Aldeia Teste (povoado)');
  await expect(page.locator('#plan-town-201')).toContainText('8 hospedagens');
  await expect(page.locator('#plan-town-state-201')).toHaveText('Noite do dia 1');
  await expect(page.locator('#plan-town-state-103')).toHaveText('Poucas hospedagens');
  await page.locator('#plan-town-201').scrollIntoViewIfNeeded();
  await flip.step('village-in-list');
  await shot(page, testInfo, 'trip-plan-village');
});
