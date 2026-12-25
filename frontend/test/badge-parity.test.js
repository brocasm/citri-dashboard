import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { phaseBadge, phaseVariant } from '../src/lib/derive.js';

// HF12: the header state badge must be an exact copy of the WIP card badge —
// both derive text+variant from the single source of truth in derive.js, and
// the header badges must be pushed to the right of the header row.

const live = (overrides) => ({
  state: 'idle', busy: false, phase: null,
  ...overrides
});

test('phaseBadge/phaseVariant parity: busy decode → same text and variant as card', () => {
  // Card contract: busy → warning; text = phaseLabel(phase) (fallback state).
  const card = { text: phaseBadge(live({ busy: true, state: 'decode', phase: 'writing' })), variant: phaseVariant(live({ busy: true, state: 'decode', phase: 'writing' })) };
  assert.equal(card.text, 'writing');
  assert.equal(card.variant, 'warning');
  // Header consumes the same function — identical output by construction.
  assert.equal(phaseBadge(live({ busy: true, state: 'decode', phase: 'writing' })), card.text);
  assert.equal(phaseVariant(live({ busy: true, state: 'decode', phase: 'writing' })), card.variant);
});

test('phaseBadge/phaseVariant parity: idle → same text and variant as card', () => {
  assert.equal(phaseBadge(live({ busy: false })), 'idle');
  assert.equal(phaseVariant(live({ busy: false })), 'success');
});

test('phaseBadge: busy with unknown phase falls back to state label', () => {
  assert.equal(phaseBadge(live({ busy: true, state: 'prefill', phase: 'weird' })), 'prefill');
  assert.equal(phaseVariant(live({ busy: true, state: 'prefill', phase: 'weird' })), 'warning');
});

test('phaseBadge/phaseVariant: no snapshot → — / secondary', () => {
  assert.equal(phaseBadge(null), '—');
  assert.equal(phaseVariant(null), 'secondary');
});

test('+page.svelte consumes phaseBadge/phaseVariant — no divergent state logic', () => {
  const src = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');
  assert.match(src, /phaseBadge/);
  assert.match(src, /phaseVariant/);
  assert.doesNotMatch(src, /STATE_VARIANT\[live\.snapshot/);
  assert.doesNotMatch(src, /live\.snapshot\?\.live\.state \|\| EM_DASH/);
});

test('LiveView.svelte consumes phaseBadge/phaseVariant — single source', () => {
  const src = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
  assert.match(src, /phaseBadge\(live\)/);
  assert.match(src, /phaseVariant\(live\)/);
});

test('app.css pushes header badges to the right', () => {
  const css = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
  assert.match(css, /\.head\s*\{[^}]*justify-content:\s*space-between/);
});
