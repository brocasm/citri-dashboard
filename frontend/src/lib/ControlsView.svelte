<script>
  import { Switch } from 'bits-ui';
  import { ENGINE_STATE_VARIANT, engineState, currentBackend, timeLabel, fmtUptime, EM_DASH } from '#lib/derive.js';

  let { controls, engine = null } = $props();
  let selected = $state('qwen4');
  let confirmKind = $state(null); // null | 'stop' | 'restart' | 'switch'

  const data = $derived(controls.data);
  const backends = $derived(data && Array.isArray(data.backends) ? data.backends : []);
  const busy = $derived(controls.busy);
  const daemonDown = $derived(controls.daemonDown || !data);
  const state = $derived(engineState({
    backends,
    busy,
    pendingKind: controls.pendingKind,
    publisherReachable: data ? data.publisher_reachable === true : false
  }));
  const variant = $derived(ENGINE_STATE_VARIANT[state] || 'secondary');
  const backendName = $derived(currentBackend({ backends, engine }));
  const recent = $derived(data && Array.isArray(data.recent) ? data.recent : []);
  // Daemon error surfaced by the core (failed action or status unavailable).
  const errorText = $derived(controls.error);

  const unitFor = (name) => (name === 'muse' ? 'citri-muse.service' : 'citri-qwen4.service');

  // Enablement per §3.6 / E-16: daemon down (daemonDown) → ALL actions disabled;
  // stopped → Start only; running → Stop/Restart/selector;
  // starting/stopping → all disabled; unknown → Start enabled, rest disabled.
  const startEnabled = $derived(!busy && !daemonDown && (state === 'stopped' || state === 'unknown'));
  const stopEnabled = $derived(!busy && !daemonDown && state === 'running');
  const restartEnabled = $derived(!busy && !daemonDown && state === 'running');
  const selectEnabled = $derived(!busy && !daemonDown && (state === 'running' || state === 'stopped' || state === 'unknown'));

  const lastActionLine = $derived.by(() => {
    const row = recent[0];
    if (!row) return 'last action: —';
    const code = row.code === null || row.code === undefined ? 'ok' : row.code;
    const when = typeof row.ts === 'string' ? row.ts.replace('T', ' ').replace('Z', '') : EM_DASH;
    const backend = typeof row.backend === 'string' && row.backend.length > 0 ? row.backend : '—';
    return `last action: ${row.action} · ${backend} · ${when} · ${code}`;
  });

  function dismissError() {
    controls.refresh(); // retry; a successful refresh clears the core error
  }

  function openConfirm(kind) {
    confirmKind = kind;
    // Focus the Confirm button when the panel opens (no autofocus attr).
    requestAnimationFrame(() => {
      const el = document.getElementById('controls-confirm-go');
      if (el) el.focus();
    });
  }

  function cancelConfirm() {
    confirmKind = null;
  }

  function onKeydown(event) {
    if (event.key === 'Escape' && confirmKind !== null) cancelConfirm();
  }

  function confirmGo() {
    const kind = confirmKind;
    confirmKind = null;
    if (!kind) return;
    controls.action(kind, selected).catch(() => {});
  }

  function onSelect(event) {
    const next = event.currentTarget.value;
    if (next !== selected) {
      selected = next;
      if (state === 'running') openConfirm('switch');
    }
  }

  // HF14 settings: read from the core (loaded on mount via $effect below),
  // written through setSetting (PUT then re-read — the server value wins,
  // never optimistic).
  const settings = $derived(controls.settings);
  const settingsErrorText = $derived(controls.settingsError);
  const busyStrictOn = $derived(settings?.busy_strict === true);
  const autoSwitchOn = $derived(settings?.auto_switch === true);
  const settingsEnabled = $derived(!daemonDown);

  $effect(() => {
    controls.loadSettings();
  });

  function onBusyStrictChange(next) {
    controls.setSetting('busy_strict', next).catch(() => {});
  }

  function onAutoSwitchChange(next) {
    controls.setSetting('auto_switch', next).catch(() => {});
  }
</script>

<svelte:window onkeydown={onKeydown} />

<section class="card" aria-label="Engine control" aria-busy={busy}>
  <h2>Engine control</h2>

  {#if daemonDown && !busy}
    <div class="state-banner" style="margin-bottom:12px;" role="status">
      <span class="badge danger big-badge">engine offline</span>
      <span class="badge success big-badge">dashboard live</span>
      <span class="state-detail">Citri engine is not reachable. Metrics and request streams are stale; the dashboard stays live, but the control daemon is unreachable — engine actions are disabled until the daemon is back.</span>
    </div>
  {/if}

  <div class="state-banner" role="status" aria-label="Engine state">
    <span class={`badge ${variant} big-badge`}>{state}</span>
    <div class="state-detail num">
      Backend: <strong>{backendName || EM_DASH}</strong>{backendName ? ` — ${backendName === 'muse' ? 'MuseGlimmer15' : 'Citri Qwen4 35B'}` : ''}
      <small>{lastActionLine}</small>
    </div>
    <div class="controls" style="margin-bottom:0;">
      <label for="controls-backend-select">Engine unit
        <select id="controls-backend-select" aria-describedby="controls-backend-hint" disabled={!selectEnabled} onchange={onSelect}>
          <option value="qwen4" selected={selected === 'qwen4'}>qwen4 — Citri Qwen4 35B</option>
          <option value="muse" selected={selected === 'muse'}>muse — MuseGlimmer15</option>
        </select>
      </label>
    </div>
  </div>
  <p class="side-line" id="controls-backend-hint">Fixed list — exactly two units. Switching while running stops the current engine, then starts the other (confirm required).</p>

  {#if errorText}
    <div class="err-banner" role="alert">
      <span class="badge danger">failed</span>
      <span class="banner-text num">{errorText}</span>
      <button type="button" class="ui-btn" onclick={dismissError}>Dismiss</button>
    </div>
  {/if}

  <div style="margin-top:14px;" class="table-wrap">
    <table aria-label="Backend details">
      <thead><tr><th>Backend</th><th>IP</th><th>Port</th><th>Requests</th><th>Uptime</th><th>State</th></tr></thead>
      <tbody>
        {#each backends as b (b.backend)}
          <tr>
            <td class="num">{b.backend || EM_DASH}</td>
            <td class="num">127.0.0.1</td>
            <td class="num">{b.port ?? EM_DASH}</td>
            <td class="num">{b.requests ?? EM_DASH}</td>
            <td class="num">{fmtUptime(b.uptime)}</td>
            <td><span class={`badge ${b.active ? 'success' : 'secondary'}`}>{b.state}</span></td>
          </tr>
        {/each}
      </tbody>
    </table>
    {#if backends.length === 0}
      <p class="side-line">No backend reported yet.</p>
    {/if}
  </div>

  <div class="btn-row" style="margin-top:12px;">
    <button type="button" class="btn success" disabled={!startEnabled} onclick={() => controls.action('start', selected)}>Start</button>
    <button type="button" class="btn danger" disabled={!stopEnabled} onclick={() => openConfirm('stop')}>Stop</button>
    <button type="button" class="btn warning" disabled={!restartEnabled} onclick={() => openConfirm('restart')}>Restart</button>
  </div>
  <p class="side-line">Stop and hot-switch always confirm. Restart confirms too (recommended for consistency). Buttons disable while an action is in flight.</p>

  <section class="settings-section" aria-label="Settings" aria-busy={busy}>
    <h2>Settings</h2>
    <div class="drops-control" style="margin-top:8px;">
      <Switch.Root
        id="settings-busy-strict"
        class="drops-pill"
        checked={busyStrictOn}
        disabled={!settingsEnabled}
        onCheckedChange={onBusyStrictChange}
        aria-labelledby="settings-busy-strict-label"
      ><span class="drops-knob"></span></Switch.Root>
      <span id="settings-busy-strict-label" class="text-muted">Strict mode — refuse cross-model requests (409)</span>
    </div>
    <div class="drops-control" style="margin-top:8px;">
      <Switch.Root
        id="settings-auto-switch"
        class="drops-pill"
        checked={autoSwitchOn}
        disabled={!settingsEnabled}
        onCheckedChange={onAutoSwitchChange}
        aria-labelledby="settings-auto-switch-label"
      ><span class="drops-knob"></span></Switch.Root>
      <span id="settings-auto-switch-label" class="text-muted">Auto-switch — load the requested engine on demand</span>
    </div>
    {#if settingsErrorText}
      <p class="side-line" role="alert">{settingsErrorText}</p>
    {/if}
    <p class="side-line">Hot toggles — applied immediately and persisted to the server conf.</p>
  </section>

  {#if confirmKind !== null}
    <div class="inline-confirm" role="alertdialog" aria-modal="false" aria-labelledby="controls-confirm-title">
      <p id="controls-confirm-title">
        {#if confirmKind === 'stop'}
          <strong>Confirm stop</strong> — Stop <strong class="num">{unitFor(selected)}</strong> (backend {selected})? The running engine will be stopped; in-flight requests are cut.
        {:else if confirmKind === 'restart'}
          <strong>Confirm restart</strong> — Restart <strong class="num">{unitFor(selected)}</strong> (backend {selected})? The engine stops, then starts again on the same backend.
        {:else}
          <strong>Confirm hot-switch</strong> — Hot-switch to <strong class="num">{unitFor(selected)}</strong> (backend {selected})? Stops the current engine, then starts the selected unit. In-flight requests are cut.
        {/if}
      </p>
      <div class="btn-row">
        <button type="button" class="ui-btn" onclick={cancelConfirm}>Cancel</button>
        <button type="button" class="btn danger" id="controls-confirm-go" onclick={confirmGo}>
          {confirmKind === 'stop' ? 'Confirm stop' : confirmKind === 'restart' ? 'Confirm restart' : 'Confirm switch'}
        </button>
      </div>
    </div>
  {/if}

  <div style="margin-top:14px;" class="table-wrap">
    <table aria-label="Recent control actions">
      <thead><tr><th>Time</th><th>Action</th><th>Backend</th><th>Result</th></tr></thead>
      <tbody>
        {#each recent as row (row.ts + row.action)}
          <tr>
            <td class="num">{timeLabel(typeof row.ts === 'string' ? Date.parse(row.ts) / 1000 : null)}</td>
            <td>{row.action}</td>
            <td class="num">{row.backend || EM_DASH}</td>
            <td><span class={`badge ${row.result === 'ok' ? 'success' : 'danger'}`}>{row.result === 'ok' ? 'ok' : row.code || 'error'}</span></td>
          </tr>
        {/each}
      </tbody>
    </table>
    {#if recent.length === 0}
      <p class="side-line">No control actions recorded yet.</p>
    {/if}
  </div>
</section>
