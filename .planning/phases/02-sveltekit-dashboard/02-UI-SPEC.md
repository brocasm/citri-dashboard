# UI-SPEC — Phase 2: SvelteKit static dashboard (`/monitor`)

Date: 2026-12-22 · Author: `ui-designer-phase2` (design contract only, no production code).
Inputs: `.planning/research/citri-dashboard-frontend.md` (§5 candidate, contrast audit,
SvelteKit 3 facts), `.planning/research/citri-dashboard-contract.md` §6.1/§6.4 (wire
schema — authoritative), reference `monitor_page.rb`, sketch 001-token-counter,
`05-BROWSER-REVIEW.md`, CONTEXT.md D-01..D-06.

Product shape: ONE prerendered SvelteKit page at `/monitor` (`paths.base = '/monitor'`,
adapter-static, no fallback, Svelte 5 runes, plain JS, scoped CSS, no component/UI
libraries, no external fonts/CDNs — system font stack only).

---

## 1. Design tokens (light + dark, AA-checked)

CSS custom properties on `html[data-theme]`; `color-scheme` set per theme so native
controls match. Dark is the default (reference behavior).

```css
html[data-theme="dark"] {
  --bg: #0f1115; --fg: #e6e6e6; --muted: #9aa0a6; --card: #181b21;
  --border: #2a2e36; --info: #4f8cff; --success: #4caf7d; --danger: #e5534b;
  --warning: #ffb347; --juice: oklch(0.82 0.17 95);
  /* badge text (fixes reference 2.71:1 / 3.70:1 failures): */
  --badge-success-text: #0b1a12;  /* on --success  = 6.61:1 (was #fff 2.71 FAIL) */
  --badge-danger-text:  #1a0605;  /* on --danger   = 5.29:1 (was #fff 3.70 FAIL) */
  --badge-warning-text: #000000;  /* on --warning  = 10.9:1 */
  --badge-secondary-text: var(--fg);
}
html[data-theme="light"] {
  --bg: #f7f8fa; --fg: #1a1d23; --muted: #5f6670; --card: #ffffff;
  --border: #d8dce3; --info: #2461d9; --success: #1e7e4d; --danger: #c0392b;
  --warning: #b06e00; --juice: oklch(0.72 0.16 95);
  /* light badges keep white/black text — already pass (success 5.06, danger 5.44, warning 5.08): */
  --badge-success-text: #ffffff; --badge-danger-text: #ffffff; --badge-warning-text: #000000;
  --badge-secondary-text: var(--fg);
}
```

Contrast rules (WCAG 2.x, normal text ≥ 4.5:1):
- Verified passes on cards/bg, both themes: dark fg 15.1, muted 6.5–7.2, info 5.4,
  success 6.4, danger 4.7, warning 9.7; light fg 15.9, muted 5.5–5.8, info 5.6,
  success 5.1, danger 5.4.
- **Light `--warning` is 4.1:1 → NEVER use as normal text/labels on light bg or
  card.** It is only a badge background with black text, or a fill.
- Badges always use the fixed `--badge-*-text` pairs above; no white text on
  `--success`/`--danger` in dark theme.
- Lemon widget palette maps to tokens: pulp=`--card`, peel/drop-stroke=`--juice`,
  juice=`--juice` (phase-driven: prefill `--juice`, thinking `--warning`,
  writing `--success`, tool_call `--danger`, idle `--muted`), leaf=`--success`.

## 2. Layout, responsive, typography, spacing

Structure (`<main lang="en">`, semantic `<header>/<section>/<footer>`, `max-width:
1200px; margin: 0 auto; padding: 24px 20px; display: flex; column; gap: 20px`):

1. **Header**: `<h1>` "Citri Monitor" (20px), subtitle 12px muted ("Live engine
   state, streamed over SSE"), connection/transport badge, theme toggle `<button>`.
2. **KPI cards** (`grid; repeat(auto-fit, minmax(150px, 1fr)); gap: 12px`):
   Model, State, tok/s (live), Requests kept, Wall time (mean · last), Decode
   mean/p95, Prompt tok/s (mean · last), Drafts (accepted/offered).
3. **Live pair** (`grid; 1fr 1fr` ≥900px, single column below):
   - **Work in progress** card: header row (`h2` + "Juice drops" checkbox label);
     body flex: Lemon SVG column (max-width 165px) + stats column (tok/s + state
     badge, prefill row, decode row, context row).
   - **Cumulative tokens** card: total (22px bold, tabular-nums) + 2×2 grid
     (Prefilled, Cached, Decoded, Cache usage) + drafts accepted/offered line.
4. **Recent requests** card (`padding: 0; overflow-x: auto`): table, newest first,
   cap displayed rows to snapshot scope (≤12 streamed / up to 100 via polling with
   `?limit=`). Columns: id (short code, `title`=full), time, finish badge, prompt,
   cached, output, prefill tok/s, tok/s (decode), wall s, error class (error rows).
5. **Footer**: "Updated HH:MM:SS" + transport/cadence ("Live (SSE)" / "Polling
   (2 s)" / "Stale — retrying" / "Offline").

Breakpoints: pair splits at **≥900px**; KPI cards wrap naturally (auto-fit);
table scrolls horizontally below ~700px (wrapper `overflow-x: auto`, no clipped
cells). Hit targets ≥ 24×24 px.

Typography/spacing (from reference): body `14px/1.5 system-ui, -apple-system,
sans-serif`; card labels 12px muted; card h2 13px; numbers `font-variant-numeric:
tabular-nums`; cards `--card` bg, 1px `--border`, radius 12px, padding 14px;
badges 12px/600 pill radius 999px, padding 2px 10px.

## 3. Number → real `/metrics` field mapping (§6.1 authoritative)

Every displayed number maps to an exact field. Null/absent/non-finite renders as
**`—`** (never 0, never fabricated). Formatting: counts `toLocaleString()`, tok/s
1 decimal, seconds 2 decimals, cumulative totals K/M compact (`1.2K`/`3.4M`),
percentages integers except cache usage 1 decimal.

| Displayed | Field |
|---|---|
| Model | `engine.model` |
| max context | `engine.max_context` |
| State badge | `live.state` + `live.busy` (busy=warning badge, idle=success) |
| live tok/s | `live.tok_s` — **null during decode → `—`**; 0.0 idle; number during prefill |
| prefill row | `live.prompt_processed` / `live.prompt_total` (tweened numerator) |
| prefill % | `round(100 · prompt_processed / prompt_total)`; `—` when `prompt_total == 0` |
| decode row numerator | **`live.output_pieces` labeled "pieces" — NOT tokens** |
| decode row denominator | none exists → `—` (no `max_output_tokens`-based fake %) |
| decode % | **not computable → always `—`** (no `generated` field in §6.1) |
| context row | `live.prompt_tokens` / `engine.max_context` |
| Requests kept | `requests_kept` |
| Wall time | `stats.wall_s.mean` · `requests[0].duration_s` (`n == 0` → `—`) |
| Decode mean / p95 | `stats.decode_tok_s.mean` / `.p95` (`n == 0` → `—`) |
| Prompt tok/s | `stats.prompt_tok_s.mean` · `requests[0].prefill_tok_s` |
| Drafts | `totals.drafts_offered` / `totals.drafts_accepted` (+ acceptance %) |
| Finish counts (recent activity line) | `finish_counts["error"/"disconnect"/"rejected"]`, missing key → 0 |
| Cumulative total | `totals.prompt_tokens + totals.output_tokens` |
| Prefilled | `totals.prompt_tokens − totals.cached_tokens` |
| Cached / Decoded | `totals.cached_tokens` / `totals.output_tokens` |
| Cache usage | `totals.cached_tokens / totals.prompt_tokens` (`prompt_tokens == 0` → `—`) |
| Updated time | client receive time; staleness vs `time` (epoch s) |
| Table row | `id, time, finish, prompt_tokens, cached_tokens, output_tokens, prefill_tok_s, decode_tok_s, duration_s, error_class` |

**Forbidden displays (v1, hard rule — D-03 / contract §6.1):**
- `live.tok_s` as a decode speed (null during decode — show `—`).
- `output_pieces` presented as tokens or as % progress.
- `live.park` ("park #N"), `cache_session`, `cache_cause`, cold-cause labels,
  cold cache count, "key changed"/"prefix diverged" — all null until upstream
  hook; do NOT render columns/badges for them. (Table columns for
  `cache_key`/`conversation_id` omitted in v1; add only if a later hook makes
  them non-null.)
- Any decode token count derived from `output_pieces` or `elapsed_s`.
- Lemon level during decode = prefill progress (which is 100% once
  `prompt_processed == prompt_total`); no invented decode fill.

## 4. Widget behavior (SVG Lemon + counters)

- **Lemon SVG** (verbatim from reference): `viewBox="150 70 380 375"`, clipPath,
  `.level` transform `translate(0, 300 − 195·p)` (p = progress 0..1), waves
  `wv1`/`wv2` (2.2s / 3.4s linear), pulp/peel/shine/leaf/vein.
- **Drops**: 3 drop/ripple pairs, **fixed 1.5s CSS loop** (delays 0s/0.8s/1.6s),
  `animation-play-state: var(--drop-state)`; running only when busy (prefill or
  decode) AND drops toggle enabled; paused + hidden otherwise. **Never derive
  animation speed from tok/s.** Toggle persisted (`citri-dashboard.drops.enabled`,
  default true).
- **Progress mapping**: prefill → `prompt_processed / prompt_total`; decode →
  prefill (complete) level; idle → 0. Missing percentage → `—` + idle level.
- **Counter tween**: rAF, ease-out cubic, ~1600 ms targeting (retargets from the
  currently displayed value on each snapshot; denominator/suffix static;
  with SSE cadence ~10 Hz shorten to `min(1600, 0.8 × observed update interval)`
  — ceiling: slight lag, documented). Snap instantly under reduced motion and on
  phase change (no backward count).
- **Phase crossfade**: on phase change fade affected rows ~200 ms, then snap new
  values without tweening; cancel pending fade timer on the next phase change
  (race acceptable — one fade cut short).
- **A11y progressbar**: `<svg role="progressbar" aria-valuemin="0"
  aria-valuemax="100" aria-valuenow="<rounded prefill %>"` during prefill;
  omit `aria-valuenow` during decode (indeterminate — no decode percentage
  exists), with `aria-label`/`aria-valuetext` = `<phase>, <pieces> pieces,
  percentage unavailable`. One
  `aria-live="polite"` region for phase/connection badge only — never announce
  counters.

## 5. States

| State | Trigger | Visual |
|---|---|---|
| Connecting | no snapshot yet | badge "Connecting…" (secondary), `—` everywhere, empty table message, no fake zeros |
| Live idle | SSE `live.busy == false` | success badge, juice 0/muted, drops paused, last context retained |
| Prefill | `live.state == "prefill"` | juice-yellow level, prefill row active + tween, drops running, badge `prefill` (warning) |
| Decode — thinking / writing / tool_call | `live.state == "decode"`, `live.phase` set | phase-colored juice, decode row active (pieces), tok/s `—`, badge busy (warning) |
| Error | newest `requests[0].finish == "error"` (or `rejected`) | danger badge + `error_class` in table; live returns to idle (no persistent error live state) |
| Disconnect → Polling | SSE `onerror` | badge "Polling (2 s)", keep last snapshot, poll `/metrics` every 2 s |
| Stale | no event/keepalive > 6 s while nominally live | badge "Stale — retrying", snapshot dimmed (opacity ~0.7), not blank |
| Offline | browser `offline` event | badge "Offline", snapshot dimmed, resume on `online` |

Theme: toggle button cycles dark/light; persisted in
`localStorage["citri-dashboard-theme"]`; default dark when no stored preference;
inline pre-paint script in `app.html` applies the stored theme before first paint
(no flash; prerender-safe).

## 6. Transport contract

- Primary: `new EventSource('/metrics/stream')`, named listener for the snapshot
  event. **Contract §6.4 fixes the event name as `snapshot`; the brief mentioned
  `metrics` — client registers listeners for BOTH `snapshot` and `metrics`
  calling one handler (first event wins), so phase-1 naming churn cannot break
  the UI. Flag to settle at plan time.**
- Every event is a complete snapshot (`replace state, never merge deltas`);
  malformed JSON ignored, last good snapshot kept; `retry: 2000`; keepalive SSE
  comment every 15 s.
- Fallback: `fetch('/metrics')` every **2 s** (no overlap: schedule next fetch
  after completion, `AbortController` on teardown/switch). Enter polling on
  EventSource unsupported, repeated errors, or staleness > 6 s; return to live on
  `onopen`/next SSE event. Immediate first fetch in every mode.
- `visibilitychange`: hidden → stop polling; visible → immediate refresh.
  `online`/`offline` update status + retry.
- Teardown: `es.close()`, clear timers, abort fetch. Controller created inside
  `onMount`/`$effect` only (never module scope — prerender in Node).
- No external fonts/CDNs/icon fonts; all assets from the gem's static build.

## 7. Accessibility checklist

- Lemon SVG progressbar attrs (§4); `aria-label` carries phase + pct + tok/s or
  pieces; updated each snapshot.
- Color never sole carrier: badges always have text; table headers
  `<th scope="col">`; sr-only table caption; sr-only text on error rows.
- Visible `:focus-visible` ring on theme toggle, drops checkbox, buttons;
  keyboard operable; labels associated with inputs.
- `@media (prefers-reduced-motion: reduce)`: no waves, drops, level transition,
  crossfade; JS `matchMedia` snaps tweens.
- No flashing > 3 Hz, no per-token announcements, `lang="en"`, viewport meta.
- Contrast per §1 (badge pairs fixed; light-warning rule).

## 8. Visual verification checklist (PO gate, D-06)

Browser captures (paired browser; do NOT claim without actual captures —
research §6 notes the browser was `paired-offline` at research time):
1. Dark idle · 2. Dark prefill (busy) · 3. Dark decode/writing (generating) ·
4. Light idle · 5. Light prefill · 6. Light decode/writing · 7. Polling/stale
badge · 8. Table with error row (danger badge, error class) · 9. Reduced-motion
spot check. Each: theme persists after reload; badge text contrast legible in
both themes; `—` placeholders visible where fields are null; no fabricated
cache/park/decode-tok/s values on screen.

Sketch: `.planning/sketches/001-dashboard/index.html` (throwaway, self-contained,
state selector to render the canned §6.3-shaped snapshots for PO validation).
