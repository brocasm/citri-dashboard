<script>
  import { onMount } from 'svelte';
  import { Tabs } from 'bits-ui';
  import { createLive } from '#lib/live.svelte.js';
  import { createControls } from '#lib/controls.svelte.js';
  import { currentTheme, setTheme, dropsEnabled, setDrops } from '#lib/prefs.js';
  import { EM_DASH, TRANSPORT_LABELS, phaseBadge, phaseLabel, phaseVariant, timeLabel } from '#lib/derive.js';
  import LiveView from '#lib/LiveView.svelte';
  import RequestsView from '#lib/RequestsView.svelte';
  import StatsView from '#lib/StatsView.svelte';
  import InfoView from '#lib/InfoView.svelte';
  import ControlsView from '#lib/ControlsView.svelte';

  const live = createLive();
  const controls = createControls();
  const BADGE_VARIANT = Object.freeze({
    connecting: 'secondary', live: 'success', polling: 'warning',
    stale: 'warning', offline: 'danger'
  });
  const FOOTER_TEXT = Object.freeze({
    connecting: 'Connecting — first snapshot pending',
    live: 'Live (SSE) · snapshot on change',
    polling: 'Polling (2 s) · waiting for SSE',
    stale: 'Stale — retrying every 2 s',
    offline: 'Browser offline · resumes on online'
  });

  let tab = $state('live');
  let theme = $state('dark');
  let drops = $state(true);

  onMount(() => {
    theme = currentTheme();
    drops = dropsEnabled();
    live.start();
    controls.start();
    return () => {
      live.stop();
      controls.stop();
    };
  });

  function toggleTheme() {
    theme = setTheme(theme === 'dark' ? 'light' : 'dark');
  }

  function onDropsChange(next) {
    drops = setDrops(next);
  }

  const transportLabel = $derived(TRANSPORT_LABELS[live.status] || TRANSPORT_LABELS.connecting);
  const badgeVariant = $derived(BADGE_VARIANT[live.status] || 'secondary');
  const stateBadge = $derived(phaseBadge(live.snapshot?.live));
  const stateVariant = $derived(phaseVariant(live.snapshot?.live));
  const footerText = $derived(FOOTER_TEXT[live.status] || FOOTER_TEXT.connecting);
  const updatedLabel = $derived(live.updatedAt === null ? EM_DASH : timeLabel(live.updatedAt / 1000));
  const phaseAnnouncement = $derived.by(() => {
    const active = live.snapshot && live.snapshot.live;
    if (!active || !active.busy) return '';
    const p = phaseLabel(active.phase);
    return p === EM_DASH ? '' : `, ${p}`;
  });
  const dimmed = $derived(live.status === 'stale' || live.status === 'offline');
</script>

<main>
  <header class="head">
    <div>
      <h1>Citri Monitor</h1>
      <p>Live engine state, streamed over SSE</p>
    </div>
    <button type="button" class="ui-btn" aria-label="Toggle light/dark theme" onclick={toggleTheme}>
      Theme
    </button>
    <div class="head-badges">
      <span class={`badge ${badgeVariant}`}>{transportLabel}</span>
      <span class={`badge ${stateVariant}`}>{stateBadge}</span>
    </div>
  </header>

  <!-- The single sr-only live region (connection + phase); visual badges carry
       no role=status/aria-live (PLAN §4). -->
  <p class="sr-only" role="status" aria-live="polite">{transportLabel}{phaseAnnouncement}</p>

  <div class={dimmed ? 'dimmed' : ''}>
    <Tabs.Root bind:value={tab} class="w-full">
      <Tabs.List aria-label="Dashboard views" class="tabs">
        <Tabs.Trigger value="live">Live</Tabs.Trigger>
        <Tabs.Trigger value="requests">Requests</Tabs.Trigger>
        <Tabs.Trigger value="stats">Stats</Tabs.Trigger>
        <Tabs.Trigger value="controls">Controls</Tabs.Trigger>
        <Tabs.Trigger value="info">Info</Tabs.Trigger>
      </Tabs.List>

      <Tabs.Content value="live" class="pt-4">
        <LiveView
          snapshot={live.snapshot}
          status={live.status}
          intervalMs={live.intervalMs}
          dropsEnabled={drops}
          onDropsChange={onDropsChange}
          queued={controls.data ? controls.data.queued : null}
        />
      </Tabs.Content>

      <Tabs.Content value="requests" class="pt-4">
        <RequestsView snapshot={live.snapshot} status={live.status} />
      </Tabs.Content>

      <Tabs.Content value="stats" class="pt-4">
        <StatsView snapshot={live.snapshot} />
      </Tabs.Content>

      <Tabs.Content value="controls" class="pt-4">
        <ControlsView controls={controls} engine={live.snapshot ? live.snapshot.engine : null} />
      </Tabs.Content>

      <Tabs.Content value="info" class="pt-4">
        <InfoView info={live.snapshot ? live.snapshot.info : null} engine={live.snapshot ? live.snapshot.engine : null} controls={controls} />
      </Tabs.Content>
    </Tabs.Root>
  </div>

  <footer class="foot">
    <span>Updated {updatedLabel}</span>
    <span>{footerText}</span>
  </footer>
</main>
