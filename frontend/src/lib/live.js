// Transport core (02-PLAN §9): pure SSE + polling state machine, fully
// injectable for tests. No browser globals at module scope — the caller
// supplies windowImpl/documentImpl and timers; the wrapper only runs in
// onMount/$effect (prerender-safe).
//
// ponytail: no client-side "silence > 6 s while live" stale timer. SSE
// keepalives are comments invisible to EventSource and an idle engine
// legitimately emits no snapshot for >6 s, so such a timer false-positives
// when healthy. `stale` here is defined observably (polling fetch failed).
// Upgrade path if a true liveness signal is ever wanted: server-emitted
// heartbeat event — requires a Phase 1 contract change and PO approval.

const DEFAULTS = {
  streamUrl: '/metrics/stream',
  pollUrl: '/metrics?limit=100',
  pollMs: 2000,
  fetchTimeoutMs: 5000
};

export function isSnapshot(value) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return false;
  const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  return (
    isObject(value.engine) &&
    (value.live === null || isObject(value.live)) &&
    Array.isArray(value.requests) &&
    isObject(value.totals) &&
    isObject(value.stats) &&
    isObject(value.finish_counts)
  );
}

export function createLiveCore(options = {}) {
  const {
    streamUrl = DEFAULTS.streamUrl,
    pollUrl = DEFAULTS.pollUrl,
    pollMs = DEFAULTS.pollMs,
    fetchTimeoutMs = DEFAULTS.fetchTimeoutMs,
    sseFactory,
    fetchImpl = (url, init) => fetch(url, init),
    now = () => Date.now(),
    setTimer = (fn, ms) => setTimeout(fn, ms),
    clearTimer = (t) => clearTimeout(t),
    windowImpl,
    documentImpl,
    onSnapshot = () => {},
    onStatus = () => {},
    onUpdated = () => {},
    onInterval = () => {}
  } = options;

  let status = null; // null until start() announces 'connecting'
  let snapshot = null;
  let lastAcceptedMs = null;
  let esOpen = false;
  let es = null;
  let pollTimer = null;
  let pollInFlight = null; // { controller, timeoutTimer }
  let pollFailing = false;
  let polling = false;
  let stopped = false;

  const win = windowImpl || (typeof window !== 'undefined' ? window : undefined);
  const doc = documentImpl || (typeof document !== 'undefined' ? document : undefined);

  const isOnline = () => !(win && win.navigator && win.navigator.onLine === false);
  const isVisible = () => !(doc && doc.visibilityState === 'hidden');

  function setStatus(next) {
    if (status === next) return;
    status = next;
    onStatus(status);
  }

  function acceptSnapshot(value) {
    if (!isSnapshot(value)) return false;
    const received = now();
    if (lastAcceptedMs !== null) onInterval(received - lastAcceptedMs);
    lastAcceptedMs = received;
    snapshot = value;
    pollFailing = false;
    onSnapshot(snapshot);
    onUpdated(received);
    return true;
  }

  // --- SSE -------------------------------------------------------------------

  function openSse() {
    if (stopped || es) return;
    if (!sseFactory) {
      startPolling();
      return;
    }
    let created;
    try {
      created = sseFactory(streamUrl);
    } catch {
      startPolling();
      return;
    }
    es = created;
    es.addEventListener('open', () => {
      esOpen = true;
      // Keep `polling` even if SSE is open-but-errored until a snapshot
      // arrives or onopen with an existing snapshot.
      if (snapshot && isOnline()) {
        stopPolling();
        setStatus('live');
      }
      // No snapshot yet → stay connecting until one arrives.
    });
    // Contract §6.4: the event name is `snapshot` only. Never listen for
    // `message`/`metrics`.
    es.addEventListener('snapshot', (event) => {
      let parsed;
      try {
        parsed = JSON.parse(event && event.data);
      } catch {
        return; // malformed JSON ignored; last good snapshot kept
      }
      if (!acceptSnapshot(parsed)) return;
      if (esOpen && isOnline()) {
        stopPolling();
        setStatus('live');
      }
    });
    es.addEventListener('error', () => {
      esOpen = false;
      // Do NOT close the EventSource (browser auto-reconnects; retry: 2000).
      if (isOnline()) startPolling();
    });
  }

  function closeSse() {
    if (es) {
      try {
        es.close();
      } catch {
        /* already closed */
      }
      es = null;
    }
    esOpen = false;
  }

  // --- polling ---------------------------------------------------------------

  function startPolling() {
    if (stopped || polling || !isOnline()) return;
    polling = true;
    setStatus(pollFailing ? 'stale' : 'polling');
    pollOnce();
  }

  function pollOnce() {
    if (stopped || !polling || !isOnline() || !isVisible() || pollInFlight) return;
    const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
    const timeoutTimer = controller ? setTimer(() => controller.abort(), fetchTimeoutMs) : null;
    pollInFlight = { controller, timeoutTimer };

    Promise.resolve()
      .then(() =>
        fetchImpl(pollUrl, {
          cache: 'no-store',
          signal: controller ? controller.signal : undefined
        })
      )
      .then((response) => {
        if (!response || !response.ok) throw new Error('poll non-2xx');
        return response.json();
      })
      .then((value) => {
        if (!isSnapshot(value)) throw new Error('poll invalid shape');
        acceptSnapshot(value);
        pollFailing = false;
        if (polling) setStatus('polling');
      })
      .catch(() => {
        if (stopped || !polling) return; // superseded by SSE live / stop
        pollFailing = true;
        setStatus('stale');
      })
      .finally(() => {
        pollInFlight = null;
        if (timeoutTimer) clearTimer(timeoutTimer);
        if (stopped || !polling) return;
        // Non-overlapping: schedule the next poll only after completion.
        pollTimer = setTimer(() => {
          pollTimer = null;
          pollOnce();
        }, pollMs);
      });
  }

  function stopPolling() {
    polling = false;
    if (pollTimer) {
      clearTimer(pollTimer);
      pollTimer = null;
    }
    if (pollInFlight) {
      if (pollInFlight.controller) pollInFlight.controller.abort();
      if (pollInFlight.timeoutTimer) clearTimer(pollInFlight.timeoutTimer);
      pollInFlight = null;
    }
  }

  // --- window/document events -------------------------------------------------

  function onOffline() {
    closeSse();
    stopPolling();
    setStatus('offline');
  }

  function onOnline() {
    if (stopped) return;
    openSse(); // always reopen SSE and wait for snapshot/onopen
    if (snapshot || !es || !esOpen) {
      startPolling(); // resume polling immediately
    }
    if (polling) setStatus(pollFailing ? 'stale' : 'polling');
    else setStatus(snapshot ? 'polling' : 'connecting');
  }

  function onVisibilityChange() {
    if (stopped) return;
    if (!isVisible()) {
      // SSE stays open; no fetch while hidden.
      if (pollTimer) {
        clearTimer(pollTimer);
        pollTimer = null;
      }
      return;
    }
    if ((polling || status === 'stale') && isOnline()) pollOnce();
    if (isOnline() && es && es.readyState === 2) {
      es = null;
      openSse();
    }
  }

  // --- public API ---------------------------------------------------------------

  function start() {
    if (stopped) return;
    if (!isOnline()) {
      setStatus('offline');
    } else {
      setStatus(snapshot ? 'polling' : 'connecting');
      openSse();
    }
    if (win) {
      win.addEventListener('offline', onOffline);
      win.addEventListener('online', onOnline);
    }
    if (doc) doc.addEventListener('visibilitychange', onVisibilityChange);
  }

  function stop() {
    stopped = true;
    stopPolling();
    closeSse();
    if (win) {
      win.removeEventListener('offline', onOffline);
      win.removeEventListener('online', onOnline);
    }
    if (doc) doc.removeEventListener('visibilitychange', onVisibilityChange);
  }

  return { start, stop };
}