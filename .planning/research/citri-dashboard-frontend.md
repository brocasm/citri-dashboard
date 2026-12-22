# Research — citri-dashboard frontend & Rack hosting

Date: 2026-12-22 (Europe/Zurich) · Author: `pm-researcher` (research only, no code).
Target: `/root/workspace/citri-project/citri-dashboard` (own repo, gem `citri-dashboard`).

Scope of this document: (1) SvelteKit static build, (2) Rack serving of the
build + `/metrics` + `/metrics/stream` SSE and frontend SSE/polling client,
(3) translation of the reference monitor page (`monitor_page.rb`) and sketch
001 to Svelte 5 runes, (4) local environment facts, (5) UI-SPEC candidate,
(6) risks and ponytail simplifications.

Sources (Context7 queried 2026-12-22; third-party docs treated as data):
- SvelteKit docs `/sveltejs/kit` — adapter-static, SPA/fallback, paths,
  prerender, migrating to SvelteKit 3, `$app/paths`, `$app/env`, FAQ
  client-only code.
- Svelte docs `/sveltejs/svelte` — runes, `$effect` lifecycle/dependencies,
  `untrack`, lifecycle hooks, event syntax.
- Rack docs `/rack/rack` — Rack 3 upgrade guide, policy SPEC (streaming body
  / partial hijack / `Rack::Files` source).
- Package versions live from `https://registry.npmjs.org/<pkg>/latest`.
- Local references (read-only): `.planning/archive/pr2-metrics-monitor/lib/citri/monitor_page.rb`,
  `.planning/sketches/001-token-counter/index.html`,
  `.planning/phases/05-verify-review/05-BROWSER-REVIEW.md`,
  `.planning/archive/pr2-metrics-monitor/CONTRACT.md`,
  `.planning/quick/261221-token-counter-animation/`, dashboard `.planning/CONTEXT.md` (D-01..D-06).

---

## 1. SvelteKit static build setup

### 1.1 Versions observed (npm registry, 2026-12-22)

| Package | Latest | Engines / peers |
|---|---|---|
| `svelte` | **5.63.0** | node `>=18` |
| `@sveltejs/kit` | **3.6.0** | node `>=22.17`; peers `vite ^8.0.12`, `svelte ^5.57.1`, `@sveltejs/vite-plugin-svelte ^7.0.0`, `typescript ^6 \|\| ^7` |
| `@sveltejs/adapter-static` | **4.0.2** | — |
| `vite` | **8.4.5** | node `^20.19 \|\| >=22.12` |
| `@sveltejs/vite-plugin-svelte` | **7.4.0** | node `^20.19 \|\| ^22.12 \|\| >=24` |

Host Node is **v26.13.0** → satisfies all of the above. Pin exact versions in
`package.json` and commit the lockfile. SvelteKit 3 is a new major; most
tutorials/snippets online still describe SvelteKit 2 (`svelte.config.js`).
Plain JS (no TypeScript) is enough for this one-page dashboard; `typescript`
is only a peer for TS projects, not required.

### 1.2 SvelteKit 3 configuration changes (pitfalls)

- **`svelte.config.js` is no longer supported.** Configuration (`adapter`,
  `paths`, `compilerOptions`, …) is passed to the `sveltekit(...)` Vite
  plugin in `vite.config.js`; options formerly under `kit.*` are top-level
  plugin options. Migration doc: "svelte.config.js is no longer supported";
  `config_file_unsupported` build error. Example from the current docs:
  ```js
  // vite.config.js
  import { defineConfig } from 'vite';
  import { sveltekit } from '@sveltejs/kit/vite';
  import adapter from '@sveltejs/adapter-static';

  export default defineConfig({
    plugins: [
      sveltekit({
        adapter: adapter({ fallback: undefined, strict: true }),
        paths: { base: '/monitor' },
      }),
    ],
  });
  ```
- **`$app/paths`: `base`, `assets`, `resolveRoute` removed** in SvelteKit 3 →
  use `asset()` and `resolve()`; leading `/` removed from `asset()` /
  pathnames (`asset('foo.png')`, `resolve('blog/hello')`; only route IDs start
  with `/`). Don't hardcode `_app` paths.
- **`$app/environment` deprecated → `$app/env`** (same exports, works in
  service workers; removal in SvelteKit 4). Use `browser` from `$app/env` for
  client-only guards.
- **`paths.relative` defaults to `true`** in SvelteKit ≥2: emitted asset URLs
  are relative (`.`, `..`, `./_app/...`) unless base/assets force absolute.
  Works when served under a prefix, but relative URLs depend on the trailing
  slash of the page URL. `trailingSlash` default is `'never'`; `'always'`
  emits `about/index.html` instead of `about.html` (affects prerender file
  layout).

### 1.3 adapter-static: options and behavior

Docs (current main) default options:

```js
adapter({
  pages: 'build',
  assets: 'build',
  fallback: undefined,
  precompress: false,
  strict: true
})
```

- **All routes must be prerenderable** unless `fallback` (SPA) or hash
  routing is set; otherwise `adapter-static` fails the build and prints the
  dynamic routes. Fix: `export const prerender = true` in
  `src/routes/+layout.js` (or `.ts`), or `fallback`, or `strict: false` (only
  when the dynamic routes are truly not needed — they become unavailable).
- **`fallback`** (e.g. `'200.html'`) creates an SPA entry used for URLs that
  were not prerendered. Docs warn against naming it `index.html` (conflicts
  with a prerendered homepage) and call SPA mode a perf/SEO compromise.
- **Two valid shapes for the dashboard**:
  - **Prerendered page, no fallback (recommended for v1):** one route `/`,
    `prerender = true`; output `build/index.html` + `build/_app/...` (+ any
    `static/` files). No host fallback logic needed. If client-side routes are
    added later, switch to `fallback: '200.html'` and serve it for unmatched
    extension-less GETs.
  - **SPA fallback:** only if we want client-side routing / no prerender.
    Not needed now; YAGNI. (`ssr = false` also turns the app into an SPA and
    is *not* the goal for a static page.)
- **Output asset hashing** (from kit build internals): client files go to
  `_app/immutable/[name].[hash].js`, `_app/immutable/chunks/[hash].js`,
  `_app/immutable/assets/[name].[hash][ext]`; only the route manifest
  `_app/manifest.js` keeps a fixed name (not user-configurable). Hashed
  files are safe to cache immutably; HTML must not be cached immutably.
- **Prerender runs components in Node at build time.** Browser-only globals
  (`window`, `document`, `EventSource`, `matchMedia`) must not run at module
  top-level. Use `onMount` (does not run during SSR) or `$effect` (browser
  only), and/or `import { browser } from '$app/env'`. Do not use `ssr = false`
  just to dodge this — for a single page, keep SSR/prerender on.
- **Build once, commit the output.** Ruby hosts have no Node and the gem must
  not bundle a frontend toolchain. Build `build/` locally (or in Docker
  `node:24-alpine`) and commit it (e.g. `lib/citri/dashboard/build/` or
  `dashboard/build/`), include it in `spec.files`, and do not ignore it in
  `.gitignore`. Ceiling: stale assets if Svelte source changes without a
  rebuild; add a Rake/README note (or a tiny check) so rebuild is part of the
  release habit. Upgrade path: CI build + drift check.

### 1.4 Mount path `/monitor` and base path

PO/PROJECT.md fixes the mount at `/monitor` (dashboard served by the Ruby gem);
`/metrics` and `/metrics/stream` stay at the site root. Two workable builds:

- **A (recommended): `paths.base = '/monitor'`** in the `sveltekit()` plugin
  options; serve `build/` under `/monitor/` (strip the `/monitor` prefix in
  the Rack middleware). Emitted asset references include `/monitor/...`, so
  `/monitor` and `/monitor/` both work without depending on trailing slash.
  Middleware can still 301 `/monitor` → `/monitor/` for clean relative
  semantics. Client `fetch('/metrics')` / `EventSource('/metrics/stream')`
  stay absolute root paths (not affected by base).
- **B: empty base, `paths.relative` default true**, serve `build/index.html`
  at `/monitor/` and assets at `/monitor/_app/...`; **requires** the trailing
  slash (a 301 from `/monitor` → `/monitor/`). More portable if the mount
  moves, but relative asset resolution is trailing-slash-sensitive.

Recommendation: A, and verify the actual `build/index.html` asset URLs during
the plan/execute phase before locking middleware routing. Keep this as an
explicit plan-time check. SvelteKit template output may include a favicon in
`static/`; serve `static/` output from the same build root.

### 1.5 Pitfalls summary

1. SvelteKit 3 config lives in `vite.config.js`; do not create `svelte.config.js`.
2. `$app/paths` API changed (use `asset()`/`resolve()`), `$app/environment` → `$app/env`.
3. adapter-static errors on non-prerenderable routes; single prerendered page, no fallback.
4. No `window`/`EventSource`/`matchMedia` at module scope during prerender.
5. Relative paths (`paths.relative: true`) + mount prefix + trailing slash must agree.
6. Don't hardcode `_app` asset paths in components; let SvelteKit emit them.
7. `build/` must be committed/packaged for the gem (no Node on Ruby hosts).

---

## 2. Rack middleware: static hosting, `/metrics`, `/metrics/stream`, client

### 2.1 Placement and routing

The gem is a Rack middleware attached via `engine.observe` (citri-core >= 0.1.4,
see `CONTEXT.md` D-05 and upstream note). In `config.ru`:

```ruby
use Citri::Dashboard::Middleware, engine   # intercepts /metrics, /metrics/stream, /monitor*
run Citri::Server.app(engine, host: '127.0.0.1')
```

Citri::Server.app routes `/v1 /props /slots /health /tools` to the engine and
falls back to `Rack::Files` for the chat UI; the dashboard middleware must run
**in front** and intercept only:
- `GET /metrics` (JSON, existing query params `?all_requests=true`, `?limit=`)
- `GET /metrics/stream` (SSE)
- `GET /monitor` and `/monitor/*` (static build + index)
Everything else passes through untouched. `/metrics` JSON stays the source of
truth; SSE should emit the **same snapshot shape** via one snapshot builder so
polling and streaming never drift. No new per-engine instrumentation.

### 2.2 Static file serving

- **Use `Rack::Files`** (from the `rack` dependency already required by the
  middleware; no new lib). Rack source shows it: checks HTTP verb against
  `ALLOWED_VERBS` (GET/HEAD; else 405 with `allow`), unescapes `PATH_INFO`,
  validates with `Utils.valid_path?`, cleans with `Utils.clean_path_info`,
  joins under `@root`, checks `File.file?`/readable, serves with
  `Rack::Mime` content type. That covers **HEAD**, path-traversal rejection,
  and 405 for free — do not hand-roll path joining.
- Prefix handling for `/monitor`:
  - `path == '/monitor'` or `'/monitor/'` → serve `index.html` from the build
    root (remap `PATH_INFO` to `/index.html`; optionally 301 `/monitor` →
    `/monitor/`).
  - `path.start_with?('/monitor/')` → strip the `/monitor` prefix and pass the
    remainder as `PATH_INFO` to `Rack::Files.new(build_root)`.
  - Unknown `/monitor/*` → 404 (no SPA fallback needed for one prerendered
    page; if fallback is added later, serve `200.html` only for GETs with no
    file extension).
  - Any other path → call the inner app unchanged (do not consume the body).
- **Rack 3 headers**: lowercase keys and a mutable Hash (`{'content-type' =>
  ...}`); Rack::Headers can auto-lowercase if needed. Header values may be
  Arrays for multi-value.
- **Cache headers** (single user/localhost, but correct):
  - `_app/immutable/` (content-hashed) → `cache-control: public, max-age=31536000, immutable`.
  - HTML / `index.html` → `cache-control: no-cache` (revalidate on each load
    so a gem upgrade isn't hidden by a stale shell).
  - Other files (favicon, static) → `no-cache` or a short max-age.
  - `Rack::Files` supplies `last-modified`/`content-length`; rely on it for
    revalidation rather than writing ETag logic.
- **MIME**: rely on `Rack::Mime`, but verify `.mjs` and `.webmanifest` types
  (core `Citri::Server` already overrides these two). Ensure HTML gets
  `text/html; charset=utf-8`.
- **Methods**: static GET + HEAD via `Rack::Files`; `/metrics` GET (HEAD
  optional, trivial); `/metrics/stream` GET only (`405` otherwise). No
  directory listing; bind loopback by default (auth is out of scope per PO).
  For defense-in-depth, reject dot-prefixed path segments in `/monitor/*` and
  never serve outside `build_root`.
- **No gzip/precompress for v1** (localhost bandwidth irrelevant); skip ETag
  custom logic and skip CSP (SvelteKit prerender inline hydration script makes
  strict CSP non-trivial; note as future hardening if exposed beyond loopback).

### 2.3 `/metrics` JSON

Same JSON contract as archived `/metrics` (`engine`, `live`, `requests`,
`requests_kept`, `totals`, `time`, `stats`, `finish_counts`; `engine.model`,
`engine.max_context` mandatory — `05-BROWSER-REVIEW.md` found the core once
omitted the `engine` envelope and the monitor displayed "—"). Respond with
`content-type: application/json; charset=utf-8` and `cache-control: no-store`.
Keep existing query params (`all_requests=true`, `limit=`). `no-store` matters
so the polling fallback never reads a cached snapshot.

### 2.4 `/metrics/stream` SSE over Rack

- **Response**: `[200, headers, body]`, headers lowercase:
  `content-type: text/event-stream`, `cache-control: no-cache`,
  `x-accel-buffering: no` (reverse proxies), optionally `connection: keep-alive`;
  **no `content-length`** (chunked; WEBrick/Puma handle streaming).
- **Rack 3 body**: an Enumerable body responding to `each` (e.g. `Enumerator`)
  that yields SSE frames is the most portable across `rackup`/WEBrick and Puma.
  Rack 3 also defines Streaming bodies (`#call`), but a body responding to both
  `#each` and `#call` is treated as Enumerable; WEBrick support for `#call`
  varies, so use `Enumerator` and verify against the actual server. Always
  implement `ensure` cleanup: the server closes the body when the client
  disconnects; writing raises (`Errno::EPIPE`/IOError) → unsubscribe, stop the
  loop, don't leak threads. **Ceiling**: one thread held per connected browser
  for the duration of the stream; fine for localhost single-user. Upgrade
  path: broadcast from an event callback or Puma threaded server; polling
  fallback always remains.
- **Frame format** (one JSON object per event, single-line JSON):
  ```
  retry: 2000\n\n
  event: metrics\ndata: {"engine":...}\n\n
  : keepalive\n\n          (comment, e.g. every 10–15 s; transparent to EventSource)
  ```
  Send an immediate snapshot on connect, then throttle (e.g. on change with a
  max rate of ~2–4 Hz while busy) or a simple timer loop (e.g. 500 ms busy /
  2 s idle) reading the same snapshot builder as `/metrics`. **Full snapshots,
  not deltas** — one parse path, idempotent reconnect, no drift. No
  `id:`/`Last-Event-ID` needed (not resumable state). `/metrics` polling can
  remain the fallback path using the same snapshot shape and cadence 2 s.
- **Data scope**: `requests` history can be large (bounded history 500); send
  the bounded snapshot (existing snapshot cap 12) in the stream by default, or
  honor `?all_requests=true`/`limit=` consistently with `/metrics`. Decide in
  plan (open question) — avoid multi-hundred-KB frames every 500 ms.

### 2.5 Frontend consumption (Svelte 5, browser only)

- **Connection controller module** (e.g. `src/lib/live.svelte.js`) using runes:
  - `$state` snapshot (`null` = no data yet), `status` (`connecting | live |
    polling | stale | offline`), `lastUpdatedAt`, `transport` (`sse | poll`).
  - Created inside `onMount`/`$effect` (never module top-level) so prerender
    in Node does not touch `EventSource`/`fetch`/`window`.
  - `new EventSource('/metrics/stream')`; named event listener
    `addEventListener('metrics', …)`; `onopen` → `live`; `onerror` → the
    browser auto-reconnects using `retry:` (default ~3 s; we send 2000 ms).
    EventSource automatically reconnects and sends `Last-Event-ID`; we don't
    use IDs, so reconnect is simply a fresh full snapshot.
  - **Staleness / fallback**: if no metrics event (or keepalive) for > ~6 s
    while nominally live, mark `stale` and start polling `/metrics` every
    2000 ms (the reference cadence); on `onopen`/next SSE event return to
    `live` and stop polling. If `EventSource` is unavailable, or repeated
    errors, stay in `polling`. Retrying SSE every ~30 s (or on `online`) is
    enough; don't fight the browser's own reconnect. Immediate first fetch in
    every mode; abort in-flight fetches with `AbortController` on teardown or
    mode switch; never overlap fetches (setTimeout after completion rather
    than setInterval).
  - `visibilitychange`: when hidden, stop polling (no background fetches);
    close or tolerate the idle SSE stream; on visible, immediate refresh /
    reconnect and resume. `online`/`offline` update connection status and
    trigger a retry.
  - **Malformed JSON**: ignore the event, keep the last good snapshot.
  - **Teardown** (`$effect` cleanup / `onDestroy`): `es.close()`, clear timers,
    abort fetch.
- **Rendering**: counters, badges and progress derive from the snapshot with
  `$derived`; missing/null/non-finite values render as `—` (reference `fmt`).
  Show "Updated HH:MM:SS" and the transport (`Live (SSE)` / `Polling (2 s)` /
  `Disconnected`). Never render fabricated zeros for missing fields.
- **No external resources**: system font stack (`system-ui, -apple-system,
  sans-serif`), inline SVG only, no webfonts/CDNs/icon fonts; everything
  served from the gem. Works offline on localhost and avoids CSP/network
  failures.

---

## 3. Reference page patterns → Svelte 5

Reference files: `.planning/archive/pr2-metrics-monitor/lib/citri/monitor_page.rb`
(559 lines, inline CSS + vanilla JS, polls `/metrics?all_requests=true` every
2 s), `.planning/sketches/001-token-counter/index.html` (token counter sketch),
`.planning/quick/261221-token-counter-animation/` (validated tween/crossfade),
`.planning/phases/05-verify-review/05-BROWSER-REVIEW.md` (light/dark visually
verified; engine envelope bug).

| Pattern | Reference behavior | Svelte 5 v1 |
|---|---|---|
| Light/dark tokens | `data-theme` on `<html>`, CSS custom properties for both themes, toggle button, `localStorage['citri-monitor-theme']`, default dark | Keep. `$state` theme + `$effect` syncing `document.documentElement.dataset.theme` + localStorage; optionally an inline pre-paint script in `app.html` to avoid a theme flash (script is prerender-safe). Keep default dark (reference) unless PO prefers `prefers-color-scheme` (open question). |
| Token set | `--bg --fg --muted --card --border --info --success --danger --warning --juice` | Reuse verbatim (see contrast caveats §5). |
| Lemon SVG widget | `viewBox="150 70 380 375"`, clipPath, `.level` translate `(0, 300 − 195·p)`, waves `wv1/wv2`, drops/rip fixed 1.5 s, pulp/peel/leaf; `--citron-juice` driven by phase | Translate to a presentational component with props `{pct, phase, dropsEnabled, active}`; computed transform via `$derived`; keep CSS animations. **Keep fixed 1.5 s drops** (quick task 7 explicitly removed dynamic drop speed from tok/s — do not reintroduce). Drop group paused/hidden when idle or toggle off. |
| Progressbar a11y | `<svg role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow=… aria-label="prefill X%, Y tok/s">`, badge in `aria-live="polite"` | Keep. One polite live region for phase/state badge only; never announce per-token counters. Add text equivalents for all status colors. |
| Phase colors | idle muted, prefill juice, thinking warning, writing success, tool_call danger | Keep only phases the observe contract actually reports (`:start`, `:progress` with field `content|reasoning_content|tool_calls`, `:finish`); don't invent others. Middleware maps fields→phase. |
| Token counter tween | rAF 1600 ms (80% of 2 s poll), ease-out cubic, retarget from currently displayed value, denominator/suffix static; snap under `prefers-reduced-motion` | Translates cleanly into a tiny rune helper (`$state` shown + rAF loop with teardown) or a module. Keep. With SSE at higher cadence, re-targeting mid-tween still works; a 1.6 s tween retargeted every ~500 ms lags slightly — acceptable, or shorten to ~min(1600, 0.8×update interval). Ceiling documented. |
| Phase crossfade | On phase change: 200 ms opacity fade out, snap new values in, no backward count | Keep as CSS class + `$state`; cheap. Known race: a new poll can preempt a fade — acceptable (reference comment); cancel pending timer on phase change if easy. |
| Polling | `fetch('/metrics?all_requests=true')` every 2 s; keeps previous snapshot on failure | Replace primary transport with SSE; keep 2 s polling as fallback; keep last snapshot on failure. |
| Requests table | id, conv, key, time, finish badge, prompt, cached, output, prefill tok/s, tok/s, wall s; newest first; up to 100 rows | Keep table with real fields only (keyed `{#each}`). Drop `conv`/`key` panels if fields absent. Table wrapper `overflow-x: auto`. |
| Recent activity + filters | finish counts (`error/disconnect/rejected`), filter select, search id/message, first 20 entries | Optional for v1; if kept, use real sanitized `error_message` only. Search/filter is client-side; label inputs. |
| Cold-cause heuristics | `coldCause()` uses `cache_key`/`cache_session` and neighboring requests to label "prefix diverged"/"key changed"/"cold start"; park badge from `live.park` | **Drop entirely** (D-03): not in observe contract; never fabricate `cache_session`/park/cold-cache values or invent heuristics. Show only usage-derived fields (`cached_tokens` from `:finish` usage). Upstream issue/PR proposal handled separately. |
| KPIs | model, requests kept, wall mean/last, cold count, decode mean/p95, prompt tok/s | Keep only where data exists (model, requests kept, wall, decode, prompt from `stats`/`timings`); "cold count" depends on cached tokens from real usage — okay; no fake fields. |
| Cumulative card | total = prompt + output (K/M formatting), prefilled = prompt − cached, cached, decoded, cache usage % | Keep, derived with `$derived`; `—` for absent. |
| Theme/drops prefs | theme + juice drops toggle persisted in localStorage | Keep; localStorage keys renamed for `citri-dashboard`; guard SSR/`browser` (localStorage only in browser lifecycle). |
| DOM imperative rendering | `document.getElementById`, `renderLogs/renderRequests/renderProgress` | Replace with declarative Svelte state and keyed each blocks. |

Reference page capabilities that should be **dropped or simplified for v1**:
- cold-cause labels, park id, `cache_session` → dropped (no fabricated signals).
- dynamic drop speed → already removed upstream; fixed 1.5 s.
- separate "logs" section with search/filter → optional/deferred; the requests
  table plus finish counts covers the useful part.
- "Auto-refresh every 2 s" footer copy → replaced by transport/update status.
- Any auth or mutation controls → out of scope (read-only monitor).

---

## 4. Local environment check (exact facts, measured 2026-12-22)

Workspace/host: cwd `/root/workspace/citri-project/citri-dashboard`; Ubuntu
24.04.5 LTS x86_64; disk 24G free (77% used); `/tmp` writable; sandbox writes
limited to the dashboard workspace — parent `.planning/research` is read-only
(write target corrected to dashboard `.planning/research/`).

- **Node toolchain** (all in `/root/.hermes/node/bin`): `node v26.13.0`,
  `npm 10.9.7`, `pnpm 11.0.9`, `corepack 0.34.6`, `bun 1.3.14` (bun present).
  Node 26.13 satisfies SvelteKit 3 (`>=22.17`), Vite 8 (`>=22.12`) and
  vite-plugin-svelte 7.
- **Install feasibility**: `https://registry.npmjs.org/svelte` reachable
  (HTTP 200). `/root/.npm` and `/root/.local/share/pnpm` are **read-only** on
  this host (`touch` → `Read-only file system`). Verified workaround:
  `NPM_CONFIG_CACHE=/tmp/npm-cache-research npm config get cache` returns the
  temp path and `npm view` succeeds with it. For pnpm use a temp store
  (`--store-dir /tmp/pnpm-store` or `PNPM_STORE_DIR`). Alternatively build
  inside Docker (`node:22-slim` / `node:24-alpine` are present locally).
  No packages were installed during this research.
- **Docker**: client+server **29.1.3** running. Local images include
  `node:22-slim`, `node:24-alpine`, `ruby:3.3` (used for Ruby tests per
  AGENTS). No browser/Playwright image present.
- **Ruby**: `ruby` not on host (`command not found`) — tests via Docker
  `ruby:3.3` only, as AGENTS states.
- **Browser**: no local binaries (`google-chrome`, `chromium`,
  `chromium-browser`, `brave-browser`, `firefox` absent). Browse MCP relay
  reports `connected: false`, `pairingState: "paired-offline"`, no tabs,
  `nextStep: "The paired browser is reconnecting; try again in a few
  seconds."` → visual screenshots (light/dark, busy/generating) depend on the
  user's paired browser reconnecting; the plan should wait for it rather than
  assume a local headless browser. (Could add Chromium in Docker later only if
  PO asks — extra weight, not required.)
- **Git**: `citri-dashboard` is a git repo on `main` with planning files;
  no production code yet. Research delivered to
  `.planning/research/citri-dashboard-frontend.md`.

---

## 5. UI-SPEC candidate (input for ui-phase + sketch)

### 5.1 Layout regions

Single page titled "Citri Monitor" at `/monitor`:

1. **Header**: `<h1>` title, subtitle ("Live engine state, streamed" or
   similar), connection/transport badge (`Live (SSE)` / `Polling` /
   `Disconnected`), theme toggle button.
2. **KPI cards** (`grid auto-fit minmax(150px,1fr)`): Model, State, tok/s,
   Requests kept, Wall time (mean · last), Decode mean/p95, Prompt tok/s.
   Only render values present in the snapshot; `—` otherwise.
3. **Live pair** (`1fr 1fr` at ≥900px, single column below):
   - **Work in progress** card: Lemon SVG (max-width ~165px) + live tok/s,
     state badge, phase rows (prefill / decode) with tweened counters and
     percentages, context usage, "Juice drops" toggle.
   - **Cumulative tokens** card: total (22px bold), prefilled / cached /
     decoded / cache usage grid.
4. **Recent requests** table card (scrollable; columns only for existing
   fields: id (short, title=full), time, finish badge, prompt, cached,
   output, prefill tok/s, decode tok/s, wall s; newest first; cap displayed
   rows to snapshot scope). Optional recent-activity/finish-count summary.
5. **Footer**: Updated HH:MM:SS, transport + cadence.

Spacing/typography from reference: body 14px/1.5 system-ui; `main`
max-width 1200px, padding 24px 20px, vertical gap 20px; cards
`--card` bg, 1px `--border`, radius 12px, padding 14px; labels 12px muted;
numbers `font-variant-numeric: tabular-nums`; no external fonts.

### 5.2 Design tokens (reference values)

```
dark:  --bg #0f1115; --fg #e6e6e6; --muted #9aa0a6; --card #181b21;
       --border #2a2e36; --info #4f8cff; --success #4caf7d; --danger #e5534b;
       --warning #ffb347; --juice oklch(0.82 0.17 95)
light: --bg #f7f8fa; --fg #1a1d23; --muted #5f6670; --card #ffffff;
       --border #d8dce3; --info #2461d9; --success #1e7e4d; --danger #c0392b;
       --warning #b06e00; --juice oklch(0.72 0.16 95)
```

`data-theme` on `<html>`, CSS custom properties, persisted toggle; set
`color-scheme` accordingly so native controls match.

**Contrast audit (WCAG 2.x, computed):**
- Text tokens pass AA on cards/bg in both themes: dark fg 15.1, muted 6.5–7.2,
  info 5.4, success 6.4, danger 4.7, warning 9.7; light fg 15.9, muted
  5.5–5.8, info 5.6, success 5.1, danger 5.4, warning 4.1 (bg) / 4.1 (card
  — **fails if used as normal text**; `--warning` is only used as a badge
  background with black text and as a fill, which passes).
- **Dark badge failures in the reference**: white on `--success #4caf7d` =
  **2.71:1 FAIL**; white on `--danger #e5534b` = **3.70:1 FAIL** (12px bold
  badges). Fix by using dark text on those backgrounds (e.g. `#0b1a12` on
  `#4caf7d` = 6.61:1; `#1a0605` on `#e5534b` = 5.29:1) or darker badge
  backgrounds with white (`#2e7d57` = 5.02:1; `#b3322b` = 6.16:1). Light
  badges already pass (success 5.06, danger 5.44, warning 5.08 with black
  text).
- Don't use `--warning` as small body/label text on light backgrounds.

### 5.3 Widget behavior

- **Progress mapping**: prefill/reading → `prompt_processed / prompt_total`;
  decode/generating → `generated / max_output_tokens` (0 when denominator
  missing); idle → 0. Lemon level `translate(0, 300 − 195·pct/100)` inside the
  clip path; if a percentage is missing render `—` and idle state.
- **Phase colors**: prefill `--juice`, thinking `--warning`, writing
  `--success`, tool_call `--danger`, idle `--muted` (only when middleware
  reports those phases; otherwise idle/prefill/decode only).
- **Drops**: three drop/ripple pairs with fixed 1.5 s CSS loop, paused/hidden
  unless busy (prefill/decode) and toggle enabled; toggle persisted. Never
  derive animation speed from tok/s.
- **Counter tween**: displayed numerator glides (rAF, ease-out cubic, ~1.6 s
  or proportionally shorter with SSE cadence) from current displayed value to
  target; denominator/suffix static; instant snap under reduced motion.
- **Phase crossfade**: on phase change fade affected rows out (~200 ms), then
  snap new values (no backward count).
- **State badge**: text from `live.state`/phase; busy=warning, idle=success,
  error= danger; `aria-live="polite"`.
- **Number formatting**: `toLocaleString()` for counts, 1 decimal for tok/s,
  2 decimals for wall seconds, K/M compact for cumulative totals, `—` for
  null/NaN.

### 5.4 Accessibility requirements

- Lemon SVG: `role="progressbar"`, `aria-valuemin="0"`,
  `aria-valuemax="100"`, `aria-valuenow` rounded pct,
  `aria-label` with phase + pct + tok/s.
- One `aria-live="polite"` region for phase/connection state changes only;
  counters not live (avoid per-tick announcements).
- Color never sole carrier: finish/state badges always have text; table
  headers use `<th scope="col">`; include sr-only caption/label where needed.
- Visible `:focus-visible` ring on all interactive controls (theme toggle,
  drops checkbox/label, search/filter, buttons); keyboard operable; labels
  associated with inputs; hit targets ≥ 24×24 px.
- Reduced motion: `@media (prefers-reduced-motion: reduce)` disables waves,
  drops, level transitions, crossfade; JS `matchMedia` check snaps tweening.
- Contrast: use fixed badge text/background pairs above; don't use
  `--warning` as small text on light.
- Semantic `<main>`, `<header>`, `<section>` with headings; `lang="en"`;
  viewport meta; no motion longer than needed / no seizure-triggering flashes.

### 5.5 States to specify/sketch

- **No data / connecting**: "Connecting…" badge, `—`/empty cards, no fake
  zeros, request table empty message.
- **Idle**: state idle, juice 0/grey, drops paused, badges neutral; last
  prompt/context retained if provided.
- **Prefill (reading)**: prefill row active, juice level, progressbar label,
  drops running (unless reduced-motion/toggle off).
- **Decode (generating)**: decode row active, juice green/phase color,
  tweened counters, tok/s; busy badge (`generating`).
- **Error (request)**: finish `error`/`rejected` rows with danger badge and
  sanitized error message (no prompt/response content).
- **Disconnect / stale / offline**: SSE lost → `Polling` badge while polling
  `/metrics`; no event/heartbeat for threshold → `Stale` with last-update
  age; browser offline → `Offline` banner; keep last snapshot visible and
  dimmed, never blank.
- **Reduced motion**: static lemon level, no waves/drops/tween/fade.
- **Theme**: light and dark; both must be captured in browser review, plus a
  busy/generating state (D-06, PO preference).

### 5.6 Open questions to settle in ui-phase / plan

1. Mount/base: option A (`paths.base = '/monitor'`, absolute hashed assets)
   vs B (relative assets + `/monitor` → `/monitor/` 301) — verify emitted
   `build/index.html` at plan time.
2. v1 scope: include recent-activity filters/search or only KPI + WIP +
   cumulative + request table?
3. Default theme: dark (reference) vs `prefers-color-scheme` when no stored
   preference.
4. SSE cadence/throttle and snapshot scope (`all_requests=true` in stream vs
   bounded snapshot cap 12); heartbeat interval.
5. Exact metric fields emitted by the new gem (the archived `/metrics` shape
   is the reference; observe contract in core 0.1.4 defines events).

---

## 6. Risks and ponytail simplifications

**Deliberately skipped for v1 (add only when a real need appears):**
- No component library / Tailwind / daisyUI — scoped CSS + custom properties
  (reference is already token-based). No chart library; inline SVG only.
- No state library, router, service worker/PWA, SSR adapter-node or dynamic
  server rendering — one prerendered page, adapter-static, no fallback.
- No external fonts/CDN/icon fonts (offline localhost).
- No frontend bundler inside the Ruby gem, no Node runtime requirement:
  commit prebuilt `build/` and package it in the gem. Ceiling: rebuild must be
  repeated on frontend changes; add a Rake/README note or CI check.
- No SPA fallback (`200.html`), no precompress/gzip, no custom ETag, no
  `Last-Event-ID`/delta protocol, no CSP, no auth (loopback only).
- No JS unit-test framework required for v1: validate with Ruby TDD tests for
  the middleware/snapshot and browser visual captures for the UI. (Could add
  `svelte-check`/Vitest later if logic grows.)
- No fabricated `cache_session` / park / cold-cache heuristics (D-03). If the
  upstream hook is absent, leave those UI elements out and prepare an issue/PR
  proposal separately.
- No dynamic drop speed (fixed 1.5 s, quick task 7).
- Don't bind the drops/lemon animations to SSE event rate; they are visual
  state, not throughput meters.

**Ceilings / upgrade paths:**
- SSE holds one server thread per connected browser (WEBrick/Puma). Fine for
  localhost single user; upgrade to event-driven broadcast if many viewers.
- WEBrick may buffer streaming bodies — verify `/metrics/stream` end-to-end
  early with the actual `rackup` server; polling fallback always works. If
  SSE fails under a server, document it and rely on 2 s polling.
- Counter tween lag if SSE cadence is faster than tween duration (retargeting
  mitigates; shorten duration if needed).
- Committed `build/` can go stale relative to Svelte source — document
  rebuild command and check in review.
- SvelteKit 3 is new: docs/examples for SvelteKit 2 (`svelte.config.js`,
  `$app/paths` old exports, `$app/environment`) are widespread; pin versions
  and follow the v3 migration docs. Node 26 host is supported by current
  engines; build in Docker if host cache isolation bites.
- Browser verification depends on the paired browser being online (currently
  `paired-offline`, no local Chromium); do not claim visual verification
  without actual captures. If blocked, fall back to DOM/HTML inspection as
  partial evidence and report the limitation to PO.
- Already-observed reference bug to avoid: `/metrics` must include `engine.model`
  and `engine.max_context` (05-BROWSER-REVIEW.md fix); frontend should show
  `—` when absent rather than breaking.
- Security: static serving via `Rack::Files` avoids path traversal; no directory
  listing; bind loopback; auth out of scope only while loopback-bound — if the
  dashboard is ever exposed beyond localhost, add auth before doing so.

**Ponytail one-line summary:** one prerendered SvelteKit page with tokens and
inline SVG; `Rack::Files` for static + `Enumerator` SSE with full snapshots +
2 s `/metrics` polling fallback; reuse the reference animations (fixed 1.5 s
drops, tween, crossfade) and drop the unverifiable cache/park heuristics; no
libraries, no bundler in the gem, no extra infrastructure.
