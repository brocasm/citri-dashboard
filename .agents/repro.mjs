import { chromium } from '/root/.npm/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
const KEY = 'bonsai-xIRXCMFwQr_AtXZYr5Aiwwkm3qkfpAxo_DmOhUdV0GQ';
const browser = await chromium.launch({ executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell' });
const page = await browser.newPage();
const logs = [];
page.on('console', m => logs.push(`[${m.type()}] ${m.text()}`));
page.on('pageerror', e => logs.push(`[pageerror] ${e.message}`));
page.on('response', r => { if (r.url().includes('control')) logs.push(`[resp ${r.status()}] ${r.url()}`); });
await page.goto('http://cachyos-ia.netbird.grevire:8080/dashboard/login', { waitUntil: 'networkidle' });
await page.fill('input[name=token]', KEY);
await page.click('button[type=submit]');
await page.waitForURL('**/monitor', { timeout: 10000 });
await page.waitForTimeout(3000);
const tab = page.locator('[role=tab]', { hasText: 'Controls' });
if (await tab.count()) { await tab.first().click(); await page.waitForTimeout(2000); }
const body = await page.textContent('body');
console.log('BODY-ENGINE:', body.includes('ENGINE OFFLINE') ? 'ENGINE OFFLINE' : 'no-offline-banner');
console.log('LOGS:'); logs.forEach(l => console.log(l));
await browser.close();