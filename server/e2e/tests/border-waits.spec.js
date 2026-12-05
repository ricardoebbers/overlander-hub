// Border waits (#121): a border day names the countries it leaves and enters
// and shows its expected wait in words and colour, with the reasons; the
// owner keeps the holiday calendar it counts on the trip page; the page
// suggests the nearest quieter departures and what each moves, and moving
// the departure updates the estimate. On desktop and phone. Made-up
// countries ("País A", "País B") and a made-up holiday only.
// March 2030 starts on a Friday: the departure, Thu 14, puts day 2 on Fri 15.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, statusShots } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

test('a border day shows its expected wait, from a calendar the owner keeps, and quieter departures', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'border-waits');
  const phone = testInfo.project.name === 'phone';

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com fronteiras (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2030-03-14');
  await page.selectOption('#new-trip-form select[name="trip[time_zone]"]', 'Etc/UTC');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 3; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [, day2] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  const wait = page.locator(`#border-wait-${day2}`);
  const level = page.locator(`#border-wait-level-${day2}`);

  // Day 2 becomes a border day between two countries.
  await page.locator(`#actions-day-${day2}`).getByRole('button', { name: 'Editar' }).click();
  const dayForm = page.locator(`#edit-day-${day2}`);
  await dayForm.locator('input[type="checkbox"][name="day[is_border_day]"]').check();
  await dayForm.locator('[name="day[leaving_country]"]').fill('País A');
  await dayForm.locator('[name="day[entering_country]"]').fill('País B');
  await dayForm.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, `#edit-day-${day2}`);
  await flip.step('countries-on-the-border-day');
  await dayForm.getByText('Salvar').click();

  // A Friday, and no holidays yet: medium, saying why.
  await expect(level).toHaveAttribute('data-level', 'medium');
  await expect(wait).toContainText('Espera média');
  await expect(wait).toContainText('País A → País B');
  await expect(wait).toContainText('Sexta-feira');
  await expect(wait).toContainText('Estimativa · calendário de feriados ainda não conferido');
  await wait.scrollIntoViewIfNeeded();
  await flip.step('a-friday-is-medium');

  // The owner adds a public holiday of País B on that Friday.
  await expect(page.locator('#border-wait-rule')).toContainText('Um dia de fronteira começa como espera curta.');
  await page.click('#show-add-holiday');
  const form = page.locator('#add-holiday');
  await form.locator('[name="holiday[country]"]').fill('País B');
  await form.locator('select[name="holiday[kind]"]').selectOption('public');
  await form.locator('[name="holiday[name]"]').fill('Feriado Teste');
  await form.locator('[name="holiday[starts_on]"]').fill('2030-03-15');
  await form.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, '#add-holiday');
  await flip.step('holiday-form');
  await form.getByText('Salvar').click();
  await expect(page.locator('#holiday-list > li')).toHaveText([/País B · Feriado · Feriado Teste · 15\/03\/2030/]);

  // The calendar was checked today.
  await page.fill('#holidays-checked-form input[name="trip[holidays_checked_on]"]', '2026-11-20');
  await page.locator('#holidays-checked-form').getByText('Salvar').click();
  await expect(wait).toContainText('Estimativa · calendário de feriados conferido em 20/11/2026');

  // Now long: a holiday in the country entered.
  await expect(level).toHaveAttribute('data-level', 'long');
  await expect(wait).toContainText('Espera longa');
  await expect(wait).toContainText('Feriado em País B: Feriado Teste');
  await wait.scrollIntoViewIfNeeded();
  await flip.step('long-on-a-holiday');
  await statusShots(page, testInfo, 'border-wait-long');

  // The nearest quieter departures, and what each moves; nothing changes on its own.
  const earlier = page.locator('#border-wait-earlier');
  const later = page.locator('#border-wait-later');
  await expect(earlier).toContainText('2 dias antes: partida ter 12/03/2030');
  await expect(earlier.locator('#border-wait-earlier-day-2')).toContainText('sex 15/03');
  await expect(earlier.locator('#border-wait-earlier-day-2')).toContainText('qua 13/03');
  await expect(earlier.locator('#border-wait-earlier-day-2')).toContainText('Espera curta');
  // Sat and Sun after a Friday holiday are a long weekend; Mon 18 is the day after it ends.
  await expect(later).toContainText('4 dias depois: partida seg 18/03/2030');
  await page.locator('#border-wait-suggestions').scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, '#border-waits');
  await flip.step('quieter-departures');
  await shot(page, testInfo, 'border-waits');
  await expect(level).toHaveAttribute('data-level', 'long');

  // The owner takes the earlier one: the border day moves to Wed 13, short.
  await page.click('#edit-trip');
  await page.fill('#trip-form input[name="trip[departure_date]"]', '2030-03-12');
  await page.locator('#trip-form').getByText('Salvar').click();
  await expect(level).toHaveAttribute('data-level', 'short');
  await expect(wait).toContainText('Espera curta');
  await expect(wait).toContainText('Nenhum dia da semana movimentado nem feriado nesta data.');
  await expect(page.locator('#border-wait-quiet')).toBeVisible();
  await wait.scrollIntoViewIfNeeded();
  await flip.step('departure-moved-short');
  if (phone) await expectFingerSized(page, `#border-wait-${day2}`);

  // The printout says it too.
  await page.emulateMedia({ media: 'print' });
  await expect(page.locator(`#itinerary-wait-${day2}`)).toContainText('Espera prevista na fronteira: Espera curta');
  await flip.step('printout');
  await page.emulateMedia({ media: 'screen' });
});
