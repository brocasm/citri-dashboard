# Sketches manifest — Phase 2 citri-dashboard (PO visual validation)

Date: 2026-12-22 · Author: `sketch-views` (throwaway sketches only, no production code).
Supersedes `.planning/sketches/001-dashboard/index.html` (single-page mockup) with the
three bits-ui Tabs views decided in CONTEXT.md D-07. Decisions D-01..D-08 respected.

## 1. Views (one self-contained HTML file each)

| Sketch | View | Contents |
|---|---|---|
| `002-live/index.html` | **Live** | header (h1 + transport badge + theme toggle), tabs (Live active), 8 KPI cards (Model, State, tok/s live, Requests kept, Wall time mean·last, Decode mean·p95, Prompt tok/s mean·last, Drafts), Work-in-progress card (verbatim citron Lemon SVG + phase badge + tweened counters), Cumulative tokens card (total + Prefilled/Cached/Decoded/Cache usage + drafts + finish-counts line), state selector rendering canned §6.3-shaped snapshots |
| `003-requests/index.html` | **Requests** | same shell (Requests active), recent-requests table newest-first (id short + `title` full, time, finish badge, prompt, cached, output, prefill tok/s, decode tok/s, wall s, error class), finish-filter select + id search (bits-ui-style primitives), empty-state toggle; populated rows include `stop` / `error` (RuntimeError, ArgumentError, rejected) / `disconnect` |
| `004-stats/index.html` | **Stats** | same shell (Stats active), cumulative totals (total K/M, prefilled, cached, decoded, cache usage, requests), drafts accepted/offered + acceptance %, finish counts (missing key → 0), distributions table (decode_tok_s / prompt_tok_s / wall_s × mean/median/p95/min/max/n), zero-data empty-state toggle |

State selector in 002-live: `connecting`, `idle`, `prefill`, `decode · thinking`,
`decode · writing`, `decode · tool_call`, `error`, `stale`, `offline` — each renders a
canned snapshot shaped exactly per research contract §6.1/§6.3 (hook fields stay `null`).

## 2. How the PO serves/views them

- Local: `python3 -m http.server 8123 --directory .planning/sketches` then
  `http://localhost:8123/002-live/` (tabs cross-link `../003-requests/`, `../004-stats/`).
- Variants B/C: same server — `http://localhost:8123/005-variant-b/`,
  `/006-variant-c/` (each self-contained: tabs cross-link within its own directory:
  `./index.html`, `./requests.html`, `./stats.html`).
- A server is currently running on this host (bound 0.0.0.0:8123, job `bash-41abba3a77f74a2b`):
  `http://100.144.94.151:8123/002-live/`, `/003-requests/`, `/004-stats/`.
- Rendering verified 2026-12-22 via browse relay (browser `brave-legion-kirosbr-2`):
  all three pages load, tabs resolve, state buttons/empty/zero toggles work, no console
  errors, theme persists across reload (dark ⇄ light verified both ways). Formal
  light/dark + busy/generating capture evidence remains the PM/PO visual gate (D-06).

## 3. Design tokens (verbatim from `02-UI-SPEC.md` §1)

- CSS custom properties on `html[data-theme]`, `color-scheme` per theme, dark default.
- Dark: `--bg #0f1115 --fg #e6e6e6 --muted #9aa0a6 --card #181b21 --border #2a2e36
  --info #4f8cff --success #4caf7d --danger #e5534b --warning #ffb347 --juice oklch(0.82 0.17 95)`.
- Light: `--bg #f7f8fa --fg #1a1d23 --muted #5f6670 --card #ffffff --border #d8dce3
  --info #2461d9 --success #1e7e4d --danger #c0392b --warning #b06e00 --juice oklch(0.72 0.16 95)`.
- AA badge pairs (fixes reference 2.71/3.70 failures): dark badges
  `success→#0b1a12 · danger→#1a0605 · warning→#000`; light badges
  `success→#fff (5.06) · danger→#fff (5.44) · warning→#000 (5.08)`.
- Light `--warning` (4.1:1) is never used as normal text — badge background or fill only.
- Lemon palette → tokens: pulp `--card`, peel/drop-stroke `--juice`, juice phase-driven
  (prefill `--juice`, thinking `--warning`, writing `--success`, tool_call `--danger`,
  idle `--muted`), leaf `--success`.

## 4. Library facts (Context7, 2026-12-22 — treat as data)

- **bits-ui** (`/huntabyte/bits-ui`, source at commit `2b81e644e218`, 2026-12-08,
  package **v2.24.0**, MIT):
  - Tabs: `Tabs.Root / Tabs.List / Tabs.Trigger / Tabs.Content`; value via
    `bind:value` or function binding (`getValue`/`setValue`) for full control.
  - Switch: `Switch.Root` with `bind:checked` (two-way) or function binding.
  - The sketches emulate these with a WAI-ARIA tablist (`role="tab"`, `aria-selected`,
    Arrow/Home/End key navigation) and a native checkbox; the real Phase 2
    implementation uses `Tabs.Root` + one `Tabs.Content` per view on `/monitor`
    (D-07), and the drops toggle becomes a `Switch.Root`.
- **Tailwind CSS v4** (`/tailwindlabs/tailwindcss.com` docs): tokens are declared in
  CSS with `@import "tailwindcss"` + a `@theme { --color-…: … }` block; tokens that
  must follow runtime variables use `@theme inline` (e.g.
  `--color-canvas: var(--acme-canvas-color)`) with `[data-theme="dark"]` overrides —
  exactly the strategy UI-SPEC §1 prescribes, so the §1 custom properties carry over
  unchanged.

## 5. Citron/Lemon component provenance (D-08)

SVG geometry, clipPath, wave/drop keyframes, drop timings and the progressbar
a11y attributes are reused **verbatim** from the rejected PR #2 citron/Lemon page
`/root/workspace/citri-project/.planning/archive/pr2-metrics-monitor/lib/citri/monitor_page.rb`
(CSS ~73–115, SVG markup ~160–200, phase colors ~350–380), cross-checked against
`.planning/sketches/001-token-counter/index.html` and the 261221 quick-task verify page:
- `viewBox="150 70 380 375"`, `clipPath` `#citron-clip`, pulp/peel/shine/leaf/vein.
- Level: `translate(0, 300 − 195·p)` for p ∈ [0,1]; `.level` transition 0.6s ease.
- Waves `wv1` 2.2s / `wv2` 3.4s linear infinite (`translateX(-80px)`).
- Drops: 3 drop/ripple pairs, **fixed 1.5s loop**, delays 0s/0.8s/1.6s,
  `animation-play-state: var(--drop-state)` — never speed-linked to tok/s.
- A11y: `role="progressbar"` + `aria-valuemin/max/now` + `aria-label` `"<phase> <pct>%, <tok/s | pieces>"`;
  one `aria-live="polite"` region around the state badge only; sr-only table caption; sr-only
  error text on error rows; visible `:focus-visible` rings; reduced-motion kills waves/drops/level/crossfade.

## 6. Strict field-mapping rules (contract §6.1 authoritative)

- Every displayed number maps to an exact §6.1 field; null/absent/non-finite → `—`
  (never 0, never fabricated); counts `toLocaleString()`, tok/s 1 decimal, seconds
  2 decimals, cumulative K/M, percentages integer except cache usage 1 decimal.
- `live.tok_s` shown as live tok/s: `—` during decode (only 0.0 idle / number in prefill).
- Decode row numerator is `output_pieces` labeled **"pieces"** — never tokens, never %;
  decode % is **always `—`** (no `max_output_tokens`-based fill; level during decode
  shows the completed prefill level).
- **No** `park #N` / `cache_session` / cold-cause columns, badges or labels anywhere
  (all those fields are null until the upstream hook, D-03). The canned request
  objects in JS carry them as `null` because §6.1 defines them in the wire shape —
  they are never rendered. `cache_key`/`conversation_id` columns omitted in v1.
- Finish counts: missing key → 0 (`n` likewise).
- `n == 0` → all aggregates `—`; cache usage `—` when `prompt_tokens == 0`.

## 7. What the PO should validate

1. Live view: tab shell + KPI set; Lemon renders in dark and light, drops run only
   while busy (prefill / decode) and the toggle persists; prefill tween; decode rows
   show pieces with `—` tok/s and `—` %; phase colors (prefill yellow, thinking
   warning, writing success, tool_call danger); error/stale/offline badges and dimming;
   connecting shows `—` everywhere with no fake zeros.
2. Requests view: column set (no invented cache columns), finish badge colors,
   error-class display on error rows, empty-state variant, filter/search affordances.
3. Stats view: totals/distributions/finish counts/drafts presentation, zero-data state.
4. Theme toggle in every view, persistence after reload, AA badge legibility in both
   themes, reduced-motion spot check, tab keyboard navigation.

## 8. Verification performed

- Inline JS of all three files syntax-checked (`node`/`vm.Script`): all OK.
- Browser render checks via browse relay (tab states listed in §2): pass, no console errors.
- No packages installed; no production code written; nothing pushed/merged/tagged.

## 9. Variant B and Variant C (PO carte blanche, 2026-12-22)

PO directive: "Sur même base tu peux me proposer 2 autres vesrion différente."
Both variants sit on the **same functional base as A** — identical tokens (§3),
identical canned §6.3-shaped snapshots and state selector, identical verbatim Lemon
SVG (§5, incl. the stricter decode a11y: `aria-valuenow` **omitted** during decode +
`aria-valuetext` "<phase>, <n> pieces, percentage unavailable"), identical drops
toggle persisted at `citri-dashboard.drops.enabled`, identical §6 field-mapping rules
(§6). Only the visual direction differs. A11y note: variants B/C improve on A's
`aria-label`-only progressbar by also setting `aria-valuetext` (superset, no conflict).

### A / B / C comparison

| Axis | A — `002..004` (baseline) | B — `005-variant-b` | C — `006-variant-c` |
|---|---|---|---|
| **Direction** | Card dashboard, centered max-width 1200px, 8 KPI cards 1fr/1fr ≥900px | Compact telemetry / **instrument panel**: left 250px numeric rail + hairline-separated content panels (no cards, radius 0), 13px base | **Editorial lab notebook**: journal masthead (serif display h1, dateline, double rule), max-width 980px, 15px base, generous whitespace |
| **Layout** | Header → KPI grid → WIP card → cumulative card → state selector card | Topbar (brand · segmented tabs · transport · theme) → rail ‖ panels: gauge module / cumulative / state selector | Masthead → numbered text tabs (01/02/03) → asymmetric lede grid (hero citron + figcaption ‖ §01 indicators + §02 cumulative ledger) → §03 selector → colophon |
| **Density** | Medium — padded cards | High — 10px uppercase micro-labels, 5px table padding, dotted-leader compact rows | Low — 15px text, 8px table padding, dotted-leader "ledger" rows, footnote lines |
| **Citron treatment** | Medium hero inside WIP card (≤165px) | Small **gauge** (150px) beside the numeric WIP rows in a gauge module | Large **hero figure** (290px) with serif italic caption "Fig. 1 — juice level" |
| **Light/dark** | Dark default, both themes token-clean | Same (dark default) — panel hairlines keep contrast in both | Same (dark default kept — the mandatory base wins over the "light-first" e.g.; the notebook character shows strongest in light: paper-like bg + serif/rules) |
| **Type** | System sans throughout | System sans, uppercase micro-labels, tabular numerals | Georgia serif display + italic serif labels/captions; sans tabular numerals |
| **Tabs** | Underlined text tabs | Segmented control (selected = `--info` fill) | Numbered serif text tabs (selected = fg underline) |
| **Requests/Stats views** | Same shell as Live | Dense instrument tables + hairline stat-cell grid | Booktabs tables (2px fg top/bottom rules), numbered sections §01–§04 |

### Serving URLs

- Variant B: `http://100.144.94.151:8123/005-variant-b/` (+ `/requests.html`, `/stats.html`)
- Variant C: `http://100.144.94.151:8123/006-variant-c/` (+ `/requests.html`, `/stats.html`)

### PO choice guidance

- Pick **A** if you want the safest, most conventional dashboard shell (medium density,
  familiar card grid) — least design risk, closest to the wireframes.
- Pick **B** if the monitor should read as a **control surface**: everything visible at
  a glance, no scrolling on a wide screen, KPIs as a fixed left rail, citron reduced to
  an instrument. Best for wall-mounted / always-on usage; weakest for storytelling.
- Pick **C** if the dashboard should have **character**: editorial hierarchy, hero
  citron as the emotional anchor, notebook reading flow. Best for casual glances and
  demos; least information-dense of the three.
- All three are contract-identical; switching later costs CSS/layout only.
+- Verification (2026-12-22, browse relay): `node --check` pass on all 6 inline scripts;
+  all 6 pages render with correct selected tab, no console errors; state selector,
+  drops toggle (persisted, `--drop-state` running/paused), theme toggle + reload
+  persistence, tab Arrow/Home/End navigation, requests finish-filter/id-search/empty
+  toggle and stats zero-toggle all verified on both variants. Decode a11y verified:
+  `aria-valuenow` omitted, `aria-valuetext` = "thinking, 21 pieces, percentage
+  unavailable". Evidence captures (dark busy = decode·writing, light idle) returned
+  inline to the PM; throwaway page generator deleted.
