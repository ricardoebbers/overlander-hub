// The owner sees the ingest tokens on /health and revokes one: the phone's next batch is refused.
// run.sh creates the token ("Telefone de teste", device iphone) and passes its raw value.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const batch = JSON.parse(
  fs.readFileSync(path.join(__dirname, '..', '..', '..', 'contracts', 'examples', 'overland', 'batch.json'), 'utf8'),
);

const sendBatch = (request) =>
  request.post('/api/overland', {
    headers: { Authorization: `Bearer ${process.env.E2E_INGEST_TOKEN}` },
    data: batch,
  });

const tokenRow = (page) => page.locator('#ingest-tokens > li', { hasText: 'Telefone de teste' });

// Tokens are setup, last on the page and closed until opened (#233).
async function openTokens(page) {
  await expect(page.locator('#ingest-tokens')).toBeHidden();
  await page.locator('#health-admin summary').click();
}

// Revoking is once per run, so it happens on desktop; the phone checks the list fits.
test('the owner revokes a phone token from the health page @desktop-only', async ({ page, request }, testInfo) => {
  page.on('dialog', (d) => d.accept());
  expect((await sendBatch(request)).status()).toBe(200);

  const flip = flipbook(page, testInfo, 'revoke-ingest-token');
  await page.goto('/health');
  await liveReady(page);
  await openTokens(page);
  const row = tokenRow(page);
  await expect(row).toHaveAttribute('data-status', 'active');
  await expect(row).toContainText('iphone');
  await expect(row).toContainText('usado por último em');
  await expect(row).not.toContainText(process.env.E2E_INGEST_TOKEN);
  await row.scrollIntoViewIfNeeded();
  await shot(page, testInfo, 'ingest-tokens');
  await flip.step('token-in-use');

  await row.getByRole('button', { name: 'Revogar' }).click();
  await expect(row).toHaveAttribute('data-status', 'revoked');
  await expect(row).toContainText('revogado em');
  await expect(row.locator('.hero-minus-circle')).toBeVisible();
  await expect(row.getByRole('button')).toHaveCount(0);
  await shot(page, testInfo, 'ingest-token-revoked');
  await flip.step('token-revoked');

  expect((await sendBatch(request)).status()).toBe(401);
});

test('the token list fits the phone @phone-only', async ({ page }, testInfo) => {
  await page.goto('/health');
  await liveReady(page);
  await openTokens(page);
  const row = tokenRow(page);
  await expect(row).toContainText('iphone');
  await row.scrollIntoViewIfNeeded();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
  await shot(page, testInfo, 'ingest-tokens');
});
