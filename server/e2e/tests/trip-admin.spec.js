// Trip admin (#9): a border day, a stay of two nights with its check-out day,
// a second stay that would share a night (refused), and the trip's contacts.
// On desktop and phone. Map tiles are a plain sea-blue tile served in the browser.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

const SEA_TILE = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYdfk+AASHAl0vf30xAAAAAElFTkSuQmCC',
  'base64',
);

test.beforeEach(async ({ page }) => {
  await page.route('https://tile.openstreetmap.org/**', (route) =>
    route.fulfill({ contentType: 'image/png', body: SEA_TILE }),
  );
});

test('border day, lodgings and contacts', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'lodgings-and-contacts');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com hospedagem (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2026-05-10');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 3; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [first, second, third] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // Day 3 crosses a border.
  await page.locator(`#actions-day-${third}`).getByText('Editar').click();
  await page.check(`#edit-day-${third} input[type="checkbox"][name="day[is_border_day]"]`);
  await flip.step('border-day-form');
  await page.locator(`#edit-day-${third}`).getByText('Salvar').click();
  await expect(page.locator(`#border-day-${third}`)).toHaveText('Dia de fronteira');
  await flip.step('border-day-marked');

  // Two nights from day 1: check-out falls on day 3.
  await page.click(`#show-add-lodging-${first}`);
  const form = page.locator(`#add-lodging-${first}`);
  await form.locator('input[name="lodging[name]"]').fill('Pousada Teste');
  await form.locator('input[name="lodging[coordinates]"]').fill('-30.5, -20.25');
  await form.locator('input[name="lodging[nights]"]').fill('2');
  await form.locator('input[name="lodging[check_in]"]').fill('14:00');
  await form.locator('input[name="lodging[check_out]"]').fill('11:00');
  await form.locator('input[name="lodging[phone]"]').fill('+00 (00) 0000-0000');
  await form.locator('input[name="lodging[booking_url]"]').fill('https://reservas.example.com/teste');
  await form.locator('input[name="lodging[parking]"]').fill('Coberto');
  await flip.step('lodging-form');
  await form.getByText('Salvar').click();
  const day1 = page.locator(`#day-${first}`);
  await expect(day1).toContainText('2 noites, check-out Dia 3 · ter 12/05 · check-in a partir das 14:00 · check-out até 11:00');
  await expect(day1.locator('a[href="tel:+000000000000"]')).toBeVisible();
  await expect(page.locator(`#show-add-lodging-${first}`)).toHaveCount(0);
  await flip.step('lodging-saved');

  // A stay on day 2 would share the second night: refused, with the reason.
  await page.click(`#show-add-lodging-${second}`);
  const clash = page.locator(`#add-lodging-${second}`);
  await clash.locator('input[name="lodging[name]"]').fill('Hotel Teste');
  await clash.locator('input[name="lodging[coordinates]"]').fill('-31, -21');
  await clash.getByText('Salvar').click();
  await expect(clash).toContainText('divide noites com a hospedagem que começa no dia 1');
  await clash.locator('input[name="lodging[nights]"]').scrollIntoViewIfNeeded();
  await flip.step('overlap-refused');
  await clash.getByText('Cancelar').click();
  await expect(clash).toHaveCount(0);

  // Contacts.
  await expect(page.locator('#contacts')).toContainText('Nenhum contato ainda');
  await page.click('#show-add-contact');
  await page.fill('#add-contact input[name="contact[name]"]', 'Pessoa Teste');
  await page.selectOption('#add-contact select[name="contact[category]"]', 'vet');
  await page.fill('#add-contact input[name="contact[phone]"]', '+00 0000 0000');
  await page.fill('#add-contact input[name="contact[city]"]', 'Cidade Teste');
  await flip.step('contact-form');
  await page.locator('#add-contact').getByText('Salvar').click();
  const contact = page.locator('#contact-list > li').first();
  await expect(contact).toContainText('Veterinário');
  await expect(contact).toContainText('Pessoa Teste');
  await expect(contact.locator('a[href="tel:+0000000000"]')).toBeVisible();
  await flip.step('contact-added');

  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll
  if (testInfo.project.name === 'phone') await expectFingerSized(page);
  await shot(page, testInfo, 'trip-lodgings-contacts');
  await nightShot(page, testInfo, 'trip-lodgings-contacts');
});
