// Readers hear when the trip starts and ends (#144): the owner invites
// "Pessoa Teste", who links Telegram on /account (no alert choices are offered
// to a reader) and chooses to hear when a trip starts and ends. The owner
// starts and then finishes a trip; the reader's chat gets the trip's name and
// that it started, then that it ended, and the owner's log on /alerts lists
// both. Nothing leaves the machine: the server talks to a fake Bot API on
// TELEGRAM_URL (run.sh sets it).
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const BOT = 'TesteOverlanderBot';
// Made-up chat ids, one per project.
const CHATS = { desktop: 300200100, phone: 300200101 };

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
      if (method === 'getUpdates') return reply(res, updates.filter((u) => u.update_id >= Number(fields.offset || 0)));
      return reply(res, { message_id: 1 });
    });
  });
  await new Promise((resolve) => fakeTelegram.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakeTelegram.close(resolve));
});

test('a reader who chose it hears when the trip starts and ends', async ({ page, browser }, testInfo) => {
  page.on('dialog', (d) => d.accept());
  updates = [];
  calls = [];
  const project = testInfo.project.name;
  const chat = CHATS[project];
  const tripName = `Viagem avisada (${project})`;
  const readerName = `Pessoa Teste avisos ${project}`;
  const sentToReader = () =>
    calls.filter((c) => c.method === 'sendMessage' && c.fields.chat_id === String(chat)).map((c) => c.fields.text);

  // The owner invites the reader, who joins on their own device. A live view
  // ("esposa"): a delayed reader hears it only once their view gets there.
  await page.goto('/people');
  await liveReady(page);
  await page.selectOption('#invite-form select[name="invite[template]"]', 'esposa');
  await page.fill('#invite-form input[name="invite[name_hint]"]', readerName);
  await page.click('#invite-form button');
  const link = (await page.textContent('#new-link code')).trim();

  const { baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale } = testInfo.project.use;
  const readerContext = await browser.newContext({
    baseURL, viewport, isMobile, hasTouch, userAgent, deviceScaleFactor, locale,
    storageState: { cookies: [], origins: [] },
    recordVideo: { dir: testInfo.outputPath('reader-video'), size: viewport },
  });
  const reader = await readerContext.newPage();
  reader.on('dialog', (d) => d.accept());
  await addVirtualAuthenticator(readerContext, reader);
  await reader.goto(link);
  await liveReady(reader);
  await reader.click('#invite-button');
  await expect(reader.locator('#dashboard-band')).toBeVisible();

  // The reader's /account: a channel and trip messages, no alert choices.
  const flip = flipbook(reader, testInfo, 'reader-trip-notifications');
  await reader.goto('/account');
  await liveReady(reader);
  const section = reader.locator('#notifications');
  await section.scrollIntoViewIfNeeded();
  await expect(section).toBeVisible();
  await expect(section.getByLabel('Alertas críticos')).toHaveCount(0);
  await expect(section.getByLabel('Alertas de atenção')).toHaveCount(0);
  await expect(section).toContainText('As mensagens esperam o horário de silêncio acabar.');
  await flip.step('reader-notifications-offered');

  await reader.click('#start-telegram');
  const code = (await reader.locator('#telegram-code').innerText()).trim();
  updates.push({ update_id: 1, message: { chat: { id: chat, type: 'private' }, text: `/start ${code}` } });
  await reader.click('#check-telegram');
  await expect(reader.locator('#telegram-confirmed')).toContainText('Vinculado');
  await flip.step('reader-telegram-linked');

  await section.getByLabel('Quando uma viagem começa e termina').check();
  await reader.locator('#notification-settings-form button').click();
  await expect(reader.getByText('Preferências de notificação salvas.')).toBeVisible();
  await expect(section.getByLabel('Quando uma viagem começa e termina')).toBeChecked();
  await shot(reader, testInfo, 'reader-trip-notifications');
  await flip.step('reader-chose-trip-messages');

  // The owner starts the trip; the reader's chat hears it.
  const ownerFlip = flipbook(page, testInfo, 'owner-trip-notifications');
  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', tripName);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2026-05-10');
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await page.click('#start-trip');
  await expect(page.locator('#finish-trip')).toBeVisible();
  await ownerFlip.step('trip-started');
  await expect.poll(sentToReader).toEqual([`${tripName}\nA viagem começou.`]);

  await page.click('#finish-trip');
  await expect(page.locator('#finish-trip')).toHaveCount(0);
  await ownerFlip.step('trip-finished');
  await expect.poll(sentToReader).toEqual([`${tripName}\nA viagem começou.`, `${tripName}\nA viagem terminou.`]);

  // The owner's log lists both.
  await page.goto('/alerts');
  await liveReady(page);
  const log = page.locator('#deliveries');
  await expect(log).toContainText(`${tripName} · Viagem iniciada → ${readerName}`);
  await expect(log).toContainText(`${tripName} · Viagem encerrada → ${readerName}`);
  await log.scrollIntoViewIfNeeded();
  await shot(page, testInfo, 'owner-delivery-log');
  await ownerFlip.step('owner-delivery-log');

  // Leave no linked chat behind for the journeys after this one.
  await reader.click('#remove-telegram');
  await expect(reader.locator('#start-telegram')).toBeVisible();
  await readerContext.close();
});
