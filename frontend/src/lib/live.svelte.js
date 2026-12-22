// Rune wrapper around the pure transport core (02-PLAN §9). Instantiated in
// onMount/$effect only — never module scope (prerender renders connecting).
import { createLiveCore } from './live.js';

export function createLive() {
  let snapshot = $state(null);
  let status = $state('connecting');
  let updatedAt = $state(null);
  let intervalMs = $state(2000);

  const core = createLiveCore({
    // SSE is the primary transport (02-PLAN §9); undefined in environments
    // without EventSource (prerender/Node SSR) → core falls back to polling.
    sseFactory: typeof EventSource !== 'undefined' ? (url) => new EventSource(url) : undefined,
    onSnapshot: (s) => {
      snapshot = s;
    },
    onStatus: (s) => {
      status = s;
    },
    onUpdated: (t) => {
      updatedAt = t;
    },
    onInterval: (ms) => {
      intervalMs = ms;
    }
  });

  return {
    get snapshot() {
      return snapshot;
    },
    get status() {
      return status;
    },
    get updatedAt() {
      return updatedAt;
    },
    get intervalMs() {
      return intervalMs;
    },
    start: () => core.start(),
    stop: () => core.stop()
  };
}