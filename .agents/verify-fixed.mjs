import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { chromium } from '/root/.npm/_npx/e41f203b7505f1fb/node_modules/playwright/index.mjs';

const ROOT = path.resolve('lib/citri/dashboard/build');
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json' };
const status = {
  ok: true, action: 'status', busy: false, publisher_reachable: true, queued: 0,
  backends: [
    { backend: 'qwen4', unit: 'citri-qwen4.service', state: 'active', active: true, ip: '127.0.0.1', port: 39115, requests: 6, uptime: 922 },
    { backend: 'muse', unit: 'citri-muse.service', state: 'inactive', active: false, ip: '127.0.0.1', port: 39116, requests: 0, uptime: null }
  ],
  recent: []
};
const server = http.createServer((req, res) => {
  const url = req.url.split('?')[0];
  if (url === '/control/status') { res.writeHead(200, { 'content-type': 'application/json' }); return res.end(JSON.stringify(status)); }
  if (url === '/control/settings') { res.writeHead(200, { 'content-type': 'application/json' }); return res.end(JSON.stringify({ busy_strict: false, auto_switch: false })); }
  if (url === '/metrics/stream') { res.writeHead(200, { 'content-type': 'text/event-stream' }); return res.write('retry: 2000\n\n: keepalive\n\n'); }
  const rel = url.startsWith('/monitor/') ? url.slice('/monitor/'.length) : 'index.html';
  const file = path.join(ROOT, rel);
  if (!fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404); return res.end('not found'); }
  res.writeHead(200, { 'content-type': MIME[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});
await new Promise(r => server.listen(18080, '127.0.0.1', r));

const browser = await chromium.launch({ executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell' });
const page = await browser.newPage();
const events = [];
page.on('console', m => events.push(`[console:${m.type()}] ${m.text()}`));
page.on('pageerror', e => events.push(`[pageerror] ${e.message}`));
page.on('request', r => { if (r.url().includes('/control/')) events.push(`[REQ] ${r.url()}`); });
page.on('response', r => { if (r.url().includes('/control/')) events.push(`[RESP ${r.status()}] ${r.url()}`); });
await page.goto('http://127.0.0.1:18080/monitor', { waitUntil: 'load' });
await page.waitForTimeout(1500);
await page.getByRole('tab', { name: 'Controls' }).first().click();
await page.waitForTimeout(500);
const text = await page.locator('section[aria-label="Engine control"]').textContent();
console.log('ENGINE OFFLINE BANNER:', text.includes('engine offline') ? 'YES (BAD)' : 'NO (GOOD)');
console.log('BACKEND qwen4/39115:', text.includes('qwen4') && text.includes('39115') ? 'YES (GOOD)' : 'NO (BAD)');
console.log('No backend reported yet:', text.includes('No backend reported yet') ? 'YES (BAD)' : 'NO (GOOD)');
events.forEach(e => console.log(e));
await browser.close();
server.close();
