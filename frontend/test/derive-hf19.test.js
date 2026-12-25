// HF19 (T8, R-30): stats abbreviations Mio/Kio/Bio/Tio.
// PO arbitrage: fmtCount used in totalsView + RequestsView; contextInfo keeps
// fmtInt (exact digits). Base 10 (1e6/1e9/1e12) per French usage, noted once.
import test from 'node:test';
import assert from 'node:assert/strict';

import { fmtCount, totalsView, mapRequestRow, contextInfo, EM_DASH } from '../src/lib/derive.js';

test('fmtCount: Kio/Mio/Bio/Tio abbreviations, base 10, 1 decimal', () => {
  assert.equal(fmtCount(999), '999');
  assert.equal(fmtCount(1000), '1.0Kio');
  assert.equal(fmtCount(1234), '1.2Kio');
  assert.equal(fmtCount(340_000), '340.0Kio');
  assert.equal(fmtCount(1e6), '1.0Mio');
  assert.equal(fmtCount(1_200_000), '1.2Mio');
  assert.equal(fmtCount(1e9), '1.0Bio');
  assert.equal(fmtCount(2.5e9), '2.5Bio');
  assert.equal(fmtCount(1e12), '1.0Tio');
  assert.equal(fmtCount(null), EM_DASH);
  assert.equal(fmtCount(-1), EM_DASH);
});

test('totalsView: prefilled/cached/decoded use fmtCount abbreviations', () => {
  const t = totalsView({ prompt_tokens: 1_500_000, cached_tokens: 2_000, output_tokens: 3_400_000 });
  assert.equal(t.prefilled, '1.5Mio'); // 1_500_000 − 2_000 = 1_498_000 → 1.5Mio
  assert.equal(t.cached, '2.0Kio');
  assert.equal(t.decoded, '3.4Mio');
  assert.equal(t.total, fmtCount(1_500_000 + 3_400_000));
  // Values below 1e3 stay plain integers; 1e3 gets the Kio suffix.
  const small = totalsView({ prompt_tokens: 2048, cached_tokens: 1000, output_tokens: 42 });
  assert.equal(small.prefilled, '1.0Kio');
  assert.equal(small.cached, '1.0Kio');
  assert.equal(small.decoded, '42');
});

test('RequestsView rows (mapRequestRow): prompt/cached/output use fmtCount', () => {
  const row = mapRequestRow({
    id: 'chatcmpl-aaaaaaaaaaaa', time: 1766419200.0, finish: 'stop',
    prompt_tokens: 2_048_000, cached_tokens: 1_000, output_tokens: 42
  });
  assert.equal(row.prompt, '2.0Mio');
  assert.equal(row.cached, '1.0Kio');
  assert.equal(row.output, '42');
  const missing = mapRequestRow({ id: 'x', time: null, finish: null });
  assert.equal(missing.prompt, EM_DASH);
  assert.equal(missing.cached, EM_DASH);
  assert.equal(missing.output, EM_DASH);
});

test('contextInfo: keeps exact digits (fmtInt), no abbreviation', () => {
  assert.equal(contextInfo({ prompt_tokens: 2_000_000 }, { max_context: 131_072 }), '2,000,000 / 131,072');
  assert.equal(contextInfo({ prompt_tokens: 2048 }, { max_context: 131072 }), '2,048 / 131,072');
});