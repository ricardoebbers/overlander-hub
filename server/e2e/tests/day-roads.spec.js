// Roads of each day (#122): the owner lists the roads a day uses with their
// state, the day shows its worst state in words and colour, a road whose
// information is older than the trip's limit asks to be checked again, and
// the day before that day the page says so. Roads reorder, change and go.
// On desktop and phone. Made-up roads and example.com sources only.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

// Departure today in UTC, so day 2 is tomorrow whenever the journey runs.
const now = new Date();
const today = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
const iso = (n) => new Date(today + n * 86400000).toISOString().slice(0, 10);

test('each day lists its roads with their state and when to check them again', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'day-roads');
  const phone = testInfo.project.name === 'phone';

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com estradas (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', iso(0));
  await page.selectOption('#new-trip-form select[name="trip[time_zone]"]', 'Etc/UTC');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 2; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [, day2] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  const day = page.locator(`#day-${day2}`);
  const roads = page.locator(`#road-list-${day2} > li`);
  const road = (name) => roads.filter({ hasText: name });

  async function add(fields, { selects = {}, shoot = null } = {}) {
    await page.click(`#show-add-road-${day2}`);
    const form = page.locator(`#add-road-${day2}`);
    for (const [name, value] of Object.entries(fields)) {
      await form.locator(`[name="road[${name}]"]`).fill(value);
    }
    for (const [name, value] of Object.entries(selects)) {
      await form.locator(`select[name="road[${name}]"]`).selectOption(value);
    }
    if (shoot) {
      await form.scrollIntoViewIfNeeded();
      if (phone) await expectFingerSized(page, `#add-road-${day2}`);
      await flip.step(shoot);
    }
    await form.getByText('Salvar').click();
    await expect(road(fields.name)).toBeVisible();
  }

  // Read 45 days ago: older than the 30-day limit.
  await add(
    {
      name: 'Rodovia Teste 1',
      distance_km: '182.5',
      dual_carriageway_pct: '60',
      toll: '2 praças',
      operator: 'Concessionária Teste',
      surface: 'asfalto',
      checked_on: iso(-45),
      notes: 'Obras perto do km 10.',
      sources: 'https://example.com/rodovia-teste-1\nhttps://estradas.example.com/boletim',
    },
    { selects: { state: 'attention' }, shoot: 'road-form' },
  );
  await expect(road('Rodovia Teste 1')).toContainText('Atenção');
  await expect(road('Rodovia Teste 1')).toContainText('183 km · 60% em pista dupla · pedágio: 2 praças');
  await expect(road('Rodovia Teste 1')).toContainText('Conferir de novo: mais de 30 dias');
  await expect(road('Rodovia Teste 1').getByRole('link', { name: 'Fonte 2 de Rodovia Teste 1' })).toHaveText('estradas.example.com');
  await expect(page.locator(`#day-roads-state-${day2}`)).toHaveText('Estradas: atenção');
  await expect(page.locator('#road-reminder')).toContainText('Amanhã é Dia 2');
  await expect(page.locator('#road-reminder')).toContainText('1 estrada para conferir de novo');
  await page.locator('#trip-header').scrollIntoViewIfNeeded();
  await flip.step('reminder-the-day-before');
  await day.scrollIntoViewIfNeeded();
  await flip.step('check-again');

  // Checked today, at risk: the day's worst state becomes risk.
  await add({ name: 'Rodovia Teste 2', distance_km: '40', surface: 'cascalho' }, { selects: { state: 'risk' } });
  await expect(page.locator(`#day-roads-state-${day2}`)).toHaveText('Estradas: risco');
  await expect(road('Rodovia Teste 2')).not.toContainText('Conferir de novo');
  await expect(roads).toHaveText([/Rodovia Teste 1/, /Rodovia Teste 2/]);
  await page.locator(`#roads-${day2}`).scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, `#roads-${day2}`);
  await flip.step('worst-state-risk');
  await shot(page, testInfo, 'day-roads');
  await nightShot(page, testInfo, 'day-roads');

  // Reordered like stops.
  await road('Rodovia Teste 2').getByRole('button', { name: 'Mover para cima' }).click();
  await expect(roads).toHaveText([/Rodovia Teste 2/, /Rodovia Teste 1/]);
  await flip.step('reordered');

  // A 60-day limit: the first road counts again and the reminder goes.
  await page.click('#edit-trip');
  await page.fill('#trip-form input[name="trip[road_check_days]"]', '60');
  await page.locator('#trip-form').getByText('Salvar').click();
  await expect(road('Rodovia Teste 1')).not.toContainText('Conferir de novo');
  await expect(page.locator('#road-reminder')).toHaveCount(0);
  await day.scrollIntoViewIfNeeded();
  await flip.step('longer-limit');

  // Edited to fine, then the risky one removed: the day reads fine.
  await road('Rodovia Teste 1').getByRole('button', { name: 'Editar' }).click();
  await page.locator(`#day-${day2} select[name="road[state]"]`).selectOption('fine');
  await page.locator(`#day-${day2} form[id^="edit-road-"]`).getByText('Salvar').click();
  await expect(road('Rodovia Teste 1')).toContainText('Boa');
  page.once('dialog', (d) => d.accept());
  await road('Rodovia Teste 2').getByRole('button', { name: 'Remover' }).click();
  await expect(roads).toHaveCount(1);
  await expect(page.locator(`#day-roads-state-${day2}`)).toHaveText('Estradas: boas');
  await day.scrollIntoViewIfNeeded();
  await flip.step('edited-and-removed');
});
