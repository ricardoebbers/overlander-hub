// A trip's history (#10, ADR 0021): every change in words, newest first, with
// the values before and after an edit; a removed day undone from the history
// comes back in its place with its leg; an undo that cannot be done cleanly
// says why. On desktop and phone. Made-up data only.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

test('the trip history says what changed and undoes a removal', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'trip-history');
  const phone = testInfo.project.name === 'phone';

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com histórico (${testInfo.project.name})`);
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 3; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const [, second, third] = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  // Day 2 gets a title, then another, and a leg; day 3 a leg.
  async function editTitle(title) {
    await page.locator(`#actions-day-${second}`).getByText('Editar').click();
    await page.fill(`#edit-day-${second} input[name="day[title]"]`, title);
    await page.locator(`#edit-day-${second}`).getByText('Salvar').click();
    await expect(page.locator(`#day-${second} h2`)).toContainText(title);
  }
  await editTitle('Ida');
  await editTitle('Ida pela costa');
  async function addLeg(day, name) {
    await page.click(`#show-add-leg-${day}`);
    await page.fill(`#add-leg-${day} input[name="leg[name]"]`, name);
    await page.locator(`#add-leg-${day}`).getByText('Salvar').click();
    await expect(page.locator(`#day-${day}`)).toContainText(name);
  }
  await addLeg(second, 'Trecho Teste');
  await addLeg(third, 'Trecho Final');

  // Day 2 removed, after the editor's confirmation as before.
  page.once('dialog', (d) => d.accept());
  await page.locator(`#actions-day-${second}`).getByText('Remover').click();
  await expect(page.locator('#days > li')).toHaveCount(2);
  await flip.step('day-removed');

  await page.click('#trip-history');
  await expect(page).toHaveURL(/\/trips\/\d+\/history$/);
  await liveReady(page);
  const lines = page.locator('#history > li[data-action]');
  const removal = lines.first();
  await expect(removal).toHaveAttribute('data-action', 'removed');
  await expect(removal).toContainText('Remoção');
  await expect(removal).toContainText('Dia 2 · “Ida pela costa”');
  const edit = lines.filter({ hasText: 'Título do dia: Ida → Ida pela costa' });
  await expect(edit).toHaveCount(1);
  await expect(edit).toContainText('Edição');
  await expect(lines.last()).toContainText(`Viagem “Viagem com histórico (${testInfo.project.name})”`);
  if (phone) await expectFingerSized(page, 'main');
  await flip.step('history');
  await shot(page, testInfo, 'trip-history');
  await nightShot(page, testInfo, 'trip-history');

  // Undo: the day comes back, the line says it was undone, a new line says so.
  await removal.getByRole('button', { name: 'Desfazer: Dia 2 · “Ida pela costa”' }).click();
  await expect(page.locator('#flash-info')).toContainText('Restaurado: Dia 2 · “Ida pela costa”.');
  await expect(lines.first()).toHaveAttribute('data-action', 'restored');
  await expect(lines.first()).toContainText('Restauração');
  const undone = lines.nth(1);
  await expect(undone).toHaveAttribute('data-undone', 'true');
  await expect(undone).toContainText('Desfeito em');
  await expect(undone.getByRole('button', { name: /Desfazer/ })).toHaveCount(0);
  await flip.step('undone');
  await shot(page, testInfo, 'trip-history-undone');

  await page.click('#back-to-trip');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  await expect(page.locator('#days > li')).toHaveCount(3);
  await expect(page.locator('#days > li').nth(1)).toContainText('Ida pela costa');
  await expect(page.locator(`#day-${second}`)).toContainText('Trecho Teste');
  await expect(page.locator('#days > li').nth(2)).toContainText('Trecho Final');
  await page.locator(`#day-${second}`).scrollIntoViewIfNeeded();
  await flip.step('day-back');

  // A leg whose day is gone cannot come back before its day: refused, with why.
  const leg = page.locator(`#day-${third}`).locator('[id^="leg-"]').first();
  const legId = (await leg.getAttribute('id')).replace('leg-', '');
  page.once('dialog', (d) => d.accept());
  await page.locator(`#actions-leg-${legId}`).getByText('Remover').click();
  await expect(page.locator(`#day-${third}`)).not.toContainText('Trecho Final');
  page.once('dialog', (d) => d.accept());
  await page.locator(`#actions-day-${third}`).getByText('Remover').click();
  await expect(page.locator('#days > li')).toHaveCount(2);

  await page.click('#trip-history');
  await liveReady(page);
  const legRemoval = lines.filter({ hasText: 'Trecho “Trecho Final”' }).filter({ hasText: 'Remoção' });
  await legRemoval.getByRole('button', { name: /Desfazer/ }).click();
  await expect(page.locator('#flash-error')).toContainText('Desfaça essa remoção primeiro');
  await expect(legRemoval.getByRole('button', { name: /Desfazer/ })).toBeVisible();
  await flip.step('refused');
  await shot(page, testInfo, 'trip-history-refused');
});
