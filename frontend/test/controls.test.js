import test from 'node:test';
import assert from 'node:assert/strict';
import { engineState, currentBackend, ENGINE_STATE_VARIANT } from '../src/lib/derive.js';
import { createControlsCore } from '../src/lib/controls.js';

// --- engineState derivation table (02-PLAN §3.6) ----------------------------

const backends = (qwen4, muse = { backend: 'muse', unit: 'citri-muse.service', state: 'inactive', active: false }) => [
  { backend: 'qwen4', unit: 'citri-qwen4.service', state: qwen4, active: qwen4 === 'active' },
  muse
];

test('engineState: daemon down (no status data) → unknown', () => {
  assert.equal(engineState({ publisherReachable: false }), 'unknown');
  assert.equal(engineState({ backends: [], publisherReachable: true }), 'unknown');
});

test('engineState: any failed unit → unknown', () => {
  assert.equal(engineState({ backends: backends('failed'), publisherReachable: true }), 'unknown');
  assert.equal(
    engineState({ backends: [{ backend: 'muse', state: 'failed' }], publisherReachable: true }),
    'unknown'
  );
});

test('engineState: busy + pending start → starting; busy + stop/switch → stopping', () => {
  assert.equal(engineState({ backends: backends('inactive'), busy: true, pendingKind: 'start' }), 'starting');
  assert.equal(engineState({ backends: backends('inactive'), busy: true, pendingKind: 'stop' }), 'stopping');
  assert.equal(engineState({ backends: backends('inactive'), busy: true, pendingKind: 'switch' }), 'stopping');
});

test('engineState: activating unit → starting', () => {
  assert.equal(engineState({ backends: backends('activating'), publisherReachable: true }), 'starting');
});

test('engineState: active + reachable → running; active + unreachable → starting', () => {
  assert.equal(engineState({ backends: backends('active'), publisherReachable: true }), 'running');
  // active but the engine is not publisher-reachable yet → starting.
  assert.equal(engineState({ backends: backends('active'), publisherReachable: false }), 'starting');
});

test('engineState: inactive units → stopped', () => {
  assert.equal(engineState({ backends: backends('inactive'), publisherReachable: true }), 'stopped');
});

test('ENGINE_STATE_VARIANT is a frozen whitelist of exactly the five states', () => {
  assert.deepEqual(
    Object.keys(ENGINE_STATE_VARIANT).sort(),
    ['running', 'starting', 'stopped', 'stopping', 'unknown'].sort()
  );
  assert.equal(ENGINE_STATE_VARIANT.running, 'success');
  assert.equal(ENGINE_STATE_VARIANT.unknown, 'danger');
  assert.throws(() => {
    ENGINE_STATE_VARIANT.running = 'x';
  }, TypeError);
});

// --- currentBackend ----------------------------------------------------------

test('currentBackend: picks the active unit', () => {
  assert.equal(currentBackend({ backends: backends('active') }), 'qwen4');
  assert.equal(
    currentBackend({ backends: [{ backend: 'muse', state: 'active', active: true }] }),
    'muse'
  );
});

test('currentBackend: else snapshot model match', () => {
  assert.equal(
    currentBackend({ backends: backends('inactive'), engine: { model: 'Citri Qwen4 35B' } }),
    'qwen4'
  );
  assert.equal(
    currentBackend({ backends: backends('inactive'), engine: { model: 'MuseGlimmer15/RX7900XTX' } }),
    'muse'
  );
});

test('currentBackend: else null (active wins over model hint)', () => {
  assert.equal(currentBackend({ backends: backends('inactive'), engine: null }), null);
  assert.equal(currentBackend({ backends: backends('inactive'), engine: { model: 'SomeOtherModel' } }), null);
  assert.equal(
    currentBackend({ backends: backends('active'), engine: { model: 'MuseGlimmer15' } }),
    'qwen4'
  );
});

// --- createControlsCore ------------------------------------------------------

// Fake fetch: routes by url, records every call, responses are canned.
function fakeFetch({ statusBody, actionOk = true } = {}) {
  const calls = [];
  let statusIndex = 0;
  return {
    calls,
    fn(url, init) {
      calls.push({ url, init });
      if (url === '/control/action') {
        return Promise.resolve({ ok: actionOk, status: actionOk ? 200 : 500, json: () => Promise.resolve({ ok: actionOk }) });
      }
      const body = statusBody ? statusBody[statusIndex++ % statusBody.length] : null;
      if (body instanceof Error) return Promise.reject(body);
      return Promise.resolve({ ok: body.ok !== false, status: body.status || 200, json: () => Promise.resolve(body.value || { ok: true }) });
    }
  };
}

function fakeClock() {
  let ms = 0;
  const timers = new Map();
  let nextId = 1;
  return {
    now: () => ms,
    advance(delta) {
      ms += delta;
      for (const [id, { fn, at }] of [...timers]) {
        if (at <= ms) {
          timers.delete(id);
          fn();
        }
      }
    },
    setTimer: (fn, delay) => {
      const id = nextId++;
      timers.set(id, { fn, at: ms + delay });
      return id;
    },
    clearTimer: (id) => {
      timers.delete(id);
    },
    get pending() {
      return timers.size;
    }
  };
}

test('core polls on start, stops polling on stop', async () => {
  const fetcher = fakeFetch({ statusBody: [{ ok: true, value: { ok: true } }] });
  const clock = fakeClock();
  const seen = [];
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer,
    onChange: (s) => seen.push(s)
  });
  core.start();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(fetcher.calls.length, 1, 'start() refreshes immediately');
  assert.equal(fetcher.calls[0].url, '/control/status');
  assert.equal(fetcher.calls[0].init.cache, 'no-store');
  assert.equal(core.state.daemonDown, false);
  assert.ok(core.state.data, 'data stored');
  assert.ok(core.state.updatedAt !== null);
  clock.advance(5000); // poll interval elapses → one more refresh
  await new Promise((r) => setTimeout(r, 0)); // refresh() fetches in a microtask
  assert.equal(fetcher.calls.length, 2);
  core.stop();
  clock.advance(60000); // no further polls after stop
  assert.equal(fetcher.calls.length, 2);
});

test('one action → exactly one POST with JSON body + confirm:true, no overlapping POSTs', async () => {
  const fetcher = fakeFetch({ statusBody: [{ ok: true, value: { ok: true } }] });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer
  });
  core.start();
  const p1 = core.action('stop', 'qwen4');
  assert.equal(core.state.busy, true);
  assert.equal(core.state.pendingKind, 'stop');
  const p2 = core.action('restart', 'qwen4'); // overlapping: ignored, no second POST
  await Promise.all([p1, p2]);
  const posts = fetcher.calls.filter((c) => c.url === '/control/action');
  assert.equal(posts.length, 1, 'exactly one POST');
  assert.equal(posts[0].init.method, 'POST');
  assert.equal(posts[0].init.headers['content-type'], 'application/json');
  assert.deepEqual(JSON.parse(posts[0].init.body), { action: 'stop', backend: 'qwen4', confirm: true });
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  // after the action, refresh() ran (status re-read)
  assert.ok(fetcher.calls.filter((c) => c.url === '/control/status').length >= 2);
  // no overlapping POSTs while busy
  assert.equal(core.state.daemonDown, false);
});

test('503 sets daemonDown without throwing; next successful refresh clears it', async () => {
  const fetcher = fakeFetch({
    statusBody: [
      { ok: true, value: { ok: true } },
      { ok: false, status: 503 },
      { ok: true, value: { ok: true } }
    ]
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer
  });
  core.start();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.daemonDown, false);
  clock.advance(5000); // poll → 503
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.daemonDown, true, '503 → daemonDown');
  assert.ok(core.state.error, 'error recorded');
  clock.advance(5000); // poll → success clears it
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.daemonDown, false);
  assert.equal(core.state.error, null);
});

test('overlapping refreshes are aborted, never double-applied', async () => {
  let resolveA;
  const gates = { a: new Promise((r) => { resolveA = r; }) };
  const signals = [];
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push(init.signal);
      // first refresh hangs until gate; later ones resolve immediately
      if (fetcher.calls.length === 1) {
        return new Promise((resolve, reject) => {
          init.signal?.addEventListener?.('abort', () => reject(new Error('aborted')));
          gates.a.then(() => resolve({ ok: true, json: () => Promise.resolve({ ok: true, v: 'A' }) }));
        });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true, v: 'B' }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer
  });
  core.start(); // refresh A in flight
  await new Promise((r) => setTimeout(r, 0));
  core.refresh(); // refresh B: aborts A
  assert.ok(fetcher.calls[0]?.aborted, 'first refresh aborted');
  await new Promise((r) => setTimeout(r, 0));
  resolveA();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.data?.v, 'B', 'last successful refresh wins');
});

// --- HF14: /control/settings (busy_strict + auto_switch hot toggles) --------
test('loadSettings() before start() does not suppress status polling', async () => {
  const fetcher = {
    calls: [],
    fn(url) {
      fetcher.calls.push(url);
      return Promise.resolve({
        ok: true,
        json: () => Promise.resolve(url === '/control/settings' ? { busy_strict: false } : { ok: true, backends: [] })
      });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  core.loadSettings();
  core.start();
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(fetcher.calls.includes('/control/status'), 'status polled even after loadSettings()');
  assert.ok(core.state.data, 'status data populated');
  assert.equal(core.state.daemonDown, false);
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false });
});

test('core loads settings and exposes them via state', async () => {
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: true, auto_switch: false }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.loadSettings();
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual(core.state.settings, { busy_strict: true, auto_switch: false });
  assert.ok(fetcher.calls.some((c) => c.url === '/control/settings'));
});

test('setSetting PUTs JSON then re-reads settings', async () => {
  let current = { busy_strict: false, auto_switch: false };
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        current = { ...current, ...JSON.parse(init.body) };
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ ...current }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ ...current }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.loadSettings();
  await new Promise((r) => setTimeout(r, 0));
  const p = core.setSetting('busy_strict', true);
  await p;
  await new Promise((r) => setTimeout(r, 0));
  const put = fetcher.calls.find((c) => c.url === '/control/settings' && c.init?.method === 'PUT');
  assert.ok(put, 'a PUT to /control/settings was sent');
  assert.equal(put.init.headers['content-type'], 'application/json');
  assert.deepEqual(JSON.parse(put.init.body), { busy_strict: true });
  assert.deepEqual(core.state.settings, { busy_strict: true, auto_switch: false });
});

test('setSetting failure surfaces an error and keeps prior settings', async () => {
  let failPut = true;
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        if (failPut) return Promise.resolve({ ok: false, status: 500, json: () => Promise.resolve({ error: 'conf write failed' }) });
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: true, auto_switch: false }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: false, auto_switch: false }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.loadSettings();
  await new Promise((r) => setTimeout(r, 0));
  await core.setSetting('busy_strict', true);
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(core.state.settingsError, 'a settings error is surfaced');
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false }, 'prior settings kept');
});

// --- update() (info-update-release Task C) ----------------------------------

// Fetcher for update tests: routes /control/action with a configurable
// response or rejection; /control/status always resolves.
function updateFetcher({ actionResponse = { ok: true, status: 200 }, reject = false } = {}) {
  const calls = [];
  return {
    calls,
    fn(url, init) {
      calls.push({ url, init });
      if (url === '/control/action') {
        if (reject) return Promise.reject(new Error('connection lost'));
        return Promise.resolve(actionResponse);
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
}

test('update() POSTs {action:update, confirm:true} with JSON content type and sets busy while in flight', async () => {
  const fetcher = updateFetcher();
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  const p = core.update();
  assert.equal(core.state.busy, true);
  assert.equal(core.state.pendingKind, 'update');
  assert.equal(core.state.updateMessage, null);
  await p;
  const post = fetcher.calls.find((c) => c.url === '/control/action');
  assert.ok(post, 'a POST to /control/action was sent');
  assert.equal(post.init.method, 'POST');
  assert.equal(post.init.headers['content-type'], 'application/json');
  assert.deepEqual(JSON.parse(post.init.body), { action: 'update', confirm: true });
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  assert.equal(core.state.updateMessage, 'Update installed — service restarting');
  // refresh ran after the update (status re-read)
  assert.ok(fetcher.calls.filter((c) => c.url === '/control/status').length >= 2);
});

test('update() non-2xx response shows the failure message without touching error', async () => {
  const fetcher = updateFetcher({ actionResponse: { ok: false, status: 500 } });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(core.state.updateMessage, 'Update failed — see the service log');
  assert.equal(core.state.error, null, 'update never touches error (ControlsView unaffected)');
  assert.equal(core.state.daemonDown, false);
});

test('update() fetch rejection shows the restarting message and never throws', async () => {
  const fetcher = updateFetcher({ reject: true });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update(); // must not throw
  assert.equal(core.state.updateMessage, 'Update requested — service restarting; reconnecting…');
  assert.equal(core.state.busy, false);
  assert.equal(core.state.error, null);
});

test('update() while busy is skipped: no second POST', async () => {
  const fetcher = updateFetcher();
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  const p1 = core.update();
  const p2 = core.update(); // overlapping: ignored
  await Promise.all([p1, p2]);
  const posts = fetcher.calls.filter((c) => c.url === '/control/action');
  assert.equal(posts.length, 1, 'exactly one POST');
});
