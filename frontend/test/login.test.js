import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';

// HF13: the login page is a SvelteKit route styled by the design system
// (app.css), not the backend inline form. Contract pins: POST to
// /dashboard/login with the form field `token`, labelled + required password,
// styled submit button, dark default theme, accessible feedback region.
// Same static-source pattern as page-v1.test.js (no DOM renderer in this repo).
const src = readFileSync(new URL('../src/routes/login/+page.svelte', import.meta.url), 'utf8');

test('login page posts the token field to /dashboard/login', () => {
  assert.match(src, /action="\/dashboard\/login"/);
  assert.match(src, /method="post"/);
  assert.match(src, /name="token"/);
});

test('token input is a labelled, required password field', () => {
  assert.match(src, /type="password"/);
  assert.match(src, /required/);
  assert.match(src, /<label[^>]+for="token"/);
});

test('submit button uses the design-system button class', () => {
  assert.match(src, /type="submit"/);
  assert.match(src, /class="[^"]*\bui-btn\b[^"]*"/);
});

test('dark theme is the default (no light toggle baked in)', () => {
  assert.doesNotMatch(src, /setTheme\(/);
  assert.match(src, /data-theme="dark"/);
});

test('login feedback is announced via a live region', () => {
  assert.match(src, /role="status"/);
  assert.match(src, /aria-live="assertive"/);
});

test('login route emits a static page in the committed build', () => {
  const page = new URL('../build/login.html', import.meta.url);
  assert.ok(existsSync(page), 'npm run build must emit build/login.html');
  const html = readFileSync(page, 'utf8');
  assert.match(html, /name="token"/);
  assert.match(html, /\/dashboard\/login/);
});
