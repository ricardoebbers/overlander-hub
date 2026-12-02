// Real-browser passkey check with a Chromium virtual authenticator (CDP).
// Usage, with the dev server running on :4000 and a fresh owner invite:
//   node e2e/passkey_e2e.js "$(mix overlander.invite_owner | tail -1)" /tmp
// Needs the playwright package and a Chromium it can launch.
// Drives the real browser flow with a Chromium virtual authenticator.
const { chromium } = require('playwright');

(async () => {
  const inviteUrl = process.argv[2];
  const shotDir = process.argv[3];
  const browser = await chromium.launch();
  const context = await browser.newContext();
  const page = await context.newPage();
  const cdp = await context.newCDPSession(page);
  await cdp.send('WebAuthn.enable');
  const { authenticatorId } = await cdp.send('WebAuthn.addVirtualAuthenticator', {
    options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true,
               hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
  });

  const step = async (label, fn) => { await fn(); console.log('ok  ', label); };

  await step('invite page loads', async () => {
    await page.goto(inviteUrl);
    await page.waitForSelector('#invite-form');
    await page.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());
  });
  await step('create passkey and land signed in', async () => {
    await page.fill('input[name="person[name]"]', 'Pessoa Teste');
    await page.fill('input[name="person[label]"]', 'Chromium');
    await page.click('#invite-button');
    await page.waitForURL('http://localhost:4000/', { timeout: 15000 });
    await page.waitForSelector('text=Olá, Pessoa Teste');
  });
  const { credentials } = await cdp.send('WebAuthn.getCredentials', { authenticatorId });
  console.log('     credentials on authenticator:', credentials.length, 'resident:', credentials[0]?.isResidentCredential);
  await page.screenshot({ path: `${shotDir}/home.png` });

  await step('owner pages reachable', async () => {
    await page.goto('http://localhost:4000/pessoas');
    await page.waitForSelector('#people >> text=Pessoa Teste');
  });
  await step('sign out', async () => {
    await page.goto('http://localhost:4000/conta');
    await page.click('text=Sair');
    await page.waitForURL('http://localhost:4000/entrar');
  });
  await step('sign in again with the passkey', async () => {
    await page.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());
    await page.click('#login-button');
    await page.waitForURL('http://localhost:4000/', { timeout: 15000 });
    await page.waitForSelector('text=Olá, Pessoa Teste');
  });
  await step('invite link is burned', async () => {
    await page.goto(inviteUrl);
    await page.waitForSelector('#invite-error');
    console.log('     message:', await page.textContent('#invite-error'));
  });
  await step('a browser without the passkey cannot sign in', async () => {
    await cdp.send('WebAuthn.removeVirtualAuthenticator', { authenticatorId });
    const other = await (await browser.newContext()).newPage();
    const cdp2 = await other.context().newCDPSession(other);
    await cdp2.send('WebAuthn.enable');
    await cdp2.send('WebAuthn.addVirtualAuthenticator', { options: { protocol: 'ctap2', transport: 'internal',
      hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true } });
    await other.goto('http://localhost:4000/entrar');
    await other.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());
    await other.click('#login-button');
    await other.waitForSelector('#login-error', { timeout: 15000 });
    console.log('     message:', await other.textContent('#login-error'));
  });
  await browser.close();
})().catch((e) => { console.error('FAIL', e.message); process.exit(1); });
