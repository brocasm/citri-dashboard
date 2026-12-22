# Phase 1 Verification (`01-VERIFY.md`)

Date: 2026-12-22 · Verifier: `gsd-verifier` (omniroute/combo-coding-local, delegated,
read-only on production code; no commits, no pushes by verifier) ·
Verified ref: `main` @ `2a2d0a8`; production code (`lib/`, `test/`, gemspec,
Gemfile, Rakefile, `examples/`) byte-identical to `1467a33` (verified with
`git diff --stat 1467a33..HEAD -- lib test Gemfile Rakefile citri-dashboard.gemspec
examples` → empty). HEAD commits after `1467a33` are planning/docs only.

## Verdict: PASS

Twice-run Docker suite GREEN at the exact expected counts (42/483/0/0/0) on both
runs; `gem build` succeeds with the exact expected file list and leaves no artifact;
`ruby -c` clean on all 23 Ruby files; wire-contract spot checks against contract §6
all match; no push/tag/release/upstream publication occurred; upstream draft
remains NOT PUBLISHED.

**N/A for Phase 1 (recorded explicitly per 01-PLAN §Artifact order):**
ui-phase N/A, sketch N/A, browser/visual verification N/A (backend-only;
light/dark + busy/generating captures are Phase 2 work). No live Citri engine
verification in Phase 1 (PO gate, see checklist below).

## 1. Twice-run Docker test protocol (exact command from 01-PLAN §Verification)

Command, run twice consecutively from repo root on `main` @ `2a2d0a8`:

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

Run 1 (raw tail):

```text
Successfully installed minitest-5.25.5
Successfully installed rake-13.4.2
Successfully installed rack-3.2.9
Successfully installed rackup-2.3.1
Successfully installed webrick-1.9.2
42 runs, 483 assertions, 0 failures, 0 errors, 0 skips
```

Run 2 (raw tail):

```text
Successfully installed minitest-5.25.5
Successfully installed rake-13.4.2
Successfully installed rack-3.2.9
Successfully installed rackup-2.3.1
Successfully installed webrick-1.9.2
42 runs, 483 assertions, 0 failures, 0 errors, 0 skips
```

Gate check: **42 runs / 483 assertions / 0 failures / 0 errors / 0 skips on both
runs — matches the required 42/483/0/0/0** and the counts recorded by
`01-REVIEW.md` and the `01-SECURITY.md` re-audit. Method census:
`recorder_test.rb` 18 + `middleware_test.rb` 15 + `sse_test.rb` 9 = 42.
`gem install` succeeded on network each run (no blocked-report needed); rack
3.2.9 pulled both times, as in prior artifact runs.

## 2. Gem build and packaging

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  'gem build citri-dashboard.gemspec --output /tmp/citri-dashboard.gem && gem spec /tmp/citri-dashboard.gem files'
```

Raw result (warnings are the expected pre-publication ones: no homepage,
open-ended dev deps — PO amends metadata at release per 01-PLAN Decision 2):

```text
  Successfully built RubyGem
  Name: citri-dashboard
  Version: 0.1.0
  File: citri-dashboard.gem
---
- LICENSE
- README.md
- lib/citri/dashboard.rb
- lib/citri/dashboard/middleware.rb
- lib/citri/dashboard/recorder.rb
- lib/citri/dashboard/version.rb
```

Packaged list is exactly `lib/**/*.rb` + `LICENSE` + `README.md`: no `docs/`,
`examples/`, test files, or lockfile leakage (Decision 2). The built gem was
written to the container's ephemeral `/tmp` (destroyed with `--rm`); artifact
removal confirmed: `find . -name '*.gem' -not -path './.git/*'` → **0 files**,
`git status --short` clean after build.

## 3. Syntax sweep (`ruby -c`)

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  'find lib test examples -name "*.rb" -print0 | xargs -0 -n1 ruby -c'
docker run --rm -v "$PWD":/src -w /src ruby:3.3 ruby -c examples/config.ru
```

All 22 `lib`+`test` `.rb` files plus `examples/config.ru` → every file
`Syntax OK` (23/23). No warnings, no failures.

## 4. Wire-contract spot checks (contract §6, real probes)

Executed as real Rack probes inside Docker `ruby:3.3` (rack 3.2.9) against the
merged `main` code. The probe script lived outside the tracked tree
(`.worktrees/`, git-ignored) and was deleted after the run; no scratch files
remain in the repo (`git status --short` empty).

### 4a. `GET /metrics` / `HEAD` / non-GET (C §6.1, Decision 9)

Via `Rack::MockRequest` (raw output):

```text
GET /metrics: 200 ct=application/json; charset=utf-8 cc=no-store nosniff=nosniff
top keys: engine,finish_counts,live,requests,requests_kept,stats,time,totals
idle live: {"state"=>"idle", "busy"=>false, "id"=>nil, "elapsed_s"=>0.0,
 "prompt_tokens"=>0, "prompt_processed"=>0, "prompt_total"=>0,
 "max_output_tokens"=>nil, "output_pieces"=>0, "tok_s"=>0.0, "phase"=>nil, "park"=>nil}
HEAD /metrics: 200 ct=application/json; charset=utf-8 body_empty=true
POST /metrics: 405 allow=GET, HEAD
```

Matches C §6.1 idle example exactly: top-level key set exact, all 11 live keys
present with idle semantics (`tok_s` 0.0, `phase` null, `park` null), JSON
headers per Decision 9, HEAD empty body, non-GET 405 with `allow`.

### 4b. `GET /metrics/stream` SSE (C §6.4, Decision 10)

Via direct `middleware.call` + driven body (note: `Rack::MockRequest`'s body
adapter deadlocks the ConditionVariable writer loop when driven synchronously;
the shipped `test/sse_test.rb` covers this exact path deterministically with a
`FakeStream` — production code is unchanged since those tests passed twice):

```text
GET /metrics/stream: 200 ct=text/event-stream cc=no-cache xab=no nosniff=nosniff cl=nil
body callable=true each=false
frame0: "retry: 2000\n\n"
frame1 head: "event: snapshot\ndata: {\"engine\":{\"model\"" (bytes=762)
snapshot keys: engine,finish_counts,live,requests,requests_kept,stats,time,totals
POST /metrics/stream: 405 allow=GET
```

Matches C §6.4: headers exact (`text/event-stream`, `no-cache`,
`x-accel-buffering: no`, nosniff, no `content-length`), Rack 3 callable body
(`call` yes / `each` no), first frame `retry: 2000\n\n`, immediate complete
`event: snapshot` frame whose `data` is single-line JSON with the exact §6.1
key set, non-GET → 405 `allow: GET`.

### 4c. `/monitor` static hosting (Decision 11)

Via `Rack::MockRequest` with a tmpdir build root fixture (`index.html`,
`_app/immutable/app.abc123.js`):

```text
GET /monitor: 200 ct=text/html; charset=utf-8 cc=no-cache nosniff=nosniff
GET immutable: 200 cc=public, max-age=31536000, immutable
HEAD /monitor: 200
GET unknown: 404
GET traversal /monitor/../Gemfile: 404
```

`/monitor` → index.html with charset + `no-cache`; hashed immutable asset →
`public, max-age=31536000, immutable`; unknown → 404; traversal → 404.
Phase 1 note: default `build_root` (`lib/citri/dashboard/build`) is absent, so
the real `/monitor*` returns 404 until Phase 2 commits the build — expected
per 01-PLAN edge cases.

### 4d. Loopback Host guard (Decision 12)

```text
host_guard: example.org=400 missing=400 localhost=200 ipv6=200
 passthrough_health=200
```

`example.org` and missing Host → 400 on `/metrics`; `localhost` and
`[::1]:8080` accepted; `/health` with a non-loopback Host passes through
untouched to the inner app (200 from inner). Matches the 24-vector audit probe
in `01-SECURITY.md`.

## 5. Requirement-by-requirement traceability (01-PLAN Decisions + C §6)

| Requirement (01-PLAN) | Status | Evidence |
|---|---|---|
| D1 naming/require path, no `Citri::Metrics` alias | ✅ | `01-REVIEW.md` conformance row 1 (grep-verified); unchanged code at `1467a33` |
| D2 gemspec deps/ruby/filters, no lockfile, MIT | ✅ | §2 packaging output above; no `Gemfile.lock` in tree |
| D3 Recorder API, one observer, ArgumentError w/o observe, mutex+CV | ✅ | suite GREEN ×2; `test_initialization_registers_exactly_one_observer`, `test_middleware_registers_one_observer_and_requires_observe` |
| D4/D5 snapshot + entry schema C §6.1 exact | ✅ | §4a/§4b probe key sets exact; `test_helper.rb` exact-key assertions in every schema test |
| D6 event mapping (guards, phases, discard) | ✅ | `01-REVIEW.md` row 6; tests 5/9/10/11/12 of recorder suite |
| D7 numeric derivations/rounding/p95 | ✅ | `01-REVIEW.md` row 7; `test_stats_exclude_non_positive_and_empty_history_is_zeroed` |
| D8 query params + SSE ignores params | ✅ | `test_metrics_query_params_all_requests_and_limit`, `test_metrics_nested_limit_params_fall_back_to_default_cap`, `test_stream_default_snapshot_ignores_query_params` |
| D9 routing exact-match + passthrough + 405 w/o body read | ✅ | §4a probe; `test_exact_route_matching_and_passthrough`, `test_metrics_rejects_other_methods_without_reading_body` |
| D10 SSE transport (retry/frames/coalesce/keepalive/cleanup/cap) | ✅ | §4b probe; sse_test 1–9 incl. cap-503, disconnect cleanup, slow-subscriber |
| D11 static hosting + traversal guard + cache/MIME policies | ✅ | §4c probe; `test_monitor_serves_static_build`, `test_monitor_rejects_traversal_and_dot_segments`, symlink + null-byte audit tests |
| D12 loopback Host guard | ✅ | §4d probe; `test_loopback_host_check`; 24-vector audit re-run in `01-SECURITY.md` |
| D13 whitelist/sanitization, no content leakage | ✅ | `test_poisoned_fields_are_whitelisted_sanitized_and_capped`, `test_metrics_json_contains_no_prompt_content_or_unknown_keys`; audit T2 |
| D14 waves/worktrees, serial merge | ✅ | `git worktree list` shows only main checkout; RED→GREEN commit chain in `01-REVIEW.md` |
| D15 upstream draft NOT published | ✅ | §6 below |
| C §6.1 JSON schema | ✅ | §4a; idle live matches plan example verbatim |
| C §6.4 SSE schema | ✅ | §4b; `retry: 2000`, single `snapshot` event, single-line data |
| Suite green twice on merged main | ✅ | §1 |
| `ruby -c` clean; gem builds; no `.gem` in repo | ✅ | §2, §3 |
| ui-phase / sketch / browser verification N/A | ✅ recorded | header of this file |

## 6. Publication / hygiene confirmation

- `git remote -v` → **empty** (no remote configured; push impossible and not attempted).
- `git tag -l` → **empty**; no release, no deploy performed.
- `git worktree list` → only the main checkout (`2a2d0a8 [main]`); wave worktrees removed per plan.
- No upstream issue/PR published; no `citri-core` patch applied (research tree untouched).
- `docs/upstream-cache-session.md` header confirms:
  "**STATUS: NOT PUBLISHED — PO GATE.** … Nothing in this document has been sent
  upstream or applied to `citri-core`."
- Working tree clean after all verification steps (`git status --short` empty);
  verifier made **zero commits** and modified **no production code**.

## 7. Non-blocking residuals (carried from 01-REVIEW / 01-SECURITY)

All are documented, INFO/NIT-level, and explicitly not merge conditions:

1. **F4/INFO** — `recorder.rb:107` `warn` embeds raw `e.message` (log-only,
   loopback). Optional hardening: sanitize with `string_value(e.message, 200)`.
2. **F5/INFO** — unknown events still bump `@version` → redundant (throttled)
   SSE frames. Harmless for a loopback observability endpoint.
3. **F6/INFO** — immutable cache policy matched on undecoded path; percent-encoded
   `/immutable/` spellings get `no-cache` (under-caching, fails safe). Revisit
   with Phase 2 asset pipeline.
4. **F7/NIT** — Rack::Files' own 404/304 lack `x-content-type-options: nosniff`
   (constant server-authored content).
5. **Subscriber-slot leak ceiling** — slot held if a server never invokes the
   body; bounded by `max_subscribers: 8`, documented planned ceiling.
6. **Review nits** (~−8 lines): `Integer(limit, exception: false)` shrink,
   inline single-caller `json_response`, `find_prior` one-liner, `.gitignore`
   `*.gem`. Quality-only, no action required for Phase 1.

## 8. PO handoff checklist (all PO-owned gates, not done in Phase 1)

- [ ] Publish upstream issue + open PR to `kazuho/citri` from
      `docs/upstream-cache-session.md` (draft issue C §8.3 + minimal patch C §8.4).
- [ ] Push `main` (incl. this artifact set) to remote; merge decisions; tag;
      release; deploy — none performed by PM/verifier.
- [ ] Live engine verification on CachyOS: real `/v1/completions` with observe
      events, SSE against actual rackup/WEBrick, engine envelope values
      (C §6.1 field values), `/monitor` serving after Phase 2 build.
- [ ] Gemspec publication metadata (homepage/authors) amended at release time.
- [ ] Accept Phase 1 verify+review and proceed to Phase 2 (SvelteKit UI:
      UI-SPEC, sketch, visual light/dark + busy/generating captures).

---

*Verifier statement: all commands above were executed against `main` @ `2a2d0a8`
on 2026-12-22 in this session; raw outputs are quoted verbatim. No production
code was edited, no commits were made by the verifier, nothing was pushed.*