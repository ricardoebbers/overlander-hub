// Trip travellers (#106): with nobody listed, one passport meets a border day
// that requires passports; once two people are listed, the day shows the one
// who has none. On desktop and phone. Made-up data only.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

test('travellers and who lacks a document on a border day', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'trip-travellers');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com viajantes (${testInfo.project.name})`);
  // Far ahead, so the border day is still to come.
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2030-05-10');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#add-day');
  await expect(page.locator('#days > li')).toHaveCount(1);
  const border = await page.locator('#days > li').first().getAttribute('data-id');

  // Day 1 crosses a border and requires a passport; Pessoa Teste has one.
  await page.locator(`#actions-day-${border}`).getByText('Editar').click();
  await page.check(`#edit-day-${border} input[type="checkbox"][name="day[is_border_day]"]`);
  await page.locator(`#edit-day-${border}`).getByText('Salvar').click();
  await page.click(`#show-add-requirement-${border}`);
  await page.fill(`#add-requirement-${border} input[name="requirement[document_kind]"]`, 'Passaporte');
  await page.locator(`#add-requirement-${border}`).getByText('Salvar').click();
  await page.click('#show-add-document');
  const documentForm = page.locator('#add-document');
  await documentForm.locator('input[name="document[kind]"]').fill('Passaporte');
  await documentForm.locator('input[name="document[owner_name]"]').fill('Pessoa Teste');
  await documentForm.getByText('Salvar').click();
  await expect(page.locator('#document-list > li')).toHaveCount(1);

  // Nobody listed: any passport meets the day.
  const travellers = page.locator('#travellers');
  const gaps = page.locator(`#requirement-gaps-${border}`);
  await expect(travellers).toContainText('Ninguém na lista ainda');
  await expect(gaps).toHaveCount(0);
  await travellers.scrollIntoViewIfNeeded();
  await flip.step('no-travellers');

  for (const name of ['Pessoa Teste', 'Pessoa Dois']) {
    await page.click('#show-add-traveller');
    const form = page.locator('#add-traveller');
    await form.locator('select[name="traveller[type]"]').selectOption('person');
    await form.locator('input[name="traveller[name]"]').fill(name);
    if (name === 'Pessoa Dois') await flip.step('traveller-form');
    await form.getByText('Salvar').click();
    await expect(page.locator('#traveller-list > li', { hasText: name })).toBeVisible();
  }
  await expect(page.locator('#traveller-list > li')).toHaveCount(2);
  await travellers.scrollIntoViewIfNeeded();
  await flip.step('travellers-added');

  // The border day now names the one without a passport.
  await expect(gaps).toHaveText('Passaporte: falta para Pessoa Dois');
  await gaps.scrollIntoViewIfNeeded();
  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll
  await flip.step('border-day-gap-for-traveller');
  if (testInfo.project.name === 'phone') await expectFingerSized(page);
  await shot(page, testInfo, 'trip-travellers');

  // Leave no gap behind for the health board journeys that run later.
  // Removing asks first.
  let asked = null;
  page.once('dialog', (d) => {
    asked = d.message();
    d.accept();
  });
  await page.getByRole('button', { name: 'Remover Pessoa Dois' }).click();
  await expect(page.locator('#traveller-list > li')).toHaveCount(1);
  expect(asked).toBe('Remover Pessoa Dois?');
  await expect(gaps).toHaveCount(0);
});
