import { chromium } from '/root/.npm/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
const COOKIE = '8125f960c1f5f3d354c05b096a10df191368ef8c226c1ab8af5cfc56c7d53488';
const browser = await chromium.launch({ executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell' });
const context = await browser.newContext();
await context.addCookies([{ name: 'citri_session', value: COOKIE, domain: 'cachyos-ia.netbird.grevire', path: '/', sameSite: 'Strict' }]);
const page = await context.newPage();
const logs = [];
page.on('console', m => logs.push(`[console:${m.type()}] ${m.text()}`));
page.on('pageerror', e => logs.push(`[pageerror] ${e.message}\n${e.stack || ''}`));
page.on('request', r => { if (!r.url().includes('_app/immutable/assets')) logs.push(`[req] ${r.method()} ${r.url().replace('http://cachyos-ia.netbird.grevire:8080','')} cookie=${r.headers()['cookie'] ? 'YES' : 'NO'}`); });
page.on('response', async r => {
  if (!r.url().includes('_app/immutable/assets')) {
    let body = '';
    try { body = (await r.text()).slice(0, 300); } catch {}
    logs.push(`[resp ${r.status()}] ${r.url().replace('http://cachyos-ia.netbird.grevire:8080','')} body=${body}`);
  }
});
await page.goto('http://cachyos-ia.netbird.grevire:8080/monitor', { waitUntil: 'load' });
await page.waitForTimeout(3000);
const tab = page.locator('[role=tab]', { hasText: 'Controls' });
if (await tab.count()) { await tab.first().click(); await page.waitForTimeout(3000); }
const body = await page.textContent('body');
console.log('=== DOM ===');
console.log(body.slice(0, 2000));
console.log('=== LOGS ===');
logs.forEach(l => console.log(l));
await browser.close();
