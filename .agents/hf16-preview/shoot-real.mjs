// Real dashboard captures via the visual harness (busy state), dark + light.
import { createRequire } from 'node:module';
const require_ = createRequire('/usr/local/lib/node_modules/@playwright/test/package.json');
const { chromium } = require_('@playwright/test');

const browser = await chromium.launch({
  headless: true,
  executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell'
});
const page = await browser.newPage({ viewport: { width: 1280, height: 1600 } });

// reset then writing (busy) state
await page.goto('http://127.0.0.1:18080/__harness/reset');
await page.goto('http://127.0.0.1:18080/__harness/state?name=writing');
await page.goto('http://127.0.0.1:18080/monitor', { waitUntil: 'domcontentloaded' });
await page.waitForTimeout(4000); // SSE stream keeps network idle from firing

const outDir = '/root/workspace/citri-project/citri-dashboard/.agents/hf16-preview';
await page.screenshot({ path: outDir + '/real-dark-busy.png', fullPage: true });

await page.evaluate(() => {
  localStorage.setItem('citri-dashboard-theme', 'light');
  document.documentElement.setAttribute('data-theme', 'light');
});
await page.waitForTimeout(400);
await page.screenshot({ path: outDir + '/real-light-busy.png', fullPage: true });

await browser.close();
console.log('real captures done');