// Rune wrapper around the pure controls core (02-PLAN §3.6). Instantiated in
// onMount only — never module scope, exactly like live.svelte.js.
import { createControlsCore } from './controls.js';

export function createControls() {
  let snapshot = $state(null);
  let error = $state(null);
  let busy = $state(false);
  let pendingKind = $state(null);
  let updatedAt = $state(null);
  let daemonDown = $state(false);
  let settings = $state(null);
  let settingsError = $state(null);
  let updateMessage = $state(null);

  const core = createControlsCore({
    onChange: (state) => {
      snapshot = state.data;
      error = state.error;
      busy = state.busy;
      pendingKind = state.pendingKind;
      updatedAt = state.updatedAt;
      daemonDown = state.daemonDown;
      settings = state.settings;
      settingsError = state.settingsError;
      updateMessage = state.updateMessage;
    }
  });

  return {
    get data() {
      return snapshot;
    },
    get error() {
      return error;
    },
    get busy() {
      return busy;
    },
    get pendingKind() {
      return pendingKind;
    },
    get updatedAt() {
      return updatedAt;
    },
    get daemonDown() {
      return daemonDown;
    },
    get settings() {
      return settings;
    },
    get settingsError() {
      return settingsError;
    },
    get updateMessage() {
      return updateMessage;
    },
    start: () => core.start(),
    stop: () => core.stop(),
    refresh: () => core.refresh(),
    action: (kind, backend) => core.action(kind, backend),
    update: () => core.update(),
    loadSettings: () => core.loadSettings(),
    setSetting: (name, value) => core.setSetting(name, value)
  };
}
