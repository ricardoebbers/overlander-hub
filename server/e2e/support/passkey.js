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

// The socket being up is not enough: clicks before the LiveView has joined
// its channel are lost. LiveView marks the joined view with .phx-connected.
async function liveReady(page) {
  await page.waitForSelector('[data-phx-main].phx-connected');
}

module.exports = { addVirtualAuthenticator, liveReady };
