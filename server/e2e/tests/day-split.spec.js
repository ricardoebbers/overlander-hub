// Split into days (#119): the owner lists the places where the car could stop
// for the night, the roads between them arrive from a fake OSRM on OSRM_URL
// (run.sh sets it), the editor proposes the fewest days within the limits,
// says which stretch does not fit when none does, and applies the proposal
// only after a review that keeps a day shaped by hand unless the owner
// replaces it. When the departure then moves, the days whose hours followed
// sunrise say so, and applying again moves only their hours when the owner
// chooses to refresh them (#184). The leg the split replaced on the day shaped
// by hand comes back from the history to its old place, the split's legs staying (#188). On desktop and phone. Made-up places on a grid in open ocean;
// the fake drives a degree of longitude in two hours. Map tiles are a plain
// sea-blue tile served in the browser.
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);

let fakeOsrm;

test.beforeAll(async () => {
  if (!process.env.OSRM_URL) throw new Error('OSRM_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.OSRM_URL);
  fakeOsrm = http.createServer((req, res) => {
    res.setHeader('content-type', 'application/json');
    const path = new URL(req.url, 'http://fake').pathname;
    const coordinates = path.split('/').pop().split(';').map((p) => p.split(',').map(Number));
    let degrees = 0;
    for (let i = 1; i < coordinates.length; i++) degrees += Math.abs(coordinates[i][0] - coordinates[i - 1][0]);
    const route = {
      geometry: { type: 'LineString', coordinates },
      distance: degrees * 100000,
      duration: degrees * 7200,
    };
    res.end(JSON.stringify({ code: 'Ok', routes: [route] }));
  });
  await new Promise((resolve) => fakeOsrm.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeOsrm.close(resolve));
});

test.beforeEach(async ({ page }) => {
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ contentType: 'image/png', body: SEA_TILE }),
  );
});

test('the owner lists overnight places, sets limits, reviews the proposed days and applies them', async ({
  page,
}, testInfo) => {
  const flip = flipbook(page, testInfo, 'day-split');
  const phone = testInfo.project.name === 'phone';
  // Day 1 is empty; day 2 the owner already shaped by hand.
  const trip = {
    schema_version: '0.7.0',
    trip: {
      name: `Viagem dividida em dias (${testInfo.project.name})`,
      departure_date: '2030-03-20',
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        { index: 1, legs: [] },
        {
          index: 2,
          title: 'Dia montado à mão',
          legs: [
            {
              name: 'Trecho à mão',
              stops: [
                { name: 'Ponto X', kind: 'start', location: { lat: -31.0, lon: -21.0 } },
                { name: 'Ponto Y', kind: 'end', location: { lat: -31.0, lon: -21.5 } },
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

  const section = page.locator('#day-split');
  await section.scrollIntoViewIfNeeded();
  await expect(page.locator('#split-empty')).toHaveText(
    'Adicione pelo menos dois lugares: onde a viagem começa e onde termina.',
  );
  await flip.step('empty');

  // Five places a degree apart; the map and search come with the form.
  const places = ['Lugar A', 'Lugar B', 'Lugar C', 'Lugar D', 'Lugar E'];
  for (const [i, name] of places.entries()) {
    await page.click('#show-add-split-place');
    const form = page.locator('#add-split-place');
    await expect(page.locator('#picker-add-split-place-map')).toBeVisible();
    await form.locator('input[name="overnight_place[name]"]').fill(name);
    await form.locator('input[name="overnight_place[coordinates]"]').fill(`-30.0, ${-20 - i}.0`);
    if (i === 0) await flip.step('place-form');
    await form.getByText('Salvar').click();
    await expect(form).toHaveCount(0);
  }
  await expect(page.locator('#split-places > li')).toHaveCount(5);

  // The roads arrive in the background and the proposal follows on its own.
  const last = await page.locator('#split-places > li').last().getAttribute('id');
  await expect(page.locator(`#${last.replace('split-place-', 'split-stretch-')}`)).toHaveText(
    'De Lugar D: 100 km · 2 h 00 min pela estrada',
    { timeout: 30_000 },
  );
  // Eight hours of driving at most: one day, A to E, arrival at 17:00 after an hour's break.
  await expect(page.locator('#split-day-1')).toContainText('Lugar A → Lugar E', { timeout: 30_000 });
  await expect(page.locator('#split-figures-1')).toHaveText(
    /^8 h 00 min ao volante · 400 km · na estrada 08:00–17:00 · \d h \d\d min de luz do dia ao chegar$/,
  );
  await page.locator('#split-places').scrollIntoViewIfNeeded();
  await flip.step('places-and-roads');

  // Five hours a day at most, starting at sunrise: two days.
  // Limits read and are typed in hours and minutes (#232); what is not is refused at the field.
  const limits = page.locator('#split-limits');
  const most = limits.locator('input[name="split_limits[max_drive_minutes]"]');
  await expect(most).toHaveValue('8:00');
  await limits.scrollIntoViewIfNeeded();
  await flip.step('limits-form');
  await most.fill('8:75');
  await limits.getByText('Salvar limites').click();
  await expect(limits).toContainText('é inválido');
  await flip.step('limits-error');
  await shot(page, testInfo, 'day-split-limits-error');
  await most.fill('5:00');
  await limits.locator('select[name="split_limits[start]"]').selectOption('sunrise');
  await flip.step('limits-filled');
  await limits.getByText('Salvar limites').click();
  await expect(page.locator('#split-limits-saved')).toBeVisible();
  await expect(page.locator('#split-day-1')).toContainText('Lugar A → Lugar C');
  await expect(page.locator('#split-day-2')).toContainText('Lugar C → Lugar E');
  await expect(page.locator('#split-figures-1')).toContainText('(nascer do sol)');
  await expect(page.locator('#split-action-1')).toHaveText('Preenche um dia vazio');
  await expect(page.locator('#split-action-2')).toHaveText('Você montou este dia');
  await page.locator('#split-proposal').scrollIntoViewIfNeeded();
  await flip.step('proposal');
  await shot(page, testInfo, 'day-split-proposal');

  // An hour and a half at most: no split fits, and the page says why.
  await limits.locator('input[name="split_limits[max_drive_minutes]"]').fill('1h30');
  await limits.getByText('Salvar limites').click();
  await expect(page.locator('#split-no-fit')).toContainText('de lá, o trecho até Lugar B não cabe no dia 1');
  await expect(page.locator('#split-no-fit li')).toHaveText(
    'leva 2 h 00 min de direção, mais que o seu máximo de 1 h 30 min',
  );
  await page.locator('#split-no-fit').scrollIntoViewIfNeeded();
  await flip.step('no-fit');
  await shot(page, testInfo, 'day-split-no-fit');

  await limits.locator('input[name="split_limits[max_drive_minutes]"]').fill('5:00');
  await limits.getByText('Salvar limites').click();
  await expect(page.locator('#split-day-2')).toContainText('Lugar C → Lugar E');

  // The review: the shaped day is kept unless the owner chooses to replace it.
  await page.click('#split-review');
  const panel = page.locator('#split-review-panel');
  await expect(page.locator('#split-review-summary')).toContainText('de 1 dia.');
  await expect(panel).toContainText('Você montou o dia 2 à mão');
  await panel.scrollIntoViewIfNeeded();
  await flip.step('review');
  await page.locator('#split-replace label').click();
  await expect(page.locator('#split-review-summary')).toContainText('de 2 dias.');
  await flip.step('review-replace');
  if (phone) await expectFingerSized(page, '#day-split');
  await shot(page, testInfo, 'day-split-review');
  await nightShot(page, testInfo, 'day-split-review');

  await page.click('#split-apply');
  await expect(page.locator('#flash-info')).toContainText('2 dias planejados a partir da proposta.');
  await expect(page.locator('#split-same')).toHaveText('Os dias já seguem esta proposta.');

  const [first, second] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  await expect(page.locator(`#legs-${first} > li`)).toHaveCount(2);
  await expect(page.locator(`#legs-${second} > li`)).toHaveCount(2);
  await expect(page.locator(`#legs-${second}`)).toContainText('Lugar C → Lugar D');
  await expect(page.locator(`#day-${second} h2`)).toContainText('Dia montado à mão');
  await expect(page.locator(`#driving-${first}`)).toHaveText(/Na estrada \d\d:\d\d–\d\d:\d\d/);
  await page.locator(`#day-${first}`).scrollIntoViewIfNeeded();
  await flip.step('applied');
  await shot(page, testInfo, 'day-split-applied');

  // The departure moves two months (#184): the days whose hours followed
  // sunrise say they no longer match it, and applying can move only their hours.
  const hoursBefore = await page.locator(`#driving-${first}`).textContent();
  await page.click('#edit-trip');
  await page.fill('#trip-form input[name="trip[departure_date]"]', '2030-05-20');
  await page.locator('#trip-form').getByText('Salvar').click();
  await expect(page.locator('#trip-form')).toHaveCount(0);
  await expect(page.locator('#split-action-1')).toHaveText('Horário não segue mais o sol');
  await expect(page.locator('#split-action-2')).toHaveText('Horário não segue mais o sol');
  await expect(page.locator(`#driving-${first}`)).toHaveText(hoursBefore);
  await page.locator('#split-proposal').scrollIntoViewIfNeeded();
  await flip.step('departure-moved');

  // Kept unless the owner chooses to refresh them.
  await page.click('#split-review');
  await expect(page.locator('#split-sun p')).toHaveText(
    'Os dias 1, 2 têm os trechos da proposta, mas o horário de direção não é o do sol das suas datas: ele fica como está, a menos que você o atualize.',
  );
  await expect(page.locator('#split-apply')).toBeDisabled();
  await page.locator('#split-review-panel').scrollIntoViewIfNeeded();
  await flip.step('review-sun');
  await page.locator('#split-sun label').click();
  await expect(page.locator('#split-review-summary')).toHaveText(
    /^\s*Aplicar passa o horário de direção de 2 dias para o sol\.\s+Títulos, notas/,
  );
  await expect(page.locator('#split-apply')).toBeEnabled();
  await flip.step('review-sun-refresh');
  if (phone) await expectFingerSized(page, '#day-split');
  await shot(page, testInfo, 'day-split-review-sun');

  await page.click('#split-apply');
  await expect(page.locator('#flash-info')).toContainText('2 dias planejados a partir da proposta.');
  await expect(page.locator('#split-same')).toHaveText('Os dias já seguem esta proposta.');
  await expect(page.locator(`#driving-${first}`)).not.toHaveText(hoursBefore);
  await expect(page.locator(`#legs-${first} > li`)).toHaveCount(2);
  await page.locator(`#day-${first}`).scrollIntoViewIfNeeded();
  await flip.step('sun-refreshed');

  // The leg the split replaced on day 2 is in the history, and comes back
  // with its stops, to its old place on the day; the split's legs stay (#188).
  await page.click('#trip-history');
  await expect(page).toHaveURL(/\/trips\/\d+\/history$/);
  await liveReady(page);
  const replaced = page
    .locator('#history > li[data-action="replaced"]')
    .filter({ hasText: 'Dia 2 · Trecho “Trecho à mão”' });
  await expect(replaced).toHaveCount(1);
  await expect(replaced).toContainText('Substituição pela divisão em dias');
  await expect(replaced).toContainText('Desfazer devolve o trecho ao seu lugar no dia; os trechos da divisão ficam.');
  await replaced.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, 'main');
  await flip.step('history-replaced');
  await shot(page, testInfo, 'day-split-history-replaced');

  await replaced.getByRole('button', { name: 'Desfazer: Dia 2 · Trecho “Trecho à mão”' }).click();
  await expect(page.locator('#flash-info')).toContainText('Restaurado: Dia 2 · Trecho “Trecho à mão”.');
  await expect(replaced).toHaveAttribute('data-undone', 'true');
  await expect(replaced.getByRole('button', { name: /Desfazer/ })).toHaveCount(0);
  await flip.step('replaced-undone');

  await page.click('#back-to-trip');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  const legs = page.locator(`#legs-${second} > li`);
  await expect(legs).toHaveCount(3);
  await expect(legs.first()).toContainText('Trecho à mão');
  await expect(legs.nth(1)).toContainText('Lugar C → Lugar D');
  await page.locator(`#day-${second}`).scrollIntoViewIfNeeded();
  await flip.step('replaced-leg-back');
  await shot(page, testInfo, 'day-split-replaced-leg-back');
});
