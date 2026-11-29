// Renders the app icon from AppIcon.svg / AppIcon-small.svg into
// App/Resources/Assets.xcassets/AppIcon.appiconset and App/AppIcon.icns.
// Needs Node with Playwright (Chromium): `node design/app-icon/render.js` from the repo root.
const fs = require('fs');
const path = require('path');
const { chromium } = require('playwright');

const here = __dirname;
const root = path.join(here, '..', '..');
const setDir = path.join(root, 'App', 'Resources', 'Assets.xcassets', 'AppIcon.appiconset');
const big = fs.readFileSync(path.join(here, 'AppIcon.svg'), 'utf8');
// 16 and 32 px use a simplified drawing (no rim, one star) so they stay crisp.
const small = fs.readFileSync(path.join(here, 'AppIcon-small.svg'), 'utf8');

// [file name, pixels, idiom size, scale]
const slots = [
  ['icon_16x16.png', 16, '16x16', '1x'], ['icon_16x16@2x.png', 32, '16x16', '2x'],
  ['icon_32x32.png', 32, '32x32', '1x'], ['icon_32x32@2x.png', 64, '32x32', '2x'],
  ['icon_128x128.png', 128, '128x128', '1x'], ['icon_128x128@2x.png', 256, '128x128', '2x'],
  ['icon_256x256.png', 256, '256x256', '1x'], ['icon_256x256@2x.png', 512, '256x256', '2x'],
  ['icon_512x512.png', 512, '512x512', '1x'], ['icon_512x512@2x.png', 1024, '512x512', '2x'],
];
// ICNS chunk types keyed by pixel size (PNG payloads).
const icnsTypes = [['icp4', 16], ['icp5', 32], ['icp6', 64], ['ic07', 128], ['ic08', 256], ['ic09', 512], ['ic10', 1024]];

(async () => {
  fs.mkdirSync(setDir, { recursive: true });
  const browser = await chromium.launch();
  const page = await browser.newPage({ deviceScaleFactor: 1 });
  const cache = {};
  async function render(px) {
    if (cache[px]) return cache[px];
    const svg = px <= 32 ? small : big;
    await page.setViewportSize({ width: px, height: px });
    await page.setContent(`<html><body style="margin:0;background:transparent">${svg.replace('<svg ', `<svg width="${px}" height="${px}" `)}</body></html>`);
    cache[px] = await page.screenshot({ omitBackground: true, clip: { x: 0, y: 0, width: px, height: px } });
    return cache[px];
  }
  const images = [];
  for (const [file, px, size, scale] of slots) {
    fs.writeFileSync(path.join(setDir, file), await render(px));
    images.push({ filename: file, idiom: 'mac', scale, size });
  }
  fs.writeFileSync(path.join(setDir, 'Contents.json'), JSON.stringify({ images, info: { author: 'xcode', version: 1 } }, null, 2) + '\n');

  const chunks = [];
  for (const [type, px] of icnsTypes) {
    const data = await render(px);
    const head = Buffer.alloc(8); head.write(type, 0, 'ascii'); head.writeUInt32BE(data.length + 8, 4);
    chunks.push(head, data);
  }
  const body = Buffer.concat(chunks);
  const head = Buffer.alloc(8); head.write('icns', 0, 'ascii'); head.writeUInt32BE(body.length + 8, 4);
  fs.writeFileSync(path.join(root, 'App', 'AppIcon.icns'), Buffer.concat([head, body]));
  await browser.close();
  console.log('Wrote', setDir, 'and App/AppIcon.icns');
})();
