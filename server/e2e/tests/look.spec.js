// The day and night looks (#156): sign-in, account, health, alerts and a
// made-up trip, shot by day and by night on desktop and phone, and health once
// more as someone with deuteranopia sees it. On the phone every control on
// sign-in and account is finger-sized and account is no wider than the screen,
// also with its text zoomed to 200 % (#229). On the trip, by day and by night,
// colour means status only (#230): Remove is in ink with an edge, and the
// border day is a flat tag, not an amber status.
// A failed passkey prompt is readable by day and by night. The theme buttons
// have spoken names and say which one is chosen.
// By night nothing is lit beyond a label, and every button has an edge or a
// fill in both looks (#231); the phone's browser bar and the overscroll area
// take the look's page colour, whether the system or the owner picks it.
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot, useLook } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');
const { expectNoGlare, expectButtonEdges, expectBarFollowsLook } = require('../support/night');

const ocean = { lat: -30.5, lon: -20.25 };

// No wider than the screen (a wider page makes the phone zoom out, which grows innerWidth).
async function expectNoWiderThanScreen(page) {
  const { scrollWidth, clientWidth } = await page.evaluate(() => {
    const { scrollWidth, clientWidth } = document.documentElement;
    return { scrollWidth, clientWidth };
  });
  expect(scrollWidth).toBeLessThanOrEqual(clientWidth);
}

// Colour means status (#230): removing is in ink at rest with an edge like any
// button, and a fact of the plan is a flat tag in ink, with no status colour.
async function expectColourMeansStatus(page) {
  const ink = await page.evaluate(() => getComputedStyle(document.body).color);
  const remove = page.getByRole('button', { name: 'Remover' }).first();
  await expect(remove).toHaveCSS('color', ink);
  await expect(remove).not.toHaveCSS('border-top-color', 'rgba(0, 0, 0, 0)');
  const borderDay = page.locator('[id^="border-day-"]');
  await expect(borderDay).toHaveCSS('color', ink);
  await expect(borderDay).toHaveCSS('background-color', 'rgba(0, 0, 0, 0)');
}

function sampleTrip(name) {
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
          lodging: { name: 'Pousada Teste', location: ocean },
        },
        { index: 2, title: 'Descanso', is_border_day: true, legs: [] },
      ],
      contacts: [{ name: 'Pessoa Teste', category: 'vet', phone: '+00 1111 1111' }],
    },
  };
}

test('every page has a day look and a night look', async ({ page, browser }, testInfo) => {
  const phone = testInfo.project.name === 'phone';

  // Sign-in, as a visitor with no session.
  const { baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale } = testInfo.project.use;
  const visitorContext = await browser.newContext({
    baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale,
    storageState: { cookies: [], origins: [] },
  });
  const visitor = await visitorContext.newPage();
  const visitorFlip = flipbook(visitor, testInfo, 'look-sign-in');
  await visitor.goto('/sign-in');
  await liveReady(visitor);
  // Sizes do not depend on the look. Measured once per page, before any
  // full-page shot: Chromium leaves the touch pointer off after taking one.
  if (phone) await expectFingerSized(visitor);
  const bar = {};
  for (const look of ['day', 'night']) {
    await useLook(visitor, look);
    bar[look] = await expectBarFollowsLook(visitor);
    await expectButtonEdges(visitor);
    if (look === 'night') await expectNoGlare(visitor);
    await shot(visitor, testInfo, `look-sign-in-${look}`);
    await visitorFlip.step(`sign-in-${look}`);
  }
  expect(bar.night).not.toBe(bar.day);
  // A device with no passkey for this site: the browser refuses, the page says so.
  await addVirtualAuthenticator(visitorContext, visitor);
  await useLook(visitor, 'day');
  await visitor.click('#login-button');
  await expect(visitor.locator('#login-error')).toBeVisible();
  await expect(visitor.locator('#login-error .hero-exclamation-circle')).toBeVisible();
  for (const look of ['day', 'night']) {
    await useLook(visitor, look);
    await shot(visitor, testInfo, `look-sign-in-error-${look}`);
    await visitorFlip.step(`sign-in-error-${look}`);
  }
  await visitorContext.close();

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(sampleTrip(`Viagem do visual (${testInfo.project.name})`)));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  const trip = new URL(page.url()).pathname;

  const flip = flipbook(page, testInfo, 'look');
  for (const [name, path] of [['account', '/account'], ['health', '/health'], ['alerts', '/alerts'], ['trip', trip]]) {
    await page.goto(path);
    await liveReady(page);
    if (phone && name === 'account') {
      await expectFingerSized(page);
      await expectNoWiderThanScreen(page);
      // Text zoomed to 200 % (WCAG 1.4.4) still fits the phone's width.
      const zoom = await page.addStyleTag({ content: 'html { font-size: 200% }' });
      await expectNoWiderThanScreen(page);
      // The bottom bar is fixed, so it never widens the page: its links must fit it.
      const overflowing = await page.evaluate(() =>
        [...document.querySelectorAll('nav ul, nav a')]
          .filter((a) => a.checkVisibility() && a.scrollWidth > a.clientWidth + 0.5)
          .map((a) => a.textContent.trim()),
      );
      expect(overflowing).toEqual([]);
      await shot(page, testInfo, 'look-account-zoom');
      await flip.step('account-zoom');
      await zoom.evaluate((style) => style.remove());
    }
    for (const look of ['day', 'night']) {
      await useLook(page, look);
      if (name === 'trip') await expectColourMeansStatus(page);
      await expectButtonEdges(page);
      if (look === 'night') await expectNoGlare(page);
      await shot(page, testInfo, `look-${name}-${look}`);
      await flip.step(`${name}-${look}`);
    }
  }

  // Status colours as someone with deuteranopia sees them.
  await page.goto('/health');
  await liveReady(page);
  await useLook(page, 'day');
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('Emulation.setEmulatedVisionDeficiency', { type: 'deuteranopia' });
  await shot(page, testInfo, 'look-health-deuteranopia');
  await flip.step('health-deuteranopia');
  await cdp.send('Emulation.setEmulatedVisionDeficiency', { type: 'none' });

  // The theme buttons have spoken names; a pick wins over the system until "system" again.
  await page.goto('/account');
  await liveReady(page);
  await page.getByRole('button', { name: 'Tema noturno' }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await expect(page.getByRole('button', { name: 'Tema noturno', pressed: true })).toBeVisible();
  expect(await expectBarFollowsLook(page)).toBe(bar.night);
  await flip.step('night-picked');
  await page.getByRole('button', { name: 'Tema do sistema' }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');
  expect(await expectBarFollowsLook(page)).toBe(bar.day);
  await flip.step('system-again');
});
