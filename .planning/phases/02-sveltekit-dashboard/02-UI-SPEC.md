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

> Provenance: PO theme decision 2026-12-22: **Blueprint Signal**
> (`sketches/themes/orch-free-2/`, combo-orchestrator `orch-free-2`), layout A.
> The exact dark and light CSS custom properties below are copied verbatim from
> that sketch; the original dark/light palette this section previously carried
> is superseded.

CSS custom properties on `html[data-theme]`; `color-scheme` set per theme so native
controls match. Dark is the default (reference behavior).

```css
html[data-theme="dark"] {
  --bg: #071426; --card: #0D213D; --fg: #EAF3FF; --muted: #A6BED8;
  --border: #2C4C73; --grid: rgba(98, 200, 255, 0.09);
  --info: #62C8FF; --success: #4CE0B3; --danger: #FF7A9C;
  --warning: #FFC857; --juice: #FFD447;
  --badge-success-text: #04101F; --badge-danger-text: #04101F;
  --badge-warning-text: #04101F; --badge-info-text: #04101F;
  --badge-secondary-text: var(--fg);
  color-scheme: dark;
}
html[data-theme="light"] {
  --bg: #E8F0F8; --card: #F5F9FD; --fg: #0C2340; --muted: #455F7E;
  --border: #A9C2DC; --grid: rgba(11, 95, 165, 0.11);
  --info: #0B5FA5; --success: #0B7556; --danger: #B31F4B;
  --warning: #8A5400; --juice: #C78A00;
  --badge-success-text: #FFFFFF; --badge-danger-text: #FFFFFF;
  --badge-warning-text: #FFFFFF; --badge-info-text: #FFFFFF;
  --badge-secondary-text: var(--fg);
  color-scheme: light;
}
```

Contrast rules (WCAG 2.x, normal text ≥ 4.5:1; computed for this palette):
- Verified passes on bg/card, both themes: dark fg 16.5/14.4, muted 9.7/8.4,
  info 9.9/8.6, success 11.1/9.7, danger 7.5/6.5, warning 12.0/10.5; light
  fg 13.7/14.9, muted 5.7/6.2, info 5.7/6.2, success 4.9/5.4, danger 5.7/6.2,
  warning 5.5/5.9. All pass as normal text.
- **Light `--juice` (#C78A00) is 2.8:1 on card → NEVER use as normal
  text/labels in light theme.** It is the citron fill/peel accent only (phase
  text/level always carried by labels or other tokens).
- Badges always use the fixed `--badge-*-text` pairs above (dark: #04101F on
  colored fills — success 11.5, danger 7.7, warning 12.4, info 10.2; light:
  white text — success 5.7, danger 6.5, warning 6.3, info 6.6). No white text on
  colored fills in dark theme. Secondary badge = `--fg` on `--border`
  (dark 7.9, light 9.6).

Blueprint Signal visual language (over the tokens above):
- **Blueprint grid**: body background double 1px grid of `--grid` lines,
  24px × 24px (two `linear-gradient` layers); decorative only.
- **Instrument panels**: cards radius 2px, 1px `--border`, with a 2px cyan
  `--info` top signal rail (`border-top: 2px solid var(--info)`); the header
  panel carries a 4px `--info` left rail.
- **Monospace telemetry type**: body 13px/1.5 `ui-monospace, 'SFMono-Regular',
  Menlo, Consolas, monospace` (see §2); numbers keep `tabular-nums`;
  uppercase/letter-spacing on headings/labels/badges per §2.
- **Citron gauge calibration well**: the Lemon column sits on a `--bg` panel
  with 1px `--border` and a repeating 10px `--grid` horizontal rule background.
  Lemon widget palette maps to tokens: pulp=`--card`, peel/drop-stroke=`--juice`,
  juice=`--juice` (phase-driven: prefill `--juice`, thinking `--warning`,
  writing `--success`, tool_call `--danger`, idle `--muted`), juice-dark=
  `--warning`, leaf=`--success`, leaf/vein stroke=`--bg`, shine=white stroke
  (0.7 opacity, from reference).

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

Typography/spacing (Blueprint Signal, from the theme sketch): body
`13px/1.5 ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace`
(telemetry monospace overrides the system stack); card labels 10px uppercase,
letter-spacing 0.12em, muted; card h2 11px uppercase, letter-spacing 0.16em,
`--info` color; numbers `font-variant-numeric: tabular-nums`; cards `--card` bg,
1px `--border`, radius 2px, 2px `--info` top rail, padding 14px; badges 10px/600
uppercase, letter-spacing 0.12em, radius 2px, 1px `--border`, padding 2px 8px;
KPI values 15px; cumulative total 22px/700.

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
the pre-paint script maps anything not stored as `light` to dark — no
`prefers-color-scheme` fallback (PO directive: dark is always the default);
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
