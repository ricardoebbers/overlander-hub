// A day's leg from a Google Maps share link (#104), and the same link shared
// from the phone (#105), on desktop and phone.
// Nothing reaches Google: the server asks for short links at a fake short-link
// host on MAPS_SHORT_LINK_URL and searches names at a fake Nominatim on
// NOMINATIM_URL (run.sh sets both). Every link is made up, its places at sea.
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

// What the short links lead to: directions through a place given by name, a
// point given by coordinates and a place the address search cannot find.
const REDIRECTS = {
  '/FakeLinkE2E': 'https://www.google.com/maps/dir/Ilha+Atalho+Teste/-31.0,-21.0/Recife+Sumido+Teste/@-31,-21,8z/data=!4m2!4m1!3e0',
  '/FakeLinkAway': 'https://example.com/maps/dir/Ilha+Teste/Boia+Teste',
};
const PLACE = { place_id: 1, display_name: 'Ilha Atalho Teste, Oceano Atlântico', lat: '-30.5000000', lon: '-20.2500000' };

let fakeShortLinks;
let fakeNominatim;

function listen(server, env) {
  if (!process.env[env]) throw new Error(`${env} is not set; run the suite through e2e/run.sh`);
  return new Promise((resolve) => server.listen(Number(new URL(process.env[env]).port), '127.0.0.1', resolve));
}

test.beforeAll(async () => {
  fakeShortLinks = http.createServer((req, res) => {
    const location = REDIRECTS[req.url.split('?')[0]];
    if (location) res.writeHead(302, { location });
    else res.writeHead(404);
    res.end();
  });
  fakeNominatim = http.createServer((req, res) => {
    const query = new URL(req.url, 'http://fake').searchParams.get('q') || '';
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify(query === 'Ilha Atalho Teste' ? [PLACE] : []));
  });
  await listen(fakeShortLinks, 'MAPS_SHORT_LINK_URL');
  await listen(fakeNominatim, 'NOMINATIM_URL');
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeShortLinks.close(resolve));
  await new Promise((resolve) => fakeNominatim.close(resolve));
});

test('a Google Maps link becomes a leg after checking its stops; other links are refused', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const flip = flipbook(page, testInfo, 'maps-link');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem do link (${testInfo.project.name})`);
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#add-day');
  const day = await page.locator('#days > li').first().getAttribute('data-id');
  const box = `#maps-link-${day}`;

  await page.click(`#show-maps-link-${day}`);
  const link = page.locator(`${box}-link`);
  await expect(link).toBeVisible();
  if (phone) await expectFingerSized(page, box);
  await flip.step('paste-form');

  // Not a Google Maps link: refused before anything is requested.
  await link.fill('https://example.com/maps/dir/Ilha+Teste/Boia+Teste');
  await page.getByRole('button', { name: 'Ler o link' }).click();
  await expect(page.locator(`${box}-error`)).toContainText('Só links do Google Maps são aceitos');
  await flip.step('refused-not-google');

  // A short link that leads away from Google Maps is not followed.
  await link.fill('https://maps.app.goo.gl/FakeLinkAway');
  await page.getByRole('button', { name: 'Ler o link' }).click();
  await expect(page.locator(`${box}-error`)).toContainText('leva para fora do Google Maps');
  await flip.step('refused-away');

  await link.fill('https://maps.app.goo.gl/FakeLinkE2E?g_st=ic');
  await page.getByRole('button', { name: 'Ler o link' }).click();
  // Names are looked up one per second.
  await expect(page.locator(`${box}-preview`)).toBeVisible({ timeout: 15_000 });
  await expect(page.locator(`${box}-leg_name`)).toHaveValue('Ilha Atalho Teste → Recife Sumido Teste');
  await expect(page.locator(`${box}-stop-0_coordinates`)).toHaveValue('-30.5, -20.25');
  await expect(page.locator(`${box}-found-0`)).toContainText('Ilha Atalho Teste, Oceano Atlântico');
  await expect(page.locator(`${box}-stop-1_coordinates`)).toHaveValue('-31.0, -21.0');
  await expect(page.locator(`${box}-stop-2_coordinates`)).toHaveValue('');
  await expect(page.locator(`${box}-unplaced-2`)).toContainText('Não encontrado no mapa');
  // Nothing is saved before the owner confirms.
  await expect(page.locator(`#legs-${day} > li`)).toHaveCount(0);
  if (phone) await expectFingerSized(page, box);
  await page.locator(`${box}-preview`).scrollIntoViewIfNeeded();
  await flip.step('preview');

  // The point the search could not find is placed by hand, and renamed.
  await page.fill(`${box}-stop-2_name`, 'Farol Teste');
  await page.fill(`${box}-stop-2_coordinates`, '-32, -22');
  await page.locator(`${box}-row-2`).scrollIntoViewIfNeeded();
  await flip.step('point-edited');
  await shot(page, testInfo, 'maps-link-preview');

  await page.getByRole('button', { name: 'Salvar trecho' }).click();
  await expect(page.locator(box)).toHaveCount(0);
  const leg = page.locator(`#legs-${day} > li`);
  await expect(leg).toHaveCount(1);
  await expect(leg).toContainText('Ilha Atalho Teste → Recife Sumido Teste');
  const stops = leg.locator('ol > li');
  await expect(stops).toHaveCount(3);
  await expect(stops.nth(0)).toContainText('Ilha Atalho Teste');
  await expect(stops.nth(1)).toContainText('-31.0,-21.0');
  await expect(stops.nth(2)).toContainText('Farol Teste');
  await expect(stops.nth(2).locator('a[href*="mlat=-32"]')).toBeVisible();
  await leg.scrollIntoViewIfNeeded();
  await flip.step('leg-saved');
  await shot(page, testInfo, 'maps-link-saved');
});

// The iPhone's share sheet runs a Shortcut that opens /trips/share with the
// link; the owner picks the trip and the day there. Signed out, the passkey
// brings them back to the same shared link.
test('a link shared from the phone goes to the trip and day the owner picks, also after signing in', async ({ page, context }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const flip = flipbook(page, testInfo, 'share-maps-link');
  const shared = `/trips/share?url=${encodeURIComponent('https://maps.app.goo.gl/FakeLinkE2E?g_st=ic')}`;
  const tripName = `Viagem compartilhada (${testInfo.project.name})`;

  // A trip with two days to choose from.
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', tripName);
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  const tripPath = new URL(page.url()).pathname;
  await liveReady(page);
  await page.click('#add-day');
  await expect(page.locator('#days > li')).toHaveCount(1);
  await page.click('#add-day');
  await expect(page.locator('#days > li')).toHaveCount(2);
  const [firstDay, secondDay] = await page.locator('#days > li').evaluateAll((days) => days.map((d) => d.dataset.id));

  // What the Shortcut opens: the link's stops, read without pasting anything.
  await page.goto(shared);
  await liveReady(page);
  // Names are looked up one per second.
  await expect(page.locator('#share-link-preview')).toBeVisible({ timeout: 15_000 });
  await expect(page.locator('#share-link-leg_name')).toHaveValue('Ilha Atalho Teste → Recife Sumido Teste');
  await expect(page.locator('#share-link-stop-0_coordinates')).toHaveValue('-30.5, -20.25');
  await expect(page.locator('#share-link-unplaced-2')).toContainText('Não encontrado no mapa');
  await flip.step('shared-link-read');

  const tripSelect = page.locator('#share-pick select[name="pick[trip_id]"]');
  const daySelect = page.locator('#share-pick select[name="pick[day_id]"]');
  await tripSelect.selectOption({ label: tripName });
  await expect(daySelect.locator(`option[value="${secondDay}"]`)).toHaveCount(1);
  await daySelect.selectOption(secondDay);
  await expect(daySelect).toHaveValue(secondDay);
  // The point the search could not find is placed by hand. (Leaving it out
  // would make the same two points as the road-figures journey's leg, whose
  // road the router would then reuse.)
  await page.fill('#share-link-stop-2_coordinates', '-33, -23');
  if (phone) await expectFingerSized(page, '#share');
  await flip.step('trip-and-day-chosen');
  await shot(page, testInfo, 'share-maps-link');

  await page.getByRole('button', { name: 'Salvar trecho' }).click();
  await expect(page).toHaveURL(new RegExp(`${tripPath}$`));
  await expect(page.locator('#flash-info')).toContainText('Trecho criado');
  const leg = page.locator(`#legs-${secondDay} > li`);
  await expect(leg).toHaveCount(1);
  await expect(leg.locator('ol > li')).toHaveCount(3);
  await expect(page.locator(`#legs-${firstDay} > li`)).toHaveCount(0);
  await leg.scrollIntoViewIfNeeded();
  await flip.step('leg-saved-on-chosen-day');

  // Signed out by dropping the cookies (signing out would end the owner
  // session the other journeys share); a passkey on this browser signs in.
  await addVirtualAuthenticator(context, page);
  await page.goto('/account');
  await liveReady(page);
  await page.fill('#add-passkey-form input[name="passkey[label]"]', `Navegador do atalho (${testInfo.project.name})`);
  await page.click('#add-passkey-form button');
  await expect(page.locator('#flash-info')).toContainText('Passkey adicionada');
  await context.clearCookies();

  await page.goto(shared);
  await expect(page).toHaveURL(/\/sign-in$/);
  await liveReady(page);
  await flip.step('signed-out-sign-in');
  await page.click('#login-button');
  await expect(page).toHaveURL((url) => url.pathname + url.search === shared);
  await expect(page.locator('#share-link-preview')).toBeVisible({ timeout: 15_000 });
  await flip.step('back-on-shared-link');
});
