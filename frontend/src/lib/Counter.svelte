<script>
  // rAF ease-out cubic counter (02-PLAN §8) with phase crossfade.
  import { onDestroy, untrack } from 'svelte';
  import { EM_DASH, fmtInt } from '#lib/derive.js';

  let { value = null, suffix = '', durationMs = 1600, stateKey = 'connecting', fade = true } = $props();

  let shown = $state(null);
  let fading = $state(false);
  let raf = 0;
  let fadeTimer = 0;
  let lastStateKey = null;

  const reducedMotion = () =>
    typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;

  const cancelRaf = (id) => {
    if (id && typeof cancelAnimationFrame === 'function') cancelAnimationFrame(id);
  };

  $effect(() => {
    const target = value;
    const dur = durationMs;
    const phaseChanged = lastStateKey !== null && stateKey !== lastStateKey;
    lastStateKey = stateKey;

    if (fadeTimer) {
      clearTimeout(fadeTimer);
      fadeTimer = 0;
    }
    cancelRaf(raf);
    raf = 0;

    if (phaseChanged && fade && !reducedMotion()) {
      // Fade out, then snap in the latest value after 200 ms (no tween).
      fading = true;
      fadeTimer = setTimeout(() => {
        fadeTimer = 0;
        shown = untrack(() => value);
        fading = false;
      }, 200);
      return;
    }
    fading = false;
    const current = untrack(() => shown);
    if (target === null || current === null || target === current || reducedMotion()) {
      shown = target;
      return;
    }
    const from = current;
    const start = performance.now();
    const step = (now) => {
      const k = Math.min(1, (now - start) / dur);
      shown = Math.round(from + (target - from) * (1 - Math.pow(1 - k, 3)));
      if (k < 1) raf = requestAnimationFrame(step);
      else raf = 0;
    };
    if (typeof requestAnimationFrame === 'function') raf = requestAnimationFrame(step);
  });

  onDestroy(() => {
    cancelRaf(raf);
    if (fadeTimer) clearTimeout(fadeTimer);
  });

  const text = $derived(`${shown === null ? EM_DASH : fmtInt(shown)}${suffix}`);
</script>

<span class={`num phase-fade${fading ? ' fading' : ''}`}>{text}</span>
