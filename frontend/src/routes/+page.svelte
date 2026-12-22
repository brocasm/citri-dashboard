<script>
  // Minimal W1 shell: header + bits-ui Tabs (Live/Requests/Stats) with
  // connecting placeholders, theme toggle, drops switch, footer. Views
  // (Citron/Counter/LiveView/RequestsView/StatsView) land in Wave 2.
  import { onMount } from 'svelte';
  import * as Tabs from 'bits-ui';
  import { createLive } from '#lib/live.svelte.js';
  import { currentTheme, setTheme, dropsEnabled, setDrops } from '#lib/prefs.js';
  import { TRANSPORT_LABELS, EM_DASH, PLACEHOLDER_ROW_MESSAGES, timeLabel } from '#lib/derive.js';

  const live = createLive();

  let tab = $state('live');
  let theme = $state('dark');
  let drops = $state(true);

  onMount(() => {
    theme = currentTheme();
    drops = dropsEnabled();
    live.start();
    return () => live.stop();
  });

  function toggleTheme() {
    theme = setTheme(theme === 'dark' ? 'light' : 'dark');
  }

  function onDropsChange(next) {
    drops = setDrops(next);
  }

  const transportLabel = $derived(TRANSPORT_LABELS[live.status] || TRANSPORT_LABELS.connecting);
  const updatedLabel = $derived(live.updatedAt === null ? EM_DASH : timeLabel(live.updatedAt / 1000));
  const isConnecting = $derived(live.status === 'connecting' && live.snapshot === null);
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
    <span class="badge secondary">{transportLabel}</span>
  </header>

  <!-- The single sr-only live region (connection + phase); visual badges carry
       no role=status/aria-live (PLAN §4). -->
  <p class="sr-only" role="status" aria-live="polite">{transportLabel}</p>

  <Tabs.Root bind:value={tab} class="w-full">
    <Tabs.List aria-label="Dashboard views" class="tabs">
      <Tabs.Trigger value="live">Live</Tabs.Trigger>
      <Tabs.Trigger value="requests">Requests</Tabs.Trigger>
      <Tabs.Trigger value="stats">Stats</Tabs.Trigger>
    </Tabs.List>

    <Tabs.Content value="live" class="pt-4">
      <p class="text-muted">{isConnecting ? PLACEHOLDER_ROW_MESSAGES.connecting : 'Live view lands in Wave 2.'}</p>
      <div class="flex items-center gap-2 mt-3">
        <button
          type="button"
          id="drops-switch"
          role="switch"
          aria-checked={drops}
          aria-labelledby="drops-label"
          class="drops-pill"
          onclick={() => onDropsChange(!drops)}
        ><span class="drops-knob"></span></button>
        <span id="drops-label" class="text-muted">Juice drops</span>
      </div>
    </Tabs.Content>

    <Tabs.Content value="requests" class="pt-4">
      <p class="text-muted">{isConnecting ? PLACEHOLDER_ROW_MESSAGES.connecting : 'Requests view lands in Wave 2.'}</p>
    </Tabs.Content>

    <Tabs.Content value="stats" class="pt-4">
      <p class="text-muted">{isConnecting ? PLACEHOLDER_ROW_MESSAGES.connecting : 'Stats view lands in Wave 2.'}</p>
    </Tabs.Content>
  </Tabs.Root>

  <footer class="foot">
    <span>Updated {updatedLabel}</span>
    <span>{transportLabel}</span>
  </footer>
</main>