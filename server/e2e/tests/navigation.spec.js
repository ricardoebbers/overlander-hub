// Getting around (#157). On a phone the owner's pages are one tap away in a bar
// at the bottom, the header takes one line and nothing hides behind the bar;
// people is reached from account. On a laptop the same links sit in one row at
// the top. The current page is announced (aria-current), and so is the chosen
// theme (aria-pressed), through LiveView's updates and on the next page.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, useLook } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

test('the owner reaches every page from the navigation', async ({ page }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  const nav = page.locator('nav');
  const current = nav.locator('[aria-current="page"]');
  const flip = flipbook(page, testInfo, 'navigation');

  await page.goto('/');
  await liveReady(page);
  await expect(current).toHaveText('Início');
  await flip.step('home');

  for (const [label, path] of [['Hoje', '/today'], ['Saúde', '/health'], ['Alertas', '/alerts'], ['Viagens', '/trips'], ['Conta', '/account']]) {
    await nav.getByRole('link', { name: label, exact: true }).click();
    await expect(page).toHaveURL(new RegExp(`${path}$`));
    await liveReady(page);
    await expect(current).toHaveText(label);
    await flip.step(path.slice(1));
  }

  // The page itself, the bar and the theme buttons all fit a finger.
  if (phone) await expectFingerSized(page);

  // A long page scrolls clear of the bar: its last control ends above it.
  const header = await page.getByRole('banner').boundingBox();
  const bar = await nav.locator('ul').boundingBox();
  if (phone) {
    // On the bottom edge (innerHeight: a page wider than the phone zooms out).
    expect(Math.round(bar.y + bar.height)).toBe(await page.evaluate(() => window.innerHeight));
    expect(header.height).toBeLessThan(80);
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    const signOut = await page.getByRole('link', { name: 'Sair' }).boundingBox();
    expect(signOut.y + signOut.height).toBeLessThanOrEqual(bar.y);
    await flip.step('account-end-clear-of-bar');
  } else {
    // One row at the top.
    expect(header.height).toBeLessThan(80);
    expect(bar.y).toBeGreaterThanOrEqual(header.y);
    expect(bar.y + bar.height).toBeLessThanOrEqual(header.y + header.height);
  }

  // People: from account on a phone, from the top bar on a laptop.
  await page.locator('#account').getByRole('link', { name: 'Pessoas e convites' }).click();
  await expect(page).toHaveURL(/\/people$/);
  await liveReady(page);
  if (phone) {
    await expect(nav.getByRole('link', { name: 'Pessoas', exact: true })).toBeHidden();
  } else {
    await expect(current).toHaveText('Pessoas');
  }
  await flip.step('people');

  // A trip page counts as trips.
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(sampleTrip(`Viagem da navegação (${testInfo.project.name})`)));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await expect(current).toHaveText('Viagens');

  if (phone) {
    for (const [name, path] of [['health', '/health'], ['trips', '/trips']]) {
      await page.goto(path);
      await liveReady(page);
      for (const look of ['day', 'night']) {
        await useLook(page, look);
        await shot(page, testInfo, `navigation-${name}-${look}`);
        await flip.step(`${name}-${look}`);
      }
    }
    await useLook(page, 'day');
  } else {
    await page.goto('/health');
    await liveReady(page);
    await shot(page, testInfo, 'navigation-health-day');
  }

  // The chosen theme and the current page stay announced while LiveView
  // patches the page (a new name changes the scope the layout reads) and on
  // the next page.
  await page.goto('/account');
  await liveReady(page);
  await expect(page.getByRole('button', { name: 'Tema do sistema', pressed: true })).toBeVisible();
  await page.getByRole('button', { name: 'Tema noturno' }).click();
  await expect(page.getByRole('button', { name: 'Tema noturno', pressed: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Tema do sistema', pressed: false })).toBeVisible();
  const nameField = page.locator('#name-form input[name="account[name]"]');
  const updated = page.locator('#flash-info');
  const name = await nameField.inputValue();
  for (const next of [`${name} Teste`, name]) {
    await nameField.fill(next);
    await page.locator('#name-form button').click();
    await expect(updated).toContainText('Nome atualizado.');
    await updated.click(); // dismissed, so the next save shows it again
    await expect(updated).toBeHidden();
    await expect(page.getByRole('button', { name: 'Tema noturno', pressed: true })).toBeVisible();
    await expect(current).toHaveText('Conta');
  }
  await nav.getByRole('link', { name: 'Viagens', exact: true }).click();
  await expect(page).toHaveURL(/\/trips$/);
  await liveReady(page);
  await expect(page.getByRole('button', { name: 'Tema noturno', pressed: true })).toBeVisible();
  await flip.step('night-kept-on-next-page');
  await page.getByRole('button', { name: 'Tema do sistema' }).click();
  await expect(page.getByRole('button', { name: 'Tema do sistema', pressed: true })).toBeVisible();
});

function sampleTrip(name) {
  const ocean = { lat: -30.5, lon: -20.25 };
  return {
    schema_version: '0.3.0',
    trip: {
      name,
      departure_date: '2030-05-10',
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        {
          index: 1,
          title: 'Saída',
          legs: [
            {
              name: 'Trecho 1',
              stops: [
                { name: 'Ponto A', kind: 'start', location: ocean },
                { name: 'Ponto B', kind: 'end', location: ocean },
              ],
            },
          ],
        },
      ],
    },
  };
}
