// Screenshot harness: local chromium headless, dark + light + busy sections.
import { createRequire } from 'node:module';
const require_ = createRequire('/usr/local/lib/node_modules/@playwright/test/package.json');
const { chromium } = require_('@playwright/test');

const browser = await chromium.launch({
  headless: true,
  executablePath: '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell'
});
const page = await browser.newPage({ viewport: { width: 1200, height: 1400 } });
await page.goto('file:///root/workspace/citri-project/citri-dashboard/.agents/hf16-preview/preview.html');
await page.waitForTimeout(300);

const outDir = '/root/workspace/citri-project/citri-dashboard/.agents/hf16-preview';
await page.screenshot({ path: outDir + '/dark-full.png', fullPage: true });

// light theme: toggle data-theme
await page.evaluate(() => { document.documentElement.setAttribute('data-theme', 'light'); });
await page.waitForTimeout(200);
await page.screenshot({ path: outDir + '/light-full.png', fullPage: true });

// back to dark, crop the busy section (3rd section)
await page.evaluate(() => { document.documentElement.setAttribute('data-theme', 'dark'); });
await page.waitForTimeout(200);
const busy = await page.locator('section[aria-label="Key indicators"]').nth(2);
await busy.screenshot({ path: outDir + '/dark-busy-cards.png' });

// after-section crop (2nd section)
const after = await page.locator('section[aria-label="Key indicators"]').nth(1);
await after.screenshot({ path: outDir + '/dark-after-cards.png' });

await browser.close();
console.log('screenshots done');