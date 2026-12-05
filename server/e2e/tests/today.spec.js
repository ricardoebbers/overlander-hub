// Today (#29): the owner's page for the trip's day. On a trip in progress
// whose second day (a border day) is today: what needs attention (the border
// day's missing document, a before-departure item still open), the day's leg
// and stops, the stay that started the day before, and the day's checklist,
// whose power-station item ticks itself once a reading reaches 80 % while
// the others are ticked by hand; then a day already done, from the
// history. On desktop and phone, by night and with deuteranopia; the border
// day is a tag, not an amber status (#230). Made-up data only (open ocean, test names).
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot, statusShots } = require('../support/shots');
const { flipbook } = require('../support/flipbook');
const { expectFingerSized, expectOnFirstScreen } = require('../support/targets');
const { ingestToken, hubUplink } = require('../support/hub');

const ocean = (lat, lon) => ({ lat, lon });
const yesterday = new Date(Date.now() - 86400000).toISOString().slice(0, 10);

function sampleTrip(name) {
  return {
    schema_version: '0.7.0',
    trip: {
      name,
      departure_date: yesterday,
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        {
          index: 1,
          title: 'Saída',
          legs: [{ name: 'Trecho 1', stops: [{ name: 'Ponto Inicial', kind: 'start', location: ocean(-30.5, -20.25) }] }],
          lodging: { name: 'Pousada Teste', location: ocean(-30.6, -20.3), nights: 2, phone: '+00 00 0000-0000' },
        },
        {
          index: 2,
          title: 'Fronteira',
          is_border_day: true,
          drive_start: '08:00',
          drive_end: '17:00',
          legs: [
            {
              name: 'Trecho 2',
              stops: [
                { name: 'Ponto A', kind: 'start', location: ocean(-30.6, -20.3) },
                { name: 'Ponto B', kind: 'border', location: ocean(-30.9, -20.6) },
              ],
            },
          ],
        },
        { index: 3, title: 'Chegada', legs: [] },
      ],
      requirements: [{ day: 2, document_kind: 'Passaporte' }],
      checklist_templates: [
        {
          name: 'Before departure',
          applies_to: 'before_departure',
          items: [{ label: 'Contratar seguro do carro', category: 'Seguro' }],
        },
      ],
    },
  };
}

test("the owner's day: what needs attention, the plan and a checklist that partly ticks itself", async ({
  page,
  baseURL,
}, testInfo) => {
  page.on('dialog', (d) => d.accept());
  const project = testInfo.project.name;
  const phone = project === 'phone';
  const flip = flipbook(page, testInfo, 'today');

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(sampleTrip(`Viagem de hoje (${project})`)));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);
  const tripUrl = page.url();
  await page.click('#start-trip');
  await expect(page.locator('#finish-trip')).toBeVisible();

  // From the navigation.
  await page.locator('nav').getByRole('link', { name: 'Hoje', exact: true }).click();
  await expect(page).toHaveURL(/\/today$/);
  await liveReady(page);
  await expect(page.locator('main header')).toContainText(`Viagem de hoje (${project})`);
  await expect(page.locator('main header')).toContainText('Dia 2');
  await expect(page.locator('#today-warnings')).toContainText('Passaporte: nenhum documento deste tipo');
  await expect(page.locator('#today-before-open')).toContainText('1 item ainda aberto');
  await expect(page.locator('#today-day')).toContainText('Ponto B');
  await expect(page.locator('#today-day')).toContainText('Dia de fronteira');
  // A border day is a fact of the plan, not something late (#230): a flag, no clock.
  await expect(page.locator('#today-day .hero-flag-mini')).toBeVisible();
  await expect(page.locator('#today-day .hero-clock-mini')).toHaveCount(0);
  await expect(page.locator('#today-lodging')).toContainText('Pousada Teste');
  const progress = page.locator('#today-checklist-progress');
  await expect(progress).toContainText('de 11 feitos');
  await expect(page.locator('#today-checklist')).toContainText('Documentos exigidos pela fronteira à mão');
  // What needs attention comes first, as the band, with each next step in it (#233).
  await expect(page.locator('#today-warnings')).toHaveAttribute('data-level', 'yellow');
  if (phone) await expectOnFirstScreen(page, ['#today-warnings']);
  await flip.step('today');

  // The power station reports through the hub: 40 %, short of 80 %, then 85 %,
  // which ticks the item and locks it. Not the car: its readings go stale in
  // 10 s, which would leave the dashboard's band red for the reader journey
  // that runs after this one on the phone (the alerts journey refreshes the
  // power station before it).
  const row = (text) => page.locator('#today-checklist li', { hasText: text });
  const fuel = row('Tanque pelo menos pela metade');
  const power = row('Estação de energia com pelo menos 80% de carga');
  const device = `e2e-hub-today-${project}`;
  const hub = await hubUplink(baseURL, ingestToken(`Hub de hoje ${project}`, device), device);
  try {
    await hub.send('bluetti', 'bluetti.status', { soc_pct: 40, input_w: 0, output_w: 50 });
    await expect(power).toContainText('Medido: 40 %');
    await expect(power).toHaveAttribute('data-done', 'false');
    await expect(power.locator('input')).toBeEnabled();
    await page.locator('#today-checklist').scrollIntoViewIfNeeded();
    await flip.step('measured-short');

    await hub.send('bluetti', 'bluetti.status', { soc_pct: 85, input_w: 120, output_w: 50 });
    await expect(power).toContainText('Medido: 85 %');
    await expect(power).toHaveAttribute('data-done', 'true');
    await expect(power.locator('input')).toBeDisabled();
    await flip.step('measured-ticks-itself');
  } finally {
    hub.close();
  }

  // Ticked by hand, and kept.
  const water = row('Água e lanches no carro');
  await water.locator('label').click();
  await expect(water).toHaveAttribute('data-done', 'true');
  // Done falls to the end of the list, still there (#233).
  await expect(page.locator('#today-checklist li').last()).toHaveAttribute('data-done', 'true');
  await flip.step('ticked-by-hand');
  if (phone) await expectFingerSized(page);
  await shot(page, testInfo, 'today');
  await statusShots(page, testInfo, 'today');

  // A day already done, from the history, and back.
  await page.locator('#today-history').getByRole('link', { name: /Dia 1/ }).click();
  await expect(page).toHaveURL(/\/today\?day=1$/);
  await expect(page.locator('main header')).toContainText('Dia 1');
  await expect(page.locator('#today-warnings')).toHaveCount(0);
  await expect(progress).toHaveText('0 de 7 feitos');
  await expect(fuel).toContainText('Só se marca sozinho no próprio dia');
  await flip.step('day-done');
  await shot(page, testInfo, 'today-day-done');
  await page.locator('#today-past a').click();
  await expect(page).toHaveURL(/\/today$/);
  await expect(water).toHaveAttribute('data-done', 'true');
  await flip.step('back-to-today');

  // Leave no trip in progress for the journeys that run later.
  await page.goto(tripUrl);
  await liveReady(page);
  await page.click('#finish-trip');
  await expect(page.locator('#finish-trip')).toHaveCount(0);
});
