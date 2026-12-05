// Trip documents (#86): a border day requires a document kind, the trip has no
// such document yet (shown on the day), a passport that expires before the
// border day is refused, a valid one clears the warning, and a kind still
// missing shows on the health board. On desktop and phone. Made-up data only.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

test('documents and what a border day requires', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'trip-documents');
  const name = `Viagem com documentos (${testInfo.project.name})`;

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', name);
  // Far ahead, so the border day is still to come on the health board.
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2030-05-10');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 2; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [, border] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // Day 2 (11/05/2030) crosses a border and requires a passport.
  await page.locator(`#actions-day-${border}`).getByText('Editar').click();
  await page.check(`#edit-day-${border} input[type="checkbox"][name="day[is_border_day]"]`);
  await page.locator(`#edit-day-${border}`).getByText('Salvar').click();
  const requirements = page.locator(`#requirements-${border}`);
  await expect(requirements).toContainText('nenhum ainda');
  await page.click(`#show-add-requirement-${border}`);
  await page.fill(`#add-requirement-${border} input[name="requirement[document_kind]"]`, 'Passaporte');
  await flip.step('requirement-form');
  await page.locator(`#add-requirement-${border}`).getByText('Salvar').click();
  const gaps = page.locator(`#requirement-gaps-${border}`);
  await expect(gaps).toHaveText('Passaporte: nenhum documento deste tipo');
  await flip.step('requirement-without-document');

  // A passport valid only until day 1 is refused, with the reason.
  await page.click('#show-add-document');
  const form = page.locator('#add-document');
  await form.locator('input[name="document[kind]"]').fill('Passaporte');
  await form.locator('input[name="document[owner_name]"]').fill('Pessoa Teste');
  await form.locator('input[name="document[valid_until]"]').fill('2030-05-10');
  await form.locator('input[name="document[physical_location]"]').fill('Pasta azul, porta-luvas');
  await flip.step('document-form');
  await form.getByText('Salvar').click();
  await expect(form).toContainText('vence antes do dia 2, um dia de fronteira que o exige');
  await form.locator('input[name="document[valid_until]"]').scrollIntoViewIfNeeded();
  await flip.step('document-expires-too-early');

  await form.locator('input[name="document[valid_until]"]').fill('2031-01-31');
  await form.getByText('Salvar').click();
  const passport = page.locator('#document-list > li').first();
  await expect(passport).toContainText('Passaporte · Pessoa Teste');
  await expect(passport).toContainText('válido até 31/01/2031');
  await expect(passport).toContainText('cópia em papel: Pasta azul, porta-luvas');
  await expect(gaps).toHaveCount(0);
  await flip.step('document-saved');

  // Insurance is required too and missing: the health board says so.
  await page.click(`#show-add-requirement-${border}`);
  await page.fill(`#add-requirement-${border} input[name="requirement[document_kind]"]`, 'Seguro');
  await page.locator(`#add-requirement-${border}`).getByText('Salvar').click();
  await expect(gaps).toHaveText('Seguro: nenhum documento deste tipo');
  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll
  if (testInfo.project.name === 'phone') await expectFingerSized(page);
  await shot(page, testInfo, 'trip-documents');
  await nightShot(page, testInfo, 'trip-documents');

  const tripUrl = page.url();
  await page.goto('/health');
  await liveReady(page);
  const board = page.locator('#document-gaps');
  await expect(board.locator('li', { hasText: name })).toContainText('Seguro: nenhum documento deste tipo');
  await board.scrollIntoViewIfNeeded();
  await flip.step('health-board');
  await shot(page, testInfo, 'health-document-gaps');

  // Leave no gap behind for the health board journeys that run later.
  await page.goto(tripUrl);
  await liveReady(page);
  let asked = null;
  page.once('dialog', (d) => {
    asked = d.message();
    d.accept();
  });
  await requirements.getByRole('button', { name: 'Remover Seguro' }).click();
  await expect(gaps).toHaveCount(0);
  expect(asked).toBe('Remover Seguro?');
});
