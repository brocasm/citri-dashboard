import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
// HF17: router queued-requests counter. The counter rides /control/status
// (the metrics snapshot is engine-owned; the real queue lives upstream in
// citri-core — see .planning/upstream-queue-issue.md). The Live tab shows a
// "Queued" card only when the counter data is present.
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');

test('LiveView renders a Queued card only when the counter is present', () => {
  assert.match(liveView, /Queued/);
  // Conditional render: the card is absent when queued is null (no data).
  assert.match(liveView, /\{#if queuedValue !== null\}/);
});

test('+page.svelte feeds the queued counter from control status data', () => {
  assert.match(page, /queued=\{controls\.data \? controls\.data\.queued : null\}/);
});