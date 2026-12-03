// Alerts: the owner confirms Pushover on /account, tunes a rule, the phone's
// feed raises an alert, which reaches Pushover, gets "Estou bem", is raised
// again when it gets worse, and is resolved. Nothing leaves the machine: the
// server sends to a fake Pushover on PUSHOVER_URL (run.sh sets it). The open
// alert, the rules and the log are also shot by night and as someone with
// deuteranopia sees them; on the phone the alert's buttons are full-width and
// every control is finger-sized.
const http = require('node:http');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot, statusShots } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized } = require('../support/targets');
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

test.beforeAll(async () => {
  if (!process.env.PUSHOVER_URL) throw new Error('PUSHOVER_URL is not set; run the suite through e2e/run.sh');
  const url = new URL(process.env.PUSHOVER_URL);
  fakePushover = http.createServer((req, res) => {
    let body = '';
    req.on('data', (chunk) => (body += chunk));
    req.on('end', () => {
      pushed.push(Object.fromEntries(new URLSearchParams(body)));
      res.setHeader('content-type', 'application/json');
      res.end(JSON.stringify({ status: 1, request: '00000000-0000-0000-0000-000000000000' }));
    });
  });
  await new Promise((resolve) => fakePushover.listen(Number(url.port), '127.0.0.1', resolve));
});

test.afterAll(async () => {
  await new Promise((resolve) => fakePushover.close(resolve));
});

// Confirms the made-up Pushover key on /account: a code is sent, typed back on
// the page. `step` records the flipbook steps in between.
async function confirmPushover(page, step = async () => {}) {
  await page.fill('#channel-form input[name="channel[address]"]', PUSHOVER_KEY);
  await step('pushover-key');
  await page.locator('#channel-form').getByText('Enviar código').click();
  await expect(page.locator('#confirm-form')).toBeVisible();
  const codeMessage = pushed.find((fields) => fields.user === PUSHOVER_KEY);
  const code = codeMessage.message.match(/\d{6}/)[0];
  await page.fill('#confirm-form input[name="confirm[code]"]', code);
  await step('pushover-code');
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

  // Pushover: the key gets a code, typed back on the page.
  await page.goto('/account');
  await liveReady(page);
  await confirmPushover(page, (label) => flip.step(label));
  await shot(page, testInfo, 'pushover-confirmed');
  await nightShot(page, testInfo, 'pushover-confirmed');
  await flip.step('pushover-confirmed');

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
test('an open alert comes first and its buttons fit a finger @phone-only', async ({ page, baseURL }, testInfo) => {
  const hub = await hubUplink(baseURL, ingestToken('Hub de teste', 'e2e-hub-alerts'), 'e2e-hub-alerts');
  try {
    const powerStation = (soc) => hub.send('bluetti', 'bluetti.status', { soc_pct: soc });
    const flip = flipbook(page, testInfo, 'power-station-alert-on-phone');
    pushed = [];
    // Pushover, unless the desktop journey's key is still confirmed (other journeys may remove it).
    await page.goto('/account');
    await liveReady(page);
    if (!(await page.locator('#pushover-confirmed').isVisible())) await confirmPushover(page);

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
    // The alert and both its buttons are on the first screen, each button as wide as the card.
    await page.evaluate(() => window.scrollTo(0, 0));
    await expect(alert).toBeInViewport({ ratio: 1 });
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

    await alert.getByText('Resolvido').click();
    await expect(page.locator('#no-open-alerts')).toBeVisible();
    await flip.step('resolved');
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
  await page.fill('#notification-settings-form input[name="settings[time_zone]"]', 'Etc/UTC');
  await form.getByText('Salvar').click();
  await expect(page.getByText('Preferências de notificação salvas.')).toBeVisible();
  await shot(page, testInfo, 'notification-preferences');
  await nightShot(page, testInfo, 'notification-preferences');
  await flip.step('saved');
});
