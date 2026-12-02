// Alerts: the owner confirms Pushover on /account, tunes a rule, the phone's
// feed raises an alert, which reaches Pushover, gets "Estou bem", is raised
// again when it gets worse, and is resolved. Nothing leaves the machine: the
// server sends to a fake Pushover on PUSHOVER_URL (run.sh sets it).
const http = require('node:http');
const path = require('path');
const { execFileSync } = require('child_process');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const serverDir = path.join(__dirname, '..', '..');

// A phone ingest token, from the same task people use (run.sh exports DB_NAME).
function phoneToken() {
  const out = execFileSync('mix', ['overlander.ingest_token.create', 'Celular de teste', 'iphone-e2e'], {
    cwd: serverDir,
    encoding: 'utf8',
  });
  return out.trim().split('\n').pop().trim();
}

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

async function ruleId(page, name) {
  return page.locator('#alert-rules > li', { hasText: name }).getAttribute('id').then((id) => id.replace('rule-', ''));
}

test('raises, answers and resolves an alert @desktop-only', async ({ page, request }, testInfo) => {
  const token = phoneToken();
  const flip = flipbook(page, testInfo, 'phone-battery-alert');
  pushed = [];

  // Pushover: the key gets a code, typed back on the page.
  await page.goto('/account');
  await liveReady(page);
  await page.fill('#channel-form input[name="channel[address]"]', PUSHOVER_KEY);
  await flip.step('pushover-key');
  await page.locator('#channel-form').getByText('Enviar código').click();
  await expect(page.locator('#confirm-form')).toBeVisible();
  const codeMessage = pushed.find((fields) => fields.user === PUSHOVER_KEY);
  const code = codeMessage.message.match(/\d{6}/)[0];
  await page.fill('#confirm-form input[name="confirm[code]"]', code);
  await flip.step('pushover-code');
  await page.locator('#confirm-form').getByText('Confirmar').click();
  await expect(page.locator('#pushover-confirmed')).toContainText('1234');
  await shot(page, testInfo, 'pushover-confirmed');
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
  await flip.step('rule-tuned');

  expect((await sendBattery(request, token, 0.15)).ok()).toBeTruthy();
  const alert = page.locator('#open-alerts > li');
  await expect(alert).toHaveAttribute('data-severity', 'warning');
  await expect(alert).toContainText('Bateria do celular baixa');
  await expect(alert).toContainText('15 %');
  await shot(page, testInfo, 'alert-raised');
  await flip.step('alert-raised');

  // The owner's phone gets it through Pushover.
  await expect
    .poll(() => pushed.find((fields) => fields.title === 'Bateria do celular baixa'))
    .toMatchObject({ user: PUSHOVER_KEY, message: 'Atenção: 15 %', priority: '0' });

  await alert.getByText('Estou bem').click();
  await expect(alert).toHaveAttribute('data-acknowledged', 'true');
  // The page reloads on the answer, so the log shows the notification as sent.
  await expect(page.locator('#deliveries > li').first()).toHaveAttribute('data-status', 'sent');
  await expect(page.locator('#deliveries > li').first()).toContainText('Bateria do celular baixa');
  await shot(page, testInfo, 'notification-sent');
  await flip.step('marked-fine');

  // Worse: raised again at once, even after "Estou bem".
  expect((await sendBattery(request, token, 0.05)).ok()).toBeTruthy();
  await expect(alert).toHaveAttribute('data-severity', 'critical');
  await expect(alert).toHaveAttribute('data-acknowledged', 'false');
  await expect(alert).toContainText('5 %');
  await shot(page, testInfo, 'alert-worse');
  await flip.step('worse-raised-again');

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
  await flip.step('saved');
});
