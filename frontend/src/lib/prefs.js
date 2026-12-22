// localStorage preferences. Dark is the default: anything not stored as
// 'light' renders dark (PO directive — no prefers-color-scheme fallback).

export const THEME_KEY = 'citri-dashboard-theme';
export const DROPS_KEY = 'citri-dashboard.drops.enabled';

function storage() {
  try {
    return typeof localStorage !== 'undefined' ? localStorage : null;
  } catch {
    return null;
  }
}

export function currentTheme() {
  const s = storage();
  let stored = null;
  try {
    stored = s ? s.getItem(THEME_KEY) : null;
  } catch {
    stored = null;
  }
  return stored === 'light' ? 'light' : 'dark';
}

export function setTheme(theme) {
  const next = theme === 'light' ? 'light' : 'dark';
  const s = storage();
  try {
    if (s) s.setItem(THEME_KEY, next);
  } catch {
    /* storage unavailable; theme still applies for this page */
  }
  if (typeof document !== 'undefined') document.documentElement.dataset.theme = next;
  return next;
}

export function dropsEnabled() {
  const s = storage();
  let stored = null;
  try {
    stored = s ? s.getItem(DROPS_KEY) : null;
  } catch {
    stored = null;
  }
  return stored !== 'false'; // default true; any other value = true
}

export function setDrops(enabled) {
  const s = storage();
  try {
    if (s) s.setItem(DROPS_KEY, enabled ? 'true' : 'false');
  } catch {
    /* non-persistent is fine */
  }
  return enabled;
}