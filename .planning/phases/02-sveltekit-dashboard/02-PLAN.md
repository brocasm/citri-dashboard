# Phase 02 — SvelteKit static dashboard · PLAN

Date: 2026-12-22 · Status: awaiting PO sketch gate before execution
Authoritative inputs (read before this plan; do not duplicate them here):

- `.planning/phases/02-sveltekit-dashboard/02-UI-SPEC.md` (design contract; tokens, field
  mapping, widget behavior, states, a11y, verification checklist)
- `.planning/phases/01-ruby-gem-backend/01-PLAN.md` (Decisions 9–13: routes, SSE event
  `snapshot`, static mount `/monitor` stripping, Host loopback guard, data whitelist)
- `.planning/research/citri-dashboard-frontend.md` §1 (SvelteKit 3 / adapter-static facts)
- `.planning/CONTEXT.md` D-01…D-08, `AGENTS.md`, `PROJECT.md`
- Sketches: `002-live/index.html`, `003-requests/index.html`, `004-stats/index.html`,
  `MANIFEST.md` (landed after this plan's first draft; read and reconciled below).
  `MANIFEST.md` supersedes `001-dashboard` and confirms 002–004 contents, state list,
  token mapping, bits-ui/Tailwind strategy and the reused Lemon provenance. Its sketch
  state list (`connecting, idle, prefill, decode·thinking, decode·writing,
  decode·tool_call, error, stale, offline`) is covered by §11 captures. Its
  "one aria-live region around the state badge" is realized as the single sr-only
  announcer in §4 (connection + phase), avoiding two live regions. Its bits-ui
  observation is package 2.24.0; registry latest is 2.24.3 (same API), so pin 2.24.3.
- Reference only (read-only, outside repo):
  `/root/workspace/citri-project/.planning/archive/pr2-metrics-monitor/lib/citri/monitor_page.rb`
  and `.planning/sketches/001-token-counter/index.html`

## Pipeline position

discuss ✅ → research ✅ → ui-phase ✅ (02-UI-SPEC) → sketch ✅ (001–004; MANIFEST
pending) → **plan (this file)** → execute (waves 1–3, serial) → verify (visual captures)
→ review (security → code/UI review → verification).

No shortcuts. PO-only gates: sketch approval, visual capture acceptance, merge/PR,
push/tag/release, deploy, live verification on the real CachyOS engine, upstream
issue/PR publication for `cache_session` (Phase 1 artifact, never published by PM).
Phase 1 Wave 2 (`Middleware`) must be merged before Phase 2 Wave 1 starts testing
middleware-backed build serving.

Supersessions recorded: D-07/D-08 replace UI-SPEC's "no component/UI libraries" line —
the shell uses **bits-ui Tabs** and styling **Tailwind CSS v4**; the Lemon SVG is reused
verbatim. Pinned contract facts stand: SSE event name is **`snapshot` only** (never
listen for `metrics`), `/metrics?limit=100` for polling up to 100 entries, SSE snapshots
cap at 12, loopback-Host guard on middleware routes.

## Decisions

### 1. Repo layout and toolchain

```
frontend/                      (SvelteKit app; private, not published to npm, not in gem)
  package.json  package-lock.json  vite.config.js
  src/app.html  src/app.css
  src/routes/+layout.js  +layout.svelte  +page.svelte
  src/lib/Citron.svelte  Counter.svelte  LiveView.svelte  RequestsView.svelte
          StatsView.svelte  derive.js  live.js  live.svelte.js  prefs.js
  test/derive.test.js  live.test.js
lib/citri/dashboard/build/     committed static build (served by Phase 1 Middleware)
test/dashboard_build_test.rb   Ruby contract test for build + static mount (Docker)
test/support/visual_harness.rb test-only mock-engine Server for browser captures
```

Plain JavaScript (no TypeScript). `frontend/package.json`: `"type": "module"`,
`"private": true`, scripts `test: "node --test test/"`, `build: "vite build"`,
`dev: "vite dev"`. Pin exact versions (no carets), commit `package-lock.json`:
`svelte@5.63.0`, `@sveltejs/kit@3.6.0`, `@sveltejs/adapter-static@4.0.2`,
`@sveltejs/vite-plugin-svelte@7.4.0`, `vite@8.4.5`, `bits-ui@2.24.3`,
`@internationalized/date@3.12.4` (required bits-ui peer), `tailwindcss@4.3.5`,
`@tailwindcss/vite@4.3.5`. No other runtime dependency. Node 26.13/npm 10.9.7 on host;
set `NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache` for every npm command
(`/root/.npm` is read-only).

`frontend/.gitignore` (or root additions): `node_modules/`, `.svelte-kit/`, `build/`
only for `frontend/`; `lib/citri/dashboard/build/` is **committed**. Root `.gitignore`
keeps `.worktrees/`; add `frontend/build/` and `frontend/.svelte-kit/`.

### 2. SvelteKit 3 build config (no `svelte.config.js`)

`frontend/vite.config.js` exports `defineConfig({ plugins: [tailwindcss(), sveltekit({...})] })`
with `sveltekit({ adapter: adapter({ pages: 'build', assets: 'build', fallback: undefined,
strict: true, precompress: false }), paths: { base: '/monitor', relative: false } })`.
`paths.relative: false` is required so emitted asset URLs are root-absolute
`/monitor/_app/...` (works for both `/monitor` and `/monitor/`). `src/routes/+layout.js`:
`export const ssr = true; (default) export const prerender = true;` — prerender renders
the connecting-state HTML in Node, so **no browser globals at module scope**; all
browser work stays in `onMount`/`$effect`/handlers.

W1 resolves the actual emitted layout once: expected `frontend/build/index.html` +
`frontend/build/_app/immutable/...` with refs `/monitor/_app/...`. If Kit 3 writes the
tree under `frontend/build/monitor/`, copy the contents of that directory into
`lib/citri/dashboard/build/`; the invariant (asserted in `test/dashboard_build_test.rb`)
is: `lib/citri/dashboard/build/index.html` exists, every `/monitor/...` asset reference
in it resolves to a file at `lib/citri/dashboard/build/<ref without /monitor>`, and no
other path scheme is emitted. Do not change Phase 1 middleware routing unless this
invariant cannot hold; if it cannot, stop and report to PM.

Build/copy recipe (run from `frontend/`):
```
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm install --no-audit --no-fund   # first time: writes lockfile
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
cp -R build/. ../lib/citri/dashboard/build/
```
Committed build must be reproducible from committed sources (`npm run build` + copy,
then `git status` shows no diff in `lib/citri/dashboard/build`). No `build/` inside the
gem source path other than `lib/citri/dashboard/build/`. `citri-dashboard.gemspec`
`s.files` already globs `lib/**/*`; no gemspec change.

### 3. Tailwind v4 + tokens

`src/app.css`: `@import "tailwindcss";` then tokens **verbatim** from UI-SPEC §1 (Blueprint Signal) inside
`html[data-theme="dark"] { ... color-scheme: dark; }` and
`html[data-theme="light"] { ... color-scheme: light; }` (background/fg/muted/card/
border/grid/info/success/danger/warning/juice plus fixed badge text tokens; include
`--badge-info-text: #04101F` dark / `#ffffff` light). Default theme is dark via
`<html data-theme="dark">` (PO directive: the pre-paint script maps anything not
stored as `light` to dark — no `prefers-color-scheme` fallback that could start
light). Map tokens for Tailwind utilities with
`@theme inline { --color-bg: var(--bg); --color-fg: var(--fg); --color-muted: var(--muted);
--color-card: var(--card); --color-border: var(--border); --color-info: var(--info);
--color-success: var(--success); --color-danger: var(--danger); --color-warning: var(--warning);
--color-juice: var(--juice); }` → `bg-bg text-fg text-muted bg-card border-border
text-info …`. Use utilities for layout/spacing/typography; keep `.badge` variants,
keyframes and the Lemon SVG in CSS (`@layer components` / scoped `<style>`) because
they key off fixed `--badge-*-text` and SVG classes from the reference. Light
`--juice` (#C78A00, 2.8:1 on card) is **never** normal-size text in light theme —
fill/peel accent only (replaces the old light-warning rule: Blueprint Signal light
`--warning` #8A5400 passes text contrast at 5.5:1). The body blueprint grid
(24px, `--grid`) and the citron calibration well (10px rule grid, `--bg` panel)
live in component CSS keyed off `--grid`/`--bg`/`--border`. No `dark:` variant
needed (theme is an explicit attribute).

### 4. Shell, tabs, theme, drops

- `app.html`: `lang="en"`, viewport meta, `<link rel="icon" href="data:,">` (no
  favicon request), pre-paint inline `<script>` in `<head>` setting
  `document.documentElement.dataset.theme` from
  `localStorage['citri-dashboard-theme'] === 'light' ? 'light' : 'dark'` (try/catch)
  — anything not stored `'light'` (including no stored value) renders dark; never
  consult `prefers-color-scheme` (PO directive: dark by default), then
  `%sveltekit.head%` / `%sveltekit.body%`.
- `+page.svelte`: header (h1 "Citri Monitor", subtitle "Live engine state, streamed over
  SSE", theme button, transport badge), bits-ui
  `Tabs.Root bind:value={tab}` with `Tabs.List aria-label="Dashboard views"` and
  `Tabs.Trigger value="live" | "requests" | "stats"` (visible labels Live / Requests /
  Stats), `Tabs.Content` for each view, one visually-hidden
  `<p class="sr-only" role="status" aria-live="polite">` announcing
  `<transport label>[, <phase>]` (the **only** live region; visual badges have no
  role=status/aria-live — this reconciles MANIFEST §5's "around the state badge only"
  with UI-SPEC §4's single region by covering both connection and phase in one
  announcer), footer with `Updated HH:MM:SS` (client receive time; `—`
  before first snapshot) + transport/cadence text. Initial tab `live`; no URL hash
  persistence.
- bits-ui usage (verified API): `Tabs.Root(value $bindable, onValueChange)` renders the
  tablist behaviour/keyboard nav; `Tabs.Trigger` requires `value`; `Tabs.Content`
  requires matching `value`. Stencil the tab bar/border/selected state from sketches
  002–004 using tokens and visible `:focus-visible` ring (2px `var(--info)`, offset 2px).
- Theme: button visible text "Theme", `aria-label="Toggle light/dark theme"`; click
  flips dark↔light, sets `dataset.theme` and persists; SSR default dark. Hit target
  ≥24×24.
- Drops toggle: bits-ui `Switch.Root` (`id="drops-switch"`, `checked={dropsEnabled}`,
  `onCheckedChange`, `aria-labelledby="drops-label"`) + visible `<span id="drops-label">
  Juice drops</span>`; persisted under `localStorage['citri-dashboard.drops.enabled']`
  as `'true'`/`'false'` (default true, any other value = true); state held in
  `+page.svelte` and passed to LiveView. Style 36×20 pill with ≥24×24 hit area and
  focus-visible ring. No Dialog/Tooltip/Label primitives in v1 (YAGNI; native `title`
  on truncated ids, full id in table cell text/`title`).

### 5. Views (mapped from sketches; remove sketch-only controls)

- **Live** (002-live): 8 KPI cards (Model, State badge, tok/s (live), Requests kept,
  Wall time mean·last, Decode tok/s mean·p95, Prompt tok/s mean·last, Drafts
  accepted/offered); pair grid `1fr 1fr` at ≥900px, single column below: _Work in
  progress_ card (h2, drops switch, Lemon SVG max-width 165px, tok/s + state badge,
  prefill row, decode row, context row, `phase-fade` on numeric rows) and _Cumulative
  tokens_ card (total 22px bold, 2×2 Prefilled/Cached/Decoded/Cache usage, drafts line,
  finish-counts line). Remove sketch state selector.
- **Requests** (003-requests): card heading "Recent requests" + count (`latest N of K
  kept` when `requests.length < requests_kept`, else `showing N of requests_kept K`);
  controls keep production-worthy filter + search: Finish `<select>` (All, stop, error,
  disconnect, rejected; labeled "Finish", `aria-label="Filter by finish reason"`) and
  Search id `<input type="search" aria-label="Search by request id">` (case-insensitive
  substring on `id`); remove "Show empty state" button. Table columns: id (short `code`
  first 12 chars after stripping `chatcmpl-`, `title` = full id), time, finish badge,
  prompt, cached, output, prefill tok/s, decode tok/s, wall s, error class. Right-align
  numeric columns; `sr-only` caption; error_class cell adds `sr-only` text
  "(request failed with …)" and row danger marker; empty messages: connecting
  "Waiting for the first snapshot…", no rows "No requests yet — rows appear as
  completions finish.", filtered-empty "No matching requests." No horizontal overflow
  trap (`overflow-x:auto`).
- **Stats** (004-stats): cards row (Total tokens prompt+output, Prefilled, Cached,
  Decoded, Cache usage, Requests (totals)); Drafts card (Accepted, Offered, Acceptance
  % or `—`); Finish counts card (stop, error, disconnect, rejected; missing key → 0);
  Distributions table (rows mean/median/p95/min/max/n × columns decode tok/s, prompt
  tok/s, wall s; all cells `—` when `n === 0`; `n` shown as integer; sr-only caption).
  Remove "Show zero-data empty state" button.

### 6. Field mapping, formatting, forbidden displays

Implement UI-SPEC §3/§4 exactly in `derive.js` (pure, unit-tested):

- `fmt(n, d)`: null/undefined/!finite → `—`, else `toFixed(d)`; `fmtInt`; `fmtCount`
  (K/M, one decimal); `agg(stats, key)` → `a.n > 0 ? fmt(a[key]) : '—'`; `timeLabel`
  (local time from epoch seconds or `—`); `finishVariant` (`error`/`rejected` danger,
  `disconnect` warning, `stop` success, else secondary).
- Prefill: numerator `live.prompt_processed`, denominator `live.prompt_total`, suffix
  ` tokens`, text `n / d tokens` (denominator 0/absent → `—`). Percent
  `round(100*processed/total)` or `—` when total ≤ 0. Decode: numerator
  `live.output_pieces`, suffix ` pieces`, text `n pieces / —`; decode % **always** `—`;
  never multiply/derive tokens; `live.tok_s === null` → `—` (live tok/s card + WIP).
  Context: `live.prompt_tokens / engine.max_context` (missing denominator → `—`).
- Totals: total = `prompt_tokens + output_tokens`; prefilled = `prompt_tokens −
  cached_tokens`; cached, decoded; cache usage = `cached/prompt` as `%` one decimal or
  `—` when prompt 0; drafts accepted/offered (+ acceptance % when offered > 0).
- **Forbidden everywhere in source and build**: `cache_session`, `cache_cause`,
  `cache_key`, `conversation_id`, `live.park` / "park #", cold-start / key-changed /
  prefix-diverged labels, decode token counts or % derived from `output_pieces`,
  fabricated zero values while connecting (show `—`, never `0` defaults except
  `finish_counts` missing keys → 0 and explicit `live.tok_s` `0.0` when server sends
  it). No `{@html}`, no dynamic class names from server strings — use whitelist maps.

### 7. Lemon SVG (`Citron.svelte`)

Copy geometry, classes, path data and drop/ripple coordinates verbatim from the
reference `monitor_page.rb` lines 160–193 / sketch 002 (viewBox `150 70 380 375`,
`clipPath#citron-clip`, `.pulp`, `.level#juice` with `.wv2.juice-dark` and `.wv1.juice`,
`.peel`, `.shine`, `.leaf`, `.vein`, 3 drops + 3 ripples at fixed coordinates, delays
0/0.8/1.6 s). CSS scoped to the component: waves 2.2 s / 3.4 s linear infinite (wv2
reverse); drop `dr` 1.5 s, ripple `rp` 1.5 s, `animation-play-state:
var(--drop-state, paused)`; `.level { transition: transform .6s ease }`; phase colors
idle muted / prefill juice / thinking warning / writing success / tool_call danger;
palette mapped per UI-SPEC §1 (Blueprint Signal): pulp=`--card`, peel/drop-stroke=
`--juice`, juice=`--juice`, juice-dark=`--warning`, leaf=`--success`, leaf/vein
stroke=`--bg` (calibration-well treatment), shine=white; gauge column styled as the
calibration well (`--bg` panel, 1px `--border`, 10px `--grid` rule background);
level transform `translate(0, 300 − 195·p)` with `p` = prefill pct/100, 100 during
decode, 0 idle (`—` pct → idle level 0). Props: `pct`, `ariaLabel`, `phaseColor`,
`dropsActive`; drops animated **only** when `live.busy && dropsEnabled`, otherwise
`--drop-state: paused` and group `visibility: hidden`. Never derive drop speed from
tok/s. Reduced-motion CSS disables wv1/wv2/drop/rip animations, `.level` transition and
`.phase-fade` transition.

Progressbar attributes: `role="progressbar" aria-valuemin="0" aria-valuemax="100"`,
`aria-valuenow` = rounded pct (prefill) / 0 (idle, connecting); **omitted during
decode** (indeterminate progressbar per WAI-ARIA — the visual level is full but
no decode percentage exists, so `aria-valuenow=100` would fabricate a value).
`aria-label`: connecting → `connecting`; idle → `idle 0%`; prefill →
`prefill <pct>%, <tok_s> tok/s` (if pct unknown: `prefill —, <tok_s> tok/s`); decode →
`<phase>, <pieces> pieces, percentage unavailable` plus `aria-valuetext` with the
same wording. PM decision 2026-12-22 correcting UI-SPEC §4 wording.

### 8. Tween and phase crossfade (`Counter.svelte`)

rAF ease-out cubic, default 1600 ms, shortened to `min(1600, 0.8 × observed update
interval)` (store measures last accepted-snapshot interval, clamped 100–2000 ms;
default 2000 before a second snapshot). Retarget from the currently displayed number;
denominator/suffix stay static; null value/target → snap and display `—` (no fake
zeros). On `live.state` change: cancel pending rAF, add `.fading` (opacity → 0, 200 ms
CSS transition), then snap new values in after 200 ms and remove class; a new phase
change cancels the pending timer. Under `prefers-reduced-motion: reduce` (checked in
JS via `matchMedia` at update time and in CSS) skip tween and crossfade — set instantly.
`ponytail:` crossfade preempted by immediate next snapshot may cut one fade short;
harmless, upgrade only if visible. `%` cells and context row are not tweened.

### 9. Transport store (`live.js` pure + `live.svelte.js` rune wrapper)

`live.js` exports `createLiveCore({ streamUrl='/metrics/stream', pollUrl='/metrics?limit=100',
pollMs=2000, fetchTimeoutMs=5000, sseFactory, fetchImpl, now, setTimer, clearTimer,
windowImpl, documentImpl, onSnapshot, onStatus, onUpdated, onInterval })` returning
`{ start, stop }`. `live.svelte.js` wraps it in `$state` `{ snapshot: null, status:
'connecting', updatedAt: null, intervalMs: 2000 }` and `start()/stop()`. `+page.svelte`
starts it in `onMount(() => live.start())` only (never module scope; SSR renders
connecting state).

State machine (pinned resolution of UI-SPEC §5/§6 and SSE keepalive reality):

| status | badge | when | transport | data |
|---|---|---|---|---|
| `connecting` | secondary "Connecting…" | no accepted snapshot yet, no failure yet | SSE open/opening or initial poll in flight | `—` placeholders, empty table message |
| `live` | success "Live (SSE)" | SSE **open** and snapshot accepted via SSE (a snapshot arriving while `polling` promotes to live) | SSE only (`snapshot` event) | latest snapshot |
| `polling` | warning "Polling (2 s)" | EventSource missing, constructor threw, or `onerror`/closed; polling loop active and last fetch OK (or none yet after an error) | `fetch(pollUrl)` every 2 s non-overlapping (setTimeout after completion) | last good snapshot kept |
| `stale` | warning "Stale — retrying" | polling loop active and last fetch failed (network/non-2xx/bad JSON/timeout); also first poll fails before any snapshot | polling retries every 2 s | last good snapshot dimmed (opacity .7); placeholders if none |
| `offline` | danger "Offline" | `window` `offline` event or `navigator.onLine === false` | SSE closed, polling paused | last snapshot dimmed/kept; updated time frozen |

Rules:

- `EventSource(streamUrl)`; listen only `addEventListener('snapshot', …)`; ignore
  `message`/`metrics`. `onopen` sets `esOpen=true`; if a snapshot exists and online →
  `live` and stop polling; if none → stay `connecting`. `onerror` sets `esOpen=false`;
  do **not** close the EventSource (browser auto-reconnects; `retry: 2000`); if online,
  enter/continue polling (status `polling` — or `stale` if polling was already failing).
  Keep `polling` even if SSE is open-but-errored until a snapshot arrives or `onopen`
  with an existing snapshot.
- Polling loop: `fetch(pollUrl, { cache: 'no-store', signal })` with AbortController +
  `fetchTimeoutMs` abort; on OK JSON that passes `isSnapshot` → accept, status
  `polling`; on failure/invalid JSON → status `stale`, keep previous snapshot; schedule
  next poll only if still polling/stale and online and visible. No overlapping fetches;
  cancel timer/fetch when leaving polling or on stop.
- Accepting a snapshot: validate shape (`engine`, `live` object|null, `requests` array,
  `totals`, `stats`, `finish_counts` objects); malformed/other → ignore, do not change
  state; record `updatedAt = now()` (client receive time) and interval vs previous
  accepted receive time; replace snapshot wholesale. Every SSE event is a complete
  snapshot.
- `offline`: close EventSource, clear poll timer, abort in-flight fetch, status
  `offline`. `online`: remove offline; if snapshot exists or SSE unavailable, restart
  polling immediately; always reopen SSE and wait for snapshot/`onopen` (status
  `polling` with data, `connecting` without). `navigator.onLine === false` at start →
  `offline` until `online`.
- `visibilitychange`: hidden → clear poll timer (SSE stays open; no fetch while
  hidden); visible → if `polling`/`stale` and online, poll immediately and resume;
  if EventSource is closed (`readyState === 2`) and online, recreate it. Stop aborts
  fetch, clears timers, closes SSE, removes window/document listeners.
- `ponytail:` no client-side "silence > 6 s while live" stale timer. SSE keepalives are
  comments (`: keepalive`) invisible to EventSource and an idle engine legitimately
  emits no snapshot for >6 s, so such a timer false-positives when healthy. `stale`
  is defined observably (polling request failed). Upgrade path if a true liveness
  signal is required: server-emitted heartbeat event — requires a Phase 1 contract
  change and PO approval; not done here.

### 10. Tests (TDD RED → GREEN)

Node (`frontend/test/`, plain `assert`, no frameworks):
- `derive.test.js`: fmt/fmtInt/fmtCount/agg/timeLabel; prefill pct incl. total 0;
  decode pct always `—`; progressbar labels for connecting/idle/prefill/decode;
  totals (prefilled, cache usage 0-denominator); drafts acceptance; finish counts
  missing keys → 0; stats rows all `—` at n=0; table filtering/search + row mapping;
  tween duration cap; **negative assertions**: no field mapping reads
  `cache_session`/`cache_cause`/`cache_key`/`conversation_id`/`park`; `output_pieces`
  never rendered with "tok" or "%".
- `live.test.js` (fake EventSource, fetch, timers, window/document, clock):
  initial connecting; SSE snapshot → live + updatedAt; malformed JSON ignored; SSE
  `onerror` → polling and 2 s non-overlapping polls; successful poll; poll failure →
  stale + keeps last snapshot; recovery; SSE snapshot during polling → live + polling
  stops; invalid shape ignored; offline pauses/closes; online resumes; visibility
  hidden stops polling and visible resumes; stop clears timers/aborts/closes/removes
  listeners; no EventSource → polling path; intervals/observed interval reported.
Ruby (`test/dashboard_build_test.rb`, run in Docker `ruby:3.3`, TDD RED before the
committed build exists): build tree + index refs invariant (§2), no external resource
loads (only allowed URL hit `http://www.w3.org/2000/svg` namespace; no fonts/CDNs/
`@import url(https…)`), no forbidden field names in build output, `Citri Dashboard`
header text present, then against real Phase-1 `Citri::Dashboard::Middleware`
(`HTTP_HOST=127.0.0.1`, `Rack::MockRequest`) `GET /monitor` → 200 index,
`GET /monitor/_app/immutable/...` (first emitted asset) → 200 + `immutable`,
`cache-control` + `nosniff`, traversal like `/monitor/../Gemfile` → 404. Confirm
middleware constructor/keyword options by reading `lib/citri/dashboard/middleware.rb`
after Phase 1 merge; adjust only the test, not Phase-1 production code.

No JS DOM test framework. No unit test for the rAF tween or Svelte markup (covered by
visual verification); pure helpers it calls are tested.

### 11. Visual verification harness and captures

`test/support/visual_harness.rb` (test-only, never packaged — gemspec includes only
`lib/**`, `LICENSE`, `README.md`): a rackup/WEBrick app listening `0.0.0.0:18080` for
Docker run `docker run --rm -p 100.144.94.151:18080:18080 -v "$PWD":/repo -w /repo
ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && ruby -Ilib
test/support/visual_harness.rb"` (fall back to `-p 127.0.0.1:18080:18080` if the
tailscale bind is unavailable). The browse browser reached the sketch server at
`http://100.144.94.151:8123/...` (MANIFEST §2), not container loopback; since the
production Middleware rejects non-loopback `Host`, **the harness rewrites `HTTP_HOST`
to `127.0.0.1:18080` on requests it delegates to Middleware**. This is a test-harness
convenience only: production Host validation in `lib/` is untouched, and the harness
is not packaged. Uses the real `Middleware` with default
`build_root` and a `HarnessEngine` (duck-typed `model_id`, `context_size`,
`properties`, `observe(&block)` storing observers, `emit(event, fields)`); real
recorder/SSE/static routes are exercised end-to-end with synthesized events shaped
exactly like core `observe` events.

Harness routes (any Host; loopback-only dev tool):
- `GET /__harness/reset` → fresh engine + fresh Middleware instance (empty history).
- `GET /__harness/state?name=idle|populate|prefill|thinking|writing|tool_call|error`:
  `populate` emits a set of completed requests (`:start` → prefill `:progress` →
  decode `:progress {field: :content|:reasoning_content|:tool_calls}` → `:finish` with
  `usage`/`timings`, including `stop`, `error` with `error: 'RuntimeError'` usage nil,
  `disconnect`, `rejected`, cached/non-cached, drafts) into a fresh middlewares';
  `prefill` emits `:start` + two prefill `:progress` (~0.3 s apart) and holds;
  `thinking`/`writing`/`tool_call` emit `:start`, prefill completion
  (`processed == total`), then N decode `:progress` with the matching `field` and hold;
  `error` populates including an error request; `idle` emits nothing further.
- `GET /__harness/mode?stream=live|delayed|closed&metrics=ok|fail`: `live` delegates
  `/metrics/stream` to middleware; `delayed` intercepts `/metrics/stream` with an SSE
  body (`retry: 2000\n\n`, no frames, held open) for the connecting-state capture;
  `closed` returns 503 for `/metrics/stream` (EventSource error → polling); `fail`
  makes harness `/metrics` return 503 (→ stale during polling). Other paths delegate
  to middleware.

Capture procedure (PO visual-validation gate; browser via browse MCP):
1. Sketches: already served by the running host job on `0.0.0.0:8123` (MANIFEST §2):
   open `http://100.144.94.151:8123/002-live/`, `/003-requests/`, `/004-stats/`; capture
   dark/light and their state buttons (available for PO before execution). If the job
   died, restart `python3 -m http.server 8123 --bind 0.0.0.0 --directory .planning/sketches`
   (use another port if 8123 is still held).
2. Gem: run Docker harness above; `curl -s 'http://127.0.0.1:18080/metrics?limit=100'`
   and `curl -sN --max-time 2 http://127.0.0.1:18080/metrics/stream` (expect
   `event: snapshot`).
3. Drive `browse__execute`: `page.goto('http://100.144.94.151:18080/monitor')` (use
   `http://127.0.0.1:18080/monitor` if the browser is local), use
   `snapshot()` + `ref()` for the Theme button, drops switch, tabs (`role=tab` name
   Live/Requests/Stats), finish filter, search; save screenshots with
   `files.write('captures/NN-<name>.png', await page.screenshot())` if the relay file
   root is writable; otherwise record each capture as returned image evidence in
   `02-CAPTURE-LOG.md` and note the limitation. Always verify page state after actions
   with a fresh `snapshot()`/`evaluate` read, not just that a click returned.
4. Required captures (UI-SPEC §8 + D-06 + 3 tabs):
   01 dark live idle · 02 dark live prefill (busy) · 03 dark live decode writing
   (generating) · 04 dark live decode thinking · 05 dark live decode tool_call ·
   06 light live idle · 07 light live prefill · 08 light live decode writing ·
   09 dark Requests with error row + filter/search · 10 dark Stats populated ·
   11 dark Stats zero-data (fresh reset = zero stats) · 12 polling badge
   (mode closed, reload/polling) · 13 stale badge + dimmed snapshot (mode closed+fail)
   · 14 offline badge (dispatch `window` offline / emulate offline) · 15 connecting
   (mode delayed + reload; capture before 5 s) · 16 reduced-motion spot check
   (`page.emulateMedia({ reducedMotion: 'reduce' })` or `browse.emulate`; verify waves/
   drops paused, no tween/crossfade) · 17 theme persistence after reload (light stays
   light after reload). Each theme check verifies contrast/legibility and that `—`
   placeholders are visible. Light and dark each for Live idle + prefill + writing
   (06–08; extend to other views as time allows).
5. Tabs switching: click each trigger and assert visible panel is the matching one;
   Requests filter/search narrows rows; error row shows danger badge + `RuntimeError`
   and row sr-only text; while prefill/decode, drops toggle off pauses/hides drops and
   persists after reload; decode row always shows pieces + `—` % and live tok/s `—`;
   no forbidden cache/park/cold-cause text anywhere.

### 12. Verification commands (Docker for Ruby)

```
# JS tests + build
cd frontend
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build && cp -R build/. ../lib/citri/dashboard/build/
# Ruby tests (build test + existing recorder/middleware/sse suites)
docker run --rm -v "$PWD/..":/repo -w /repo ruby:3.3 sh -c \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
# Build assertions
test -f lib/citri/dashboard/build/index.html
grep -q 'Citri Monitor' lib/citri/dashboard/build/index.html
! grep -RInE 'cache_session|cache_cause|cache_key|conversation_id|park #' lib/citri/dashboard/build
grep -RInE 'https?://' lib/citri/dashboard/build | grep -v 'www.w3.org/2000/svg' && exit 1 || true
# Reproducibility: rebuild and confirm no diff under lib/citri/dashboard/build
# Gem packaging includes the build
docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 sh -c \
  "gem build citri-dashboard.gemspec --output /tmp/citri-dashboard.gem >/dev/null && gem spec /tmp/citri-dashboard.gem files"
# expect lib/citri/dashboard/build/index.html and _app/immutable assets listed
```

Acceptance: JS tests green (RED→GREEN evidence recorded for derive/live/build test),
Ruby suite green in Docker including `dashboard_build_test.rb`, no external resource
loads, no forbidden field displays, built tree reproducible, gem files include the
static build, all required captures reviewed by PO, a11y checklist (progressbar attrs,
single live region, focus-visible, labels, hit targets, reduced motion) satisfied, and
no unrequested libraries/abstractions (no router, no chart lib, no SPA fallback, no
precompress/ETag/CSP/auth).

## File map and waves (serial, one worktree per wave, PM merges)

| Wave | Worktree | Executor + model | Files |
|---|---|---|---|
| W1 | `phase2-wave1` | `pm-executor` · `omniroute/combo-coding-local` | `frontend/package.json`, `frontend/package-lock.json` (npm install), `frontend/vite.config.js`, `frontend/.gitignore`, `frontend/src/app.html`, `frontend/src/app.css`, `frontend/src/routes/+layout.js`, `frontend/src/routes/+layout.svelte`, `frontend/src/routes/+page.svelte` (minimal shell: header + bits-ui Tabs + connecting placeholders + theme toggle + footer), `frontend/src/lib/derive.js`, `frontend/src/lib/live.js`, `frontend/src/lib/live.svelte.js`, `frontend/src/lib/prefs.js`, `frontend/test/derive.test.js`, `frontend/test/live.test.js`, `test/dashboard_build_test.rb`, `test/support/visual_harness.rb`, `lib/citri/dashboard/build/**` (initial build from minimal shell), root `.gitignore` additions |
| W2 | `phase2-wave2` | `pm-executor` · `omniroute/combo-ui` | `frontend/src/lib/Citron.svelte`, `frontend/src/lib/Counter.svelte`, `frontend/src/lib/LiveView.svelte`, `frontend/src/lib/RequestsView.svelte`, `frontend/src/lib/StatsView.svelte`, `frontend/src/routes/+page.svelte` (final tabs/views/status announcer/drops persistence), `frontend/src/app.css` (badge/component CSS additions), `lib/citri/dashboard/build/**` (final rebuild); may fix bugs in `derive.js`/`live.js`/`live.svelte.js`/`prefs.js` in the same worktree if tests/docs require, keeping W1 tests green |
| W3 | `phase2-wave3` | `pm-executor` · `omniroute/combo-coding-fast` | `README.md` (dashboard frontend build/verification section + server-side serving note; no scope creep) |
| verify/review | — | `pm-reviewer` · `omniroute/combo-review` | `.planning/phases/02-sveltekit-dashboard/02-SECURITY.md`, then `02-REVIEW.md` (code + UI review), then `02-VERIFICATION.md` + `02-CAPTURE-LOG.md` + `captures/*.png` (artifact order security → review → verification) |

Sequencing: W1 starts only after Phase 1 Wave 2 merge (middleware available). W2
starts after W1 merge + PO sketch gate. W3 after W2. PM merges each wave serially in
the main checkout, removes each worktree after merge (`git worktree remove`), and
sweeps orphan worktrees at the end. No `git push`/PR/tag/release by PM.

Skills for executors: W1 loads `svelte-code-writer`/svelte best-practices (per role
table); W2 loads `impeccable`, `ui-ux-pro-max`, `svelte-code-writer`,
`svelte-core-bestpractices`, `svelte5-best-practices`; reviewer loads `impeccable`,
`ui-ux-pro-max`, `ponytail-review`, `ponytail-audit`. Context7 facts already
verified for this plan: bits-ui 2.24.3 (Tabs.Root/List/Trigger/Content, Switch.Root
`checked` bindable + `onCheckedChange`, peers `svelte ^5.33`, `@internationalized/date
^3.8.1`), Tailwind v4.3.5 `@tailwindcss/vite` + `@import "tailwindcss"` + `@theme
inline`, Kit 3.6.0 `sveltekit({...})` plugin config with `paths.relative:false`,
adapter-static 4.0.2; kit 3 requires Node ≥22.17 (host 26.13).

## Risks / open items for PO

1. **Stale-on-silence resolution (§9):** SSE keepalives are comments invisible to
   EventSource and idle periods emit no snapshots, so a 6 s client silence timer would
   false-positive. Plan defines stale = polling fetch failure, polling = SSE
   unavailable/errored, offline = browser offline; silent-hung SSE is only caught by
   EventSource error (documented ceiling). If PO wants stronger liveness, a server
   heartbeat event is a Phase 1 contract change.
2. **Decode progressbar (§7) — decided by PM:** omit `aria-valuenow` during decode
   (indeterminate progressbar) and describe with `aria-label`/`aria-valuetext`
   "percentage unavailable"; no fabricated `100%` in either attribute.
3. Sketch `MANIFEST.md` landed and is reconciled (002–004 authoritative; 001 legacy).
4. **Remote browser vs loopback Host guard:** the browse browser reached sketches via
   `http://100.144.94.151:8123/...`, while the production Middleware accepts only
   loopback `Host`. Visual verification of the real gem therefore goes through the
   test-only harness Host rewrite (§11) on the tailscale interface; production loopback
   behaviour is independently covered by `dashboard_build_test.rb`. Browser capture
   file persistence depends on the browse relay having a writable file root; fallback
   is inline returned images recorded in the capture log.
5. Phase 1 W2 middleware shape (`initialize` signature, options) must be confirmed
   from merged `lib/citri/dashboard/middleware.rb` before finalizing
   `test/dashboard_build_test.rb` and the harness.
