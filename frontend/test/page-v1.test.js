import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Regression pin for V-1 (02-VERIFICATION.md): +page.svelte must pass the
// reactive `drops` $state to <LiveView>, not the imported `dropsEnabled`
// function (always truthy → drops never paused/hidden while busy, preference
// lost on reload).
const src = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');

test('V-1: LiveView receives reactive drops state, not the dropsEnabled function', () => {
  assert.match(src, /dropsEnabled=\{drops\}/);
  assert.doesNotMatch(src, /(?<![=])\{\s*dropsEnabled\s*\}/);
});