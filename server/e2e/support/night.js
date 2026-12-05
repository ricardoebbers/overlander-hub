// Checks on the looks' colours as the browser paints them (#231). Colours are
// painted on a one-pixel canvas, so oklch, color-mix and opacity all come out
// as the screen's sRGB; contrast is WCAG 2's ratio.
const { expect } = require('@playwright/test');

// In the page: window.paint(...colours) paints the colours one over the other
// on black and returns the pixel's luminance (WCAG 2) and its "r,g,b";
// window.surface(el) is the background of el's nearest opaque ancestor.
// Only background colours count: not images (map tiles), gradients or ::before.
function installPaint() {
  if (window.paint) return;
  const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
  window.paint = (...colours) => {
    for (const colour of ['#000', ...colours]) {
      ctx.fillStyle = colour;
      ctx.fillRect(0, 0, 1, 1);
    }
    const [r, g, b] = ctx.getImageData(0, 0, 1, 1).data;
    const linear = [r, g, b].map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
    return { luminance: 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2], rgb: `${r},${g},${b}` };
  };
  window.ratio = (a, b) => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
  window.surface = (el) => {
    for (let p = el.parentElement; p; p = p.parentElement) {
      const bg = getComputedStyle(p).backgroundColor;
      if (window.paint(bg).rgb === window.paint('#fff', bg).rgb) return bg;
    }
    return getComputedStyle(document.documentElement).backgroundColor;
  };
}

// By night nothing larger than a button's label is lit: no element over
// 2,000 px² (a 14 px label is about 1,100) has a light background (luminance
// over 0.1; the night text is 0.73, the night primary button's fill 0.05). A
// status (a badge) is exempt: it is its own label, and its colour is its meaning.
async function expectNoGlare(page) {
  await page.evaluate(installPaint);
  const lit = await page.evaluate(() =>
    [...document.querySelectorAll('body *')].flatMap((el) => {
      if (!el.checkVisibility() || el.closest('.badge')) return [];
      const { width, height } = el.getBoundingClientRect();
      if (width * height <= 2000) return [];
      const { luminance } = window.paint(window.surface(el), getComputedStyle(el).backgroundColor);
      if (luminance <= 0.1) return [];
      const name = (el.id || el.getAttribute('class') || el.tagName).slice(0, 60);
      return [`${name} ${Math.round(width)}×${Math.round(height)} at ${luminance.toFixed(2)}`];
    }),
  );
  expect(lit, 'lit areas by night').toEqual([]);
}

// Every button (and the theme switch, and the map's zoom buttons) has an edge
// or a fill of at least 3:1 against the surface it sits on. A disabled button
// is exempt (ADR 0014: it loses its edge). The zoom buttons are measured
// against the map's own background, not the tiles under them (ADR 0014 gives
// their figures against the tiles' colours).
async function expectButtonEdges(page) {
  await page.evaluate(installPaint);
  const faint = await page.evaluate(() => {
    const buttons = [
      ...document.querySelectorAll('.btn:not(:disabled, [disabled], .btn-disabled), .leaflet-bar'),
      ...new Set([...document.querySelectorAll('[data-phx-theme]')].map((b) => b.parentElement)),
    ];
    return buttons.flatMap((el) => {
      if (!el.checkVisibility()) return [];
      const style = getComputedStyle(el);
      const around = window.surface(el);
      const base = window.paint(around).luminance;
      const edge = parseFloat(style.borderTopWidth) > 0 ? window.paint(around, style.borderTopColor).luminance : base;
      const fill = window.paint(around, style.backgroundColor).luminance;
      const best = Math.max(window.ratio(edge, base), window.ratio(fill, base));
      if (best >= 3) return [];
      const name = (el.id || el.textContent.trim() || el.getAttribute('class')).slice(0, 40);
      return [`"${name}" ${best.toFixed(1)}:1`];
    });
  });
  expect(faint, 'buttons with no edge or fill of 3:1').toEqual([]);
}

// The phone's browser bar (theme-color) and the overscroll area (the root's
// background) are the page's colour in the current look; returns it as "r,g,b".
async function expectBarFollowsLook(page) {
  await page.evaluate(installPaint);
  const [bar, root] = await page.evaluate(() => [
    window.paint(document.querySelector('meta[name=theme-color]').content).rgb,
    window.paint(getComputedStyle(document.documentElement).backgroundColor).rgb,
  ]);
  // A channel may round one step apart between the two conversions.
  bar.split(',').forEach((v, i) => expect(Math.abs(v - root.split(',')[i])).toBeLessThanOrEqual(1));
  return bar;
}

module.exports = { expectNoGlare, expectButtonEdges, expectBarFollowsLook };
