# Phase 02 — VERIFICATION (SvelteKit static dashboard `/monitor`)

Date: 2026-12-22 · Verifier: `gsd-verifier` (`omniroute/combo-coding-local`) ·
HEAD under test: `85054ea` (re-verification after V-1 fix; initial run at `0f5f1ef`
found defect V-1, fixed at `85054ea` — see below). Main tree clean at start and end
apart from these planning artifacts.

## Verdict: **PASS**

Section A (build, tests, packaging, reproducibility, honesty assertions) and section B
(real-browser visual gate D-06) all pass at `85054ea` with exact evidence below:
npm **43/43**, Docker Ruby suite **55 runs / 785 assertions / 0 failures** twice,
gem packaging includes the build, rebuild zero diff, and the full browser capture
run is **54 checks / 54 PASS / 0 FAIL** with all 18 PNGs re-captured against the
fixed build.

> **V-1 — FIXED at `85054ea`.** At `0f5f1ef` the initial verification found
> `frontend/src/routes/+page.svelte:85` passing `{dropsEnabled}` (the imported
> function from `#lib/prefs.js`, always truthy) to `LiveView` instead of the reactive
> `let drops = $state(true)` (line 26): the Juice-drops switch toggled and wrote
> localStorage, but drops never paused/hid while busy and the visual preference did
> not survive reload (2 failed checks; PLAN §11 capture-5 requirement). Fix
> `85054ea`: `{dropsEnabled}` → `dropsEnabled={drops}`, plus regression pin
> `frontend/test/page-v1.test.js` (fixer recorded RED→GREEN: headless-browser
> RED 2 FAIL → GREEN 0 FAIL). Re-verified by this run: both checks now PASS and all
> captures reflect the fixed build. No other defect was found in any state, theme,
> or transport mode.

## A. Twice-run verification protocol — raw evidence

### A1. Frontend install + tests + build (at `85054ea`)

```
$ cd frontend && NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci   # exit 0
$ NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
ℹ tests 43
ℹ pass 43
ℹ fail 0
$ NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
```

43/43 (42 prior + `page-v1.test.js` V-1 regression pin).

Rebuild at `85054ea` reproduces the committed tree with **zero diff**:

```
$ diff -r frontend/build lib/citri/dashboard/build
ZERO DIFF vs committed build
$ rm -rf lib/citri/dashboard/build && mkdir -p lib/citri/dashboard/build && cp -R build/. ../lib/citri/dashboard/build/
$ git status --porcelain -- lib/ | wc -l
0
```

No restore needed; the committed build is exactly reproducible from source.

### A2. Pinned Docker Ruby suite — twice consecutively (at `85054ea`)

```
$ docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 sh -c "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
Finished in 0.335838s, 163.7694 runs/s, 2337.4363 assertions/s.
55 runs, 785 assertions, 0 failures, 0 errors, 0 skips        <- run 1

$ (same command again)
Finished in 0.346839s, 158.5748 runs/s, 2263.2948 assertions/s.
55 runs, 785 assertions, 0 failures, 0 errors, 0 skips        <- run 2
```

Both runs: **55 runs, 785 assertions, 0 failures, 0 errors, 0 skips** — exactly as
expected, including `dashboard_build_test.rb` against the committed build tree.

### A3. Gem packaging

```
$ docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 sh -c \
    "gem build citri-dashboard.gemspec --output /tmp/citri-dashboard.gem >/dev/null && gem spec /tmp/citri-dashboard.gem files"
```

31 files listed; 15 under `lib/citri/dashboard/build/`, including
`lib/citri/dashboard/build/index.html` and 13 `_app/immutable` assets (entry chunks,
nodes, css). The `.gem` was built to `/tmp` inside the container (removed with
`--rm`); no `.gem` artifact in the repo (`ls *.gem` → none).

### A4. Build assertions (PLAN §12)

```
$ test -f lib/citri/dashboard/build/index.html                # present
$ grep -q 'Citri Monitor' lib/citri/dashboard/build/index.html # present
$ grep -RInE 'cache_session|cache_cause|cache_key|conversation_id|park #' lib/citri/dashboard/build
(no matches — "no forbidden field names")
$ grep -RInE '(src|href)=["'"'"'](https?:)?//' lib/citri/dashboard/build
(no matches — no external src/href URLs)
```

The §12 blanket `https?://` grep does hit string-literal constants inside bundled JS
(Svelte error-doc URLs `https://svelte.dev/e/…`, the Tailwind MIT-license comment) —
these are **not** resource loads. The authoritative check is
`dashboard_build_test.rb#test_no_external_resource_loads_anywhere_in_build`
(green in A2): no `fetch`/`XHR`/`import()` of http(s) URLs, no remote `@import`, and
every URL literal is on the allowlist (w3.org namespaces, svelte.dev error docs,
tailwindcss.com license). `git status --porcelain` clean except the new planning
artifacts below.

## B. Real browser visual verification (PO gate D-06)

Environment: browse relay `paired-offline` (checked `mcp__browse__status` first) →
sanctioned fallback: local Python `playwright.sync_api` + headless Chromium
(`chromium_headless_shell-1259`) at 1440×960 against
`http://100.144.94.151:18080/monitor`.

Harness (test-only Docker job, tailscale bind worked — no 127.0.0.1 fallback needed):

```
$ docker run --rm -d -p 100.144.94.151:18080:18080 -v "$PWD":/repo -w /repo ruby:3.3 \
    sh -c "gem install --no-document rack rackup webrick >/dev/null && ruby -Ilib test/support/visual_harness.rb"
$ curl -s 'http://100.144.94.151:18080/metrics?limit=100'   # JSON snapshot ok
$ curl -sN --max-time 2 http://100.144.94.151:18080/metrics/stream   # "event: snapshot"
$ curl -s -o /dev/null -w '%{http_code}' http://100.144.94.151:18080/monitor   # 200
```

All 17 required captures (`01-dark-live-idle.png` … `17-light-theme-persisted.png`,
plus supplementary `09b-requests-filtered.png`) are in `captures/` with per-capture
fresh-DOM evidence and inline references in `02-CAPTURE-LOG.md`; **all 18 PNGs were
re-captured at 22:28 UTC against the fixed `85054ea` build** (busy/idle drops states
reflect the fix). Driver: `captures/capture_run.py` (test-only scratch; retained as
procedure evidence, safe to delete). Result: **54 checks, 54 PASS, 0 FAIL** (full
list in `02-CAPTURE-LOG.md`; the two checks that failed at `0f5f1ef` — drops toggle
pause/hide and reload persistence — now pass).

Per-state verification highlights (all fresh DOM reads, not action returns):

- Badges exactly `Live (SSE)` / `Polling (2 s)` / `Stale — retrying` / `Offline` /
  `Connecting…` in the right modes; `.dimmed` wrapper computed opacity 0.7 for
  stale/offline; snapshot kept (not cleared) in polling/stale/offline.
- Decode rows: `pieces / —` (or `— pieces / —` before any piece), never tok/% for
  pieces; live tok/s `—` during decode; decode progressbar has **no** `aria-valuenow`
  and `aria-valuetext` includes "percentage unavailable"; prefill progressbar has
  `aria-valuenow` (PM decision 2 honored).
- Drops: running/visible while busy; toggle-off → paused/hidden PASS; reload
  persistence PASS (V-1 fixed at `85054ea`).
- bits-ui Tabs: `role=tablist`, Live/Requests/Stats, ArrowRight/End/Home move
  selection, panels swap (`hidden` on inactive).
- Requests: error row `row-error` + danger `ERROR` badge + `RuntimeError` + sr-only
  "(request failed with …)"; finish=error filter narrows 4→1; search narrows further.
- Stats: populated vs zero-data (fresh reset) both correct; finish counts card present.
- Reduced motion (`reduced_motion='reduce'`): wave animations `none`/0.01 ms,
  `.level` transition `none`, drops hidden — tween/crossfade skipped.
- Theme: toggle works both directions; light persists after reload (17); dark default.
- `—` placeholders visible in every null-field state; no forbidden cache/park/
  cold-cause text on screen in any capture; AA-legible in dark and light.
- Zero console errors/pageerrors on every page/context (excluding harness-injected
  503/500 resource messages from `mode=closed|fail` and favicon).

Harness artifacts encountered (not UI defects, documented in CAPTURE-LOG):
`/__harness/state` without a preceding `/__harness/reset` re-emits fixed harness
request ids → duplicate `{#each}` key → `each_key_duplicate` crash; the driver always
resets first per §11 ("into a fresh middlewares").

## Requirement-by-requirement traceability

| Source | Requirement | Status | Evidence |
|---|---|---|---|
| PLAN D-1/§2 | Committed static build under `lib/citri/dashboard/build`, refs resolve | PASS | A1 zero-diff rebuild; `dashboard_build_test` tree invariant green |
| PLAN D-3/§4 | Header `Citri Monitor`, tabs, single sr-only live region, footer | PASS | captures 01–08; `+page.svelte:59,70`; build test header assert |
| PLAN D-4/§7 | Lemon SVG, phase colors, drops only when busy+enabled, progressbar attrs (decode indeterminate) | PASS | captures 02–05, 16; decode attrs PASS; drops toggle + persistence PASS at `85054ea` (V-1 fixed) |
| PLAN D-5/§5 | Three views (Live indicators/WIP, Requests table, Stats) | PASS | captures 01–11; filter/search/tab assertions |
| PLAN D-6/§8 | Tween + phase crossfade, reduced-motion skip | PASS | capture 16 (animations none/0.01 ms); tween unit-tested in derive.test |
| PLAN D-7/§9 | Transport state machine connecting/live/polling/stale/offline | PASS | captures 12–15; live.test.js 20+ cases green; offline via context.set_offline |
| PLAN D-8/§10 | Node tests (no framework) + Ruby build test in Docker | PASS | 43/43 node; 55 runs/785 assertions ×2 |
| PLAN §10 | Negative assertions (no forbidden fields; pieces never tok/%) | PASS | A4 greps; build test FORBIDDEN list; captures |
| UI-SPEC §1/§2 | Tokens, AA contrast, typography both themes | PASS | captures 01/06/13/15 visual inspection; tokens AA-checked at design |
| UI-SPEC §3 | Field mapping per contract §6.1 (no fabricated values) | PASS | decode `—`, cache usage 0-denominator `—`, drafts; capture 03/11 |
| UI-SPEC §8 / D-06 | 17 browser captures, both themes, placeholders, no fabrication | PASS | `02-CAPTURE-LOG.md`; 54/54 checks at `85054ea` |
| Contract §6.1 | Snapshot shape acceptance/validation | PASS | live.js isSnapshot + live.test.js malformed-ignored case |
| 02-SECURITY.md | PASS (F1/F2 fixed at cfde075; F4/F5 info only) | PASS | referenced; re-verified no external loads (A4) |
| 02-REVIEW.md | APPROVE at cfde075; nits N1–N5 non-gating | PASS | referenced below |

## Non-blocking residuals

- Review nits **N1–N5** (02-REVIEW.md): prefill label wording vs PM decision; Stats
  drafts layout deviation; in-flight poll not aborted on `visibilitychange`;
  offline→online without snapshot lands `polling` not `connecting`; test-name drift.
  All documented non-gating; none observed to misbehave in captures.
- Security info **F4** (six lockfile entries lack `integrity`) and **F5** (harness
  binds 0.0.0.0 and serves `/__harness/*` — test-only, never packaged, verified by
  gem spec file list). Accepted risks per 02-SECURITY.md.
- **Stale-on-silence ceiling** (PLAN §9 / risk 1): a silently-hung SSE stream is only
  caught by EventSource error; no client silence timer by design. Documented ceiling,
  upgrade path = server heartbeat (Phase 1 contract change + PO approval).
- Harness hardening suggestion (new, non-gating): give `HarnessEngine`/`populate`
  unique request ids per invocation so mid-session state switches without reset can't
  produce duplicate `{#each}` keys.

## V-1 fix verification (re-verification at `85054ea`)

- `85054ea` diff: `frontend/src/routes/+page.svelte:85` `{dropsEnabled}` →
  `dropsEnabled={drops}`; new `frontend/test/page-v1.test.js` regression pin.
- npm test 43/43 (was 42/42); Docker suite unchanged 55/785 ×2; build zero diff.
- Browser (fresh computed-style reads): drops toggle off while prefill-busy →
  `#drops-group` `--drop-state: paused; visibility: hidden`; reload → switch
  `aria-checked="false"` and drops stay hidden. Both checks PASS; all 18 PNGs
  re-captured against the fixed build.

## PO handoff checklist

- [x] **V-1 fixed** at `85054ea` (`+page.svelte:85` + regression pin); build
      reproducible; captures re-run 54/54 PASS.
- [ ] Upstream issue/PR noting V-1 found-in-verification and fixed (repo convention:
      Gitea origin + GitHub mirror).
- [ ] `git push` / tag / release — PM does not push; PO gate.
- [ ] CachyOS live-engine verification: serve the gem against the real engine on
      CachyOS and spot-check live/polling behavior outside the harness.
- [ ] Final PO visual sign-off on `captures/` (17 captures + 09b, fixed build).

## Cleanup

Harness Docker job stopped after captures (`docker stop citri-visual-harness`).
Scratch files: `captures/capture_run.py` + `captures/capture_results.txt` retained as
test-only evidence of the procedure (inside the captures dir, not packaged); no
production code, build output, sketches, or git state touched.