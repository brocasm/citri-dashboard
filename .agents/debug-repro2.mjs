import { chromium } from '/root/.npm/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
const COOKIE = '8125f960c1f5f3d354c05b096a10df191368ef8c226c1ab8af5cfc56c7d53488';
const browser = await chromium.launch({ executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell' });
const context = await browser.newContext();
await context.addCookies([{ name: 'citri_session', value: COOKIE, domain: 'cachyos-ia.netbird.grevire', path: '/', sameSite: 'Strict' }]);
const page = await context.newPage();
const t0 = Date.now();
const events = [];
page.on('console', m => events.push(`[console:${m.type()}] ${m.text()}`));
page.on('pageerror', e => events.push(`[pageerror] ${e.message}`));
page.on('request', r => { if (r.url().includes('/control/')) events.push(`[${Date.now()-t0}ms REQ] ${r.url().replace('http://cachyos-ia.netbird.grevire:8080','')}`); });
page.on('response', async r => { if (r.url().includes('/control/')) events.push(`[${Date.now()-t0}ms RESP ${r.status()}] ${r.url().replace('http://cachyos-ia.netbird.grevire:8080','')} ${(await r.text()).slice(0,200)}`); });
await page.goto('http://cachyos-ia.netbird.grevire:8080/monitor', { waitUntil: 'load' });
await page.waitForTimeout(7000);
const controlsTab = page.getByRole('tab', { name: 'Controls' });
events.push(`[tab count] ${await controlsTab.count()}`);
if (await controlsTab.count()) { await controlsTab.first().click(); await page.waitForTimeout(1500); }
const banner = page.locator('.state-banner').allTextContents();
const controlsSection = page.locator('section[aria-label="Engine control"]');
events.push('[controls section count] ' + await controlsSection.count());
if (await controlsSection.count()) {
  events.push('[CONTROLS TEXT] ' + (await controlsSection.first().textContent()).slice(0, 900));
}
events.push('[BANNERS] ' + JSON.stringify(await banner));
events.forEach(e => console.log(e));
await browser.close();
