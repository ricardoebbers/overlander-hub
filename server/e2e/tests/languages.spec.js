// The UI follows the browser's language, and a saved choice on /account wins.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

test('a Spanish browser gets Spanish; the owner switches to English and back', async ({ page, browser }, testInfo) => {
  // Anonymous visitor with a Spanish browser.
  const { baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor } = testInfo.project.use;
  const visitorContext = await browser.newContext({ baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale: 'es-ES', storageState: { cookies: [], origins: [] } });
  const visitor = await visitorContext.newPage();
  const visitorFlip = flipbook(visitor, testInfo, 'spanish-browser');
  await visitor.goto('/sign-in');
  await liveReady(visitor);
  await expect(visitor.locator('#login-button')).toHaveText('Entrar con passkey');
  await expect(visitor.locator('html')).toHaveAttribute('lang', 'es');
  // The tab names the page and the app, not the framework.
  await expect(visitor).toHaveTitle('Entrar · Overlander');
  await shot(visitor, testInfo, 'sign-in-es');
  await visitorFlip.step('sign-in-in-spanish');
  await visitorContext.close();

  // The owner (browser in Portuguese) picks English, then goes back to the browser's language.
  const flip = flipbook(page, testInfo, 'switch-language');
  await page.goto('/account');
  await liveReady(page);
  await flip.step('account-in-portuguese');
  try {
    await page.selectOption('#locale-form select', 'en');
    await page.locator('#locale-form button').click();
    await expect(page.locator('h1')).toHaveText('My account');
    await expect(page.locator('nav')).toContainText('Trips');
    await expect(page).toHaveTitle('My account · Overlander');
    await liveReady(page);
    await shot(page, testInfo, 'account-en');
    await flip.step('account-in-english');

    await page.goto('/trips');
    await expect(page.locator('h1')).toHaveText('Trips');
    // Set by the live page on navigation, with the same suffix.
    await expect(page).toHaveTitle('Trips · Overlander');
    await flip.step('trips-in-english');
  } finally {
    await page.goto('/account');
    await liveReady(page);
    await page.selectOption('#locale-form select', '');
    await page.locator('#locale-form button').click();
    await expect(page.locator('h1')).toHaveText('Minha conta');
  }
  await flip.step('back-to-portuguese');
});
