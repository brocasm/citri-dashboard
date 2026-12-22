import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { compileModule } from 'svelte/compiler';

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
  close() {
    this.closed = true;
    this.readyState = FakeEventSource.CLOSED;
  }
}

// The production wrapper (live.svelte.js) must pass an sseFactory so start()
// opens EventSource('/metrics/stream') in browsers (02-PLAN §9, UI-SPEC:210).
// Runes are not plain JS: compile the module, then import it from a temp file
// inside the package so `svelte/internal/client` resolves via node_modules
// (data URLs can't resolve bare specifiers).
async function loadCreateLive() {
  const sourceUrl = new URL('../src/lib/live.svelte.js', import.meta.url);
  const source = fs.readFileSync(sourceUrl, 'utf8');
  const { js } = compileModule(source, { filename: 'live.svelte.js' });
  const tmp = new URL('./.live.svelte.compiled.mjs', sourceUrl); // same dir → './live.js' resolves
  fs.writeFileSync(tmp, js.code);
  try {
    const mod = await import(tmp.href);
    return mod.createLive;
  } finally {
    fs.unlinkSync(tmp);
  }
}

test('createLive(): start() constructs an EventSource against /metrics/stream', async () => {
  const createLive = await loadCreateLive();
  const prevEventSource = globalThis.EventSource;
  const prevWindow = globalThis.window;
  const prevDocument = globalThis.document;
  FakeEventSource.instances = [];
  globalThis.EventSource = FakeEventSource;
  // No window/document globals → the core runs detached, start() only opens SSE.
  delete globalThis.window;
  delete globalThis.document;
  try {
    const live = createLive();
    try {
      live.start();
      assert.equal(FakeEventSource.instances.length, 1, 'SSE must be opened, not polling');
      assert.equal(FakeEventSource.instances[0].url, '/metrics/stream');
    } finally {
      live.stop();
    }
    assert.equal(FakeEventSource.instances[0].closed, true);
  } finally {
    if (prevEventSource === undefined) delete globalThis.EventSource;
    else globalThis.EventSource = prevEventSource;
    if (prevWindow !== undefined) globalThis.window = prevWindow;
    if (prevDocument !== undefined) globalThis.document = prevDocument;
  }
});