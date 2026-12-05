// Alerts: the owner confirms Pushover (on the desktop after a second tab sent
// a newer code, #195) and links Telegram on /account, orders
// them, tunes a rule, the phone's feed raises an alert, which reaches
// Pushover, gets "Estou bem", is raised again when it gets worse, and is
// resolved. A critical alert falls back to Telegram (#88): on the desktop
// because Pushover refuses it, on the phone because nobody answers it within
// the minute the owner set. Nothing leaves the machine: the server sends to a
// fake Pushover on PUSHOVER_URL and a fake Bot API on TELEGRAM_URL (run.sh
// sets both). The open alert, the rules and the log are also shot by night
// and as someone with deuteranopia sees them; on the phone the alert's
// buttons are full-width and every control is finger-sized.
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot, statusShots } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized, expectOnFirstScreen } = require('../support/targets');
const { ingestToken, hubUplink } = require('../support/hub');

// One Overland point in open ocean with the given battery level (0-1), stamped now.
function sendBattery(request, token, level) {
  return request.post('/api/overland', {
    headers: { Authorization: `Bearer ${token}` },
    data: {
      locations: [
        {
          type: 'Feature',
          geometry: { type: 'Point', coordinates: [-20.25, -30.5] },
          properties: { timestamp: new Date().toISOString(), battery_level: level, battery_state: 'unplugged' },
        },
      ],
    },
  });
}

// Made up, in Pushover's format (30 letters and digits).
const PUSHOVER_KEY = 'uTesteTesteTesteTesteTeste1234';

// Form fields of every request the server sent to the fake Pushover.
let pushed = [];
let fakePushover;
// While true, the fake Pushover refuses high-priority (critical) messages, as
// it does a key that is no longer valid.
let refuseCritical = false;

// The fake Bot API: updates "sent" to the bot, and the texts the server sent.
const BOT = 'TesteOverlanderBot';
// A made-up chat id.
const CHAT = 100200300;
let updates = [];
let telegrammed = [];
let fakeTelegram;

function listen(server, url) {
  return new Promise((resolve) => server.listen(Number(new URL(url).port), '127.0.0.1', resolve));
}

function readForm(req, then) {
  let body = '';
  req.on('data', (chunk) => (body += chunk));
  req.on('end', () => then(Object.fromEntries(new URLSearchParams(body))));
}

test.beforeAll(async () => {
  if (!process.env.PUSHOVER_URL) throw new Error('PUSHOVER_URL is not set; run the suite through e2e/run.sh');
  if (!process.env.TELEGRAM_URL) throw new Error('TELEGRAM_URL is not set; run the suite through e2e/run.sh');
  fakePushover = http.createServer((req, res) =>
    readForm(req, (fields) => {
      pushed.push(fields);
      res.setHeader('content-type', 'application/json');
      if (refuseCritical && fields.priority === '1') {
        res.statusCode = 400;
        return res.end(JSON.stringify({ user: 'invalid', errors: ['user key is invalid'], status: 0 }));
      }
      res.end(JSON.stringify({ status: 1, request: '00000000-0000-0000-0000-000000000000' }));
    }),
  );
  fakeTelegram = http.createServer((req, res) =>
    readForm(req, (fields) => {
      const method = req.url.split('/').pop();
      const reply = (result) => {
        res.setHeader('content-type', 'application/json');
        res.end(JSON.stringify({ ok: true, result }));
      };
      if (method === 'getMe') return reply({ id: 1, is_bot: true, username: BOT });
      if (method === 'getUpdates') return reply(updates.filter((u) => u.update_id >= Number(fields.offset || 0)));
      telegrammed.push(fields.text);
      return reply({ message_id: 1 });
    }),
  );
  await listen(fakePushover, process.env.PUSHOVER_URL);
  await listen(fakeTelegram, process.env.TELEGRAM_URL);
});

test.afterAll(async () => {
  await new Promise((resolve) => fakePushover.close(resolve));
  await new Promise((resolve) => fakeTelegram.close(resolve));
});

// Links Telegram on /account, unless already linked: the code shown is "sent"
// to the bot as the t.me link's Start button would.
async function linkTelegram(page) {
  if (await page.locator('#telegram-confirmed').isVisible()) return;
  await page.click('#start-telegram');
  const code = (await page.locator('#telegram-code').innerText()).trim();
  updates.push({ update_id: updates.length + 1, message: { chat: { id: CHAT, type: 'private' }, text: `/start ${code}` } });
  await page.click('#check-telegram');
  await expect(page.locator('#telegram-confirmed')).toContainText('Vinculado');
}

// Confirms the made-up Pushover key on /account: a code is sent, typed back on
// the page.
async function confirmPushover(page) {
  await page.fill('#channel-form input[name="channel[address]"]', PUSHOVER_KEY);
  await page.locator('#channel-form').getByText('Enviar código').click();
  await expect(page.locator('#confirm-form')).toBeVisible();
  const codeMessage = pushed.find((fields) => fields.user === PUSHOVER_KEY);
  const code = codeMessage.message.match(/\d{6}/)[0];
  await page.fill('#confirm-form input[name="confirm[code]"]', code);
  await page.locator('#confirm-form').getByText('Confirmar').click();
  await expect(page.locator('#pushover-confirmed')).toContainText('1234');
}

async function ruleId(page, name) {
  return page.locator('#alert-rules > li', { hasText: name }).getAttribute('id').then((id) => id.replace('rule-', ''));
}

test('raises, answers and resolves an alert @desktop-only', async ({ page, request }, testInfo) => {
  const token = ingestToken('Celular de teste', 'iphone-e2e');
  const flip = flipbook(page, testInfo, 'phone-battery-alert');
  pushed = [];
  telegrammed = [];
  refuseCritical = true;

  // Pushover: the key gets a code, typed back on the page. Two more tabs send
  // the key a code too (#195, #206): each older code is then told apart from
  // a wrong one, and the code sent last confirms the key.
  await page.goto('/account');
  await liveReady(page);
  await page.fill('#channel-form input[name="channel[address]"]', PUSHOVER_KEY);
  await flip.step('pushover-key');
  await page.locator('#channel-form').getByText('Enviar código').click();
  await expect(page.locator('#confirm-form')).toBeVisible();
  for (let tab = 0; tab < 2; tab++) {
    const other = await page.context().newPage();
    await other.goto('/account');
    await liveReady(other);
    await other.fill('#channel-form input[name="channel[address]"]', PUSHOVER_KEY);
    await other.locator('#channel-form').getByText('Enviar código').click();
    await expect(other.locator('#confirm-form')).toBeVisible();
    await other.locator('#notifications').scrollIntoViewIfNeeded();
    await flip.step('pushover-other-tab-code', other);
    await other.close();
  }
  const [oldest, older, code] = pushed.filter((fields) => fields.user === PUSHOVER_KEY).map((fields) => fields.message.match(/\d{6}/)[0]);
  const replacedText = 'Este código foi trocado por um mais novo. Digite outro código que você recebeu.';
  await page.fill('#confirm-form input[name="confirm[code]"]', oldest);
  await flip.step('pushover-replaced-code');
  await page.locator('#confirm-form').getByText('Confirmar').click();
  await expect(page.locator('#flash-error')).toHaveText(replacedText);
  await shot(page, testInfo, 'pushover-code-replaced');
  await flip.step('pushover-code-replaced');
  await page.locator('#flash-error').click();
  await expect(page.locator('#flash-error')).toHaveCount(0);
  await page.fill('#confirm-form input[name="confirm[code]"]', older);
  await page.locator('#confirm-form').getByText('Confirmar').click();
  await expect(page.locator('#flash-error')).toHaveText(replacedText);
  await flip.step('pushover-older-code-replaced');
  await page.fill('#confirm-form input[name="confirm[code]"]', code);
  await flip.step('pushover-code');
  await page.locator('#confirm-form').getByText('Confirmar').click();
  await expect(page.locator('#pushover-confirmed')).toContainText('1234');
  await shot(page, testInfo, 'pushover-confirmed');
  await nightShot(page, testInfo, 'pushover-confirmed');
  await flip.step('pushover-confirmed');

  // Telegram too (#88): second, as it was linked second.
  await linkTelegram(page);
  const channels = page.locator('#channels > li');
  await expect(channels.nth(0)).toHaveAttribute('id', 'pushover-confirmed');
  await expect(channels.nth(1)).toHaveAttribute('id', 'telegram-confirmed');
  await expect(page.locator('#channel-order')).toContainText('Um alerta crítico vai também para o seguinte');
  await page.locator('#notifications').scrollIntoViewIfNeeded();
  await shot(page, testInfo, 'two-channels');
  await nightShot(page, testInfo, 'two-channels');
  await flip.step('two-channels');

  // The owner may put either first, and back.
  await page.click('#first-telegram');
  await expect(channels.nth(0)).toHaveAttribute('id', 'telegram-confirmed');
  await expect(channels.nth(0)).toContainText('1.');
  await flip.step('telegram-first');
  await page.click('#first-pushover');
  await expect(channels.nth(0)).toHaveAttribute('id', 'pushover-confirmed');
  await flip.step('pushover-first-again');

  await page.goto('/alerts');
  await liveReady(page);
  await expect(page.locator('#no-open-alerts')).toBeVisible();
  await flip.step('no-alerts');

  // Tune the phone battery rule so one reading is enough.
  const id = await ruleId(page, 'Bateria do celular baixa');
  await page.click(`#edit-rule-${id}`);
  await page.fill(`#rule-form-${id} input[name="rule[min_duration_s]"]`, '0');
  await flip.step('editing-rule');
  await page.locator(`#rule-form-${id}`).getByText('Salvar').click();
  await expect(page.locator(`#rule-${id}`)).toContainText('Abaixo de 20 % (crítico abaixo de 10 %) por 0 s');
  await shot(page, testInfo, 'alert-rules');
  await flip.step('rule-tuned');
  await statusShots(page, testInfo, 'alert-rules');

  expect((await sendBattery(request, token, 0.15)).ok()).toBeTruthy();
  const alert = page.locator('#open-alerts > li');
  await expect(alert).toHaveAttribute('data-severity', 'warning');
  await expect(alert).toContainText('Bateria do celular baixa');
  await expect(alert).toContainText('15 %');
  // Severity in an icon and a word as well as a colour.
  await expect(alert.locator('.hero-clock-mini')).toBeVisible();
  await expect(alert).toContainText('Atenção');
  await shot(page, testInfo, 'alert-raised');
  await flip.step('alert-raised');
  await statusShots(page, testInfo, 'alert-raised');

  // The owner's phone gets it through Pushover.
  await expect
    .poll(() => pushed.find((fields) => fields.title === 'Bateria do celular baixa'))
    .toMatchObject({ user: PUSHOVER_KEY, message: 'Atenção: 15 %', priority: '0' });

  await alert.getByText('Estou bem').click();
  await expect(alert).toHaveAttribute('data-acknowledged', 'true');
  // The page reloads on the answer, so the log shows the notification as sent.
  await expect(page.locator('#deliveries > li').first()).toHaveAttribute('data-status', 'sent');
  await expect(page.locator('#deliveries > li').first()).toContainText('Bateria do celular baixa');
  await expect(page.locator('#deliveries > li').first().locator('.hero-check-circle-mini')).toBeVisible();
  await shot(page, testInfo, 'notification-sent');
  await flip.step('marked-fine');
  await statusShots(page, testInfo, 'notification-sent');

  // Worse: raised again at once, even after "Estou bem".
  expect((await sendBattery(request, token, 0.05)).ok()).toBeTruthy();
  await expect(alert).toHaveAttribute('data-severity', 'critical');
  await expect(alert).toHaveAttribute('data-acknowledged', 'false');
  await expect(alert).toContainText('5 %');
  await expect(alert.locator('.hero-x-circle-mini')).toBeVisible();
  await expect(alert).toContainText('Crítico');
  await shot(page, testInfo, 'alert-worse');
  await flip.step('worse-raised-again');
  await statusShots(page, testInfo, 'alert-worse');

  // Pushover refuses the critical alert, so it goes to Telegram at once (#88).
  await expect.poll(() => telegrammed).toContain('Bateria do celular baixa\nCrítico: 5 %');
  await page.reload();
  await liveReady(page);
  const [onTelegram, onPushover] = [page.locator('#deliveries > li').nth(0), page.locator('#deliveries > li').nth(1)];
  await expect(onPushover).toHaveAttribute('data-status', 'refused');
  await expect(onPushover).toContainText('Recusada');
  await expect(onPushover).toContainText('Pushover');
  await expect(onPushover).toContainText('user key is invalid');
  await expect(onTelegram).toHaveAttribute('data-status', 'sent');
  await expect(onTelegram).toContainText('Telegram');
  await expect(onTelegram.locator('[data-escalation="undelivered"]')).toContainText(
    'Repassada: o canal anterior não a entregou',
  );
  await page.locator('#deliveries').scrollIntoViewIfNeeded();
  await shot(page, testInfo, 'critical-refused-sent-on');
  await flip.step('critical-refused-sent-on-telegram');
  await statusShots(page, testInfo, 'critical-refused-sent-on');
  refuseCritical = false;

  await alert.getByText('Resolvido').click();
  await expect(page.locator('#no-open-alerts')).toBeVisible();
  await flip.step('resolved');
});

test('the rules fit the phone @phone-only', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'alert-rules-on-phone');
  await page.goto('/alerts');
  await liveReady(page);

  const id = await ruleId(page, 'Starlink lenta');
  await page.click(`#edit-rule-${id}`);
  await page.fill(`#rule-form-${id} input[name="rule[critical_at]"]`, '500');
  await page.locator(`#rule-form-${id}`).getByText('Salvar').click();
  await expect(page.locator(`#rule-form-${id}`)).toContainText('deve ser maior que o limite de atenção');
  await flip.step('critical-below-warning-refused');

  await page.fill(`#rule-form-${id} input[name="rule[critical_at]"]`, '2000');
  await page.locator(`#rule-form-${id}`).getByText('Salvar').click();
  await expect(page.locator(`#rule-${id}`)).toContainText('Acima de 800 ms (crítico acima de 2000 ms) por 5 min');
  await shot(page, testInfo, 'alert-rules');
  await flip.step('rule-saved');
  await statusShots(page, testInfo, 'alert-rules');
});

// An alert on a phone. The power station (through the hub uplink), since the
// phone battery rule stays quiet for 30 minutes after the desktop journey
// resolved its alert.
// After the critical raise nobody answers for the minute the owner set, so
// the alert also goes to Telegram (#88): the test waits for Oban's timer.
test('an open alert comes first and its buttons fit a finger @phone-only', async ({ page, baseURL }, testInfo) => {
  test.setTimeout(180_000);
  const hubToken = ingestToken('Hub de teste', 'e2e-hub-alerts');
  const hub = await hubUplink(baseURL, hubToken, 'e2e-hub-alerts');
  try {
    const powerStation = (soc) => hub.send('bluetti', 'bluetti.status', { soc_pct: soc });
    const flip = flipbook(page, testInfo, 'power-station-alert-on-phone');
    pushed = [];
    telegrammed = [];
    refuseCritical = false;
    // Pushover, unless the desktop journey's key is still confirmed (other journeys may remove it),
    // then Telegram, second.
    await page.goto('/account');
    await liveReady(page);
    if (!(await page.locator('#pushover-confirmed').isVisible())) await confirmPushover(page);
    await linkTelegram(page);
    if (await page.locator('#first-pushover').isVisible()) await page.click('#first-pushover');
    await expect(page.locator('#channels > li').nth(0)).toHaveAttribute('id', 'pushover-confirmed');
    // An unanswered critical alert moves on after one minute.
    await page.fill('#notification-settings-form input[name="settings[escalate_after_min]"]', '0:01');
    await page.locator('#notification-settings-form').getByText('Salvar').click();
    await expect(page.getByText('Preferências de notificação salvas.')).toBeVisible();
    await page.locator('#notifications').scrollIntoViewIfNeeded();
    await expectFingerSized(page, '#notifications');
    await shot(page, testInfo, 'two-channels');
    await flip.step('two-channels-one-minute');

    await page.goto('/alerts');
    await liveReady(page);
    await expect(page.locator('#no-open-alerts')).toBeVisible();

    const id = await ruleId(page, 'Bateria da estação de energia baixa');
    await page.click(`#edit-rule-${id}`);
    await page.fill(`#rule-form-${id} input[name="rule[min_duration_s]"]`, '0');
    await page.locator(`#rule-form-${id}`).getByText('Salvar').click();
    await expect(page.locator(`#rule-${id}`)).toContainText('por 0 s');

    await powerStation(15);
    const alert = page.locator('#open-alerts > li');
    await expect(alert).toHaveAttribute('data-severity', 'warning');
    await expect(alert.locator('.hero-clock-mini')).toBeVisible();
    await expect(alert).toContainText('Atenção');
    // The alert and both its buttons are on the first screen, above the bar at
    // the bottom (#233), each button as wide as the card.
    await expectOnFirstScreen(page, ['#open-alerts > li']);
    const card = await alert.boundingBox();
    for (const button of [alert.getByRole('button', { name: 'Estou bem' }), alert.getByRole('button', { name: 'Resolvido' })]) {
      expect((await button.boundingBox()).width).toBeGreaterThan(card.width - 40);
    }
    // Before any full-page shot: Chromium leaves the touch pointer off after taking one.
    await expectFingerSized(page);
    await shot(page, testInfo, 'alert-raised');
    await flip.step('alert-raised');
    await statusShots(page, testInfo, 'alert-raised');

    // Sent before the answer, which reloads the log.
    await expect.poll(() => pushed.some((fields) => fields.title === 'Bateria da estação de energia baixa')).toBe(true);
    await alert.getByText('Estou bem').click();
    await expect(alert).toHaveAttribute('data-acknowledged', 'true');
    const sent = page.locator('#deliveries > li').first();
    await expect(sent).toContainText('Bateria da estação de energia baixa');
    await expect(sent).toHaveAttribute('data-status', 'sent');
    await expect(sent.locator('.hero-check-circle-mini')).toBeVisible();
    await shot(page, testInfo, 'notification-sent');
    await flip.step('marked-fine');
    await statusShots(page, testInfo, 'notification-sent');

    await powerStation(5);
    await expect(alert).toHaveAttribute('data-severity', 'critical');
    await expect(alert.locator('.hero-x-circle-mini')).toBeVisible();
    await expect(alert).toContainText('Crítico');
    await shot(page, testInfo, 'alert-worse');
    await flip.step('worse-raised-again');
    await statusShots(page, testInfo, 'alert-worse');

    // Pushover delivers it, nobody answers: a minute later it goes to Telegram too.
    // run.sh makes that minute 5 s; the long timeout is for a run against the
    // production image, which waits a real one.
    await expect.poll(() => pushed.some((fields) => fields.priority === '1')).toBe(true);
    await expect
      .poll(() => telegrammed, { timeout: 120_000 })
      .toContain('Bateria da estação de energia baixa\nCrítico: 5 %');
    await page.reload();
    await liveReady(page);
    const [onTelegram, onPushover] = [page.locator('#deliveries > li').nth(0), page.locator('#deliveries > li').nth(1)];
    await expect(onPushover).toHaveAttribute('data-status', 'sent');
    await expect(onPushover).toContainText('Pushover');
    await expect(onTelegram).toHaveAttribute('data-status', 'sent');
    await expect(onTelegram).toContainText('Telegram');
    await expect(onTelegram.locator('[data-escalation="unanswered"]')).toContainText('Repassada: sem resposta a tempo');
    await page.locator('#deliveries').scrollIntoViewIfNeeded();
    await shot(page, testInfo, 'critical-unanswered-sent-on');
    await flip.step('critical-unanswered-sent-on-telegram');
    await statusShots(page, testInfo, 'critical-unanswered-sent-on');

    await alert.getByText('Resolvido').click();
    await expect(page.locator('#no-open-alerts')).toBeVisible();
    await flip.step('resolved');

    // Back to the default wait for the journeys after this one.
    await page.goto('/account');
    await liveReady(page);
    await page.fill('#notification-settings-form input[name="settings[escalate_after_min]"]', '0:10');
    await page.locator('#notification-settings-form').getByText('Salvar').click();
    await expect(page.getByText('Preferências de notificação salvas.')).toBeVisible();
    // A fresh, healthy power station after the wait, for the reader
    // dashboard journey that expects it fresh. On a new uplink: the helper
    // sends no heartbeats, so the server may have dropped the first one meanwhile.
    const again = await hubUplink(baseURL, hubToken, 'e2e-hub-alerts');
    try {
      await again.send('bluetti', 'bluetti.status', { soc_pct: 85 });
    } finally {
      again.close();
    }
  } finally {
    hub.close();
  }
});

test('notification preferences fit the phone @phone-only', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'notification-preferences-on-phone');
  await page.goto('/account');
  await liveReady(page);
  const form = page.locator('#notification-settings-form');
  await form.scrollIntoViewIfNeeded();
  await flip.step('preferences');

  await page.fill('#notification-settings-form input[name="settings[quiet_from]"]', '22:00');
  await form.getByText('Salvar').click();
  await expect(form).toContainText('informe os dois horários, diferentes entre si');
  await flip.step('one-time-refused');

  // Quiet hours that start two hours from now (UTC), so the desktop journey's
  // warning is never held, whichever project runs first.
  const hour = (h) => `${String(h % 24).padStart(2, '0')}:00`;
  const now = new Date().getUTCHours();
  await page.fill('#notification-settings-form input[name="settings[quiet_from]"]', hour(now + 2));
  await page.fill('#notification-settings-form input[name="settings[quiet_until]"]', hour(now + 3));
  await page.selectOption('#notification-settings-form select[name="settings[time_zone]"]', 'Etc/UTC');
  await form.getByText('Salvar').click();
  await expect(page.getByText('Preferências de notificação salvas.')).toBeVisible();
  await shot(page, testInfo, 'notification-preferences');
  await nightShot(page, testInfo, 'notification-preferences');
  await flip.step('saved');
});
