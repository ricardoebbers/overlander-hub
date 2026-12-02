// Turns the owner's first-run invite into a signed-in session shared by every test.
const fs = require('fs');
const path = require('path');
const { chromium } = require('@playwright/test');
const { addVirtualAuthenticator, liveReady } = require('./passkey');

module.exports = async (config) => {
  // Frames from an earlier run would end up in this run's flipbooks.
  fs.rmSync(path.join(__dirname, '..', 'artifacts', 'frames'), { recursive: true, force: true });

  const invite = process.env.E2E_OWNER_INVITE;
  if (!invite) throw new Error('E2E_OWNER_INVITE is not set; run the suite through e2e/run.sh');

  const { baseURL, launchOptions } = config.projects[0].use;
  const browser = await chromium.launch(launchOptions);
  const context = await browser.newContext({ baseURL, locale: 'pt-BR' });
  const page = await context.newPage();
  await addVirtualAuthenticator(context, page);

  await page.goto(invite);
  await liveReady(page);
  await page.fill('input[name="person[name]"]', 'Pessoa Dona');
  await page.fill('input[name="person[label]"]', 'Navegador de teste');
  await page.click('#invite-button');
  await page.waitForURL(`${baseURL}/`);

  fs.mkdirSync(path.join(__dirname, '..', '.auth'), { recursive: true });
  await context.storageState({ path: path.join(__dirname, '..', '.auth', 'owner.json') });
  await browser.close();
};
