// Named screenshots for checking a change: artifacts/shots/<project>-<name>.png
const path = require('path');
const { expect } = require('@playwright/test');
const { expectNoGlare, expectButtonEdges } = require('./night');

async function shot(page, testInfo, name) {
  const file = path.join(__dirname, '..', 'artifacts', 'shots', `${testInfo.project.name}-${name}.png`);
  await page.screenshot({ path: file, fullPage: true });
  await testInfo.attach(name, { path: file, contentType: 'image/png' });
}

// The theme script follows the system's dark mode while the choice is "system".
async function useLook(page, look) {
  await page.emulateMedia({ colorScheme: look === 'night' ? 'dark' : 'light' });
  await expect(page.locator('html')).toHaveAttribute('data-theme', look === 'night' ? 'dark' : 'light');
  // Buttons fade to the new colours; shoot once they got there. A button that
  // is not drawn (in a closed <details>) never runs its fade, so it is not awaited.
  await page.evaluate(() =>
    Promise.all(
      document
        .getAnimations()
        .filter((a) => a instanceof CSSTransition && a.effect.target.checkVisibility())
        .map((a) => a.finished.catch(() => {})),
    ),
  );
}

// A page by night (`<name>-night`), with nothing lit and every button edged
// (#231); the page is back to the day look after.
async function nightShot(page, testInfo, name) {
  await useLook(page, 'night');
  await expectNoGlare(page);
  await expectButtonEdges(page);
  await shot(page, testInfo, `${name}-night`);
  await useLook(page, 'day');
}

// A status page by night (`<name>-night`) and as someone with deuteranopia sees
// it by day (`<name>-deuteranopia`); the page is back to the day look after.
async function statusShots(page, testInfo, name) {
  await nightShot(page, testInfo, name);
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('Emulation.setEmulatedVisionDeficiency', { type: 'deuteranopia' });
  await shot(page, testInfo, `${name}-deuteranopia`);
  await cdp.send('Emulation.setEmulatedVisionDeficiency', { type: 'none' });
  await cdp.detach();
}

module.exports = { shot, useLook, nightShot, statusShots };
