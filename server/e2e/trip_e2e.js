// Trip editor in Chromium: passkey sign-up, trip, days, legs, stops, drag and drop, phone layout.
// Usage, with a fresh dev database and the server on :4000:
//   node e2e/trip_e2e.js "$(mix overlander.invite_owner | tail -1)" /tmp
const { chromium, devices } = require('playwright');
const out = process.argv[3];
const BASE = 'http://localhost:4000';

(async () => {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await ctx.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  page.on('console', (m) => { if (m.type() === 'error') errors.push(m.text()); });
  page.on('dialog', (d) => d.accept());
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('WebAuthn.enable');
  await cdp.send('WebAuthn.addVirtualAuthenticator', { options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true } });
  const ready = () => page.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());
  const ok = (m) => console.log('ok  ', m);

  await page.goto(process.argv[2]); await ready();
  await page.fill('input[name="person[name]"]', 'Pessoa Teste');
  await page.click('#invite-button'); await page.waitForURL(BASE + '/');
  ok('signed up as owner');

  await page.click('nav >> text=Viagens'); await page.waitForURL(BASE + '/viagens'); await ready();
  await page.fill('#new-trip-form input[name="trip[name]"]', 'Viagem de teste');
  await page.fill('#new-trip-form input[name="trip[departure_date]"]', '2026-05-10');
  await page.fill('#new-trip-form input[name="trip[departure_time]"]', '07:30');
  await page.click('#new-trip-form button');
  await page.waitForURL(/\/viagens\/\d+$/); await ready();
  await page.waitForSelector('text=Saída: 10/05/2026 07:30 (America/Sao_Paulo)');
  ok('trip created with default time zone');

  for (let i = 0; i < 3; i++) { await page.click('#add-day'); await page.waitForSelector(`#days > li:nth-child(${i + 1})`); }
  const headings = await page.$$eval('#days > li h2', (hs) => hs.map((h) => h.textContent.trim()));
  console.log('     days:', headings.join(' | '));

  // Give each day a title so order is visible.
  const dayIds = await page.$$eval('#days > li', (ls) => ls.map((l) => l.dataset.id));
  for (const [i, id] of dayIds.entries()) {
    await page.click(`#actions-day-${id} >> text=Editar`);
    await page.fill(`#edit-day-${id} input[name="day[title]"]`, ['A', 'B', 'C'][i]);
    await page.click(`#edit-day-${id} >> text=Salvar`);
    await page.waitForSelector(`#day-${id} h2 >> text=${['A', 'B', 'C'][i]}`);
  }
  ok('days titled A B C');

  // Leg and two stops on day A.
  await page.click(`#show-add-leg-${dayIds[0]}`);
  await page.fill(`#add-leg-${dayIds[0]} input[name="leg[name]"]`, 'Trecho 1');
  await page.click(`#add-leg-${dayIds[0]} >> text=Salvar`);
  await page.waitForSelector(`#legs-${dayIds[0]} > li`);
  const legId = await page.$eval(`#legs-${dayIds[0]} > li`, (l) => l.dataset.id);
  for (const [name, coords] of [['Ponto X', '-30.5, -20.25'], ['Ponto Y', '-31 -21']]) {
    await page.click(`#show-add-stop-${legId}`);
    await page.fill(`#add-stop-${legId} input[name="stop[name]"]`, name);
    await page.fill(`#add-stop-${legId} input[name="stop[coordinates]"]`, coords);
    await page.click(`#add-stop-${legId} >> text=Salvar`);
    await page.waitForSelector(`#stops-${legId} >> text=${name}`);
  }
  ok('leg with two stops');

  // Drag day C onto day A (desktop drag and drop).
  await page.locator(`#day-${dayIds[2]}`).dragTo(page.locator(`#day-${dayIds[0]}`), { targetPosition: { x: 40, y: 10 } });
  await page.waitForFunction((id) => document.querySelector('#days > li').dataset.id === id, dayIds[2]);
  const order = await page.$$eval('#days > li h2', (hs) => hs.map((h) => h.textContent.trim()));
  console.log('     after drag:', order.join(' | '));
  ok('drag and drop reorders days');

  // Drag stop Y above stop X, inside the nested list (must not move days).
  const stopIds = await page.$$eval(`#stops-${legId} > li`, (ls) => ls.map((l) => l.dataset.id));
  await page.locator(`#stop-${stopIds[1]}`).dragTo(page.locator(`#stop-${stopIds[0]}`), { targetPosition: { x: 20, y: 5 } });
  await page.waitForFunction((args) => document.querySelector(`#stops-${args.leg} > li`).dataset.id === args.id, { leg: legId, id: stopIds[1] });
  const dayOrderAfterStopDrag = await page.$$eval('#days > li', (ls) => ls.map((l) => l.dataset.id));
  console.log('     day order unchanged by nested drag:', JSON.stringify(dayOrderAfterStopDrag) === JSON.stringify([dayIds[2], dayIds[0], dayIds[1]]));
  ok('nested drag reorders stops only');

  await page.screenshot({ path: `${out}/trip-desktop.png`, fullPage: true });

  // Phone layout.
  const phone = await browser.newContext({ ...devices['iPhone 13'], storageState: await ctx.storageState() });
  const p2 = await phone.newPage();
  await p2.goto(page.url()); await p2.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());
  const layout = await p2.evaluate(() => ({ inner: window.innerWidth, scroll: document.documentElement.scrollWidth }));
  console.log('     phone layout width (expect 390, no zoom-out):', JSON.stringify(layout));
  if (layout.inner !== 390 || layout.scroll > 390) {
    const wide = await p2.evaluate(() => [...document.querySelectorAll('body *')]
      .filter((el) => el.getBoundingClientRect().right > 391)
      .filter((el) => !el.parentElement || el.parentElement.getBoundingClientRect().right <= 391)
      .slice(0, 8).map((el) => `${el.tagName}.${(el.className || '').toString().slice(0, 60)} right=${Math.round(el.getBoundingClientRect().right)} w=${Math.round(el.getBoundingClientRect().width)}`));
    console.log(wide.join('\n'));
    await p2.screenshot({ path: `${out}/trip-phone.png` });
    throw new Error('page wider than the phone');
  }
  await p2.click(`#actions-day-${dayIds[0]} button[aria-label="Mover para cima"]`);
  await p2.waitForFunction((id) => document.querySelector('#days > li').dataset.id === id, dayIds[0]);
  ok('arrow buttons work on the phone');
  await p2.screenshot({ path: `${out}/trip-phone.png`, fullPage: true });

  console.log('     browser errors:', errors.length ? errors : 'none');
  await browser.close();
})().catch((e) => { console.error('FAIL', e.message); process.exit(1); });
