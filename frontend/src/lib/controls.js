// Controls transport core (02-PLAN §3.6, W4-T2): pure polling state machine
// over /control/status + /control/action, fully injectable like live.js.
// Never throws: every non-2xx (including 503) becomes { daemonDown: true }.

export function createControlsCore(options = {}) {
  const {
    statusUrl = '/control/status',
    actionUrl = '/control/action',
    settingsUrl = '/control/settings',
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
  let settings = null; // HF14: { busy_strict, auto_switch } from /control/settings
  let settingsError = null;
  let updateMessage = null;
  let pollTimer = null;
  let inFlight = null; // abort controller of the running refresh
  let stopped = true;

  function emit() {
    onChange({ data, error, busy, pendingKind, updatedAt, daemonDown, settings, settingsError, updateMessage });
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

  // Manual update (info-update-release): POST {action:'update', confirm:true}
  // — no backend, no configurable target; the server owns the gem list. Never
  // throws and never touches `error` (ControlsView unaffected); the outcome
  // lands in `updateMessage`. A fetch rejection is expected when the service
  // exits before replying (systemd restart) — reported as "restarting".
  function update() {
    if (busy) return Promise.resolve(); // no overlapping POSTs
    busy = true;
    pendingKind = 'update';
    updateMessage = null;
    emit();
    return Promise.resolve()
      .then(() =>
        fetchImpl(actionUrl, {
          method: 'POST',
          cache: 'no-store',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ action: 'update', confirm: true })
        })
      )
      .then((response) => {
        updateMessage = response && response.ok
          ? 'Update installed — service restarting'
          : 'Update failed — see the service log';
        emit();
      })
      .catch(() => {
        updateMessage = 'Update requested — service restarting; reconnecting…';
        emit();
      })
      .finally(() => {
        busy = false;
        pendingKind = null;
        emit();
        refresh();
      });
  }


  // HF14: read the settings flags (best-effort: a failure leaves settings
  // null and is surfaced through settingsError, never daemonDown). Also
  // marks the core as running so late replies are not discarded — the
  // component may call it before start().
  function loadSettings() {
    stopped = false;
    return Promise.resolve()
      .then(() => fetchImpl(settingsUrl, { cache: 'no-store' }))
      .then((response) => {
        if (!response || !response.ok) throw new Error('settings non-2xx');
        return response.json();
      })
      .then((value) => {
        if (stopped) return;
        settings = { busy_strict: value.busy_strict === true, auto_switch: value.auto_switch === true };
        settingsError = null;
        emit();
      })
      .catch(() => {
        if (stopped) return;
        settingsError = 'settings unavailable';
        emit();
      });
  }

  // HF14: flip one flag — PUT the JSON body, then re-read so the toggle
  // reflects the server (and its persisted conf), never an optimistic guess.
  function setSetting(name, value) {
    return Promise.resolve()
      .then(() =>
        fetchImpl(settingsUrl, {
          method: 'PUT',
          cache: 'no-store',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ [name]: value })
        })
      )
      .then((response) => {
        if (!response || !response.ok) throw new Error('settings PUT non-2xx');
        return loadSettings();
      })
      .catch(() => {
        settingsError = `settings ${name} failed`;
        emit();
      });
  }

  function start() {
    if (pollTimer || inFlight) return;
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
    update,
    loadSettings,
    setSetting,
    get state() {
      return { data, error, busy, pendingKind, updatedAt, daemonDown, settings, settingsError, updateMessage };
    }
  };
}
