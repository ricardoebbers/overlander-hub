// Trip editor: days, legs, stops, ordering by drag (desktop) and by arrows (phone);
// export to a JSON file and import it back.
const fs = require('fs');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

async function newTrip(page, name) {
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', name);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2026-05-10');
  await page.fill('#new-trip-form input[name="trip[departure_time]"]', '07:30');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
}

async function addTitledDays(page, titles) {
  for (const [i, title] of titles.entries()) {
    await page.click('#add-day');
    const day = page.locator('#days > li').nth(i);
    await expect(day).toBeVisible();
    const id = await day.getAttribute('data-id');
    await page.locator(`#actions-day-${id}`).getByText('Editar').click();
    await page.fill(`#edit-day-${id} input[name="day[title]"]`, title);
    await page.locator(`#edit-day-${id}`).getByText('Salvar').click();
    await expect(page.locator(`#day-${id} h2`)).toContainText(title);
  }
  return page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
}

const dayOrder = async (page) =>
  (await page.locator('#days > li h2').allTextContents()).map((t) => t.replace(/\s+/g, ' ').trim());

test('builds a trip and reorders by drag and drop @desktop-only', async ({ page }, testInfo) => {
  page.on('dialog', (d) => d.accept());

  const flip = flipbook(page, testInfo, 'build-and-reorder-trip');
  await newTrip(page, 'Viagem de teste (desktop)');
  await expect(page.locator('#trip-header')).toContainText('Saída: 10/05/2026 07:30');
  await flip.step('trip-created');
  const [a] = await addTitledDays(page, ['A', 'B', 'C']);
  await flip.step('days-added');
  expect(await dayOrder(page)).toEqual(['Dia 1 · dom 10/05 · A', 'Dia 2 · seg 11/05 · B', 'Dia 3 · ter 12/05 · C']);

  await page.click(`#show-add-leg-${a}`);
  await page.fill(`#add-leg-${a} input[name="leg[name]"]`, 'Trecho 1');
  await page.locator(`#add-leg-${a}`).getByText('Salvar').click();
  const leg = await page.locator(`#legs-${a} > li`).first().getAttribute('data-id');
  for (const [name, coords] of [['Ponto X', '-30.5, -20.25'], ['Ponto Y', '-31 -21']]) {
    await page.click(`#show-add-stop-${leg}`);
    await page.fill(`#add-stop-${leg} input[name="stop[name]"]`, name);
    await page.fill(`#add-stop-${leg} input[name="stop[coordinates]"]`, coords);
    await page.locator(`#add-stop-${leg}`).getByText('Salvar').click();
    await expect(page.locator(`#stops-${leg}`)).toContainText(name);
  }
  await shot(page, testInfo, 'trip-built');
  await flip.step('leg-and-stops');

  const days = page.locator('#days > li');
  await days.nth(2).dragTo(days.nth(0), { targetPosition: { x: 40, y: 10 } });
  await expect(page.locator('#days > li h2').first()).toContainText('C');
  expect(await dayOrder(page)).toEqual(['Dia 1 · dom 10/05 · C', 'Dia 2 · seg 11/05 · A', 'Dia 3 · ter 12/05 · B']);
  await flip.step('day-dragged-to-top');

  // Dragging a stop moves only stops, never the days around it.
  const stops = page.locator(`#stops-${leg} > li`);
  await stops.nth(1).dragTo(stops.nth(0), { targetPosition: { x: 20, y: 5 } });
  await expect(stops.first()).toContainText('Ponto Y');
  expect(await dayOrder(page)).toEqual(['Dia 1 · dom 10/05 · C', 'Dia 2 · seg 11/05 · A', 'Dia 3 · ter 12/05 · B']);
  await shot(page, testInfo, 'trip-reordered');
  await flip.step('stop-dragged');
});

test('exports a trip and imports it back; a wrong file changes nothing @desktop-only', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'export-and-import-trip');
  await newTrip(page, 'Viagem exportada');
  await addTitledDays(page, ['A', 'B']);
  const original = page.url();
  await flip.step('trip-to-export');

  const [download] = await Promise.all([page.waitForEvent('download'), page.click('#export-trip')]);
  const file = testInfo.outputPath('viagem.json');
  await download.saveAs(file);
  const exported = JSON.parse(fs.readFileSync(file, 'utf8'));
  expect(exported.schema_version).toBe('0.3.0');
  expect(exported.trip.days.map((d) => d.title)).toEqual(['A', 'B']);

  await page.goto('/trips');
  await liveReady(page);
  await page.setInputFiles('#import-trip-form input[type="file"]', file);
  await expect(page.locator('#import-trip-button')).toBeEnabled();
  await flip.step('file-chosen');
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  expect(page.url()).not.toBe(original);
  await liveReady(page);
  await expect(page.locator('#flash-info')).toContainText('Viagem importada.');
  expect(await dayOrder(page)).toEqual(['Dia 1 · dom 10/05 · A', 'Dia 2 · seg 11/05 · B']);
  await shot(page, testInfo, 'trip-imported');
  await flip.step('trip-imported');

  // Same export, pasted as text instead of chosen as a file.
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', fs.readFileSync(file, 'utf8'));
  await shot(page, testInfo, 'text-pasted');
  await flip.step('text-pasted');
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await expect(page.locator('#flash-info')).toContainText('Viagem importada.');
  expect(await dayOrder(page)).toEqual(['Dia 1 · dom 10/05 · A', 'Dia 2 · seg 11/05 · B']);
  await flip.step('pasted-trip-imported');

  const bad = testInfo.outputPath('ruim.json');
  fs.writeFileSync(bad, JSON.stringify({ schema_version: '0.3.0', trip: { name: 'Sem fuso', state: 'planned', days: [] } }));
  await page.goto('/trips');
  await liveReady(page);
  const trips = await page.locator('#trips > li').count();
  await page.setInputFiles('#import-trip-form input[type="file"]', bad);
  await page.click('#import-trip-button');
  await expect(page.locator('#import-problems')).toContainText('Nada foi alterado.');
  await expect(page.locator('#import-problems')).toContainText("property 'time_zone' is required");
  await expect(page.locator('#trips > li')).toHaveCount(trips);
  await shot(page, testInfo, 'import-refused');
  await flip.step('import-refused');
});

test('fits the phone and reorders with the arrows @phone-only', async ({ page }, testInfo) => {

  const flip = flipbook(page, testInfo, 'reorder-on-phone');
  await newTrip(page, 'Viagem de teste (celular)');
  await addTitledDays(page, ['A', 'B']);
  await flip.step('two-days');

  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.inner).toBe(testInfo.project.use.viewport.width); // no zoom-out
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll

  const second = await page.locator('#days > li').nth(1).getAttribute('data-id');
  await page.locator(`#actions-day-${second} button[aria-label="Mover para cima"]`).click();
  await expect(page.locator('#days > li h2').first()).toContainText('B');
  await shot(page, testInfo, 'trip-phone');
  await flip.step('moved-up');
});
