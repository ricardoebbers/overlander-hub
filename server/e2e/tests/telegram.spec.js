// Telegram (#89): the owner links a Telegram chat on /account by sending the
// bot the code shown there, then removes it. Nothing leaves the machine: the
// server talks to a fake Bot API on TELEGRAM_URL (run.sh sets it), which
// answers getUpdates with the message the journey queues as if typed in Telegram.
// A link started again in a second tab replaces the first tab's code, and the
// first tab says so (#195).
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const BOT = 'TesteOverlanderBot';
// A made-up chat id.
const CHAT = 100200300;

// Updates "sent" to the bot, and every method the server called.
let updates = [];
let calls = [];
let fakeTelegram;

function reply(res, result) {
  res.setHeader('content-type', 'application/json');
  res.end(JSON.stringify({ ok: true, result }));
}

test.beforeAll(async () => {
  if (!process.env.TELEGRAM_URL) throw new Error('TELEGRAM_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.TELEGRAM_URL);
  fakeTelegram = http.createServer((req, res) => {
    let body = '';
    req.on('data', (chunk) => (body += chunk));
    req.on('end', () => {
      const method = req.url.split('/').pop();
      const fields = Object.fromEntries(new URLSearchParams(body));
      calls.push({ method, fields });
      if (method === 'getMe') return reply(res, { id: 1, is_bot: true, username: BOT });
      // Lower ids count as confirmed, as on Telegram.
      if (method === 'getUpdates') return reply(res, updates.filter((u) => u.update_id >= Number(fields.offset || 0)));
      return reply(res, { message_id: 1 });
    });
  });
  await new Promise((resolve) => fakeTelegram.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeTelegram.close(resolve));
});

test('links Telegram with a code sent to the bot, and removes it', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'telegram-link');
  page.on('dialog', (d) => d.accept());
  updates = [];
  calls = [];

  await page.goto('/account');
  await liveReady(page);
  // A chat linked by the alerts journey goes first; a Pushover key it confirmed stays (#88).
  if (await page.locator('#telegram-confirmed').isVisible()) {
    await page.click('#remove-telegram');
    await expect(page.locator('#start-telegram')).toBeVisible();
  }
  const section = page.locator('#notifications');
  await section.scrollIntoViewIfNeeded();
  await flip.step('telegram-offered');

  await page.getByText('Vincular o Telegram').click();
  let code = (await page.locator('#telegram-code').innerText()).trim();
  expect(code).toMatch(/^[A-Za-z0-9_-]{22}$/);
  await expect(page.locator('#open-telegram')).toHaveAttribute('href', `https://t.me/${BOT}?start=${code}`);
  await expect(section).toContainText(`@${BOT}`);
  await shot(page, testInfo, 'telegram-code');
  await nightShot(page, testInfo, 'telegram-code');
  await flip.step('telegram-code');

  // Pressed before sending anything: the page says the bot has not got it.
  await page.getByText('Já enviei').click();
  await expect(page.getByText('O bot ainda não recebeu o código.')).toBeVisible();
  await flip.step('telegram-not-received-yet');

  // Two tabs (#195): "Vincular o Telegram" in another tab makes a newer code,
  // so this page says its code was replaced instead of waiting for it.
  const other = await page.context().newPage();
  await other.goto('/account');
  await liveReady(other);
  await other.click('#start-telegram');
  await expect(other.locator('#telegram-code')).toHaveText(/^[A-Za-z0-9_-]{22}$/);
  expect((await other.locator('#telegram-code').innerText()).trim()).not.toBe(code);
  await other.locator('#notifications').scrollIntoViewIfNeeded();
  await flip.step('telegram-other-tab-code', other);
  await page.getByText('Já enviei').click();
  await expect(page.getByText('Um código mais novo foi criado em outra aba ou dispositivo')).toBeVisible();
  await expect(page.locator('#telegram-code')).toBeHidden();
  await shot(page, testInfo, 'telegram-code-replaced');
  await flip.step('telegram-code-replaced');
  await other.close();

  // Linked again here: this page's new code is the one the bot gets.
  await page.click('#start-telegram');
  code = (await page.locator('#telegram-code').innerText()).trim();
  await flip.step('telegram-code-again');

  // What Telegram delivers when the person presses Start on the t.me link.
  updates.push({ update_id: 1, message: { chat: { id: CHAT, type: 'private' }, text: `/start ${code}` } });
  await page.getByText('Já enviei').click();
  await expect(page.locator('#telegram-confirmed')).toContainText('Vinculado');
  await expect(page.getByText('Telegram vinculado.')).toBeVisible();
  // The server confirmed what it read, so Telegram would drop it.
  expect(calls.some((c) => c.method === 'getUpdates' && c.fields.offset === '2')).toBeTruthy();
  await shot(page, testInfo, 'telegram-linked');
  await nightShot(page, testInfo, 'telegram-linked');
  await flip.step('telegram-linked');

  await page.click('#remove-telegram');
  await expect(page.getByText('Telegram removido.')).toBeVisible();
  await expect(page.locator('#start-telegram')).toBeVisible();
  await flip.step('telegram-removed');
});
