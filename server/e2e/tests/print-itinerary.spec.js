// Printed itinerary (#118): a made-up trip with stays, contacts, documents and
// a border day, printed from the trip page. Print media shows only the
// itinerary: no forms, buttons, map or navigation, nothing past the right
// margin at A4 or Letter width. Keeps a print-media screenshot and an A4 PDF.
// Desktop only: a printout's width is the paper's, not the screen's.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('@playwright/test');
const { liveReady } = require('../support/passkey');
const { shot } = require('../support/shots');
const { flipbook } = require('../support/flipbook');

const ocean = { lat: -30.5, lon: -20.25 };

function sampleTrip(name) {
  return {
    schema_version: '0.8.0',
    trip: {
      name,
      departure_date: '2030-05-10',
      departure_time: '07:30',
      time_zone: 'Etc/UTC',
      state: 'planned',
      days: [
        {
          index: 1,
          title: 'Saída',
          notes: 'Sair cedo. Reserva RESERVA-TESTE-0000000000000000000000000000000000000000000000000000000000000000.',
          drive_start: '08:00',
          drive_end: '17:30',
          legs: [
            {
              name: 'Trecho 1',
              stops: [
                { name: 'Ponto A', kind: 'start', location: ocean },
                { name: 'Ponto B', kind: 'fuel', location: ocean },
                { name: 'Ponto C', kind: 'end', location: ocean },
              ],
            },
          ],
          lodging: {
            name: 'Pousada Teste',
            location: ocean,
            nights: 2,
            check_in: '14:00',
            check_out: '11:00',
            address: 'Rua Inventada, 1, Cidade Teste',
            phone: '+00 (00) 0000-0000',
            booking_url: 'https://reservas.example.com/teste',
          },
        },
        { index: 2, title: 'Descanso', notes: 'Dia livre.', legs: [] },
        {
          index: 3,
          title: 'Fronteira',
          is_border_day: true,
          legs: [{ name: 'Trecho 2', stops: [{ name: 'Posto de fronteira teste', kind: 'border', location: ocean }] }],
          roads: [
            {
              name: 'Rodovia Teste 1',
              distance_km: 120,
              dual_carriageway_pct: 30,
              toll: '1 praça',
              state: 'risk',
              notes: 'Buracos depois da ponte.',
              sources: ['https://estradas.example.com/boletins/rodovia-teste-1/situacao-atual-com-um-endereco-bem-comprido-para-testar-a-margem'],
              checked_on: '2026-11-20',
            },
            { name: 'Rodovia Teste 2', state: 'fine', checked_on: '2026-11-20' },
          ],
          lodging: { name: 'Hotel Teste', location: ocean, phone: '+00 0000 1111' },
        },
      ],
      contacts: [
        { name: 'Seguradora Teste', category: 'insurer', phone: '+00 0000 0000', notes: 'Apólice 000-TESTE' },
        { name: 'Pessoa Teste', category: 'vet', phone: '+00 1111 1111', city: 'Cidade Teste', country: 'Paisinventado' },
        { name: 'Consulado Teste', category: 'consulate', phone: '+00 2222 2222' },
      ],
      documents: [
        { owner: 'person', owner_name: 'Pessoa Teste', kind: 'Passaporte', valid_until: '2031-01-31', physical_location: 'Pasta azul, porta-luvas' },
        { owner: 'car', kind: 'Documento do carro' },
      ],
    },
  };
}

// A4 and Letter minus the browser's usual 1 cm margins, in CSS pixels.
const PAPER = { a4: 718, letter: 740 };

test('prints the trip as an itinerary @desktop-only', async ({ page }, testInfo) => {
  const flip = flipbook(page, testInfo, 'print-itinerary');
  await page.setViewportSize({ width: PAPER.a4, height: 1000 });

  await page.goto('/trips');
  await liveReady(page);
  await page.fill('#import_text', JSON.stringify(sampleTrip('Viagem impressa')));
  await page.click('#import-trip-button');
  await expect(page).toHaveURL(/\/trips\/\d+$/);
  await liveReady(page);

  // An open stop form, with its map, must not reach the paper either.
  const [leg] = await page.locator('#days > li').first().locator('ol[data-type="leg"] > li').evaluateAll((ls) => ls.map((l) => l.dataset.id));
  await page.click(`#show-add-stop-${leg}`);
  const map = page.locator(`#picker-add-${leg}-map`);
  await expect(map).toBeVisible();
  await expect(page.locator('#itinerary')).toBeHidden();
  await flip.step('editor-on-screen');

  await page.emulateMedia({ media: 'print' });
  const itinerary = page.locator('#itinerary');
  await expect(itinerary).toBeVisible();
  await expect(map).toBeHidden();
  for (const selector of ['form', 'button', 'nav', '.leaflet-container', '#days', '#contacts', '#documents', '#trip-header']) {
    await expect(page.locator(`${selector}:visible`), selector).toHaveCount(0);
  }

  await expect(itinerary.locator('h1')).toHaveText('Viagem impressa');
  await expect(itinerary).toContainText('Saída: 10/05/2030 07:30 (Etc/UTC)');
  await expect(page.locator('#itinerary-as-of')).toContainText(/Roteiro como estava em \d{2}\/\d{2}\/\d{4} \d{2}:\d{2} \(Etc\/UTC\)/);
  const days = itinerary.locator('section[id^="itinerary-day-"]');
  await expect(days).toHaveCount(3);
  await expect(days.nth(0)).toContainText('Dia 1 · sex 10/05 · Saída');
  await expect(days.nth(0)).toContainText('Na estrada 08:00–17:30');
  await expect(days.nth(0).locator('li li')).toHaveText(['Partida: Ponto A', 'Posto: Ponto B', 'Chegada: Ponto C']);
  await expect(days.nth(0)).toContainText('2 noites, check-out Dia 3 · dom 12/05 · check-in a partir das 14:00 · check-out até 11:00');
  await expect(days.nth(0)).toContainText('Rua Inventada, 1, Cidade Teste');
  await expect(days.nth(0)).toContainText('+00 (00) 0000-0000');
  await expect(days.nth(2).locator('h2')).toContainText('Dia de fronteira');
  await expect(days.nth(0).locator('h2')).not.toContainText('Dia de fronteira');
  const roads = days.nth(2).locator('div[id^="itinerary-roads-"]');
  await expect(roads).toContainText('Estradas: risco');
  await expect(roads.locator('ol > li')).toHaveText([
    /Rodovia Teste 1 · Risco · 120 km · 30% em pista dupla · pedágio: 1 praça · conferida em 20\/11\/2026 · .*Buracos depois da ponte\..*https:\/\/estradas\.example\.com/s,
    /Rodovia Teste 2 · Boa · conferida em 20\/11\/2026/,
  ]);
  await expect(itinerary.locator('#itinerary-contacts h3')).toHaveText(['Seguradora', 'Veterinário', 'Consulado']);
  await expect(page.locator('#itinerary-contacts-insurer')).toContainText('Seguradora Teste · +00 0000 0000');
  await expect(page.locator('#itinerary-documents')).toContainText('Passaporte · Pessoa Teste · válido até 31/01/2031 · cópia em papel: Pasta azul, porta-luvas');
  await flip.step('print-days');
  await page.locator('#itinerary-contacts').scrollIntoViewIfNeeded();
  await flip.step('print-contacts-and-documents');

  // Nothing past the right margin, the long reservation code included.
  for (const [paper, width] of Object.entries(PAPER)) {
    await page.setViewportSize({ width, height: 1000 });
    const overflow = await page.evaluate(() => {
      const limit = document.documentElement.clientWidth;
      const past = [...document.querySelectorAll('#itinerary, #itinerary *')]
        .filter((e) => e.getBoundingClientRect().right > limit)
        .map((e) => e.id || e.tagName);
      return { scroll: document.documentElement.scrollWidth, limit, past };
    });
    expect(overflow.past, paper).toEqual([]);
    expect(overflow.scroll, paper).toBeLessThanOrEqual(overflow.limit);
  }
  await page.setViewportSize({ width: PAPER.a4, height: 1000 });
  await shot(page, testInfo, 'trip-print');

  // The A4 PDF, as "save as PDF" would make it.
  const pdf = path.join(__dirname, '..', 'artifacts', 'print', `${testInfo.project.name}-itinerary-a4.pdf`);
  fs.mkdirSync(path.dirname(pdf), { recursive: true });
  await page.pdf({ path: pdf, format: 'A4', margin: { top: '1cm', right: '1cm', bottom: '1cm', left: '1cm' } });
  await testInfo.attach('itinerary-a4', { path: pdf, contentType: 'application/pdf' });
});
