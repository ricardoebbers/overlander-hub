// Road distance and driving time (#112): each leg and each driving day of the
// trip editor shows them, from the road a fake OSRM on OSRM_URL (run.sh sets
// it) returns; a day whose driving does not fit its driving hours is flagged
// with the shortfall; a leg with no road says so and the trip's totals wait
// for it. Moving its stop onto a road updates the page without a reload.
// On desktop and phone. Everything is made up (open ocean).
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

// The fake finds no road to a stop at this longitude, and 123.4 km taking
// 2 h 30 min for any other leg.
const SEA_LON = '-25.5';

let fakeOsrm;

test.beforeAll(async () => {
  if (!process.env.OSRM_URL) throw new Error('OSRM_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.OSRM_URL);
  fakeOsrm = http.createServer((req, res) => {
    res.setHeader('content-type', 'application/json');
    const path = new URL(req.url, 'http://fake').pathname;
    const points = path.split('/').pop().split(';');
    if (points.some((p) => p.startsWith(`${SEA_LON},`))) {
      res.statusCode = 400;
      res.end(JSON.stringify({ code: 'NoRoute', message: 'Impossible route' }));
      return;
    }
    const coordinates = points.map((p) => p.split(',').map(Number));
    const route = { geometry: { type: 'LineString', coordinates }, distance: 123400.0, duration: 9000.0 };
    res.end(JSON.stringify({ code: 'Ok', routes: [route] }));
  });
  await new Promise((resolve) => fakeOsrm.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeOsrm.close(resolve));
});

test('the owner sees each day\'s road distance and driving time, and the trip\'s totals', async ({
  page,
}, testInfo) => {
  const flip = flipbook(page, testInfo, 'trip-road-figures');
  const trip = {
    schema_version: '0.3.0',
    trip: {
      name: `Viagem com distâncias (${testInfo.project.name})`,
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        {
          index: 1,
          title: 'Dia curto',
          drive_start: '08:00:00',
          drive_end: '10:00:00',
          legs: [
            {
              name: 'Trecho 1',
              stops: [
                { name: 'Ponto A', kind: 'start', location: { lat: -30.5, lon: -20.25 } },
                { name: 'Ponto B', kind: 'end', location: { lat: -31.0, lon: -21.0 } },
              ],
            },
          ],
        },
        {
          index: 2,
          title: 'Dia no mar',
          legs: [
            {
              name: 'Trecho 2',
              stops: [
                { name: 'Ponto C', kind: 'start', location: { lat: -31.0, lon: -21.0 } },
                { name: 'Ponto no mar', kind: 'end', location: { lat: -31.5, lon: Number(SEA_LON) } },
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

  const [short, sea] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  const [shortLeg, seaLeg] = await page
    .locator('[id^="legs-"] > li')
    .evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // The roads arrive in the background and the page follows on its own.
  await expect(page.locator(`#leg-road-${shortLeg}`)).toHaveText('123 km · 2 h 30 min pela estrada', {
    timeout: 30_000,
  });
  await expect(page.locator(`#leg-road-${seaLeg}`)).toContainText('Nenhuma estrada encontrada', {
    timeout: 30_000,
  });
  await expect(page.locator(`#day-road-${short}`)).toHaveText('Pela estrada: 123 km · 2 h 30 min');
  await expect(page.locator(`#day-short-${short}`)).toHaveText(
    'A direção leva 2 h 30 min: 30 min a mais que o horário de direção do dia.',
  );
  // No straight-line guess for the day at sea, and the totals wait for it.
  await expect(page.locator(`#day-road-${sea}`)).toHaveCount(0);
  await expect(page.locator('#trip-totals')).toHaveText(
    '2 dias · distância e tempo de direção quando mais 1 trecho tiver estrada',
  );
  await page.locator(`#day-${short}`).scrollIntoViewIfNeeded();
  await flip.step('day-flagged');
  await page.locator(`#leg-${seaLeg}`).scrollIntoViewIfNeeded();
  await flip.step('leg-without-road');
  await shot(page, testInfo, 'road-figures-waiting');

  // The stop at sea moves onto a road: no reload, the figures follow.
  const seaStop = await page.locator(`#stops-${seaLeg} > li`).last().getAttribute('data-id');
  await page.locator(`#actions-stop-${seaStop}`).getByText('Editar').click();
  await page.locator(`#edit-stop-${seaStop} input[name="stop[coordinates]"]`).fill('-31.5, -21.5');
  await page.locator(`#edit-stop-${seaStop}`).getByText('Salvar').click();
  await expect(page.locator(`#edit-stop-${seaStop}`)).toHaveCount(0);

  await expect(page.locator(`#leg-road-${seaLeg}`)).toHaveText('123 km · 2 h 30 min pela estrada', {
    timeout: 30_000,
  });
  await expect(page.locator(`#day-road-${sea}`)).toHaveText('Pela estrada: 123 km · 2 h 30 min');
  await expect(page.locator(`#day-short-${sea}`)).toHaveCount(0);
  await expect(page.locator('#trip-totals')).toHaveText(
    '2 dias · 247 km · 5 h 00 min ao volante · 2 h 30 min por dia de estrada, em média',
  );
  await page.locator('#trip-header').scrollIntoViewIfNeeded();
  await flip.step('totals');
  await shot(page, testInfo, 'road-figures');
});
