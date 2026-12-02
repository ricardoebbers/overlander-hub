// Chromium's virtual authenticator, so passkey ceremonies run without hardware.
async function addVirtualAuthenticator(context, page) {
  const cdp = await context.newCDPSession(page);
  await cdp.send('WebAuthn.enable');
  const { authenticatorId } = await cdp.send('WebAuthn.addVirtualAuthenticator', {
    options: {
      protocol: 'ctap2',
      transport: 'internal',
      hasResidentKey: true,
      hasUserVerification: true,
      isUserVerified: true,
      automaticPresenceSimulation: true,
    },
  });
  return { cdp, authenticatorId };
}

async function liveReady(page) {
  await page.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected());
}

module.exports = { addVirtualAuthenticator, liveReady };
