// Driving hours (#74): a day with a leg is on the road all day until the owner
// sets when its driving starts and ends; an end before the start is refused.
// Outside those hours, alerts use the parked rules; a rest day's form offers
// no hours. A day that crosses time zones, accepted while the departure is
// undecided, is flagged when a departure across a DST change makes its driving
// end before it starts (#135). On desktop and phone.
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

// Pacific/Tarawa keeps UTC+12 all year; Pacific/Auckland is UTC+13 in its
// summer, UTC+12 in its winter. An undecided departure checks the hours on
// today's offsets, so the day starts in the zone that is ahead today, its
// driving lasts 30 minutes now, and the departure falls in Auckland's other
// season, where it ends 30 minutes before it starts (as `dst_crossing_day/0`
// in the unit tests).
function dstCrossingDay() {
  // Read, like the server, near 08:00 in Auckland on today's UTC date: 19:30 UTC
  // the day before (DST changes there happen at 02:00 or 03:00).
  const now = new Date();
  const morning = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()) - 4.5 * 3600e3);
  const offset = new Intl.DateTimeFormat('en', { timeZone: 'Pacific/Auckland', timeZoneName: 'longOffset' })
    .formatToParts(morning)
    .find((p) => p.type === 'timeZoneName').value;
  return offset === 'GMT+13:00'
    ? { from: 'Pacific/Auckland', to: 'Pacific/Tarawa', end: '07:30', departure: '2027-07-15' }
    : { from: 'Pacific/Tarawa', to: 'Pacific/Auckland', end: '08:30', departure: '2027-01-15' };
}

test('a crossing day whose driving a departure turns around is flagged', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'driving-hours-crossing');
  const crossing = dstCrossingDay();

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem sem data (${testInfo.project.name})`);
  await page.selectOption('#new-trip-form select[name="trip[time_zone]"]', 'Pacific/Tarawa');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#add-day');
  await expect(page.locator('#days > li')).toHaveCount(1);
  const day = await page.locator('#days > li').getAttribute('data-id');
  await page.click(`#show-add-leg-${day}`);
  await page.fill(`#add-leg-${day} input[name="leg[name]"]`, 'Trecho 1');
  await page.locator(`#add-leg-${day}`).getByText('Salvar').click();

  // Without a date, 30 minutes of driving across the zones is accepted.
  await page.locator(`#actions-day-${day}`).getByText('Editar').click();
  const form = page.locator(`#edit-day-${day}`);
  await form.locator('select[name="day[time_zone]"]').selectOption(crossing.from);
  await form.locator('select[name="day[end_time_zone]"]').selectOption(crossing.to);
  await form.locator('input[name="day[drive_start]"]').fill('08:00');
  await form.locator('input[name="day[drive_end]"]').fill(crossing.end);
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await expect(page.locator(`#driving-${day}`)).toHaveText(
    `Na estrada 08:00 (${crossing.from})–${crossing.end} (${crossing.to})`,
  );
  await expect(page.locator(`#driving-reversed-${day}`)).toHaveCount(0);
  await flip.step('crossing-accepted');

  // The departure falls across a DST change: driving now ends before it starts.
  await page.click('#edit-trip');
  await page.fill('#trip-form input[name="trip[departure_date]"]', crossing.departure);
  await page.locator('#trip-form').getByText('Salvar').click();
  await expect(page.locator('#trip-form')).toHaveCount(0);
  const flag = page.locator(`#driving-reversed-${day}`);
  await expect(flag).toContainText('a direção termina antes de começar');
  await flag.scrollIntoViewIfNeeded();
  await flip.step('crossing-flagged');
  await shot(page, testInfo, 'driving-crossing-flagged');

  // New hours clear the flag.
  await page.locator(`#actions-day-${day}`).getByText('Editar').click();
  await form.locator('input[name="day[drive_end]"]').fill('17:30');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  await expect(flag).toHaveCount(0);
  await flip.step('crossing-fixed');
});
