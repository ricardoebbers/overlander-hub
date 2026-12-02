// Named screenshots for the PR's "Validation" section: artifacts/shots/<project>-<name>.png
const path = require('path');

async function shot(page, testInfo, name) {
  const file = path.join(__dirname, '..', 'artifacts', 'shots', `${testInfo.project.name}-${name}.png`);
  await page.screenshot({ path: file, fullPage: true });
  await testInfo.attach(name, { path: file, contentType: 'image/png' });
}

module.exports = { shot };
