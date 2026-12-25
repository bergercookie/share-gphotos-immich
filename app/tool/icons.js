// Renders the launcher and web icons from one drawing. Run: just app::icons
const { chromium } = require('playwright');
const path = require('path');
const root = path.join(__dirname, '..');
const svg = (inset, round) => {
  const s = 24 - inset; // smaller drawing for masked icons
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 108 108"><rect width="108" height="108" rx="${round}" fill="#0B3558"/>
<g transform="translate(54 55) scale(${s / 16}) translate(-54 -55)" stroke="#F1F7FA" stroke-width="3" fill="none">
<path d="M27 37L54 44V73L27 66Z" fill="#F1F7FA" stroke="none"/><path d="M27 37L54 44L81 37V66L54 73L27 66ZM54 44V73"/></g></svg>`;
};
const out = [
  ...Object.entries({ mdpi: 48, hdpi: 72, xhdpi: 96, xxhdpi: 144, xxxhdpi: 192 }).map(([d, n]) => [`android/app/src/main/res/mipmap-${d}/ic_launcher.png`, n, 0, 20]),
  ['web/icons/icon-192.png', 192, 0, 20], ['web/icons/icon-512.png', 512, 0, 20],
  ['web/icons/icon-maskable-512.png', 512, 8, 0], ['web/favicon.png', 48, 0, 16],
];
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage();
  for (const [file, n, inset, round] of out) {
    await p.setViewportSize({ width: n, height: n });
    await p.setContent(`<style>*{margin:0}svg{display:block;width:${n}px}</style>${svg(inset, round)}`);
    await p.screenshot({ path: path.join(root, file), omitBackground: true });
  }
  await b.close();
})();
