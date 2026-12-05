// Sun times and driving in the dark (#113): a driving day shows dawn, sunrise,
// sunset and dusk at its first and last stop, worked out on the server, and
// warns in words and colour when its driving hours start before first light
// or end after dark. A made-up stop in the Gulf of Guinea (0°, 0°) on the
// March equinox, in UTC: dawn 05:44, sunrise 06:04, sunset 18:11, dusk 18:31.
// On desktop and phone.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

// Frames show the day's sun times in the middle of the screen, phone included.
const centre = (locator) => locator.evaluate((el) => el.scrollIntoView({ block: 'center' }));

test('a driving day warns when its hours run in the dark', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'daylight');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem ao amanhecer (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2026-03-20');
  await page.selectOption('#new-trip-form select[name="trip[time_zone]"]', 'Etc/UTC');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#add-day');
  await expect(page.locator('#days > li')).toHaveCount(1);
  const day = await page.locator('#days > li').first().getAttribute('data-id');
  const daylight = page.locator(`#daylight-${day}`);

  // A leg without stops: no sun times yet, and the day says why.
  await page.click(`#show-add-leg-${day}`);
  await page.fill(`#add-leg-${day} input[name="leg[name]"]`, 'Trecho 1');
  await page.locator(`#add-leg-${day}`).getByText('Salvar').click();
  await expect(daylight).toContainText('ainda não têm paradas');
  await flip.step('no-stops');

  const leg = await page.locator(`#legs-${day} > li`).first().getAttribute('data-id');
  await page.click(`#show-add-stop-${leg}`);
  await page.fill(`#add-stop-${leg} input[name="stop[name]"]`, 'Ponto A');
  await page.fill(`#add-stop-${leg} input[name="stop[coordinates]"]`, '0.0, 0.0');
  await page.locator(`#add-stop-${leg}`).getByText('Adicionar parada').click();
  await expect(daylight).toContainText(
    'Ponto A: amanhecer 05:44 · nascer do sol 06:04 · pôr do sol 18:11 · anoitecer 18:31',
  );
  await expect(daylight).toContainText('não tem horário de direção');
  await expect(daylight).toContainText('precisão de um ou dois minutos');
  await centre(daylight);
  await flip.step('sun-times');

  // Driving from 05:00 to 19:00 starts before dawn and ends after dusk.
  await page.locator(`#actions-day-${day}`).getByText('Editar').click();
  const form = page.locator(`#edit-day-${day}`);
  await form.locator('input[name="day[drive_start]"]').fill('05:00');
  await form.locator('input[name="day[drive_end]"]').fill('19:00');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  const dark = page.locator(`#daylight-${day}-dark`);
  await expect(dark).toContainText('Direção no escuro');
  await expect(dark).toContainText('44 minutos de direção antes do amanhecer');
  await expect(dark).toContainText('29 minutos de direção depois de escurecer');
  await centre(daylight);
  await flip.step('dark-driving-warning');
  await shot(page, testInfo, 'daylight-dark-driving');

  // Hours within daylight: the warning goes away.
  await page.locator(`#actions-day-${day}`).getByText('Editar').click();
  await form.locator('input[name="day[drive_start]"]').fill('06:00');
  await form.locator('input[name="day[drive_end]"]').fill('18:00');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await expect(dark).toHaveCount(0);
  await expect(page.locator(`#driving-${day}`)).toHaveText('Na estrada 06:00–18:00');
  await centre(daylight);
  await flip.step('daylight-hours');
});
