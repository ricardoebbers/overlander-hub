// Invite → passkey → sign out → sign in again, as a reader the owner invited.
// Sign-in, invite and people are also shot by night; on the phone every
// control on invite and people is finger-sized, and removing a person sits
// apart from the other actions.
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');

test('a reader joins by invite and signs in again with the passkey', async ({ page, browser }, testInfo) => {
  const phone = testInfo.project.name === 'phone';
  page.on('dialog', (d) => d.accept());

  await page.goto('/people');
  await liveReady(page);
  await page.selectOption('#invite-form select[name="invite[template]"]', 'amigo');
  await page.fill('#invite-form input[name="invite[name_hint]"]', 'Pessoa Amiga');
  await page.click('#invite-form button');
  const link = (await page.textContent('#new-link code')).trim();
  await shot(page, testInfo, 'people-invite');
  await nightShot(page, testInfo, 'people-invite');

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
  // Before any full-page shot: Chromium leaves the touch pointer off after taking one.
  if (phone) await expectFingerSized(reader);
  await shot(reader, testInfo, 'invite');
  await nightShot(reader, testInfo, 'invite');
  await flip.step('invite');
  await reader.click('#invite-button');
  await expect(reader.getByText('Olá, Pessoa Amiga')).toBeVisible();
  await flip.step('signed-in');

  // Readers are offered only home and account, in the header: no bar at the
  // bottom of a phone, where the brand already leads home.
  const nav = reader.locator('nav');
  await expect(nav.getByRole('link')).toHaveText(phone ? ['Conta'] : ['Início', 'Conta']);
  expect(await nav.locator('ul').evaluate((el) => getComputedStyle(el).position)).not.toBe('fixed');
  // The desktop journey runs first on a fresh database: no trip has started and
  // nothing has sent a position, so home says so in one line, with no map (#233).
  if (!phone) {
    await expect(reader.locator('#dashboard-map')).toHaveCount(0);
    await expect(reader.locator('#dashboard-position')).toHaveText('Nenhuma posição ou rota ainda, então nenhum mapa.');
  }
  await shot(reader, testInfo, 'reader-home');
  // On the narrowest phones the header wraps rather than run off the screen.
  if (phone) {
    await reader.setViewportSize({ width: 320, height: 568 });
    expect(await reader.getByRole('banner').evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    await reader.setViewportSize(viewport);
  }

  // The owner sees the reader with finger-sized actions; removal is at the far end.
  await page.goto('/people');
  await liveReady(page);
  // The desktop and phone journeys share the database; either Pessoa Amiga has the same actions.
  const person = page.locator('#people > li', { hasText: 'Pessoa Amiga' }).first();
  const remove = person.getByRole('button', { name: 'Remover' });
  const row = await person.boundingBox();
  const removeBox = await remove.boundingBox();
  expect(Math.abs(removeBox.x + removeBox.width - (row.x + row.width))).toBeLessThanOrEqual(1);
  // After this page's first shots: the touch sizes hold here through the phone's width alone.
  if (phone) await expectFingerSized(page);
  await shot(page, testInfo, 'people');
  await nightShot(page, testInfo, 'people');

  // Readers stay out of owner pages.
  await reader.goto('/trips');
  await expect(reader).toHaveURL(/\/$/);

  await reader.goto('/account');
  await reader.getByText('Sair').click();
  await expect(reader).toHaveURL(/\/sign-in$/);
  await liveReady(reader);
  await shot(reader, testInfo, 'sign-in');
  await nightShot(reader, testInfo, 'sign-in');
  await flip.step('signed-out');
  await reader.click('#login-button');
  await expect(reader.getByText('Olá, Pessoa Amiga')).toBeVisible();
  await flip.step('signed-in-again');

  await readerContext.close();
});
