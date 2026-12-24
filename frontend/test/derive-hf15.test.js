import test from 'node:test';
import assert from 'node:assert/strict';

import { fmtUptime } from '../src/lib/derive.js';

// HF15: uptime is derived by consumers from the entry's started_at.
test('fmtUptime: human duration from seconds, — for anything invalid', () => {
  assert.equal(fmtUptime(0), '0s');
  assert.equal(fmtUptime(65), '1m 5s');
  assert.equal(fmtUptime(3700), '1h 1m');
  assert.equal(fmtUptime(90061), '1d 1h');
  assert.equal(fmtUptime(null), '—');
  assert.equal(fmtUptime(undefined), '—');
  assert.equal(fmtUptime(-5), '—');
});
