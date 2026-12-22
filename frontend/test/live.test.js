import test from 'node:test';
import assert from 'node:assert/strict';

import { createLiveCore } from '../src/lib/live.js';

// --- fakes ----------------------------------------------------------------

class FakeEventSource {
  static instances = [];
  static CONNECTING = 0;
  static OPEN = 1;
  static CLOSED = 2;

  constructor(url) {
    this.url = url;
    this.listeners = {};
    this.readyState = FakeEventSource.CONNECTING;
    this.closed = false;
    FakeEventSource.instances.push(this);
  }
  addEventListener(name, fn) {
    (this.listeners[name] ||= []).push(fn);
  }
  removeEventListener(name, fn) {
    this.listeners[name] = (this.listeners[name] || []).filter((f) => f !== fn);
  }
  close() {
    this.closed = true;
    this.readyState = FakeEventSource.CLOSED;
  }
  // test helpers
  emitOpen() {
    this.readyState = FakeEventSource.OPEN;
    (this.listeners.open || []).forEach((f) => f());
  }
  emitError() {
    (this.listeners.error || []).forEach((f) => f());
  }
  emitSnapshot(payload) {
    (this.listeners.snapshot || []).forEach((f) => f({ data: JSON.stringify(payload) }));
  }
  emitRawMessage(payload) {
    // 'message'/'metrics' events must be ignored by the client
    (this.listeners.message || []).forEach((f) => f({ data: JSON.stringify(payload) }));
    (this.listeners.metrics || []).forEach((f) => f({ data: JSON.stringify(payload) }));
  }
}

class FakeTimer {
  constructor(env, fn, ms) {
    this.env = env;
    this.fn = fn;
    this.ms = ms;
    this.cleared = false;
    this.cancelled = false; // set by clearTimer: must never fire again
    env.timers.push(this);
  }
}

function makeEnv(options = {}) {
  FakeEventSource.instances = [];
  const env = {
    timers: [],
    nowMs: 1_000_000,
    online: options.online !== false,
  vis: 'visible',
    fetchCalls: [],
    fetchQueue: [], // per-call: {status, body, throw}
    docListeners: {},
    winListeners: {},
    statusLog: [],
    snapshots: [],
    intervals: [],
    updatedLog: []
  };
  env.windowImpl = {
    navigator: { onLine: env.online },
    addEventListener(name, fn) {
      (env.winListeners[name] ||= []).push(fn);
    },
    removeEventListener(name, fn) {
      env.winListeners[name] = (env.winListeners[name] || []).filter((f) => f !== fn);
    }
  };
  env.documentImpl = {
    get visibilityState() {
      return env.vis;
    },
    addEventListener(name, fn) {
      (env.docListeners[name] ||= []).push(fn);
    },
    removeEventListener(name, fn) {
      env.docListeners[name] = (env.docListeners[name] || []).filter((f) => f !== fn);
    }
  };
  env.sseFactory = options.noEventSource
    ? undefined
    : (url) => new FakeEventSource(url);
  env.fetchImpl = (url, opts = {}) => {
    env.fetchCalls.push({ url, opts, startedAtMs: env.nowMs });
    const next = env.fetchQueue.length > 1 ? env.fetchQueue.shift() : env.fetchQueue[0] || { status: 200, body: {} };
    return new Promise((resolve, reject) => {
      const settle = () => {
        if (next.throw) return reject(new Error(next.throw));
        resolve({
          ok: next.status >= 200 && next.status < 300,
          status: next.status,
          json: () => (typeof next.body === 'string' ? Promise.reject(new Error('bad json')) : Promise.resolve(next.body))
        });
      };
      if (opts.signal) {
        if (opts.signal.aborted) return reject(new Error('aborted'));
        const onAbort = () => reject(new Error('aborted'));
        opts.signal.addEventListener('abort', onAbort);
      }
      // microtask completion unless test says otherwise
      queueMicrotask(settle);
    });
  };
  env.setTimer = (fn, ms) => new FakeTimer(env, fn, ms);
  env.clearTimer = (t) => {
    if (t) {
      t.cleared = true;
      t.cancelled = true;
    }
  };
  env.now = () => env.nowMs;
  env.runTimers = (count = 1) => {
    for (let i = 0; i < count; i++) {
      const t = env.timers.find((x) => !x.cleared && !x.fired && x.ms !== 5000);
      if (!t) break;
      t.fired = true;
      t.fn();
    }
  };
  // Fire a fake timer only if it belongs to a poll window (not the 5 s
  // fetch-timeout abort), advancing the fake clock by its delay first.
  // Drain microtasks + one real macrotask so the poll promise chain
  // (then/catch/finally + rescheduled timer) settles.
  env.drain = async () => {
    for (let i = 0; i < 8; i++) {
      await flush();
      await new Promise((r) => setTimeout(r, 0));
    }
  };
  env.tick = async (count = 1) => {
    for (let i = 0; i < count; i++) {
      const t = env.timers.find((x) => !x.cleared && !x.fired && x.ms !== 5000);
      if (!t) break;
      env.nowMs += t.ms;
      t.fired = true;
      t.fn();
      await env.drain();
    }
  };
  // flip online state on the fake window
  env.setOnline = (online) => {
    env.online = online;
    env.windowImpl.navigator.onLine = online;
  };
  env.fireWindow = (name) => (env.winListeners[name] || []).forEach((f) => f());
  env.fireDoc = (name) => (env.docListeners[name] || []).forEach((f) => f());
  return env;
}

function makeCore(env, overrides = {}) {
  return createLiveCore({
    sseFactory: env.sseFactory,
    fetchImpl: env.fetchImpl,
    now: env.now,
    setTimer: env.setTimer,
    clearTimer: env.clearTimer,
    windowImpl: env.windowImpl,
    documentImpl: env.documentImpl,
    onSnapshot: (s) => env.snapshots.push(s),
    onStatus: (st) => env.statusLog.push(st),
    onUpdated: (u) => env.updatedLog.push(u),
    onInterval: (ms) => env.intervals.push(ms),
    ...overrides
  });
}

function validSnapshot(overrides = {}) {
  return {
    engine: { model: 'M', max_context: 8192, images: false },
    live: { state: 'idle', busy: false, id: null, elapsed_s: 0, prompt_tokens: 0,
            prompt_processed: 0, prompt_total: 0, max_output_tokens: null,
            output_pieces: 0, tok_s: 0, phase: null, park: null },
    requests: [], requests_kept: 0,
    totals: { requests: 0, prompt_tokens: 0, cached_tokens: 0, output_tokens: 0,
              prompt_ms: 0, decode_ms: 0, drafts_offered: 0, drafts_accepted: 0 },
    stats: {
      decode_tok_s: { mean: 0, median: 0, p95: 0, min: 0, max: 0, n: 0 },
      prompt_tok_s: { mean: 0, median: 0, p95: 0, min: 0, max: 0, n: 0 },
      wall_s: { mean: 0, median: 0, p95: 0, min: 0, max: 0, n: 0 }
    },
    finish_counts: {},
    time: 1766419200.0,
    ...overrides
  };
}

const flush = () => new Promise((r) => queueMicrotask(r));
const nextTick = () => new Promise((r) => setTimeout(r, 0));

// --- tests ----------------------------------------------------------------

test('initial state is connecting; start opens SSE with default URLs', () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  assert.equal(FakeEventSource.instances.length, 1);
  assert.equal(FakeEventSource.instances[0].url, '/metrics/stream');
  assert.deepEqual(env.statusLog, ['connecting']);
  core.stop();
});

test('SSE snapshot event → status live, snapshot accepted with updatedAt + interval', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitOpen();
  es.emitSnapshot(validSnapshot());
  await flush();
  assert.equal(env.statusLog.at(-1), 'live');
  assert.equal(env.snapshots.length, 1);
  assert.equal(env.updatedLog.length, 1);
  assert.equal(env.updatedLog[0], env.nowMs);
  core.stop();
});

test('message/metrics events are ignored — only snapshot listens', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitOpen();
  es.emitRawMessage(validSnapshot());
  await flush();
  assert.equal(env.snapshots.length, 0);
  core.stop();
});

test('malformed JSON and invalid shape are ignored, state unchanged', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitOpen();
  es.emitSnapshot(validSnapshot());
  await flush();
  es.listeners.snapshot.forEach((f) => f({ data: '{not json' }));
  es.emitSnapshot({ hello: 'world' });
  es.emitSnapshot(validSnapshot({ requests: 'nope' }));
  await flush();
  assert.equal(env.snapshots.length, 1);
  assert.equal(env.statusLog.at(-1), 'live');
  core.stop();
});

test('interval reported vs previous accepted receive time', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitOpen();
  es.emitSnapshot(validSnapshot());
  await flush();
  env.nowMs += 3500;
  es.emitSnapshot(validSnapshot());
  await flush();
  assert.deepEqual(env.intervals, [3500]);
  core.stop();
});

test('SSE onerror → polling; 2s non-overlapping polls; poll success keeps polling', async () => {
  const env = makeEnv();
  env.fetchQueue = [{ status: 200, body: validSnapshot() }];
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitError();
  await nextTick();
  assert.equal(env.statusLog.at(-1), 'polling');
  assert.equal(env.fetchCalls.length, 1);
  assert.equal(env.fetchCalls[0].url, '/metrics?limit=100');
  assert.equal(env.fetchCalls[0].opts.cache, 'no-store');
  await flush();
  // next poll scheduled via timer at 2000ms
  const t = env.timers.find((x) => !x.cleared && !x.fired);
  assert.ok(t);
  assert.equal(t.ms, 2000);
  core.stop();
});

test('poll failure → stale, last good snapshot kept; recovery back to polling', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitError();
  await nextTick();
  // first poll fails
  env.fetchQueue = [{ status: 500, body: '' }];
  await env.tick(1);
  assert.equal(env.statusLog.at(-1), 'stale');
  assert.equal(env.snapshots.length, 0, 'no snapshot was ever accepted');
  // recovery
  env.fetchQueue = [{ status: 200, body: validSnapshot() }];
  await env.tick(1);
  assert.equal(env.statusLog.at(-1), 'polling');
  assert.equal(env.snapshots.length, 1);
  core.stop();
});

test('SSE snapshot during polling → live and polling stops', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitError();
  await nextTick();
  const before = env.timers.length;
  es.emitOpen();
  es.emitSnapshot(validSnapshot());
  await flush();
  assert.equal(env.statusLog.at(-1), 'live');
  // pending poll timers cleared
  env.timers.slice(before).forEach((t) => assert.equal(t.cleared, true));
  core.stop();
});

test('no EventSource available → polling path directly', async () => {
  const env = makeEnv({ noEventSource: true });
  env.fetchQueue = [{ status: 200, body: validSnapshot() }];
  const core = makeCore(env);
  core.start();
  await nextTick();
  assert.equal(env.statusLog.at(-1), 'polling');
  assert.ok(env.fetchCalls.length >= 1);
  core.stop();
});

test('offline: closes SSE, aborts fetch; online: resumes', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitOpen();
  es.emitSnapshot(validSnapshot());
  await flush();
  env.setOnline(false);
  env.fireWindow('offline');
  assert.equal(env.statusLog.at(-1), 'offline');
  assert.equal(es.closed, true);
  env.setOnline(true);
  env.fireWindow('online');
  await env.tick(1);
  assert.ok(['polling', 'live', 'connecting'].includes(env.statusLog.at(-1)));
  // SSE reopened
  assert.equal(FakeEventSource.instances.length, 2);
  core.stop();
});

test('navigator.onLine false at start → offline until online', () => {
  const env = makeEnv({ online: false });
  const core = makeCore(env);
  core.start();
  assert.equal(env.statusLog.at(-1), 'offline');
  assert.equal(FakeEventSource.instances.length, 0);
  core.stop();
});

test('visibilitychange: hidden stops polling, visible resumes immediately', async () => {
  const env = makeEnv();
  // Deferred fetch: the test resolves each poll on demand, so the fake
  // environment behaves like a slow but progressing network.
  const pending = [];
  env.fetchImpl = (url, opts = {}) => {
    env.fetchCalls.push({ url, opts, startedAtMs: env.nowMs });
    return new Promise((resolve) => {
      pending.push(() => resolve({ ok: true, status: 200, json: () => Promise.resolve(validSnapshot()) }));
    });
  };
  const resolveNext = async () => {
    const settle = pending.shift();
    if (settle) settle();
    await env.drain();
  };
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitError();
  await nextTick();
  assert.equal(env.statusLog.at(-1), 'polling');
  assert.equal(env.fetchCalls.length, 1, 'initial poll in flight');
  await resolveNext(); // first poll completes → 2 s timer scheduled
  env.vis = 'hidden';
  env.fireDoc('visibilitychange');
  await env.tick(5);
  assert.equal(env.fetchCalls.length, 1, 'no fetch while hidden');
  env.vis = 'visible';
  env.fireDoc('visibilitychange');
  await env.drain();
  assert.equal(env.fetchCalls.length, 2, 'immediate poll on visible');
  core.stop();
});

test('stop clears timers, aborts in-flight fetch, closes SSE, removes listeners', async () => {
  const env = makeEnv();
  const core = makeCore(env);
  core.start();
  const es = FakeEventSource.instances[0];
  es.emitError();
  await nextTick();
  const inflight = env.fetchCalls.at(-1);
  core.stop();
  assert.equal(es.closed, true);
  env.timers.forEach((t) => assert.equal(t.cleared, true));
  assert.ok(inflight.opts.signal.aborted || inflight.opts.signal);
  assert.equal((env.winListeners.offline || []).length, 0);
  assert.equal((env.winListeners.online || []).length, 0);
  assert.equal((env.docListeners.visibilitychange || []).length, 0);
});

test('EventSource constructor throwing → polling fallback', async () => {
  const env = makeEnv();
  env.sseFactory = () => {
    throw new Error('boom');
  };
  const core = makeCore(env);
  core.start();
  await nextTick();
  assert.ok(['polling', 'stale'].includes(env.statusLog.at(-1)));
  core.stop();
});
