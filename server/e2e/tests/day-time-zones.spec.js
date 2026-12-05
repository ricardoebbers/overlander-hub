// Time zones per day (#125): a day without its own zone uses the trip's and
// shows nothing more. A day that crosses into another zone says so, and its
// driving hours and check-in name the zone each is in; a day in another zone
// shows that zone. An unknown zone is refused. Made-up trip from Auckland to
// the Chatham Islands. On desktop and phone.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

test('the owner gives days their own time zones', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'day-time-zones');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com fusos (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2027-06-10');
  await page.fill('#new-trip-form input[name="trip[time_zone]"]', 'Pacific/Auckland');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 2; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [crossing, away] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // Day 1 drives 08:00–17:30 and ends in a stay that checks in at 15:00.
  await page.click(`#show-add-leg-${crossing}`);
  await page.fill(`#add-leg-${crossing} input[name="leg[name]"]`, 'Trecho 1');
  await page.locator(`#add-leg-${crossing}`).getByText('Salvar').click();
  await page.locator(`#actions-day-${crossing}`).getByText('Editar').click();
  let form = page.locator(`#edit-day-${crossing}`);
  await form.locator('input[name="day[drive_start]"]').fill('08:00');
  await form.locator('input[name="day[drive_end]"]').fill('17:30');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await page.click(`#show-add-lodging-${crossing}`);
  const lodging = page.locator(`#add-lodging-${crossing}`);
  await lodging.locator('input[name="lodging[name]"]').fill('Pousada Teste');
  await lodging.locator('input[name="lodging[coordinates]"]').fill('-40.5, -170.25');
  await lodging.locator('input[name="lodging[check_in]"]').fill('15:00');
  await lodging.getByText('Salvar').click();
  await expect(lodging).toHaveCount(0);

  // In the trip's zone: no badge, times without a zone.
  await expect(page.locator(`#day-zone-${crossing}`)).toHaveCount(0);
  await expect(page.locator(`#driving-${crossing}`)).toHaveText('Na estrada 08:00–17:30');
  await flip.step('trip-zone');
  await shot(page, testInfo, 'day-in-trip-zone');

  // An unknown zone is refused, with the reason.
  await page.locator(`#actions-day-${crossing}`).getByText('Editar').click();
  form = page.locator(`#edit-day-${crossing}`);
  await expect(form.locator('input[name="day[time_zone]"]')).toHaveAttribute('placeholder', 'Pacific/Auckland');
  await form.locator('input[name="day[end_time_zone]"]').fill('Pacific/Nowhere');
  await flip.step('zones-form');
  await form.getByText('Salvar').click();
  await expect(form).toContainText('não é um fuso IANA conhecido');
  await flip.step('unknown-zone-refused');

  // Day 1 crosses into Chatham: driving ends and check-in happen there.
  await form.locator('input[name="day[end_time_zone]"]').fill('Pacific/Chatham');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await expect(page.locator(`#day-zone-${crossing}`)).toHaveText('Cruza fusos horários: Pacific/Auckland → Pacific/Chatham');
  await expect(page.locator(`#driving-${crossing}`)).toHaveText('Na estrada 08:00 (Pacific/Auckland)–17:30 (Pacific/Chatham)');
  await expect(page.locator(`#day-${crossing}`)).toContainText('check-in a partir das 15:00 (Pacific/Chatham)');
  await flip.step('crossing-day');

  // Day 2 stays in Chatham.
  await page.locator(`#actions-day-${away}`).getByText('Editar').click();
  form = page.locator(`#edit-day-${away}`);
  await form.locator('input[name="day[time_zone]"]').fill('Pacific/Chatham');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await expect(page.locator(`#day-zone-${away}`)).toHaveText('Fuso horário: Pacific/Chatham');
  await expect(page.locator(`#day-zone-${away} .hero-globe-alt-mini`)).toBeVisible();
  await flip.step('day-in-another-zone');
  await shot(page, testInfo, 'day-time-zones');
});
