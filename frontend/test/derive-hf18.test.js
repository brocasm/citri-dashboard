import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

import { decodeInfo, progressbarAttrs } from '../src/lib/derive.js';

// HF18 (T7 Phase 6): "pieces" → "tokens" in decodeInfo text+aria.
// Accessibility: visible text and announced text must agree.

test('decodeInfo: text uses "tokens" not "pieces"', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.ok(d.text.includes('tokens'), `expected "tokens" in text, got: ${d.text}`);
  assert.ok(!d.text.includes('pieces'), `text must not contain "pieces": ${d.text}`);
});

test('decodeInfo: aria uses "tokens" not "pieces"', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.ok(d.aria.includes('tokens'), `expected "tokens" in aria, got: ${d.aria}`);
  assert.ok(!d.aria.includes('pieces'), `aria must not contain "pieces": ${d.aria}`);
});

test('decodeInfo: text and aria both mention "tokens"', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.ok(d.text.includes('tokens'), 'text must use "tokens"');
  assert.ok(d.aria.includes('tokens'), 'aria must use "tokens"');
});

test('progressbarAttrs: decode aria contains "tokens" (via decodeInfo)', () => {
  const bar = progressbarAttrs({ state: 'decode', phase: 'writing', output_pieces: 37 });
  assert.ok(bar.label.includes('tokens'), `progressbar label must contain "tokens": ${bar.label}`);
  assert.ok(!bar.label.includes('pieces'), `progressbar label must not contain "pieces": ${bar.label}`);
  assert.ok(bar.valuetext.includes('tokens'), `progressbar valuetext must contain "tokens": ${bar.valuetext}`);
});

// HF18 (T7 Phase 6): Citron.svelte must derive peel and juice-dark from phaseColor.
// Source assertions: --citron-peel and --citron-juice-dark must reference phaseColor.

test('Citron.svelte: --citron-peel derives from phaseColor, not hardcoded', () => {
  const src = readFileSync(new URL('../src/lib/Citron.svelte', import.meta.url), 'utf8');
  // The inline style must set --citron-peel and --citron-juice-dark from phaseColor
  // (or their derivatives), not just --citron-juice.
  assert.ok(
    src.includes('--citron-peel') && src.includes('phaseColor'),
    'Citron.svelte must connect --citron-peel to phaseColor'
  );
  assert.ok(
    src.includes('--citron-juice-dark') && src.includes('phaseColor'),
    'Citron.svelte must connect --citron-juice-dark to phaseColor'
  );
  // The old hardcoded values must be gone (or at least not the sole source).
  // Check that --citron-peel is not hardcoded to var(--juice) alone.
  const peelMatch = src.match(/--citron-peel:\s*var\(--juice\)/);
  assert.ok(!peelMatch, '--citron-peel must not be hardcoded to var(--juice) only');
});