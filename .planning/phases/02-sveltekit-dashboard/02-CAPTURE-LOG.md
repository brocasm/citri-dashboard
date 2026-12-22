# Phase 02 — CAPTURE LOG (PO visual gate D-06)

Date: 2026-12-22 · Verifier: `gsd-verifier` (`omniroute/combo-coding-local`) ·
HEAD under test: `85054ea` (re-verification after V-1 fix; initial run at `0f5f1ef`
found defect V-1 — see "Defect" section, now FIXED)

## Method

- Browse relay was `paired-offline` at verification time (`mcp__browse__status`:
  `connected: false, pairingState: "paired-offline"`), so captures were taken with the
  sanctioned fallback: local Python `playwright.sync_api` driving headless Chromium
  (`chromium_headless_shell-1259`) — test-only verification, equivalent to a real browser.
- Harness: test-only Docker job (plan §11), tailscale bind succeeded:
  `docker run --rm -d -p 100.144.94.151:18080:18080 -v "$PWD":/repo -w /repo ruby:3.3
  sh -c "gem install --no-document rack rackup webrick >/dev/null && ruby -Ilib test/support/visual_harness.rb"`
  serving the real `Citri::Dashboard::Middleware` + `HarnessEngine` on
  `http://100.144.94.151:18080/monitor`.
- Driver: `captures/capture_run.py` (test-only scratch script, removed after the run;
  full check output preserved below and in `02-VERIFICATION.md`). Every action was
  followed by a fresh DOM read (badge text, progressbar attributes, computed styles,
  row counts), never just the action's return value. Console + pageerror listeners
  ran on every page/context.
- Viewport 1440×960. State changes go through `/__harness/reset` +
  `/__harness/state?name=…` per §11 ("into a fresh middlewares").

## Harness notes (not UI defects)

- Re-emitting `/__harness/state` **without** `/__harness/reset` re-emits the harness's
  fixed request ids (`chatcmpl-dddd…` twice) into one recorder history; the Requests
  table then crashes on a duplicate `{#each}` key (`each_key_duplicate` console error,
  Svelte 500 fallback). This is a harness test-data artifact (fixed ids, §11 specifies
  fresh middleware per state), not production behavior — real engine ids are unique.
  The driver always resets first. Worth a harness hardening note for future phases.
- `mode=closed` / `mode=fail` produce expected `Failed to load resource: 503/500`
  console entries (transport fault simulation); excluded from the zero-console-error
  check as intentional.

## Defect V-1 — FIXED at `85054ea` (was gating at `0f5f1ef`)

**V-1 (functional) — Juice-drops toggle never paused/hid the drops and did not
persist its visual state.** `frontend/src/routes/+page.svelte:85` passed
`{dropsEnabled}` — the **imported function** from `#lib/prefs.js` (always truthy) — to
`LiveView` instead of the reactive `let drops = $state(true)` (line 26). Observed at
`0f5f1ef` (reproduced across 4 independent runs, mouse click and keyboard Enter):

- Clicking the switch flipped `aria-checked` and wrote
  `localStorage['citri-dashboard.drops.enabled']='false'`, but `#drops-group` stayed
  `--drop-state: running; visibility: visible` indefinitely while busy (>2.4 s checked).
- After reload the switch re-rendered `aria-checked="true"`, losing the visual
  preference.
- PLAN §11 capture-5 requirement "drops toggle off pauses/hides drops and persists
  after reload" failed (2 checks).

**Fix (`85054ea`):** `frontend/src/routes/+page.svelte:85` `{dropsEnabled}` →
`dropsEnabled={drops}`, plus regression pin `frontend/test/page-v1.test.js`
(RED→GREEN recorded by the fixer: headless-browser RED 2 FAIL → GREEN 0 FAIL).

**Re-verification at `85054ea`:** full 54-check browser run re-executed against the
fixed build — `drops toggle off -> paused/hidden while busy` **PASS**, `drops toggle
persists after reload (off)` **PASS**. All 18 PNGs re-captured at 22:28 UTC against
the fixed build (busy/idle drops states reflect the fix).

## Captures (17 required + 1 supplementary)

| # | File | State | Key DOM evidence (fresh read) |
|---|------|-------|-------------------------------|
| 01 | `captures/01-dark-live-idle.png` | dark, live, idle | badge `Live (SSE)`; `— / — tokens`, `— pieces / —`, mean `—` placeholders visible |
| 02 | `captures/02-dark-live-prefill.png` | dark, live, prefill (busy) | badge `Live (SSE)` + `prefill`; prefill progressbar has `aria-valuenow`; drops `running`/visible while busy; toggle off → paused/hidden PASS; persists after reload PASS (V-1 fixed) |
| 03 | `captures/03-dark-live-decode-writing.png` | dark, live, decode writing | `WRITING` badge; decode row `pieces / —` with live tok/s `—`; progressbar no `aria-valuenow`, `aria-valuetext` contains "percentage unavailable" |
| 04 | `captures/04-dark-live-decode-thinking.png` | dark, live, decode thinking | `thinking` phase; same decode honesty attrs |
| 05 | `captures/05-dark-live-decode-tool-call.png` | dark, live, decode tool_call | `tool call` phase badge; decode row pieces / — |
| 06 | `captures/06-light-live-idle.png` | light, live, idle | `data-theme="light"`; AA-legible badges; `—` placeholders visible |
| 07 | `captures/07-light-live-prefill.png` | light, live, prefill | light persists across reload + busy |
| 08 | `captures/08-light-live-decode-writing.png` | light, live, decode writing | light persists; decode pieces / — |
| 09 | `captures/09-dark-requests-error-row.png` | dark, Requests, error row | `ERROR` danger badge + `RuntimeError` class + sr-only "request failed with …"; 4 rows |
| 09b | `captures/09b-requests-filtered.png` | dark, Requests, filter=error + search | finish filter narrows 4→1 row; search narrows further |
| 10 | `captures/10-dark-stats-populated.png` | dark, Stats populated | Cumulative totals / Distributions / Finish counts cards with real numbers |
| 11 | `captures/11-dark-stats-zero-data.png` | dark, Stats zero-data (fresh reset) | all `—` placeholders, finish counts 0 |
| 12 | `captures/12-polling-badge.png` | dark, mode closed | badge `Polling (2 s)`; last good snapshot kept |
| 13 | `captures/13-stale-badge-dimmed.png` | dark, closed+fail | badge `Stale — retrying`; `.dimmed` wrapper computed opacity 0.7; snapshot kept |
| 14 | `captures/14-offline-badge.png` | dark, context.set_offline(True) | badge `Offline`; snapshot dimmed |
| 15 | `captures/15-connecting.png` | dark, mode delayed + reload | badge `Connecting…` captured <5 s after load; all `—` placeholders |
| 16 | `captures/16-reduced-motion.png` | `reduced_motion='reduce'`, writing | wave animations `none`/0.01 ms; `.level` transition `none`; drops hidden |
| 17 | `captures/17-light-theme-persisted.png` | light after reload | light stays light (`data-theme="light"` persisted in localStorage) |

![01 dark live idle](captures/01-dark-live-idle.png)
![03 dark live decode writing](captures/03-dark-live-decode-writing.png)
![06 light live idle](captures/06-light-live-idle.png)
![09 dark Requests error row](captures/09-dark-requests-error-row.png)
![09b requests filtered](captures/09b-requests-filtered.png)
![13 stale badge dimmed](captures/13-stale-badge-dimmed.png)
![15 connecting](captures/15-connecting.png)
![17 light theme persisted](captures/17-light-theme-persisted.png)

## Interaction assertions (fresh DOM reads)

- bits-ui Tabs: `role=tablist` with tabs `Live/Requests/Stats`; ArrowRight → Requests
  selected, End → Stats, Home → Live (automatic activation); panel `data-value`
  matches selection; other panels `hidden`. PASS
- Requests filter `error` narrows rows 4→1; search `chatcmpl-dddd` narrows further;
  error row: `row-error` class, danger `ERROR` badge, `RuntimeError` visible,
  sr-only "(request failed with …)" present. PASS
- Decode rows always `pieces / —`, never tok/% for pieces; live tok/s `—` during
  decode; decode progressbar: no `aria-valuenow`, `aria-valuetext` includes
  "percentage unavailable"; prefill progressbar has `aria-valuenow`. PASS
- Drops visible/running while busy; toggle off → paused/hidden: PASS; reload
  persistence of the visual state: PASS (V-1 fixed at `85054ea`).
- Theme toggle + reload persistence both directions: PASS.
- No forbidden cache/park/cold-cause text anywhere on screen: PASS.
- AA contrast legibility in dark and light (badge/text on cards): PASS by visual
  inspection of 01/06/13/15 (tokens were AA-checked at UI-SPEC §1 design time).
- Zero console errors / pageerrors (excluding harness-injected 5xx resource messages
  and favicon): PASS.

## Full check output (final run at `85054ea`, 54 checks, 0 FAIL)

```
PASS  01-dark-live-idle: badge=Live (SSE)
PASS  01-dark-live-idle: dark theme
PASS  01-dark-live-idle: em-dash placeholders visible
PASS  01-dark-live-idle: no forbidden cache/park text
PASS  02-dark-live-prefill: badge Live (SSE)
PASS  02-dark-live-prefill: prefill progressbar has aria-valuenow
PASS  02-dark-live-prefill: drops running while busy
PASS  02-dark-live-prefill: phase badge warning/busy
PASS  02-dark-live-prefill: drops toggle off -> paused/hidden while busy
PASS  02-dark-live-prefill: drops toggle persists after reload (off)
PASS  03-dark-live-decode-writing: decode row shows pieces / —
PASS  03-dark-live-decode-writing: decode row never shows tok or % for pieces
PASS  03-dark-live-decode-writing: decode progressbar has no aria-valuenow
PASS  03-dark-live-decode-writing: decode aria-valuetext includes "percentage unavailable"
PASS  03-dark-live-decode-writing: live tok/s shows — during decode
PASS  03-dark-live-decode-writing: drops running while decoding
PASS  04-dark-live-decode-thinking: decode pieces / — visible
PASS  04-dark-live-decode-thinking: thinking progressbar no valuenow + valuetext
PASS  05-dark-live-decode-tool-call: tool call phase shown
PASS  05-dark-live-decode-tool-call: decode pieces / — visible
PASS  06-light-live-idle: light theme applied
PASS  06-light-live-idle: em-dash placeholders visible
PASS  07-light-live-prefill: light theme persists across reload+busy
PASS  07-light-live-prefill: prefill busy badge
PASS  08-light-live-decode-writing: light theme persists
PASS  08-light-live-decode-writing: decode pieces / — visible
PASS  17-light-theme-persisted: light stays light after reload
PASS  09-dark-requests-error-row: bits-ui Tabs role=tablist with Live/Requests/Stats
PASS  09-dark-requests-error-row: ArrowRight moves selection to Requests
PASS  09-dark-requests-error-row: End key selects Stats
PASS  09-dark-requests-error-row: Home key selects Live
PASS  09-dark-requests-error-row: error row visible (row-error)
PASS  09-dark-requests-error-row: RuntimeError shown in error class cell
PASS  09-dark-requests-error-row: danger badge on error row finish
PASS  09-dark-requests-error-row: sr-only request-failed text present
PASS  09-dark-requests-error-row: finish=error filter narrows rows
PASS  09-dark-requests-error-row: search narrows rows further
PASS  10-dark-stats-populated: stats cards present
PASS  10-dark-stats-populated: finish counts card present
PASS  11-dark-stats-zero-data: zero data shows em-dash placeholders
PASS  12-polling-badge: badge Polling (2 s)
PASS  12-polling-badge: snapshot data kept while polling
PASS  13-stale-badge-dimmed: badge Stale — retrying
PASS  13-stale-badge-dimmed: snapshot dimmed (.dimmed)
PASS  13-stale-badge-dimmed: dimmed opacity ~0.7
PASS  14-offline-badge: badge Offline
PASS  14-offline-badge: snapshot dimmed while offline
PASS  15-connecting: badge Connecting…
PASS  15-connecting: em-dash placeholders in connecting
PASS  16-reduced-motion: prefers-reduced-motion: reduce active
PASS  16-reduced-motion: waves animation disabled under reduced motion
PASS  16-reduced-motion: drops paused/hidden under reduced motion
PASS  16-reduced-motion: .level transition disabled under reduced motion
PASS  console: zero console errors/pageerrors

54 checks, 0 FAIL
```

All 54 checks PASS at `85054ea`. The two checks that failed at `0f5f1ef` (drops
toggle pause/hide + reload persistence) now pass after the V-1 fix.
