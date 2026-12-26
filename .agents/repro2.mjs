import { chromium } from '/root/.npm/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';
const KEY = 'bonsai-xIRXCMFwQr_AtXZYr5Aiwwkm3qkfpAxo_DmOhUdV0GQ';
const browser = await chromium.launch({ executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell' });
const page = await browser.newPage();
const logs = [];
page.on('console', m => logs.push(`[${m.type()}] ${m.text()}`));
page.on('response', r => {
  if (r.url().includes('_app/immutable')) logs.push(`[resp ${r.status()}] ${r.url().split('/').pop()}`);
});
await page.goto('http://cachyos-ia.netbird.grevire:8080/dashboard/login', { waitUntil: 'networkidle' });
await page.fill('input[name=token]', KEY);
await page.click('button[type=submit]');
await page.waitForURL('**/monitor', { timeout: 10000 });
await page.waitForTimeout(3000);
// Check cookies
const cookies = await page.context().cookies(); console.log('FULL COOKIE:', JSON.stringify(cookies.map(c=>({name:c.name,domain:c.domain,path:c.path,sameSite:c.sameSite,secure:c.secure,expires:c.expires})),null,1));
console.log('COOKIES:', cookies.map(c => `${c.name}=${c.value.slice(0,12)}... path=${c.path} sameSite=${c.sameSite}`).join(' | '));
console.log('ASSET-RESPONSES:'); logs.forEach(l => console.log(l)); const reqs = []; page.on('request', r => { if (r.url().includes('_app/immutable')) reqs.push(r.url().split('/').pop()); });
await browser.close();