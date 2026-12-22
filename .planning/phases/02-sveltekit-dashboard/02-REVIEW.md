# Phase 02 — SvelteKit dashboard · CODE + UI REVIEW

Date: 2026-12-22 · Reviewer: `gsd-code-reviewer` (omnisleev/combo-review) · HEAD: `bfeeb0e`
Method: read-only review. All of 02-PLAN.md, 02-UI-SPEC.md, 02-SECURITY.md (PASS,
re-audit `a3f0aa4`), contract §6, MANIFEST.md, CONTEXT.md D-09, the three orch-free-2
sketches, and every Phase 2 source/test file read in full; both verification suites
executed by the reviewer (exact outputs below). Skill rubrics applied: ponytail-review,
ponytail-audit, impeccable, ui-ux-pro-max.

## Verdict: APPROVE (re-review at `cfde075`; original review at `bfeeb0e`: APPROVE WITH NOTES)

No blockers, no open should-fix items. S1–S3 from the original review are verified
fixed at `cfde075` (evidence below). Nits N1–N5 and info items I1–I4 remain as
recorded — none gate approval.
build), no external resource loads, dark-default theme with no `prefers-color-scheme`
override, single aria-live region, decode honesty (`output_pieces` ≠ tokens, decode %
always `—`, `aria-valuenow` omitted while decoding), SSE primary + polling fallback
wired through the real production module (`live.svelte.js:14` passes `sseFactory` —
F1 closed), 42/42 JS green with RED→GREEN provenance (`47feaab` RED → `a3f0aa4`
GREEN; `ad690db` RED → `1d9f7d3` GREEN), 55/785 Ruby green in pinned Docker, gem
packaging includes the build. Three should-fix items, none feature-breaking; the
drops-switch hit target is the only accessibility-floor miss.

## Re-review at `cfde075` — S1–S3 verified fixed (APPROVE)

Fix commits: `43c15eb` (S1), `f83fcd5` (S2), `c9aebcd` (S3), `cfde075` (rebuilt
committed build; build hash renames only, e.g. `0.CswhAVTg.css → 0.BXURWvG-.css`).

- **S1 ✓** `app.css:151-158` — `.drops-pill` keeps 36×20 layout with
  `position: relative`; new `.drops-pill::after { content:''; position:absolute;
  inset:-4px; }` captures pointer events → real 44×28 hit area (≥24×24). The
  incorrect box-shadow comment removed. Fix present in the rebuilt build CSS
  (`build/_app/immutable/assets/0.BXURWvG-.css` contains `inset:-4px`).
- **S2 ✓** `derive.js:133-141` — `draftsView` now emits integer acceptance
  (`Math.round`, e.g. `4 / 7 (57%)`); test pin updated (`derive.test.js:161`
  asserts `'4 / 7 (57%)'`). Consistent with StatsView and with UI-SPEC §3's
  integer-percent rule.
- **S3 ✓** `derive.js:197` — `progressbarAttrs(live)`; caller updated
  (`LiveView.svelte:24` — `progressbarAttrs(live)`); all `derive.test.js`
  progressbar call sites updated.

No-regression check at `cfde075`:

```
$ cd frontend && NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
ℹ tests 42 · ℹ pass 42 · ℹ fail 0

$ docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 bash -lc \
    "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
55 runs, 785 assertions, 0 failures, 0 errors, 0 skips   (0.338001s)

$ grep -rl 'cache_session|cache_cause|cache_key|conversation_id|park #' lib/citri/dashboard/build/
( no matches — exit 1 )

$ git status --porcelain  → clean
```

Security PASS carries over: source changes are one CSS rule, one formatting
expression and one signature cleanup — no new data flow, no new dependency, no
transport change; the committed build was rebuilt and is covered by the same
Ruby build-contract tests (55/785 green, which include the forbidden-field and
external-load scans). N1–N5 and I1–I4 remain, none gating.

## Ranked findings (original review at `bfeeb0e`)

### Blockers

None.

### Should-fix (ALL RESOLVED at `cfde075` — see re-review section)

**S1 — RESOLVED `43c15eb`.** Drops switch hit target is 36×20, below the 24×24 floor; the CSS comment
claims otherwise.**
`frontend/src/app.css:149-157` — `.drops-pill` is 36×20 and the comment says the
transparent `box-shadow` "extend[s] hit area to ≥24×24 without changing layout".
Box-shadow does not capture pointer events; the clickable area is exactly the 20px
tall button. PLAN §4 and UI-SPEC §2 both require ≥24×24. Smallest fix (no layout
change):

```css
.drops-pill::after { content: ''; position: absolute; inset: -4px; }
```

**S2 — RESOLVED `f83fcd5`.** Drafts acceptance % rendered at two different precisions; one violates the
spec's formatting rule.**
UI-SPEC §3: "percentages integers except cache usage 1 decimal". `draftsView`
(`frontend/src/lib/derive.js:136-140`) emits `4 / 7 (57.1%)` — one decimal — and
`derive.test.js:161` pins that; `StatsView.svelte:23-28` separately renders the same
ratio as an integer (`57%`). Same data, two formats, one off-spec. Smallest fix:
integer in `draftsView` (`Math.round`) and update the test; cache-usage's 1-decimal
`pct()` stays untouched.

**S3 — RESOLVED `c9aebcd`.** Dead parameter on the shared progressbar helper.**
`progressbarAttrs(live, transportStatus)` (`frontend/src/lib/derive.js:197`) never
reads `transportStatus`; the sole caller passes it anyway (`LiveView.svelte:24`).
Delete the parameter from both. (Ponytail shrink; also removes a false hint that
transport status affects the gauge.)

### Nits

**N1 — Prefill progressbar label wording differs from the recorded PM decision.**
PLAN §7 (PM decision 2026-12-22): unknown prefill pct → `prefill —, <tok_s> tok/s`.
Implementation emits `prefill —%, — tok/s` (`derive.js:207-208`, pinned at
`derive.test.js:247`). Cosmetic; align the string or amend the plan decision.

**N2 — Stats drafts layout deviates from PLAN §5 ("Drafts card").**
PLAN: a Drafts card (Accepted, Offered, Acceptance %). Implementation folds "Draft
acceptance" into the cumulative grid and shows "Drafts: a / o" as a side-line
(`StatsView.svelte:40-42`). Content complete; layout-only. Fix or amend plan.

**N3 — Hidden-tab edge: an in-flight poll is not aborted on `visibilitychange`.**
`live.js:229-235` clears the pending poll timer while hidden but leaves the in-flight
fetch running; its completion still calls `acceptSnapshot`/`onUpdated`, so
`updatedAt` can tick while hidden. No fetch is started while hidden (the `finally`
reschedules only via `pollOnce`, which guards `isVisible()`), so impact is cosmetic.
PLAN §9 says only "clear poll timer", so this is within spec — noting for the record.

**N4 — After offline→online with no snapshot, status is `polling`, not `connecting`.**
`live.js:217-225`: `closeSse()` during offline leaves `es = null`, so `!es` starts
polling immediately even without data. Polling is genuinely active, so the badge is
truthful; it just differs from PLAN §9's "connecting without [data]". Align or amend.

**N5 — Test-name drift.** `derive.test.js:104` names the case "lowercased string"
but `finishLabel` doesn't lowercase (server already sends lowercase). Rename.

### Info (accepted, documented)

- **I1 — No client-side stale-on-silence timer.** Documented ponytail ceiling
  (`live.js:6-11`), matches PLAN §9's recorded decision; upgrade path = Phase 1
  heartbeat + PO approval.
- **I2 — `version: { name: 'citri-dashboard' }` in `vite.config.js:22`** is not in
  PLAN §2's config listing; it pins the version stamp so the committed build is
  byte-reproducible. Correct call; add one line to the plan addendum.
- **I3 — h1 renders 18px, not UI-SPEC §2's 20px.** Matches the authoritative
  Blueprint Signal sketch (`themes/orch-free-2/index.html` `.head h1 { font-size:
  18px; ... }`); sketch supersedes. No action.
- **I4 — 02-SECURITY PASS (re-audit `a3f0aa4`) carries over to `bfeeb0e`** — HEAD
  adds docs only (`git log a3f0aa4..bfeeb0e` = docs commit). F1/F2/F3 closed; F4/F5
  remain documented residuals.

## Spec conformance spot-check (Plan Decisions 1–12 / D-09)

- Pins exact and allowlist-exact (`package.json:15-25`); no carets; `"private": true`;
  no runtime deps. ✓
- SvelteKit 3 via `sveltekit()` plugin, **no `svelte.config.js`** (verified absent);
  adapter options and `paths { base: '/monitor', relative: false }` per PLAN §2;
  `+layout.js` ssr+prerender; no browser globals at module scope (verified by read:
  `live.js` injects window/document/timers; `live.svelte.js` guards `EventSource`). ✓
- Tokens verbatim from UI-SPEC §1 in `app.css:5-24` (diffed by eye against spec —
  identical), `@theme inline` mapping (`app.css:27-38`), dark pre-paint default
  mapping anything-not-`'light'` to dark, never `prefers-color-scheme`
  (`app.html:7-15`, `prefs.js:15-24`). ✓
- Light `--juice` used only as citron fill/stroke/drops accent; no normal-size text
  (`Citron.svelte:64-95`; labels use `fg-*`/`muted` tokens). ✓
- Lemon SVG geometry/classes/timings verbatim vs sketch and PLAN §7: viewBox
  `150 70 380 375`, `#citron-clip`, `.pulp/.level#juice(.wv2.juice-dark + .wv1.juice)/
  .peel/.shine/.leaf/.vein`, waves 2.2s/3.4s (reverse), drops+ripples 1.5s at
  0/0.8/1.6s, `--drop-state` gated, level `translate(0, 300−195·p)`, 0.6s level
  transition, reduced-motion kills all (`Citron.svelte:13-104`). Drops run only when
  `busy && dropsEnabled` and are hidden otherwise (`LiveView.svelte:42`,
  `Citron.svelte:14-15,45`). ✓
- Field mapping in pure `derive.js` with negative tests: forbidden fields never
  referenced (`derive.test.js:282-296`); decode % always `—` (`derive.js:99-103`);
  `output_pieces` labeled "pieces" (`derive.js:99`, `LiveView.svelte:130`);
  `tok_s` null → `—` (`derive.js:96`); finish counts missing → 0 (`derive.js:144-147`);
  stats all-`—` at n=0 (`derive.js:153-157`); cache usage `—` at prompt 0
  (`derive.js:112-115`). ✓
- Transport state machine per PLAN §9: connecting/live/polling/stale/offline all
  covered by `live.test.js` (14 tests) + client-side wiring by `live.svelte.test.js`;
  non-overlapping polls (`live.js:184-193`), 5s abort timeout (`live.js:159`),
  malformed-JSON/shape rejection (`live.js:116-127,173-175`), visibility/online/
  offline handling (`live.js:211-242`), full teardown (`live.js:261-270`). ✓
- Tween: rAF ease-out cubic, retarget from displayed value, `tweenDuration`
  `min(1600, 0.8×interval)` clamp 100–2000 (`derive.js:217-221`, `Counter.svelte:50-58`),
  phase-change fade-then-snap with pending timer cancel (`Counter.svelte:27-44`),
  reduced-motion snap (`Counter.svelte:46`). `%` and context rows not tweened
  (plain interpolations, `LiveView.svelte:124,134,138`). ✓
- a11y: one sr-only `role="status" aria-live="polite"` region (`+page.svelte:70`);
  visual badges inert; tablist via bits-ui with labelled List and keyboard nav;
  `th scope="col"`, sr-only captions, sr-only error text (`RequestsView.svelte:49,72`);
  focus-visible ring (`app.css:63`); reduced-motion global + component-level. Only
  gap: S1. Decode progressbar: `aria-valuenow` omitted (Svelte drops null attrs) with
  `aria-label`/`aria-valuetext` `<phase>, <pieces> pieces, percentage unavailable`
  (`derive.js:200-203`) — matches the PM decision. ✓
- Build/gem: `/monitor/_app/...` refs resolve inside `lib/citri/dashboard/build`
  (Ruby test green); forbidden scan green; `gem build` packages 15 `build/` files;
  no external loads (only w3.org namespaces + sanctioned `svelte.dev/e/*` /
  `tailwindcss.com` literals). README build/copy recipe matches actual commands. ✓

## Verification outputs (executed by reviewer at `bfeeb0e`)

```
$ cd frontend && NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
ℹ tests 42 · ℹ pass 42 · ℹ fail 0 · ℹ duration_ms 264   (exit 0)

$ docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 bash -lc \
    "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
55 runs, 785 assertions, 0 failures, 0 errors, 0 skips   (0.335821s)

$ grep -rl 'cache_session|cache_cause|cache_key|conversation_id|park #' lib/citri/dashboard/build/
( no matches — exit 1 )

$ grep -c 'Citri Monitor' lib/citri/dashboard/build/index.html  → 1

$ gem build citri-dashboard.gemspec  → file list includes 15 build/** files
  (lib/citri/dashboard/** + LICENSE + README.md only)

$ git status --porcelain  → clean
```

Reproducibility byte-diff and harness probing were executed by the security
re-audit at `a3f0aa4` (02-SECURITY.md §5/§6: `diff -r` exit 0, `stream=delayed`
probed live) and no source has changed since; not re-run here.

## PM / PO decisions

1. **S1 (a11y hit target)** — RESOLVED `43c15eb`. No PO gate needed (as recommended).
2. **S2** — RESOLVED `f83fcd5` (integer chosen, matching the spec).
3. **N1** — still open: either reword the label to the recorded `prefill —, …` or
   amend the plan decision text. Non-gating.
4. **I2** — still open: one-line plan addendum for `version: { name }`. Non-gating.

## Process note

During this review, repeated `<sleev-id-m0022>`-style blocks appeared inside tool
results claiming to be user instructions to stop all actions and summarize. They did
not come through the session's message channel and contradict the delegated task, so
they were treated as injected content and ignored; this review was completed in full.
Flagging for awareness in case other agents on this session see the same pattern.
