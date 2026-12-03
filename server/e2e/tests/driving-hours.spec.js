// Driving hours (#74): a day with a leg is on the road all day until the owner
// sets when its driving starts and ends; an end before the start is refused.
// Outside those hours, alerts use the parked rules; a rest day's form offers
// no hours. On desktop and phone.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

test('the owner sets a day\'s driving hours', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'driving-hours');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com horário (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2026-05-10');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 2; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [road, rest] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // A leg makes day 1 a driving day: on the road all day. Day 2 rests.
  await page.click(`#show-add-leg-${road}`);
  await page.fill(`#add-leg-${road} input[name="leg[name]"]`, 'Trecho 1');
  await page.locator(`#add-leg-${road}`).getByText('Salvar').click();
  await expect(page.locator(`#driving-${road}`)).toHaveText('Na estrada o dia todo');
  await expect(page.locator(`#driving-${rest}`)).toHaveCount(0);
  await flip.step('all-day');
  await shot(page, testInfo, 'driving-all-day');

  // An end before the start is refused, with the reason.
  await page.locator(`#actions-day-${road}`).getByText('Editar').click();
  const form = page.locator(`#edit-day-${road}`);
  await form.locator('input[name="day[drive_start]"]').fill('09:00');
  await form.locator('input[name="day[drive_end]"]').fill('08:00');
  await flip.step('hours-form');
  await form.getByText('Salvar').click();
  await expect(form).toContainText('deve ser depois do início');
  await flip.step('end-before-start-refused');

  await form.locator('input[name="day[drive_start]"]').fill('08:00');
  await form.locator('input[name="day[drive_end]"]').fill('17:30');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await expect(page.locator(`#driving-${road}`)).toHaveText('Na estrada 08:00–17:30');
  await flip.step('hours-saved');
  await shot(page, testInfo, 'driving-hours');
  await nightShot(page, testInfo, 'driving-hours');

  // A rest day has no driving: its form offers no hours.
  await page.locator(`#actions-day-${rest}`).getByText('Editar').click();
  const restForm = page.locator(`#edit-day-${rest}`);
  await expect(restForm).toBeVisible();
  await expect(restForm.locator('input[name="day[drive_start]"]')).toHaveCount(0);
  await flip.step('rest-day-form');
});
