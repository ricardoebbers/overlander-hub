// The trip map's layers, route colours and jumps (#123): the owner turns on
// places stored on the trip (contacts by kind, a pet shop among them, and a
// supermarket near a stay), each layer's checkbox showing its marker and
// saying what it is; colours the route by road state and by toll, with a
// legend in words and dashes that keep their meaning without colour (shot by
// night and with deuteranopia too); and jumps to a part of the trip between
// border days and to one day. On desktop and phone; the phone's controls are
// checked for finger size. Everything is made up (open ocean); map tiles get a
// plain sea-blue tile in the browser, and roads stay straight lines (no OSRM).
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, statusShots, useLook } = require('../support/shots');
const { expectNoGlare } = require('../support/night');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);

const at = (lat, lon) => ({ lat, lon });
const leg = (name, ...stops) => ({
  name,
  stops: stops.map(([stopName, kind, lat, lon]) => ({ name: stopName, kind, location: at(lat, lon) })),
});

// Day 2 crosses a border: part 1 is days 1–2, part 2 days 2–4.
const sampleTrip = (name) => ({
  schema_version: '0.9.0',
  trip: {
    name,
    departure_date: '2026-05-10',
    time_zone: 'Etc/UTC',
    state: 'planned',
    days: [
      {
        index: 1,
        title: 'Saída',
        legs: [leg('Trecho 1', ['Ponto de partida', 'start', -27.0, -17.0], ['Posto Teste', 'fuel', -28.5, -18.5])],
        lodging: { name: 'Pousada Teste', location: at(-30.6, -20.9) },
        roads: [{ name: 'Rodovia Teste 1', state: 'fine' }],
      },
      {
        index: 2,
        title: 'Fronteira',
        is_border_day: true,
        legs: [leg('Trecho 2', ['Saída da pousada', 'start', -30.6, -20.9], ['Fronteira Teste', 'border', -31.0, -21.5])],
        lodging: { name: 'Hotel Teste', location: at(-31.4, -22.3) },
        roads: [
          { name: 'Rodovia Teste 2', state: 'fine', toll: '2 praças' },
          { name: 'Rodovia Teste 3', state: 'risk' },
        ],
      },
      {
        index: 3,
        title: 'Estrada',
        legs: [leg('Trecho 3', ['Saída do hotel', 'start', -31.4, -22.3], ['Mirante Teste', 'sight', -31.9, -22.8])],
        lodging: { name: 'Pousada Final', location: at(-32.1, -23.0) },
        roads: [{ name: 'Rodovia Teste 4', state: 'attention' }],
      },
      {
        index: 4,
        title: 'Chegada',
        legs: [leg('Trecho 4', ['Saída', 'start', -32.1, -23.0], ['Chegada Teste', 'end', -32.5, -23.5])],
      },
    ],
    contacts: [
      { name: 'Veterinário Teste', category: 'vet', location: at(-30.2, -21.6), open_24h: true },
      { name: 'Pet Shop Teste', category: 'pet_shop', location: at(-31.5, -22.4) },
      { name: 'Carregador Teste', category: 'charger', location: at(-31.95, -22.85) },
      { name: 'Oficina Teste', category: 'garage' },
    ],
  },
});

// The zoom level the map shows: the highest of its tiles ("z/x/y.png").
const tileZoom = (page) =>
  page
    .locator('#trip-map-canvas img.leaflet-tile')
    .evaluateAll((tiles) => Math.max(0, ...tiles.map((t) => Number(new URL(t.src).pathname.split('/')[1]))));

test('the owner turns places on the trip map on and off, colours the route and jumps to a part', async ({
  page,
}, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ status: 200, contentType: 'image/png', body: SEA_TILE }),
  );
  const flip = flipbook(page, testInfo, 'trip-map-layers');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(sampleTrip(`Viagem com camadas (${testInfo.project.name})`)));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  const days = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // A supermarket near a stay compared for day 1 (#120).
  await page.click(`#show-add-candidate-${days[0]}`);
  const form = page.locator(`#add-candidate-${days[0]}`);
  await form.locator('input[name="stay_candidate[name]"]').fill('Pousada Teste');
  await form.locator('input[name="stay_candidate[coordinates]"]').fill('-30.6, -20.9');
  await page.click(`#add-candidate-${days[0]}-add-supermarket`);
  await form.locator('input[name="stay_candidate[supermarkets][0][name]"]').fill('Mercado Teste');
  await form.locator('input[name="stay_candidate[supermarkets][0][coordinates]"]').fill('-30.62, -20.85');
  await form.locator('input[name="stay_candidate[supermarkets][0][walk_m]"]').fill('300');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);

  const map = page.locator('#trip-map-canvas');
  // Each step from the top of the map, with no flash over it.
  const toMap = async () => {
    const flash = page.locator('#flash-info');
    if (await flash.isVisible()) await flash.click();
    await expect(flash).toBeHidden();
    await map.evaluate((el) => el.scrollIntoView({ block: 'start' }));
  };
  const layers = page.locator('#trip-map-layers');
  const places = map.locator('.leaflet-marker-icon > .bg-base-100');
  await expect(map).toHaveClass(/leaflet-container/);

  // Every layer starts off; each says in words what its marker is. The
  // garage has no place, so it has no layer.
  await expect(layers.locator('label')).toHaveText([
    'Veterinário (1)',
    'Pet shop (1)',
    'Carregador (1)',
    'Supermercados perto das hospedagens (1)',
  ]);
  await expect(places).toHaveCount(0);
  await expect(page.locator('#trip-map-lines')).toContainText('Um dia: contínua');
  await toMap();
  await flip.step('layers-off');

  // Turned on by their checkboxes: each place its icon in a circle.
  await layers.getByLabel('Veterinário (1)').check();
  await layers.getByLabel('Pet shop (1)').check();
  await expect(places).toHaveCount(2);
  await expect(places.locator('.hero-heart-mini')).toHaveCount(1);
  await expect(places.locator('.hero-shopping-bag-mini')).toHaveCount(1);
  if (!phone) {
    // From the keyboard too: the checkboxes are in the tab order.
    await layers.getByLabel('Carregador (1)').focus();
    await page.keyboard.press('Space');
    await page.keyboard.press('Tab');
    await expect(layers.getByLabel('Supermercados perto das hospedagens (1)')).toBeFocused();
    await page.keyboard.press('Space');
  } else {
    await layers.getByLabel('Carregador (1)').check();
    await layers.getByLabel('Supermercados perto das hospedagens (1)').check();
  }
  await expect(places).toHaveCount(4);
  await expect(places.locator('.hero-shopping-cart-mini')).toHaveCount(1);
  if (!phone) {
    await places.locator('.hero-heart-mini').hover();
    await expect(page.locator('.leaflet-tooltip')).toHaveText('Veterinário: Veterinário Teste · Aberto 24 h');
    // By night the tooltip is dark like the page, not a white label (#231).
    await useLook(page, 'night');
    await expectNoGlare(page);
    await useLook(page, 'day');
  }
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  if (phone) await expectFingerSized(page, '#trip-map');
  await toMap();
  await flip.step('layers-on');

  // By road state: each day's worst, in colour, dashes and words.
  await page.selectOption('#map_colour', 'state');
  await expect(map).toHaveAttribute('data-colour', 'state');
  await expect(page.locator('#trip-map-lines li')).toHaveText([
    'Estradas bem: contínua',
    'Estradas pedem atenção: tracejada',
    'Estradas em risco: traço e ponto',
    'Sem dados recentes, ou ainda sem estradas: pontilhada',
    /pior estado/,
  ]);
  await expect(map.locator('path.stroke-success')).not.toHaveCount(0);
  await expect(map.locator('path.stroke-error').first()).toHaveAttribute('stroke-dasharray', '14 10 1 10');
  await expect(map.locator('path.stroke-warning').first()).toHaveAttribute('stroke-dasharray', '10 10');
  await expect(map.locator('path[class~="stroke-base-content/60"]').first()).toHaveAttribute('stroke-dasharray', '1 9');
  await toMap();
  await flip.step('by-road-state');
  await shot(page, testInfo, 'trip-map-road-state');
  await statusShots(page, testInfo, 'trip-map-road-state');

  // By toll: day 2 has one, the others none, day 4 no roads.
  await page.selectOption('#map_colour', 'toll');
  await expect(page.locator('#trip-map-lines')).toContainText('Uma estrada do dia tem pedágio: contínua');
  await expect(map.locator('path.stroke-primary')).not.toHaveCount(0);
  await expect(map.locator('path.stroke-base-content').first()).toHaveAttribute('stroke-dasharray', '10 10');
  await toMap();
  await flip.step('by-toll');

  // Jump to the part after the border: days 2 to 4, closer in.
  const zoomWhole = await tileZoom(page);
  await expect(page.locator('#map_view option')).toHaveText([
    'Viagem inteira',
    'Parte 1: Dias 1–2',
    'Parte 2: Dias 2–4',
    'Dia 1 · dom 10/05 · Saída',
    'Dia 2 · seg 11/05 · Fronteira',
    'Dia 3 · ter 12/05 · Estrada',
    'Dia 4 · qua 13/05 · Chegada',
  ]);
  await page.selectOption('#map_view', 'part-2');
  await expect(map).toHaveAttribute('data-selected', days.slice(1).join(','));
  await expect(page.locator('#trip-map-all')).toHaveAttribute('aria-pressed', 'false');
  await expect.poll(() => tileZoom(page)).toBeGreaterThan(zoomWhole);
  await expect(page.locator('#trip-map-parts-note')).toContainText('nome do país');
  await toMap();
  await flip.step('part-2');

  // And to one day, from the same list.
  await page.selectOption('#map_view', `day-${days[2]}`);
  await expect(map).toHaveAttribute('data-selected', days[2]);
  await expect(page.locator(`#show-on-map-${days[2]}`)).toHaveAttribute('aria-pressed', 'true');
  await toMap();
  await flip.step('day-3');

  // "Whole trip" again; the layers and the colours stay as chosen.
  await page.click('#trip-map-all');
  await expect(page.locator('#map_view')).toHaveValue('');
  await expect(places).toHaveCount(4);
  await expect(map).toHaveAttribute('data-colour', 'toll');
  await toMap();
  await flip.step('whole-trip');
});
