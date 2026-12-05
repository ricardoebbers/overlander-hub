// Touch targets: on a phone every visible control is at least 44 × 44 CSS px.
// A link inside a sentence is exempt (WCAG 2.5.8's inline exception); a
// checkbox or radio counts with the <label> around it, which is what a finger hits.
const { expect } = require('@playwright/test');

const MIN = 44;

// Within `within` (a CSS selector) when given, else the whole page.
async function expectFingerSized(page, within = null) {
  const small = await page.evaluate(([min, within]) => {
    const root = within ? document.querySelector(within) : document;
    const controls = root.querySelectorAll('a[href], button, input:not([type=hidden]), select, textarea, [role=button]');
    return [...controls].flatMap((el) => {
      if (!el.checkVisibility()) return [];
      const inSentence =
        el.tagName === 'A' &&
        getComputedStyle(el).display === 'inline' &&
        el.parentElement.textContent.trim() !== el.textContent.trim();
      if (inSentence) return [];
      const target = ['checkbox', 'radio'].includes(el.type) ? el.closest('label') ?? el : el;
      const { width, height } = target.getBoundingClientRect();
      // Half a pixel of slack for sub-pixel layout (2.75rem is exactly 44 px).
      if (width + 0.5 >= min && height + 0.5 >= min) return [];
      const name = (el.getAttribute('aria-label') || el.textContent || el.name || '').trim().slice(0, 40);
      return [`${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''} "${name}" ${Math.round(width)}×${Math.round(height)}`];
    });
  }, [MIN, within]);
  expect(small, `controls under ${MIN} × ${MIN} px`).toEqual([]);
}

// The first screen of a glance page (#233): every element matching each
// selector is whole without scrolling, above the owner's bar at the bottom of
// a phone when there is one (Playwright's toBeInViewport does not see the bar).
async function expectOnFirstScreen(page, selectors) {
  await page.evaluate(() => window.scrollTo(0, 0));
  const out = await page.evaluate((selectors) => {
    const bar = document.querySelector('nav ul');
    const fixed = bar && getComputedStyle(bar).position === 'fixed';
    const end = fixed ? bar.getBoundingClientRect().top : window.innerHeight;
    return selectors.flatMap((selector) => {
      const found = [...document.querySelectorAll(selector)];
      if (found.length === 0) return [`${selector}: none on the page`];
      return found.flatMap((el) => {
        const { bottom } = el.getBoundingClientRect();
        // Half a pixel of slack for sub-pixel layout.
        if (bottom <= end + 0.5) return [];
        return [`${selector}${el.id ? ` #${el.id}` : ''} ends at ${Math.round(bottom)} px, the first screen at ${Math.round(end)} px`];
      });
    });
  }, selectors);
  expect(out, 'off the first screen').toEqual([]);
}

module.exports = { expectFingerSized, expectOnFirstScreen };
