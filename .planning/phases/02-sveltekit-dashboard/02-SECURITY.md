# Phase 02 — SvelteKit static dashboard · SECURITY AUDIT

Date: 2026-12-22 · Auditor: `gsd-code-reviewer` (omnisleev/combo-review) · HEAD: `b71dfdc`
Re-audit: 2026-12-22 · HEAD: `a3f0aa4` (post-fix, RED `47feaab` / GREEN `a3f0aa4`) — verdict
updated to **PASS** (see "Post-fix re-audit" under the verdict and the marked findings).
Method: read-only audit. Diff + sources read in full; lockfile parsed; committed build
grepped; both verification suites executed by the auditor (outputs below). Base for
Phase 1 invariants: `.planning/phases/01-ruby-gem-backend/01-SECURITY.md` (PASS,
`1467a33`); `git log 1467a33..HEAD -- lib/citri/dashboard/{middleware,recorder}.rb
lib/citri/dashboard.rb` is empty — **no Phase 1 production file changed**, so Phase 1
PASS invariants (SSE cap 8 → 503 `no-store`, ≤10 Hz coalescing + 15 s keepalive,
dot-segment + realpath containment, loopback-Host guard, whitelist-only recorder
reads, `JSON.generate` only) are intact by construction and re-asserted green below.

## Verdict: PASS

**Post-fix re-audit (HEAD `a3f0aa4`): PASS.** All three actionable findings from the
initial audit (F1 blocker-functional, F2 should-fix, F3 nit) are fixed and
independently re-verified. The fix diff (`git diff b71dfdc..a3f0aa4`) touches only
`frontend/src/lib/live.svelte.js`, a new `frontend/test/live.svelte.test.js`, harness /
test-support comments and the rebuilt build — no `lib/*.rb` changes (git log
`1467a33..a3f0aa4` for `lib/citri/dashboard/{middleware,recorder}.rb` +
`lib/citri/dashboard.rb` is empty), no new dependencies. No security vulnerability in
any Phase 2 deliverable. Remaining residuals are INFO only (F4, F5).

The original `b71dfdc` audit found one **blocker-severity functional defect** (SSE
transport never opens — F1): it did not weaken security (polling is same-origin and
well-behaved), but it shipped a contract-breaking feature and made part of this
audit's SSE checklist pass vacuously. Findings and evidence retained below, marked
RESOLVED where fixed.

## Ranked findings

### BLOCKER

**F1 — Production dashboard never opens `/metrics/stream`; SSE state machine is dead
code (contract violation, not a vuln).**
`frontend/src/lib/live.svelte.js:11-24` calls `createLiveCore({...})` passing only the
four callbacks — no `sseFactory`. `frontend/src/lib/live.js:91-94` (`openSse`): falsy
`sseFactory` → immediate `startPolling()` fallback. Production wiring is therefore
poll-only: status `live` / badge "Live (SSE)" (`derive.js:27`, `+page.svelte:14`) is
unreachable, and the transport never exercises the Phase 1 SSE path (cap, coalescing,
keepalives) — including the streaming route's audit checklist, which this report can
only mark green on the server side (Phase 1 tests), not client-side. Evidence:

- `grep -rl "new EventSource" lib/citri/dashboard/build` → no match (exit 1);
  `"/metrics/stream"` appears only as the bundled DEFAULTS literal
  (`_app/immutable/nodes/2.Z8V1fNlk.js`).
- `grep -rn sseFactory frontend/src frontend/test` → only the parameter in `live.js`
  and test injections (`frontend/test/live.test.js:168,429`); no production caller.
- All 41 JS tests pass **only because** every test injects a fake factory, so the gap
  is invisible to the suite.
- Violates UI-SPEC `02-UI-SPEC.md:210` ("Primary: `new EventSource('/metrics/stream')`")
  and 02-PLAN §9 (SSE primary, polling fallback).

Minimal fix (one line in `createLive()`, `live.svelte.js`):

```js
sseFactory: typeof EventSource !== 'undefined' ? (url) => new EventSource(url) : undefined,
```

then rebuild and copy the build per README §Dashboard frontend, re-run
`dashboard_build_test.rb` and re-verify reproducibility. Route: PM → executor → code
review; security audit does not need to gate this fix beyond confirming the rebuild.

**RESOLVED (re-audit `a3f0aa4`, GREEN commit):** `createLive()` passes exactly the
line above (`frontend/src/lib/live.svelte.js:11`, with a comment citing 02-PLAN §9 and
the prerender/Node-SSR fallback). A new `frontend/test/live.svelte.test.js` compiles
the *real* production module with `svelte/compiler` (`compileModule`), stubs
`globalThis.EventSource` and deletes `window`/`document`, then asserts `start()` opens
exactly one `EventSource` against `/metrics/stream` and `stop()` closes it — it cannot
be satisfied by fake-factory wiring. The rebuilt bundle
`_app/immutable/nodes/2.j9-wEAXZ.js` contains `new EventSource` (1 hit) and
`/metrics/stream`. `npm test` is now 42/42 (was 41/41).

### SHOULD-FIX

**F2 — Harness mode `stream=delayed` was not implemented; capture 15 (connecting) was
unproducible.** 02-PLAN §11 defines `GET /__harness/mode?stream=live|delayed|closed`,
where `delayed` returns a held-open SSE body (`retry: 2000\n\n`, no frames) to capture
the connecting state. `test/support/visual_harness.rb:119-127` (`set_mode`) implements
only `closed` (`@closed_stream`) and `fail` (`@metrics_fail`); `stream=delayed` is
silently treated as `live`, so the connecting-state capture must rely on a pre-frame
race instead of the scripted mode. Test-support only; no production path. Minimal fix:
a `delayed` branch in `set_mode`/`delegate` returning the held-open SSE body for
`/metrics/stream`.

**RESOLVED (re-audit `a3f0aa4`):** `test/support/visual_harness.rb` now implements it —
`set_mode` (lines ~135-144) sets `@delayed_stream = stream == 'delayed'`;
`delegate` (lines ~110-113) serves `/metrics/stream` from `DelayedStreamBody`
(lines ~61-66), which writes `retry: 2000\n\n` then holds the WEBrick socket open
(`sleep 3600`; client times out first — documented in the harness). Probed live by the
auditor in pinned `ruby:3.3`: `curl 'http://127.0.0.1:18080/__harness/mode?stream=delayed'`
→ `{"ok":true,"stream":"delayed","metrics":"ok"}`; `curl -sN --max-time 2 /metrics/stream`
→ `retry: 2000` then the connection held until max-time (exit 28) — capture 15 is
producible. Test-support only; production path unchanged.

### INFO / NITS

**F3 (nit, doc-only) — Stale "doubled DEFAULT_BUILD_ROOT" comments.** Both
`test/support/visual_harness.rb:63-67` and `test/dashboard_build_test.rb:97-101` claim
Phase 1 `DEFAULT_BUILD_ROOT` "currently resolves to
lib/citri/dashboard/dashboard/build (doubled segment) … until that one-word fix lands."
The fix already landed: `lib/citri/dashboard/middleware.rb:17` is
`DEFAULT_BUILD_ROOT = File.expand_path('build', __dir__)` →
`lib/citri/dashboard/build` (commit `fix(phase1): DEFAULT_BUILD_ROOT ->
lib/citri/dashboard/build`). The explicit `build_root:` the harness/test pass is now
exactly equivalent to the default. Update the two comments; no behavior change.

**RESOLVED (re-audit `a3f0aa4`):** both comments rewritten —
`test/support/visual_harness.rb:77-79` and `test/dashboard_build_test.rb:98` now state
that the default resolves to `lib/citri/dashboard/build` after the `a19e227` fix
(the citation hash verified against `git log`). No other content changed in those hunks.

**F4 (info, supply chain) — Six lockfile entries lack `integrity`.**
`@tailwindcss/oxide-wasm32-wasi/node_modules/{@emnapi/core,@emnapi/runtime,
@emnapi/wasi-threads,@napi-rs/wasm-runtime,@tybys/wasm-util,tslib}` — nested deps of
the wasm fallback of the prebuilt Tailwind oxide binary; unreachable when the native
oxide resolves (the normal path here). No action required; note for any future
`npm audit --lockfile` triage.

**F5 (info, accepted risk) — Harness binds `0.0.0.0:18080` and serves `/__harness/*`
control routes on any Host.** By design for the remote-browser capture procedure
(README §Dashboard frontend, 02-PLAN §11); serves synthetic data only, never packaged
(gem file list verified below), and the `HTTP_HOST` rewrite is scoped to `delegate`
(`visual_harness.rb:92-101`); production Host validation untouched. Fine as
documented.

## Audit checklist results (with citations)

1. **Supply chain — PASS.**
   - `frontend/package.json:15-25`: exactly the 02-PLAN §1 allowlist, all exact pins,
     no carets, `"private": true`; `#lib/*` import alias only.
   - `package-lock.json` v3, 113 packages; every `resolved` URL is
     `https://registry.npmjs.org/*` (0 exceptions); **zero** lifecycle scripts
     (preinstall/install/postinstall/prepare) across all entries; top-level set
     matches the allowlist exactly; no git/tarball sources. Residual: F4.
   - Committed build: no CDN, no font files, no external `<script src>`/`@import
     url(https…)`. `frontend/src/app.css:1` imports only `@import "tailwindcss"`;
     fonts are system stacks (app.css:51). External URL strings in the build are
     non-loading literals only: `https://svelte.dev/e/*` error-doc links and the
     Tailwind license comment — explicitly sanctioned as non-loads by
     `test/dashboard_build_test.rb:55-78` (which scans for actual
     fetch/XHR/`import()` of external URLs), green in the run below.
2. **XSS / injection — PASS.**
   - No `{@html}`, `innerHTML`, `outerHTML`, `insertAdjacentHTML`, `document.write`,
     `eval`, `new Function` anywhere in `frontend/src/**` or `frontend/test/**`
     (grep, 0 hits).
   - All engine-derived values are Svelte text/attribute interpolations
     (auto-escaped): e.g. `LiveView.svelte:53` (`engine?.model` text + `title`),
     `RequestsView.svelte:60-72` (id/finish/error_class), `+page.svelte:65,70`.
   - Class names from server data only via frozen whitelists
     (`derive.js:14-20,26-28`; `RequestsView.svelte:62`; `+page.svelte:12-15,43-45`);
     no dynamic class from server strings, no `href`/`src` bound from data.
   - Transport URLs are compile-time constants: `live.js:14-15` (`/metrics/stream`,
     `/metrics?limit=100`), same-origin relative paths, no query/echo into them.
   - Committed `index.html` contains no inline `on*= handlers` (grep, 0 hits).
3. **Data handling / contract honesty — PASS.**
   - Shape gate before acceptance: `isSnapshot` (`live.js:20-31`); malformed JSON
     ignored, last good snapshot kept (`live.js:117-121` SSE, `live.js:173-183` poll);
     poll failure → `stale` while keeping the previous snapshot; poll never
     overlaps, AbortController timeout 5 s (`live.js:156-194`).
   - Crafted values cannot crash or fabricate: `isNum` finite check (`derive.js:34`)
     → `—` for null/absent/NaN/Infinity/strings; `fmtInt` rejects
     non-integer/negative/>`MAX_SAFE_INTEGER` (`derive.js:42`); `n.toLocaleString`
     after truncation; `statsRow`/`agg` all-`—` at `n=0` (`derive.js:54-57,153-157`);
     `pct` guards denominator ≤ 0 (`derive.js:112-115`). Control characters in server
     strings are inert (text nodes). (JSON.parse cannot produce NaN/Infinity at all,
     and the server side emits via `JSON.generate` only — Phase 1.)
   - Forbidden identity fields (`cache_session`, `cache_cause`, `cache_key`,
     `conversation_id`, `park`) are never read or displayed: absent from
     `frontend/src/**` (grep) and from the committed build (FORBIDDEN scan of
     `test/dashboard_build_test.rb:80-87`, green). No fabrication of those schema
     keys anywhere in the client.
   - `error_class` is displayed (sanctioned field, `derive.js:164-181`) but never
     `error_message`; the extra text is a static sr-only phrase "(request failed
     with …)" (`derive.js:180`, `RequestsView.svelte:72`).
   - Decode honesty: `%` always `—` (`derive.js:99-103`), `aria-valuenow` omitted
     during decode (`derive.js:200-202`, indeterminate), `output_pieces` never
     rendered with "tok" or "%" (derive tests assert negatives).
   - `localStorage` is fully try/catch-guarded (`prefs.js:7-13` storage accessor;
     `app.html:11-14` pre-paint script) and stores only safe whitelist values:
     `citri-dashboard-theme` = `'light'|'dark'`, `citri-dashboard.drops.enabled` =
     `'true'|'false'`; reads clamp (`stored === 'light'` else dark; `!== 'false'`).
4. **Static serving / harness boundary — PASS.**
   - `lib/citri/dashboard/*.rb` untouched since Phase 1 PASS `1467a33` (git log
     empty), so SSE cap/coalescing/keepalive, traversal/null-byte containment and the
     loopback Host guard are unchanged.
   - New contract test adds independent green evidence against the real Middleware:
     traversal vectors `/monitor/../Gemfile`, `..%2FGemfile`, `%2e%2e/` → 404 ×3;
     `Host: evil.example.com` → 400; immutable assets →
     `cache-control: public, max-age=31536000, immutable` + `x-content-type-options:
     nosniff` (`test/dashboard_build_test.rb:110-140`).
   - `test/support/visual_harness.rb` is test-only and **not packaged**: gemspec
     `files = Dir['lib/**/*', 'LICENSE', 'README.md']`
(`citri-dashboard.gemspec:13`); a `gem build` in pinned `ruby:3.3` listed
exactly `lib/citri/dashboard/**` (incl. `build/`), `LICENSE`, `README.md` — no
`frontend/`, no `test/`, no `.planning/`.
   - Host rewrite documented and scoped: `visual_harness.rb:92-101` rewrites
     `HTTP_HOST` to `127.0.0.1:18080` on delegated requests only; README:113-115
     documents it; production guard independently asserted by the 400 test. Residual:
     F5 (F2 resolved in re-audit).
5. **Build output inspection — PASS.**
   - Forbidden field names: 0 hits across `lib/citri/dashboard/build/**`
     (FORBIDDEN test green; manual grep agrees).
   - External URLs: only the sanctioned non-loading literals (§1 above); no
     `www.w3.org` needed in this build, no fetch/XHR/remote `import()` of any
     http(s) URL, no remote `@import`.
   - Inline event handlers in HTML: none. Minified chunks contain
     Svelte-internal bound handler identifiers only (e.g. `onclick=this.onclick
     .bind(this)` inside component code) — not HTML attribute injection.
   - No data exfiltration channel: the only outbound calls are the two fixed
     same-origin URLs; `localStorage` writes limited to theme/drops; no `postMessage`
     /`window.open`/`navigator.sendBeacon` in source or build.
   - Build reproducibility: `npm ci && npm run build` then `diff -r frontend/build
     lib/citri/dashboard/build` → exit 0 (byte-identical; `git status` clean after).
6. **Verification evidence — executed by the auditor, exact outputs:**
   - `NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test` (from `frontend/`):
     `tests 41 · pass 41 · fail 0 · duration_ms 98.5` (exit 0).
   - `docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 … rake test` (pinned
     `ruby:3.3`, minitest 5.25.5): `55 runs, 785 assertions, 0 failures, 0 errors,
     0 skips` (0.34 s) — includes `dashboard_build_test.rb`.
   - `gem build citri-dashboard.gemspec` in `ruby:3.3`: packaged file list = `lib/**`
     + `LICENSE` + `README.md` only (see §4).
   - Rebuild diff: byte-identical (see §5).
   - Both suites were run **before** the F1 fix exists, so their green status does
     not exercise client-side SSE (see F1).

   - **Re-audit outputs (HEAD `a3f0aa4`), executed by the auditor:**
     - `NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test` (from `frontend/`):
       `tests 42 · pass 42 · fail 0` (exit 0; includes the new
       `live.svelte.test.js` client-side SSE test).
     - Docker `rake test` (pinned `ruby:3.3`, minitest 5.25.5): `55 runs, 785
       assertions, 0 failures, 0 errors, 0 skips`.
     - Rebuild from lockfile (`npm ci && npm run build`, cached
       `NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache`): `diff -r
       frontend/build lib/citri/dashboard/build` → exit 0, byte-identical;
       `git status` clean afterwards.
     - Harness `stream=delayed` probed live (see F2 RESOLVED).
     - The caveat above no longer applies: the client-side SSE path is now exercised
       by `live.svelte.test.js` against the real production module.

## PO / PM decisions requested

Post-fix re-audit: F1/F2/F3 are closed — no PM/PO decision outstanding from this
audit (capture 15 is unblocked via the live-probed `stream=delayed` mode; no
substitute needed).

- No decision needed on F4/F5 (documented residuals).
