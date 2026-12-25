<script>
  import { Switch } from 'bits-ui';
  import Citron from './Citron.svelte';
  import Counter from './Counter.svelte';
  import {
    EM_DASH, agg, contextInfo, decodeInfo, draftsView, elapsedAnchor,
    finishCounts, fmt, fmtInt, phaseBadge, phaseLabel, phaseVariant, prefillInfo, prefillTiming, progressbarAttrs,
    ramInfo, totalsView, tweenDuration
  } from '#lib/derive.js';

  let { snapshot = null, status = 'connecting', intervalMs = 2000, dropsEnabled = true, onDropsChange = () => {}, queued = null } = $props();

  const finite = (v) => typeof v === 'number' && Number.isFinite(v);

  // HF17: router queued counter (approximation — real queue is engine-side).
  // Card only when the data is present.
  const queuedValue = $derived(finite(queued) ? queued : null);

  const live = $derived(snapshot ? snapshot.live : null);
  const engine = $derived(snapshot ? snapshot.engine : null);
  const totals = $derived(snapshot ? snapshot.totals : null);
  const stats = $derived(snapshot ? snapshot.stats : null);
  const newest = $derived(snapshot && snapshot.requests && snapshot.requests[0] ? snapshot.requests[0] : null);
  const fc = $derived(finishCounts(snapshot ? snapshot.finish_counts : null));
  const tv = $derived(totalsView(totals));
  const pre = $derived(prefillInfo(live));
  const dec = $derived(decodeInfo(live));
  const timing = $derived(prefillTiming(live));

  // Elapsed ticks locally between SSE snapshots: anchor on each snapshot, then
  // interpolate from a 250 ms clock that only runs while busy and visible.
  let tick = $state(0);
  $effect(() => {
    if (!live?.busy) return;
    const doc = document;
    let timer = null;
    const sync = () => {
      if (timer !== null) { clearInterval(timer); timer = null; }
      if (doc.visibilityState !== 'hidden') timer = setInterval(() => { tick += 1; }, 250);
    };
    sync();
    doc.addEventListener('visibilitychange', sync);
    return () => {
      if (timer !== null) clearInterval(timer);
      doc.removeEventListener('visibilitychange', sync);
    };
  });
  const anchor = $derived(elapsedAnchor(live));
  const displayedElapsed = $derived.by(() => {
    tick; // re-read the clock counter so each tick re-evaluates
    return anchor ? `${fmt(anchor.base + (Date.now() - anchor.at) / 1000, 1)} s` : EM_DASH;
  });
  const bar = $derived(progressbarAttrs(live));
  const duration = $derived(tweenDuration(intervalMs));
  const phaseColor = $derived(
    !live || !live.busy ? 'var(--muted)' :
    live.phase === 'thinking' ? 'var(--warning)' :
    live.phase === 'writing' ? 'var(--success)' :
    live.phase === 'tool_call' ? 'var(--danger)' : 'var(--juice)'
  );
  const levelPct = $derived(
    live && live.state === 'decode' ? 100 :
    live && live.state === 'prefill' && pre.pct !== null ? pre.pct : 0
  );
  const dropsActive = $derived(dropsEnabled && !!(live && live.busy));
  const liveTokS = $derived(live ? fmt(live.tok_s, 1) : EM_DASH);
  const prefillDenom = $derived(
    live && finite(live.prompt_total) && live.prompt_total > 0 ? fmtInt(live.prompt_total) : EM_DASH
  );
  const stateKey = $derived(live ? live.state : 'connecting');
  const ram = $derived(ramInfo(snapshot ? snapshot.system : null));
</script>

<section class="grid cards" aria-label="Key indicators">
  <div class="card">
    <div class="label">Model</div>
    <div class="value wrap" title={engine?.model || EM_DASH}>{engine?.model || EM_DASH}</div>
  </div>
  <div class="card">
    <div class="label">tok/s (live)</div>
    <div class="value num">{liveTokS}</div>
  </div>
  <div class="card">
    <div class="label">Requests kept</div>
    <div class="value main num">{fmtInt(snapshot ? snapshot.requests_kept : null)} <small>/ {fmtInt(totals ? totals.requests : null)} kept</small></div>
  </div>
  <div class="card">
    <div class="label">Wall time</div>
    <div class="value main num">{agg(stats?.wall_s, 'mean', 2)} s <small>mean</small></div>
    <p class="side-line num">last {newest ? fmt(newest.duration_s, 2) : EM_DASH} s</p>
  </div>
  <div class="card">
    <div class="label">Decode tok/s</div>
    <div class="value main num">{agg(stats?.decode_tok_s, 'mean', 1)} <small>mean tok/s</small></div>
    <p class="side-line num">p95 {agg(stats?.decode_tok_s, 'p95', 1)} tok/s</p>
  </div>
  <div class="card">
    <div class="label">Prompt tok/s</div>
    <div class="value main num">{agg(stats?.prompt_tok_s, 'mean', 1)} <small>mean tok/s</small></div>
    <p class="side-line num">last {newest ? fmt(newest.prefill_tok_s, 1) : EM_DASH}</p>
  </div>
  <div class="card">
    <div class="label">Drafts (acc/offered)</div>
    <div class="value wrap num">{draftsView(totals)}</div>
  </div>
  <div class="card">
    <div class="label">RAM available</div>
    <div class="value main num">{ram.available} <small>{ram.percent}</small></div>
    <p class="side-line num">of {ram.total} total</p>
  </div>
  <div class="card">
    <div class="label">Server RAM (dashboard+router)</div>
    <div class="value main num">{ram.process} <small>VmRSS</small></div>
    <p class="side-line">router + dashboard, même process</p>
  </div>
  <div class="card">
    <div class="label">Engine RAM (child)</div>
    <div class="value main num">{ram.engine} <small>VmRSS</small></div>
    <p class="side-line">child engine process</p>
  </div>
  {#if queuedValue !== null}
    <div class="card">
      <div class="label">Queued</div>
      <div class="value num">{fmtInt(queuedValue)} <small>pending</small></div>
      <p class="side-line">router approximation (engine queue is upstream)</p>
    </div>
  {/if}
</section>

<section class="grid pair">
  <div class="card">
    <div class="wip-head">
      <h2>Work in progress</h2>
      <div class="drops-control">
        <Switch.Root
          id="drops-switch"
          class="drops-pill"
          checked={dropsEnabled}
          onCheckedChange={onDropsChange}
          aria-labelledby="drops-label"
        ><span class="drops-knob"></span></Switch.Root>
        <span id="drops-label" class="text-muted">Juice drops</span>
      </div>
    </div>
    <div class="wip-body">
      <div class="citri-col">
        <Citron
          pct={levelPct}
          ariaNow={bar.now}
          ariaLabel={bar.label}
          ariaValuetext={bar.valuetext}
          {phaseColor}
          {dropsActive}
        />
        <div class="tok num">{liveTokS} <small>tok/s</small></div>
      </div>
      <div class="wip-stats">
        <div class="wip-row">
        <div class="tok num">{liveTokS} <small>tok/s</small></div>
        <span class={`badge ${phaseVariant(live)}`}>{phaseBadge(live)}</span>
          <span class="timing num"><span>{displayedElapsed}</span><span>{timing.eta}</span></span>
        </div>
        <div class={live?.state === 'prefill' ? 'wip-row active' : 'wip-row'}>
          <Counter
            value={live && finite(live.prompt_processed) ? live.prompt_processed : null}
            suffix={` / ${prefillDenom} tokens`}
            durationMs={duration}
            {stateKey}
          />
          <span class="muted num">{live?.state === 'prefill' && pre.pct !== null ? `${pre.pct}%` : EM_DASH}</span>
          <span class="fg-info">prefill</span>
        </div>
        <div class={live?.state === 'decode' ? 'wip-row active' : 'wip-row'}>
          <Counter
            value={live && finite(live.output_pieces) ? live.output_pieces : null}
            suffix={` tokens / ${EM_DASH}`}
            durationMs={duration}
            {stateKey}
          />
          <span class="muted num">{EM_DASH}</span>
          <span class="fg-success">decode</span>
        </div>
        <div class="wip-row muted">
          <span class="num">{contextInfo(live, engine)} context</span>
        </div>
      </div>
    </div>
  </div>
  <div class="card">
    <h2>Cumulative tokens</h2>
    <div class="cum-total num">{tv.total}</div>
    <div class="cum-grid">
      <div><span class="label">Prefilled</span><span class="value num">{tv.prefilled}</span></div>
      <div><span class="label">Cached</span><span class="value num">{tv.cached}</span></div>
      <div><span class="label">Decoded</span><span class="value num">{tv.decoded}</span></div>
      <div><span class="label">Cache usage</span><span class="value num">{tv.cacheUsage}</span></div>
    </div>
    <p class="side-line num">Drafts: {draftsView(totals)}</p>
    <p class="side-line num">Recent activity: stop {fc.stop} · error {fc.error} · disconnect {fc.disconnect} · rejected {fc.rejected}</p>
  </div>
</section>
