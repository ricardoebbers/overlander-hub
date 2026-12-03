// Before departure (#116): the trip's to-do list, whose deadlines follow the
// plan. Items with each kind of deadline, overdue and due-within-a-week first,
// the departure moved (relative deadlines move), the trip day an item counts
// from removed (the item stays and says so), done items hidden, an item
// removed and restored. On desktop and phone. Made-up data only.
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, nightShot } = require('../support/shots');
const { expectFingerSized } = require('../support/targets');
const { flipbook } = require('../support/flipbook');

// Dates around today, so "overdue" and "due soon" hold whenever the journey runs.
// Margins of a few days keep them true in any time zone.
const now = new Date();
const today = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
const day = (n) => new Date(today + n * 86400000);
const iso = (n) => day(n).toISOString().slice(0, 10);
const br = (n) => iso(n).split('-').reverse().join('/');

test('a to-do list before departure whose deadlines follow the plan', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'before-departure');
  const phone = testInfo.project.name === 'phone';

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#new-trip-form input[name="trip[name]"]', `Viagem com lista (${testInfo.project.name})`);
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', iso(20));
  await page.click('#new-trip-form button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  for (let i = 1; i <= 3; i++) {
    await page.click('#add-day');
    await expect(page.locator('#days > li')).toHaveCount(i);
  }
  const days = await page.locator('#days > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));

  const section = page.locator('#before-departure');
  await expect(section).toContainText('Nada a fazer ainda');
  await section.scrollIntoViewIfNeeded();
  await flip.step('empty');

  const items = page.locator('#checklist > li');
  const item = (label) => items.filter({ hasText: label });
  const form = page.locator('#checklist-form');

  async function add({ label, category, deadline = '', fields = {}, dayId = null, shoot = null }) {
    await page.click('#checklist-add');
    await form.locator('input[name="checklist_item[label]"]').fill(label);
    await form.locator('input[name="checklist_item[category]"]').fill(category);
    await form.locator('select[name="checklist_item[deadline]"]').selectOption(deadline);
    if (dayId) await form.locator('select[name="checklist_item[day_id]"]').selectOption(dayId);
    for (const [name, value] of Object.entries(fields)) {
      await form.locator(`input[name="checklist_item[${name}]"]`).fill(value);
    }
    if (shoot) {
      await form.scrollIntoViewIfNeeded();
      if (phone) await expectFingerSized(page, '#checklist-form');
      await flip.step(shoot);
    }
    await form.getByText('Salvar').click();
    await expect(item(label)).toBeVisible();
  }

  await add({ label: 'Renovar documento de Pessoa Teste', category: 'Documentos', deadline: 'departure', fields: { days_before: '5' } });
  await add({ label: 'Contratar seguro do carro', category: 'Seguro', deadline: 'date', fields: { date: iso(-5) } });
  await add({ label: 'Revisar o carro', category: 'Carro', deadline: 'departure', fields: { days_before: '16' } });
  // "Between 20 and 3 days before day 3" (day 3 is departure + 2).
  await add({
    label: 'Atestado do Pet Teste',
    category: 'Pet',
    deadline: 'day',
    dayId: days[2],
    fields: { days_before: '3', from_days_before: '20' },
    shoot: 'window-before-a-day-form',
  });
  await add({ label: 'Separar papéis da fronteira', category: 'Documentos', deadline: 'day', dayId: days[2], fields: { days_before: '1' } });
  await add({ label: 'Comprar adaptador de tomada', category: 'Compras' });

  // Overdue first, then due within a week, then the later ones by date, then no date.
  await expect(page.locator('#checklist-progress')).toHaveText('0 de 6 feitos');
  await expect(items).toHaveText([
    /Contratar seguro do carro.*Atrasado/s,
    /Revisar o carro.*Vence em [45] dias/s, // 4, or 5 when it is still yesterday at the origin
    /Renovar documento de Pessoa Teste.*5 dias antes da saída · até/s,
    /Atestado do Pet Teste.*De 20 a 3 dias antes do Dia 3/s,
    /Separar papéis da fronteira.*1 dia antes do Dia 3/s,
    /Comprar adaptador de tomada/,
  ]);
  await expect(item('Atestado do Pet Teste')).toContainText(`${br(2)} – ${br(19)}`);
  await section.scrollIntoViewIfNeeded();
  await flip.step('items-with-deadlines');
  if (phone) await expectFingerSized(page);
  await shot(page, testInfo, 'before-departure');
  await nightShot(page, testInfo, 'before-departure');

  // Departure 20 days later: every relative deadline moves with it.
  await page.click('#edit-trip');
  await page.fill('#trip-form input[name="trip[departure_date]"]', iso(40));
  await page.locator('#trip-form').getByText('Salvar').click();
  await expect(item('Revisar o carro')).toContainText(`16 dias antes da saída · até ${br(24)}`);
  await expect(item('Atestado do Pet Teste')).toContainText(`${br(22)} – ${br(39)}`);
  await expect(item('Contratar seguro do carro')).toContainText(`Até ${br(-5)}`);
  await expect(items.first()).toContainText('Contratar seguro do carro');
  await expect(item('Revisar o carro')).toHaveAttribute('data-status', 'later');
  await section.scrollIntoViewIfNeeded();
  await flip.step('departure-moved');

  // Removing day 3 keeps the items that counted from it, and says so.
  page.once('dialog', (d) => d.accept());
  await page.locator(`#actions-day-${days[2]}`).getByText('Remover').click();
  await expect(page.locator('#days > li')).toHaveCount(2);
  for (const label of ['Atestado do Pet Teste', 'Separar papéis da fronteira']) {
    await expect(item(label)).toContainText('O dia dele foi removido: edite para escolher outro');
    await expect(item(label)).toHaveAttribute('data-status', 'undated');
  }
  await expect(item('Separar papéis da fronteira')).toContainText('1 dia antes de um dia que foi removido');
  await expect(page.locator('#checklist-progress')).toHaveText('0 de 6 feitos');
  await section.scrollIntoViewIfNeeded();
  await flip.step('day-removed');

  // Ticked items go last, and can be hidden.
  for (const label of ['Contratar seguro do carro', 'Comprar adaptador de tomada']) {
    await item(label).getByRole('checkbox').check();
    await expect(item(label).getByRole('checkbox')).toBeChecked();
  }
  await expect(page.locator('#checklist-progress')).toHaveText('2 de 6 feitos');
  await expect(items.last()).toContainText('Comprar adaptador de tomada'); // done, and no date
  await section.scrollIntoViewIfNeeded();
  await flip.step('done-ticked');
  await page.click('#checklist-hide-done');
  await expect(page.locator('#checklist-hide-done')).toHaveAttribute('aria-pressed', 'true');
  await expect(items).toHaveCount(4);
  await flip.step('done-hidden');

  // A removed item asks first, waits under "Removidos" and comes back as it was.
  let asked = null;
  page.once('dialog', (d) => {
    asked = d.message();
    d.accept();
  });
  await item('Revisar o carro').getByRole('button', { name: 'Remover Revisar o carro' }).click();
  expect(asked).toBe('Remover Revisar o carro? Dá para restaurar depois.');
  await expect(items).toHaveCount(3);
  await expect(page.locator('#checklist-progress')).toHaveText('2 de 5 feitos');
  const removed = page.locator('#checklist-removed');
  await removed.getByText('Removidos (1)').click();
  await expect(removed.getByRole('button', { name: 'Restaurar Revisar o carro' })).toBeVisible();
  await removed.scrollIntoViewIfNeeded();
  if (phone) await expectFingerSized(page, '#before-departure');
  await flip.step('removed');
  await removed.getByRole('button', { name: 'Restaurar Revisar o carro' }).click();
  await expect(item('Revisar o carro')).toContainText(`16 dias antes da saída · até ${br(24)}`);
  await expect(removed).toHaveCount(0);
  await expect(page.locator('#checklist-progress')).toHaveText('2 de 6 feitos');
  await section.scrollIntoViewIfNeeded();
  await flip.step('restored');
});
