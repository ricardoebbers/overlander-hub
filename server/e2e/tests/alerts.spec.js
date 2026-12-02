// Alerts: the owner tunes a rule, the phone's feed raises an alert, which gets
// "Estou bem", is raised again when it gets worse, and is resolved.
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

async function ruleId(page, name) {
  return page.locator('#alert-rules > li', { hasText: name }).getAttribute('id').then((id) => id.replace('rule-', ''));
}

test('raises, answers and resolves an alert @desktop-only', async ({ page, request }, testInfo) => {
  const token = phoneToken();
  const flip = flipbook(page, testInfo, 'phone-battery-alert');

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

  await alert.getByText('Estou bem').click();
  await expect(alert).toHaveAttribute('data-acknowledged', 'true');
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
