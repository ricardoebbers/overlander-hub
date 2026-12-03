// Trip editor: days, legs, stops, ordering by drag (desktop) and by arrows (phone);
// export to a JSON file and import it back.
const fs = require('fs');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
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

  // Stops go straight on the day, one after another; the first brings its leg.
  await page.click(`#show-add-day-stop-${a}`);
  const form = page.locator(`#add-stop-day-${a}`);
  for (const [name, coords] of [['Ponto X', '-30.5, -20.25'], ['Ponto Y', '-31 -21']]) {
    await form.locator('input[name="stop[name]"]').fill(name);
    await form.locator('input[name="stop[coordinates]"]').fill(coords);
    await form.getByRole('button', { name: 'Adicionar parada' }).click();
    await expect(page.locator(`#legs-${a}`)).toContainText(name);
  }
  await form.getByRole('button', { name: 'Fechar' }).click();
  await expect(form).toHaveCount(0);
  const leg = await page.locator(`#legs-${a} > li`).first().getAttribute('data-id');
  await shot(page, testInfo, 'trip-built');
  await nightShot(page, testInfo, 'trip-built');
  await flip.step('leg-and-stops');

  // Both days on screen at once: a drag does not scroll the page under the mouse.
  // The list starts below the trip map, so it is scrolled to the top.
  await page.evaluate(() => document.getElementById('days').scrollIntoView());
  const days = page.locator('#days > li');
  // Both days in view before the drag: dragTo presses on the source, then
  // scrolls to the target, and the press would start on whatever slid under it.
  await page.evaluate(() => document.getElementById('days').scrollIntoView());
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
  await nightShot(page, testInfo, 'trip-reordered');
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
  expect(exported.schema_version).toBe('0.10.0');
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
  await nightShot(page, testInfo, 'trip-imported');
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
  await nightShot(page, testInfo, 'import-refused');
  await flip.step('import-refused');
});

test('fits the phone and reorders with the arrows @phone-only', async ({ page }, testInfo) => {

  const flip = flipbook(page, testInfo, 'reorder-on-phone');
  await page.goto('/trips');
  await liveReady(page);
  await expectFingerSized(page);
  await newTrip(page, 'Viagem de teste (celular)');
  await addTitledDays(page, ['A', 'B']);
  await flip.step('two-days');

  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.inner).toBe(testInfo.project.use.viewport.width); // no zoom-out
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll

  const [first, second] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  await page.locator(`#actions-day-${second} button[aria-label="Mover para cima"]`).click();
  await expect(page.locator('#days > li h2').first()).toContainText('B');
  await flip.step('moved-up');

  // A leg with a stop, so every kind of row is on the page.
  await page.click(`#show-add-day-stop-${first}`);
  const form = page.locator(`#add-stop-day-${first}`);
  await form.locator('input[name="stop[name]"]').fill('Ponto X');
  await form.locator('input[name="stop[coordinates]"]').fill('-30.5, -20.25');
  await form.getByRole('button', { name: 'Adicionar parada' }).click();
  await expect(page.locator(`#legs-${first}`)).toContainText('Ponto X');
  await form.getByRole('button', { name: 'Fechar' }).click();
  const leg = await page.locator(`#legs-${first} > li`).first().getAttribute('data-id');
  await expectFingerSized(page);

  // Remove sits at the far end of its row, away from Editar.
  const stop = await page.locator(`#stops-${leg} > li`).first().getAttribute('data-id');
  const actions = page.locator(`#actions-stop-${stop}`);
  const edit = await actions.getByRole('button', { name: 'Editar' }).boundingBox();
  const remove = await actions.getByRole('button', { name: 'Remover' }).boundingBox();
  expect(remove.x - (edit.x + edit.width)).toBeGreaterThanOrEqual(44);
  await shot(page, testInfo, 'trip-phone');
  await nightShot(page, testInfo, 'trip-phone');
  await flip.step('leg-and-stop-finger-sized');
});

test('opens a leg in Google Maps, in parts when it has many stops', async ({ page }, testInfo) => {
  // Google is never reached: the popup gets a stand-in page, and only its URL is checked.
  await page.context().route('https://www.google.com/**', (route) => route.fulfill({ body: 'Google Maps' }));

  const flip = flipbook(page, testInfo, 'leg-in-google-maps');
  await newTrip(page, `Viagem com rota (${testInfo.project.name})`);
  const [day] = await addTitledDays(page, ['A']);
  await page.click(`#show-add-leg-${day}`);
  await page.fill(`#add-leg-${day} input[name="leg[name]"]`, 'Trecho longo');
  await page.locator(`#add-leg-${day}`).getByText('Salvar').click();
  const leg = await page.locator(`#legs-${day} > li`).first().getAttribute('data-id');
  const directions = page.locator(`#directions-${leg}`);

  // The stop form stays open for the next stop.
  await page.click(`#show-add-stop-${leg}`);
  const addStop = async (n) => {
    await page.fill(`#add-stop-${leg} input[name="stop[name]"]`, `Ponto ${n}`);
    await page.fill(`#add-stop-${leg} input[name="stop[coordinates]"]`, `-31, -2${n}`);
    await page.locator(`#add-stop-${leg}`).getByRole('button', { name: 'Adicionar parada' }).click();
    await expect(page.locator(`#stops-${leg}`)).toContainText(`Ponto ${n}`);
  };

  await addStop(1);
  await expect(directions).toHaveCount(0);
  await flip.step('one-stop-no-link');

  await addStop(2);
  const whole = page.getByRole('link', { name: 'Abrir no Google Maps: Trecho longo', exact: true });
  await expect(whole).toHaveAttribute('target', '_blank');
  await expect(whole).toHaveAttribute('rel', 'noopener');
  const [popup] = await Promise.all([page.waitForEvent('popup'), whole.click()]);
  expect(popup.url()).toBe(
    'https://www.google.com/maps/dir/?api=1&origin=-31.0%2C-21.0&destination=-31.0%2C-22.0&travelmode=driving',
  );
  await popup.close();
  await shot(page, testInfo, 'leg-google-maps-link');
  await flip.step('two-stops-one-link');

  for (const n of [3, 4, 5, 6]) await addStop(n);
  await expect(directions).toContainText('O Google Maps aceita até 5 paradas por link no celular; abra em partes:');
  await expect(directions.getByRole('link')).toHaveCount(2);
  const first = page.getByRole('link', { name: 'Abrir no Google Maps: Trecho longo, parte 1 de 2' });
  const second = page.getByRole('link', { name: 'Abrir no Google Maps: Trecho longo, parte 2 de 2' });
  await expect(first).toHaveText('Parte 1 de 2');
  await expect(first).toHaveAttribute(
    'href',
    'https://www.google.com/maps/dir/?api=1&origin=-31.0%2C-21.0&destination=-31.0%2C-25.0' +
      '&waypoints=-31.0%2C-22.0%7C-31.0%2C-23.0%7C-31.0%2C-24.0&travelmode=driving',
  );
  // The second part starts where the first ends: no stop is skipped.
  await expect(second).toHaveAttribute(
    'href',
    'https://www.google.com/maps/dir/?api=1&origin=-31.0%2C-25.0&destination=-31.0%2C-26.0&travelmode=driving',
  );
  await directions.scrollIntoViewIfNeeded();
  await shot(page, testInfo, 'leg-google-maps-parts');
  await flip.step('six-stops-in-parts');
});
