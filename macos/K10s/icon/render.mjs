// Renders k10s-icon.svg into AppIcon.iconset (ADR 0008).
// Usage: node macos/K10s/icon/render.mjs   (needs Playwright with Chromium)
import { createRequire } from 'node:module';
import { readFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const { chromium } = createRequire(import.meta.url)('playwright'); // resolved like require(), so a global install works
const dir = dirname(fileURLToPath(import.meta.url));
const svg = readFileSync(join(dir, 'k10s-icon.svg'), 'utf8');
const out = join(dir, 'AppIcon.iconset');
mkdirSync(out, { recursive: true });

const browser = await chromium.launch();
const page = await browser.newPage();
for (const base of [16, 32, 128, 256, 512]) {
  for (const scale of [1, 2]) {
    const px = base * scale;
    const small = px <= 32; // belly grooves vanish below 64 px
    await page.setViewportSize({ width: px, height: px });
    await page.setContent(
      `<style>html,body{margin:0;background:transparent}svg{display:block;width:${px}px;height:${px}px}` +
        (small ? '#full{display:none}#small{display:inline}' : '') + `</style>${svg}`);
    const name = `icon_${base}x${base}${scale === 2 ? '@2x' : ''}.png`;
    await page.screenshot({ path: join(out, name), omitBackground: true });
  }
}
await browser.close();
