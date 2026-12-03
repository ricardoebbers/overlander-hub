// Invite → passkey → sign out → sign in again, as a reader the owner invited.
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

test('a reader joins by invite and signs in again with the passkey', async ({ page, browser }, testInfo) => {
  page.on('dialog', (d) => d.accept());

  await page.goto('/people');
  await liveReady(page);
  await page.selectOption('#invite-form select[name="invite[template]"]', 'amigo');
  await page.fill('#invite-form input[name="invite[name_hint]"]', 'Pessoa Amiga');
  await page.click('#invite-form button');
  const link = (await page.textContent('#new-link code')).trim();
  await shot(page, testInfo, 'people-invite');

  // The reader opens the link on their own device: no owner session there.
  const { baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale } = testInfo.project.use;
  const readerContext = await browser.newContext({
    baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale,
    storageState: { cookies: [], origins: [] }, // a separate person: no owner session
    recordVideo: { dir: testInfo.outputPath('reader-video'), size: viewport },
  });
  const reader = await readerContext.newPage();
  await addVirtualAuthenticator(readerContext, reader);
  const flip = flipbook(reader, testInfo, 'join-and-sign-in');
  await reader.goto(link);
  await liveReady(reader);
  await expect(reader.locator('input[name="person[name]"]')).toHaveValue('Pessoa Amiga');
  await shot(reader, testInfo, 'invite');
  await flip.step('invite');
  await reader.click('#invite-button');
  await expect(reader.getByText('Olá, Pessoa Amiga')).toBeVisible();
  await flip.step('signed-in');

  // Readers are offered only home and account, in the header: no bar at the
  // bottom of a phone, where the brand already leads home.
  const nav = reader.locator('nav');
  await expect(nav.getByRole('link')).toHaveText(testInfo.project.name === 'phone' ? ['Conta'] : ['Início', 'Conta']);
  expect(await nav.locator('ul').evaluate((el) => getComputedStyle(el).position)).not.toBe('fixed');
  await shot(reader, testInfo, 'reader-home');
  // On the narrowest phones the header wraps rather than run off the screen.
  if (testInfo.project.name === 'phone') {
    await reader.setViewportSize({ width: 320, height: 568 });
    expect(await reader.locator('header').evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    await reader.setViewportSize(viewport);
  }

  // Readers stay out of owner pages.
  await reader.goto('/trips');
  await expect(reader).toHaveURL(/\/$/);

  await reader.goto('/account');
  await reader.getByText('Sair').click();
  await expect(reader).toHaveURL(/\/sign-in$/);
  await liveReady(reader);
  await shot(reader, testInfo, 'sign-in');
  await flip.step('signed-out');
  await reader.click('#login-button');
  await expect(reader.getByText('Olá, Pessoa Amiga')).toBeVisible();
  await flip.step('signed-in-again');

  await readerContext.close();
});
