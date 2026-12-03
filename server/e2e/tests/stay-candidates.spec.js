// Candidate stays (#120): two places compared for one night, one marked as a
// favourite and seen alone, picked as the day's stay, then the other picked
// instead. On desktop and phone. Made-up places in open ocean and example
// links only; the Booking.com link is never opened. Map tiles are a plain
// sea-blue tile served in the browser.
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

test('compare candidate stays, favourite one, pick one and then another', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'stay-candidates');
  const phone = testInfo.project.name === 'phone';

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com candidatas (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2030-05-10');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 2; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [first] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  const section = page.locator('#stay-candidates');
  const dayGroup = page.locator(`#candidates-day-${first}`);
  await expect(page.locator(`#candidates-stay-${first}`)).toHaveText('Nenhuma hospedagem escolhida');

  // First candidate: two nights, the figures to compare, a supermarket nearby.
  await page.click(`#show-add-candidate-${first}`);
  const form = page.locator(`#add-candidate-${first}`);
  await expect(page.locator(`#picker-add-candidate-${first}-map`)).toBeVisible();
  await form.locator('input[name="stay_candidate[name]"]').fill('Pousada Teste');
  await form.locator('input[name="stay_candidate[coordinates]"]').fill('-30.5, -20.25');
  await form.locator('input[name="stay_candidate[booking_url]"]').fill('https://www.booking.com/hotel/xx/pousada-teste.html');
  await form.locator('input[name="stay_candidate[nights]"]').fill('2');
  await form.locator('input[name="stay_candidate[price_per_night]"]').fill('250');
  await form.locator('input[name="stay_candidate[currency]"]').fill('BRL');
  await form.locator('input[name="stay_candidate[rating]"]').fill('8.7');
  await form.locator('input[name="stay_candidate[reviews]"]').fill('120');
  await form.locator('input[name="stay_candidate[checked_on]"]').fill('2030-03-01');
  await form.locator('input[name="stay_candidate[pet_policy]"]').fill('Aceita, até 10 kg');
  await form.locator('input[name="stay_candidate[parking]"]').fill('Coberto');
  await form.locator('input[name="stay_candidate[centre_km]"]').fill('1.2');
  await form.locator('input[type="checkbox"][name="stay_candidate[air_conditioning]"]').check();
  await page.click(`#add-candidate-${first}-add-supermarket`);
  await form.locator('input[name="stay_candidate[supermarkets][0][name]"]').fill('Mercado Teste');
  await form.locator('input[name="stay_candidate[supermarkets][0][coordinates]"]').fill('-30.501, -20.249');
  await form.locator('input[name="stay_candidate[supermarkets][0][walk_m]"]').fill('350');
  await flip.step('candidate-form');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);

  const pousada = dayGroup.locator('li', { hasText: 'Pousada Teste' }).first();
  const pousadaId = (await pousada.getAttribute('id')).replace('candidate-', '');
  await expect(page.locator(`#candidate-figures-${pousadaId}`)).toHaveText(
    '2 noites · nota 8.7 (120 avaliações) · 250 BRL por noite · 1.2 km do centro · ar-condicionado',
  );
  // The night's dates go into the Booking.com link.
  await expect(page.locator(`#candidate-link-${pousadaId}`)).toHaveAttribute(
    'href',
    'https://www.booking.com/hotel/xx/pousada-teste.html?checkin=2030-05-10&checkout=2030-05-12',
  );
  await expect(page.locator(`#candidate-supermarkets-${pousadaId} a`)).toHaveAttribute('href', /travelmode=walking/);

  // Second candidate: a plain link to a site the editor does not know.
  await page.click(`#show-add-candidate-${first}`);
  await form.locator('input[name="stay_candidate[name]"]').fill('Hotel Teste');
  await form.locator('input[name="stay_candidate[coordinates]"]').fill('-31, -21');
  await form.locator('input[name="stay_candidate[booking_url]"]').fill('https://example.com/hotel-teste');
  await form.locator('input[name="stay_candidate[price_per_night]"]').fill('310');
  await form.locator('input[name="stay_candidate[currency]"]').fill('BRL');
  await form.getByText('Salvar').click();
  await expect(form).toHaveCount(0);
  const hotel = dayGroup.locator('li', { hasText: 'Hotel Teste' }).first();
  const hotelId = (await hotel.getAttribute('id')).replace('candidate-', '');
  await expect(page.locator(`#candidate-link-${hotelId}`)).toHaveAttribute('href', 'https://example.com/hotel-teste');
  await section.scrollIntoViewIfNeeded();
  await flip.step('two-candidates');

  // The Hotel is the favourite: it comes first, and alone with "favourites only".
  await page.click(`#candidate-favourite-${hotelId}`);
  await expect(page.locator(`#candidate-favourite-${hotelId}`)).toHaveAttribute('aria-pressed', 'true');
  await expect(dayGroup.locator('ul > li').first()).toHaveId(`candidate-${hotelId}`);
  await page.click('#candidates-favourites-only');
  await expect(page.locator(`#candidate-${pousadaId}`)).toHaveCount(0);
  await expect(page.locator(`#candidate-${hotelId}`)).toBeVisible();
  await section.scrollIntoViewIfNeeded();
  await flip.step('favourites-only');
  await page.click('#candidates-favourites-only');
  await expect(page.locator(`#candidate-${pousadaId}`)).toBeVisible();

  // Picking the Pousada makes it day 1's stay, two nights.
  await page.click(`#candidate-pick-${pousadaId}`);
  await expect(page.locator(`#candidate-chosen-${pousadaId}`)).toHaveText('Hospedagem escolhida');
  await expect(page.locator(`#candidates-stay-${first}`)).toHaveText('Hospedagem: Pousada Teste');
  await expect(page.locator(`#day-${first}`)).toContainText('2 noites, check-out Dia 3');
  await section.scrollIntoViewIfNeeded();
  await flip.step('first-picked');

  // Picking the Hotel instead asks first, then replaces the stay; both stay listed.
  let asked = null;
  page.once('dialog', (d) => {
    asked = d.message();
    d.accept();
  });
  await page.click(`#candidate-pick-${hotelId}`);
  await expect(page.locator(`#candidate-chosen-${hotelId}`)).toBeVisible();
  expect(asked).toBe(
    'Substituir a hospedagem Pousada Teste por Hotel Teste? Os horários de check-in e check-out são apagados.',
  );
  await expect(page.locator(`#candidates-stay-${first}`)).toHaveText('Hospedagem: Hotel Teste');
  await expect(page.locator(`#day-${first}`)).toContainText('1 noite, check-out Dia 2');
  await expect(page.locator(`#candidate-pick-${pousadaId}`)).toBeVisible();
  await section.scrollIntoViewIfNeeded();
  const width = await page.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  expect(width.scroll).toBeLessThanOrEqual(width.inner); // no sideways scroll
  await flip.step('another-picked');
  if (phone) await expectFingerSized(page);
  await shot(page, testInfo, 'stay-candidates');
  await nightShot(page, testInfo, 'stay-candidates');
});
