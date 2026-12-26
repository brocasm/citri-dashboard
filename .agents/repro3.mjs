import { chromium } from '/root/.npm/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
const KEY = 'bonsai-xIRXCMFwQr_AtXZYr5Aiwwkm3qkfpAxo_DmOhUdV0GQ';
const browser = await chromium.launch({ executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell' });
const page = await browser.newPage();
const assetReqs = [];
page.on('request', r => {
  if (r.url().includes('_app/immutable')) {
    const h = r.headers();
    assetReqs.push({ url: r.url().split('/').pop(), cookie: h['cookie'] ? h['cookie'].slice(0, 30) : 'NONE' });
  }
});
await page.goto('http://cachyos-ia.netbird.grevire:8080/dashboard/login', { waitUntil: 'networkidle' });
await page.fill('input[name=token]', KEY);
await page.click('button[type=submit]');
await page.waitForURL('**/monitor', { timeout: 10000 });
await page.waitForTimeout(2000);
console.log('ASSET REQUESTS (cookie header sent?):');
assetReqs.forEach(a => console.log(`  ${a.url}: cookie=${a.cookie}`));
await browser.close();