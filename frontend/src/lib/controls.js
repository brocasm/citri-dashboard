// Controls transport core (02-PLAN §3.6, W4-T2): pure polling state machine
// over /control/status + /control/action, fully injectable like live.js.
// Never throws: every non-2xx (including 503) becomes { daemonDown: true }.

export function createControlsCore(options = {}) {
  const {
    statusUrl = '/control/status',
    actionUrl = '/control/action',
    pollMs = 5000,
    fetchImpl = (url, init) => fetch(url, init),
    now = () => Date.now(),
    setTimer = (fn, ms) => setTimeout(fn, ms),
    clearTimer = (t) => clearTimeout(t),
    onChange = () => {}
  } = options;

  let data = null;
  let error = null;
  let busy = false;
  let pendingKind = null;
  let updatedAt = null;
  let daemonDown = false;
  let pollTimer = null;
  let inFlight = null; // abort controller of the running refresh
  let stopped = true;

  function emit() {
    onChange({ data, error, busy, pendingKind, updatedAt, daemonDown });
  }

  // Poll/refresh. Overlapping refreshes are aborted; every failure (network,
  // non-2xx, 503) sets daemonDown without ever throwing.
  function refresh() {
    if (inFlight) inFlight.abort();
    const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
    inFlight = controller;
    Promise.resolve()
      .then(() =>
        fetchImpl(statusUrl, {
          cache: 'no-store',
          signal: controller ? controller.signal : undefined
        })
      )
      .then((response) => {
        if (!response || !response.ok) throw new Error('status non-2xx');
        return response.json();
      })
      .then((value) => {
        if (stopped || inFlight !== controller) return; // superseded
        data = value;
        error = null;
        daemonDown = false;
        updatedAt = now();
        emit();
      })
      .catch(() => {
        if (stopped || inFlight !== controller) return; // superseded by stop
        error = 'control status unavailable';
        daemonDown = true;
        emit();
      })
      .finally(() => {
        if (inFlight === controller) inFlight = null;
        if (!stopped) {
          pollTimer = setTimer(() => {
            pollTimer = null;
            refresh();
          }, pollMs);
        }
      });
  }

  // One mutating action: POST once with confirm:true, then refresh immediately.
  function action(kind, backend) {
    if (busy) return Promise.resolve(); // no overlapping POSTs
    busy = true;
    pendingKind = kind;
    emit();
    return Promise.resolve()
      .then(() =>
        fetchImpl(actionUrl, {
          method: 'POST',
          cache: 'no-store',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ action: kind, backend, confirm: true })
        })
      )
      .then(() => null)
      .catch(() => {
        error = `action ${kind} failed`;
        emit();
      })
      .finally(() => {
        busy = false;
        pendingKind = null;
        emit();
        refresh();
      });
  }

  function start() {
    if (!stopped) return;
    stopped = false;
    refresh();
  }

  function stop() {
    stopped = true;
    if (pollTimer) {
      clearTimer(pollTimer);
      pollTimer = null;
    }
    if (inFlight) inFlight.abort();
    inFlight = null;
  }

  return {
    start,
    stop,
    refresh,
    action,
    get state() {
      return { data, error, busy, pendingKind, updatedAt, daemonDown };
    }
  };
}
