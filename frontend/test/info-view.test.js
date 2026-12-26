import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const view = readFileSync(new URL('../src/lib/InfoView.svelte', import.meta.url), 'utf8');
const css = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');

test('InfoView imports and calls backendsView (no hardcoded backend/gem names)', () => {
  assert.match(view, /from\s+['"]#lib\/derive\.js['"]/);
  assert.match(view, /backendsView\s*\(/);
  for (const forbidden of ['qwen4', 'muse', 'citri-qwen4', 'citri-muse', 'MuseGlimmer']) {
    assert.ok(!view.includes(forbidden), `InfoView.svelte must not hardcode ${forbidden}`);
  }
});

test('InfoView renders the Backends card with tablist, table and update badges', () => {
  for (const needle of [
    'class="tabs"', 'role="tablist"', 'role="tab"', 'aria-selected', 'aria-label="Backends"',
    'scope="col"', 'scope="row"', 'No backends reported.', 'class="card backends-card"',
    'class={`badge ${row.variant}`}'
  ]) {
    assert.ok(view.includes(needle), `InfoView.svelte missing: ${needle}`);
  }
});

test('InfoView side-line says the dashboard is checked against RubyGems, not GitHub', () => {
  assert.match(view, /the dashboard against RubyGems/);
  assert.ok(!view.includes('GitHub'), 'InfoView.svelte must not mention GitHub releases');
});

test('InfoView keeps the six existing info cards', () => {
  for (const label of ['citri-core version', 'Backend', 'Dashboard version', 'Mode',
                       'citri-core updates', 'Dashboard updates']) {
    assert.ok(view.includes(label), `InfoView.svelte missing card label: ${label}`);
  }
});

test('app.css defines the full-width backends card', () => {
  assert.ok(css.includes('.card.backends-card'), 'app.css missing .card.backends-card');
});

test('InfoView renders the update card with confirm dialog and live status', () => {
  for (const needle of [
    'hasUpdates(', 'class="card update-card"', 'disabled={!canUpdate}',
    'role="status"', 'aria-live="polite"', 'role="alertdialog"', 'controls.update()',
    'Install available updates for the dashboard, core and backends, then restart the service?'
  ]) {
    assert.ok(view.includes(needle), `InfoView.svelte missing: ${needle}`);
  }
  // No hardcoded gem name in the update card (forbidden backend names already checked above).
  assert.ok(!view.includes('citri-server'), 'update card must not hardcode a gem name');
});

test('+page.svelte passes controls to InfoView', () => {
  assert.match(page, /<InfoView[^>]*controls=\{controls\}/);
});

test('app.css defines the full-width update card', () => {
  assert.ok(css.includes('.card.update-card'), 'app.css missing .card.update-card');
});
