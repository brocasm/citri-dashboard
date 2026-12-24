import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Source assertions for Wave 4 Controls wiring (02-PLAN §3.6, W4-T3).
const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');
const controlsView = readFileSync(new URL('../src/lib/ControlsView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const controlsSvelte = readFileSync(new URL('../src/lib/controls.svelte.js', import.meta.url), 'utf8');

test('Controls trigger sits between stats and info', () => {
  const stats = page.indexOf('value="stats"');
  const controls = page.indexOf('value="controls"');
  const info = page.indexOf('value="info"');
  assert.ok(stats > -1 && controls > -1 && info > -1);
  assert.ok(stats < controls && controls < info, `order stats(${stats}) < controls(${controls}) < info(${info})`);
});

test('ControlsView is rendered with the controls instance', () => {
  assert.match(page, /<ControlsView controls=\{controls\}/);
  assert.match(page, /engine=\{live\.snapshot \? live\.snapshot\.engine : null\}/);
  assert.match(page, /controls\.start\(\)/);
  assert.match(page, /controls\.stop\(\)/);
});

test('ControlsView: exactly two options qwen4 and muse, inline confirm is an alertdialog', () => {
  const options = [...controlsView.matchAll(/<option value="([^"]+)"/g)].map((m) => m[1]);
  assert.deepEqual(options, ['qwen4', 'muse']);
  assert.match(controlsView, /role="alertdialog"/);
  assert.match(controlsView, /aria-labelledby=/);
  assert.match(controlsView, /aria-busy=\{busy\}/);
});

test('ControlsView uses runes only: no on:click, no slots', () => {
  assert.doesNotMatch(controlsView, /on:click/);
  assert.doesNotMatch(controlsView, /<slot/);
  assert.doesNotMatch(page, /on:click/);
  assert.doesNotMatch(page, /<slot/);
});

test('app.css carries the Variant B control classes, no new palette tokens', () => {
  for (const selector of ['.btn', '.btn-row', '.state-banner', '.big-badge', '.state-detail', '.inline-confirm', '.err-banner']) {
    assert.ok(appCss.includes(selector), `app.css must contain ${selector}`);
  }
});

test('LiveView RAM label renamed (D-7)', () => {
  assert.match(liveView, /Engine process RAM/);
  assert.doesNotMatch(liveView, /Server \+ Dashboard RAM/);
});

test('ControlsView: daemon down disables all action buttons (E-16)', () => {
  // Source assertion: each enablement derivation must include the daemonDown gate.
  for (const name of ['startEnabled', 'stopEnabled', 'restartEnabled']) {
    const m = controlsView.match(new RegExp(`const ${name} = \\$derived\\(([^;]+?)\\);`));
    assert.ok(m, `${name} derivation must exist`);
    assert.match(m[1], /!daemonDown/, `${name} must gate on !daemonDown (daemon down disables it)`);
  }
  // The offline banner must not claim the daemon is operational.
  assert.doesNotMatch(controlsView, /control daemon and this tab are operational/);
  assert.match(controlsView, /control daemon is unreachable/);
});

test('controls.svelte.js holds no module-scope $state', () => {
  // Every $state() must sit inside the createControls() factory.
  assert.match(controlsSvelte, /export function createControls\(\)/);
  const factoryStart = controlsSvelte.indexOf('export function createControls()');
  assert.ok(factoryStart > -1);
  assert.doesNotMatch(controlsSvelte.slice(0, factoryStart), /\$state\(/);
  // No top-level mutable state: only the export function may exist.
  const topLevel = controlsSvelte
    .split('\n')
    .filter((line) => /^\s*(let|const|var)\s/.test(line) && !/^\s{2,}/.test(line));
  assert.deepEqual(topLevel, []);
});

// --- HF14: settings section (busy_strict + auto_switch toggles) -------------
test('ControlsView renders a Settings section with two Switch toggles', () => {
  assert.match(controlsView, /Settings/);
  const roots = [...controlsView.matchAll(/<Switch\.Root/g)];
  assert.equal(roots.length, 2, 'exactly two Switch.Root toggles (busy_strict, auto_switch)');
  assert.match(controlsView, /id="settings-busy-strict"/);
  assert.match(controlsView, /id="settings-auto-switch"/);
  // bits-ui Switch pattern (LiveView L114-120): onCheckedChange wiring, no on:click.
  assert.match(controlsView, /onCheckedChange=/);
});

test('ControlsView toggles read the settings flags and write through controls', () => {
  assert.match(controlsView, /controls\.settings/);
  assert.match(controlsView, /controls\.setSetting\(/);
  // The component loads the flags on mount (PUT then re-read lives in the core).
  assert.match(controlsView, /controls\.loadSettings\(\)/);
});

// --- HF15: per-backend engine table (IP/port/requests/uptime) ---------------
test('ControlsView renders a per-backend table with IP, port, requests, uptime columns', () => {
  assert.match(controlsView, /aria-label="Backend details"/);
  for (const header of ['Backend', 'IP', 'Port', 'Requests', 'Uptime', 'State']) {
    assert.match(controlsView, new RegExp(`<th>${header}</th>`), `missing column ${header}`);
  }
  // Rows come from the status payload backends; IP is the constant child bind.
  assert.match(controlsView, /\{#each backends as b/);
  assert.match(controlsView, /127\.0\.0\.1/);
  assert.match(controlsView, /b\.requests/);
  assert.match(controlsView, /fmtUptime/);
});
