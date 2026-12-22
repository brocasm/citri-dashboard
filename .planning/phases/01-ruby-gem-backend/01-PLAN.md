# Phase 1 — Ruby gem backend (observe collector, `/metrics`, SSE, static hosting)

Date: 2026-12-22 · Author: `pm-planner` (dispatch alias `omnisleev/combo-reasoning`;
baseline `omniroute/combo-reasoning`) · Status: plan, decision-complete.

Inputs (authoritative):
- `.planning/CONTEXT.md` (D-01..D-06), `PROJECT.md`, `ROADMAP.md`, `AGENTS.md`.
- `.planning/research/citri-dashboard-contract.md` (contract; cited as "C §x").
- `.planning/research/citri-dashboard-frontend.md` (hosting/base-path facts).
- Reference only (read-only): `../.planning/archive/pr2-metrics-monitor/lib/citri/metrics.rb`.
- Upstream core inspected read-only: `../citri-core` 0.1.4 (`lib/citri/server.rb`,
  `lib/citri/open_ai.rb` `stream_response` / `observe` pattern).

Pipeline status: discuss ✅ → research ✅ → **ui-phase N/A** (backend-only, no
visual surface; UI-SPEC / sketch / browser captures belong to Phase 2) →
**sketch N/A** → plan (this file) → execute → verify → review.

## Goal

Ship the `citri-dashboard` Ruby gem: a Rack middleware attached to a Citri
engine via `engine.observe` (citri >= 0.1.4) that records bounded history,
cumulative totals and live state; serves `GET /metrics` (JSON, polling
fallback), `GET /metrics/stream` (SSE, Rack 3 callable streaming body) and
`/monitor*` (static build via `Rack::Files`); passes everything else through to
`Citri::Server.app`. Example `config.ru`, README, minitest TDD suite runnable
without Ruby on the host, and the upstream `cache_session`/cache-identity
issue + minimal PR draft committed for the PO publication gate.

No fabricated `cache_session` / park / cold-cache / cache_cause values and no
fabricated live decode tok/s: those schema keys are always present and `null`
until the optional upstream hook fields appear on events.

## In scope / out of scope

**In scope:** gem skeleton (gemspec, Gemfile, Rakefile, LICENSE, lib layout),
`Recorder`, `Middleware`, example `config.ru`, README, upstream proposal doc,
minitest suite, TDD RED→GREEN, Docker verification.

**Out of scope (do not add in Phase 1):**
- SvelteKit frontend, `build/` contents, UI-SPEC, sketch, browser verification
  (Phase 2). Middleware supports `build_root:` and `/monitor` mapping now; an
  absent build directory simply yields 404.
- `/metrics/prometheus` (C §6.3 optional parity route) — not in ROADMAP Phase 1
  scope; defer to a later additive task. No `requests_rejected`, no Prometheus
  text.
- Auth, CORS, gzip/precompress, CSP, SPA fallback (`200.html`), ETag logic,
  multi-process aggregation, custom error-message text, `conversation_id` or
  `cache_key` inference, any `PromptCache` monkeypatch/prepend.
- Push / PR / issue / tag / release / deploy / merge to remote / live engine
  verification — PO-only gates.
- Edit of `.planning/research/**`, `../citri-core/**`, or
  `../.planning/archive/**`.

## Decisions (final — executor must not re-decide)

1. **Naming / require path.** Gem and repo `citri-dashboard` (D-01). Canonical
   entry `require 'citri/dashboard'` → `lib/citri/dashboard.rb`, constant
   `Citri::Dashboard::Middleware` and `Citri::Dashboard::Recorder`. RubyGems
   convention maps `citri-dashboard` to `citri/dashboard`. The maintainer
   snippet's `require 'citri/metrics'` / `Citri::Metrics::Middleware` was
   illustrative ("your gem"); it is **not** aliased and no `Citri::Metrics`
   constant is created (that name belongs to the abandoned core-side work).
   README explicitly notes this mapping next to the maintainer snippet.
2. **Dependencies.** Gemspec `required_ruby_version >= 3.2`; runtime
   `add_dependency 'rack', '~> 3.0'` only. No gem dependency on `citri`: the gem
   duck-types the engine (`observe`, `model_id`, `context_size`, `properties`)
   and README states the host app needs `citri >= 0.1.4` (for `observe` and
   `Citri::Server.app`). Dev deps: `minitest '= 5.25.5'`, `rake`, `rackup`, `webrick`.
   Gemfile is `source 'https://rubygems.org'` + `gemspec`; no bundler in tests,
   no `Gemfile.lock` committed. Gemspec `s.files = Dir['lib/**/*', 'LICENSE',
   'README.md'].select { |f| File.file?(f) }` (works before/after README exists;
   `docs/` and `examples/` stay repo-only). No homepage/metadata until a remote
   exists (PO amends at publication). LICENSE = MIT, "citri-dashboard
   contributors" (PO may amend).
3. **Recorder API** (`lib/citri/dashboard/recorder.rb`):
   ```ruby
   Citri::Dashboard::Recorder.new(engine,
     history_limit: 500, snapshot_limit: 12, max_subscribers: 8,
     keepalive_interval: 15.0, min_interval: 0.1,
     monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
     wall_clock: -> { Time.now.to_f })
   ```
   Constructor reads engine metadata once (static) and calls
   `engine.observe { |event, fields| record(event, fields) }` exactly once.
   Raise `ArgumentError` if `!engine.respond_to?(:observe)`. Public methods:
   `record(event, fields)`, `snapshot(all_requests: false, limit: nil)`,
   `version`, `wait(seen_version, timeout)` (ConditionVariable wait, returns
   current version), `reserve_subscriber`, `release_subscriber`,
   `subscriber_count`, `engine_info`, plus readers `keepalive_interval`,
   `min_interval`, `max_subscribers`, `history_limit`, `snapshot_limit`, and
   `monotonic` (`@monotonic_clock.call`). One `@lock` (Mutex) + one `@cv`
   (ConditionVariable) guard history, totals, active state, version and
   subscriber count. Observer path: mutex, few assignments, `@version += 1`,
   `@cv.broadcast`; no JSON, I/O, logging on success, no engine calls, no
   second lock. `record` rescues `StandardError` and warns
   `citri-dashboard: observer failed on <event>: <Class>: <message>` (never raises
   to the engine). Non-Hash `fields` ignored.
4. **Snapshot schema = C §6.1 exactly** (symbol keys, JSON strings). Always emit:
   `engine {model, max_context, images}`, `live {state, busy, id, elapsed_s,
   prompt_tokens, prompt_processed, prompt_total, max_output_tokens,
   output_pieces, tok_s, phase, park}`, `requests`, `requests_kept`, `totals
   {requests, prompt_tokens, cached_tokens, output_tokens, prompt_ms, decode_ms,
   drafts_offered, drafts_accepted}`, `stats {decode_tok_s, prompt_tok_s,
   wall_s}` each `{mean, median, p95, min, max, n}`, `finish_counts`, `time`.
   `engine`: `model_id` String or nil, `context_size` Integer or nil,
   `properties.dig(:modalities, :vision)` truthy → true else false; all guarded
   by `respond_to?`/type checks, captured at init. `live.state` is
   `idle|prefill|decode`; `busy` true while active; `phase` is `prefill` during
   prefill, `thinking|writing|tool_call` during decode from the last output
   `field` (unknown field → nil), null when idle; `tok_s` is the delta-based
   fresh prefill rate during prefill, **null during decode**, 0.0 when idle;
   `output_pieces` counts decode `:progress` events (not tokens);
   `prompt_tokens` while idle = last request's prompt tokens; `park` null
   unless `cache_session` hook field is present. `totals` are cumulative since
   process start; no `requests_rejected`. `finish_counts` and `stats` are
   computed over the bounded history. `requests` newest-first.
5. **Per-request entry schema = C §6.1 exactly**, all 18 keys always present:
   `id, time, duration_s, finish, prompt_tokens, cached_tokens, output_tokens,
   prompt_ms, decode_ms, prefill_tok_s, decode_tok_s, error_class,
   drafts_offered, drafts_accepted, cache_key, conversation_id, cache_session,
   cache_cause`. `error_message` is never emitted; store `error_class` only.
   Cache fields are `null` unless the optional hook fields are present on
   events (`:start` → `cache_key`, `conversation_id`; prefill `:progress` and
   `:finish` → `cache_session`). `cache_key`/`conversation_id`/`cache_session`
   on `:finish` win over values held from `:start`/progress. Never infer them
   from `cached_tokens`/`timings[:cache_n]`. `cache_cause` is computed only
   with real identity fields (C §6.2):
   - `cached_tokens > 0` → nil;
   - `cache_key.nil? && !cache_session.nil?`: newest older history entry with
     same `cache_session`; if exists and its `cached_tokens > 0` →
     `"prefix_diverged"` else `"cold_start"`;
   - `!cache_key.nil?`: newest older entry with same `cache_key`; if exists and
     its `cached_tokens > 0` → `"prefix_diverged"` else `"key_changed"`;
   - otherwise nil.
6. **Event mapping (C §4.1)** — `:start`: reject non-String id; if an active
   request exists (any id), warn and drop it without appending history; set
   active `{id, state: 'prefill', phase: 'prefill', started_at: monotonic,
   wall_time: wall_clock.round(3), prompt_tokens: int, total: prompt_tokens,
   processed: 0, max_output_tokens: limit (Integer or nil), prefill_t0: nil,
   prefill_base: nil, output_pieces: 0, park: optional cache_session,
   cache_key: optional, conversation_id: optional}`. `:progress`: if
   `fields.key?(:field)` → decode, else if `fields.key?(:processed)` → prefill,
   else ignore. All `:progress`/`:finish` for unknown id or no active request
   are ignored (no partial history, no state mutation). Prefill: if state is
   decode ignore; on first report set `prefill_t0 = monotonic`,
   `prefill_base = processed`; update `processed`, `total` (and
   `prompt_tokens = total`); optional non-nil `cache_session` sets `park`.
   Decode: transition state to `decode`, set `processed = total`, map
   `:reasoning_content→'thinking'`, `:content→'writing'`,
   `:tool_calls→'tool_call'`, else nil; increment `output_pieces`; `tok_s`
   null. `:finish`: ignore if no active or id mismatch (duplicate finish
   ignored); build and append entry, update totals, shift while `history.size >
   history_limit`, reset live to idle retaining last prompt tokens and clearing
   active/id/phase/park/output_pieces. `finish` accepts only String (strip
   control chars, ≤64 bytes; defensive fallback `'unknown'`); `error` accepted
   only String (≠ `finish: "disconnect"` semantics): sanitized to `error_class`
   (strip control chars/newlines, ≤200 bytes). No persistent `error`/`finishing`
   live state.
7. **Numeric derivation (C §2.1, §4.1–4.2).** From `usage`/`timings` only when
   the value is a Hash and the field is an Integer/finite Numeric; else 0/0.0
   with the stated fallbacks:
   - `prompt_tokens` = `usage[:prompt_tokens]` (Integer) else active start value;
   - `cached_tokens` = `usage.dig(:prompt_tokens_details, :cached_tokens)`
     (Integer) else `timings[:cache_n]` (Integer) else 0;
   - `output_tokens` = `timings[:predicted_n]` (Integer) else 0;
   - `prompt_ms` = `timings[:prompt_ms]` Numeric→Float else 0.0;
     `decode_ms` = `timings[:predicted_ms]` else 0.0 (raw floats, not rounded);
   - `prefill_tok_s` = `prompt_ms > 0 ? ((prompt_tokens - cached_tokens) /
     (prompt_ms / 1000.0)).round(2) : 0.0`;
   - `decode_tok_s` = `timings[:predicted_per_second]` finite Numeric →
     `.to_f.round(2)`, else 0.0;
   - `drafts_offered` = `timings[:draft_n] || 0`, `drafts_accepted` =
     `timings[:draft_n_accepted] || 0` (Integer guards; absent → 0, never nil
     arithmetic);
   - `duration_s = (monotonic - active[:started_at]).round(3)`;
   - `time` = active wall time at `:start` (epoch float, round 3);
   - `live.elapsed_s` and prefill `live.tok_s` are recomputed at snapshot read
     time from monotonic timestamps; prefill `tok_s = ((processed -
     prefill_base) / (now - prefill_t0)).round(2)` when `now > prefill_t0`,
     else `0.0`;
   - `duration_s`/`elapsed_s` round 3; rates round 2; stats aggregate values
     round 2 (mean/median/p95/min/max) with `n` Integer; skip samples `<= 0`;
     linear-interpolation p95; empty stats `{mean: 0.0, median: 0.0, p95: 0.0,
     min: 0.0, max: 0.0, n: 0}`. `wall_s` samples = `duration_s`.
   - `snapshot.time = wall_clock.call.round(3)`.
8. **Query params (`/metrics`).** `all_requests=true` (exact string `'true'`)
   returns up to all kept entries; otherwise default cap `snapshot_limit` (12).
   `limit=N`: parsed strictly as Integer; positive → `[N, history_limit].min`;
   zero/negative/invalid falls back to `all_requests ? all : snapshot_limit`.
   `requests_kept` always full `history.size`. Snapshot entries are dups
   (snapshot mutation cannot alter stored history). SSE always sends the
   default snapshot (12, ignores query params).
9. **HTTP routing (middleware).** Exact matches only:
   - `GET /metrics` → 200 JSON (`content-type: application/json; charset=utf-8`,
     `cache-control: no-store`, `x-content-type-options: nosniff`);
     `HEAD /metrics` → 200 same headers, empty body; any other method → 405
     (`allow: GET, HEAD`, plain text) without touching `rack.input`.
   - `GET /metrics/stream` → 200 SSE; any other method → 405 (`allow: GET`)
     without touching `rack.input`.
   - `GET|HEAD /monitor`, `/monitor/`, `/monitor/*` → static (Decision 11);
     other methods → 405 from `Rack::Files` behavior.
   - `/metricsX`, `/metrics/`, `/monitorX` and every other path → call inner
     app with the unchanged env (do not consume body, do not read `rack.input`).
10. **SSE transport (C §4.4, §6.4).** Body is a `proc { |stream| ... }`
    (responds to `call`, **not** `each`) — Rack 3 streaming body, same pattern
    as citri-core `stream_response`. Headers: `content-type: text/event-stream`,
    `cache-control: no-cache`, `x-accel-buffering: no`, `x-content-type-options:
    nosniff`; no `content-length`. Subscriber slot reserved at request dispatch
    under the recorder lock (`reserve_subscriber`); if at cap (`max_subscribers`,
    default 8) → `503` JSON `{"error":"too many subscribers"}`
    (`content-type: application/json; charset=utf-8`, `cache-control: no-store`).
    Body: write `retry: 2000\n\n`, then immediate `event: snapshot\ndata:
    <JSON.generate(snapshot)>\n\n` (`flush` if stream responds to it); loop:
    wait on `recorder.wait(seen_version, timeout)` (CV wait, never hold lock
    during writes/serialization); when version changed and
    `now >= last_write + min_interval` write a fresh snapshot (latest state
    only, coalesced, ≤10 Hz; `min_interval` 0.1 s); when
    `now - last_write >= keepalive_interval` write `: keepalive\n\n`; reset
    `last_write` on each write. No observer-thread queue/backpressure. Rescue
    `Errno::EPIPE`, `Errno::ECONNRESET`, `IOError` → exit quietly. `ensure`:
    `stream.close rescue nil` and `release_subscriber` (also when the body is
    never called? release happens when body proc exits; cap test drives body).
    One writer loop per connection thread; no background broadcast thread.
    `JSON.generate` single-line.
11. **Static `/monitor` hosting.** `Rack::Files.new(build_root)` where
    `build_root` defaults to `File.expand_path('build', __dir__)`
    (`lib/citri/dashboard/build`, populated in Phase 2; option `build_root:`
    overrides for tests). Map `path == '/monitor' || path == '/monitor/'` →
    `PATH_INFO = '/index.html'`; `path.start_with?('/monitor/')` → strip the
    `/monitor` prefix (target starts with `/`). No redirect between `/monitor`
    and `/monitor/`. Before delegating, decode path (`Rack::Utils.unescape_path`)
    and return 404 if any segment is `.`/`..` or starts with `.` (defense in
    depth on top of `Rack::Files`' own validation). Pass `env.merge('PATH_INFO'
    => target)`; do not mutate the caller's env. For successful (200/304)
    responses: `x-content-type-options: nosniff`; `cache-control: public,
    max-age=31536000, immutable` when target starts with `/` and contains
    `/immutable/` (i.e. `/_app/immutable/...`), otherwise `cache-control:
    no-cache`; `.html` content-type gets `; charset=utf-8`; override
    `.webmanifest → application/manifest+json`, `.mjs → application/javascript`,
    `.wasm → application/wasm` (parity with `Citri::Server`). Unknown files →
    Rack::Files 404; no directory listing/SPA fallback.
12. **Host security.** Middleware serves only loopback Host on its own routes:
    for paths it recognizes (`/metrics`, `/metrics/stream`, `/monitor`,
    `/monitor/*`), validate `HTTP_HOST` with the same rule as
    `Citri::Server.local_authority?` (localhost, IPv4 loopback via IPAddr, `[::1]`,
    optional valid port; reimplemented locally with `ipaddr`, no citri
    dependency). Invalid/missing Host → `400` plain text explaining loopback-only.
    Other paths pass through untouched so the inner app applies its own check.
    This is documented in README as loopback-only, no auth (C §5.7).
13. **Data whitelist / sanitization (C §5).** Never merge `fields` or
    `usage`/`timings` wholesale into stored/emitted state; read only named keys
    with type checks. Strings stored: `id`, `finish`, `error_class`,
    `cache_key`, `conversation_id` (+ engine model) — strip control chars
    (`[[:cntrl:]]`), then truncate on character boundaries to ≤ `256` bytes
    (≤ `200` for `error_class`, ≤ `64` for `finish`), scrub invalid UTF-8, so
    `JSON.generate` can never fail on stored text. Non-string/NaN/Infinity
    values are ignored/defaulted. Never read `rack.input`, never log fields,
    no prompt/response content anywhere (none is passed by core). JSON is
    produced with `JSON.generate`.
14. **Single-slot execution / waves.** Wave 1 = skeleton + `Recorder` + tests.
    Wave 2 = `Middleware`/SSE/static + tests, then docs task (config.ru, README,
    upstream doc). One worktree per wave, PM merges serially; tasks touch
    disjoint files (see File map). `use_worktrees: true` is already in
    `.planning/config.json`; `.worktrees/` is already ignored.
15. **Upstream proposal artifact.** Commit `docs/upstream-cache-session.md`
    containing the issue draft (C §8.3) and minimal patch (C §8.4, both
    `open_ai.rb` and companion `prompt_cache.rb` hunks) with a header "Draft —
    NOT published; publication to kazuho/citri is a PO-owned gate" and the
    notes for the PR (C §8.4 end). No publication, no patch applied to
    `citri-core`.

## File map (paths relative to repo root `/root/workspace/citri-project/citri-dashboard`)

| Wave / task | Files (owner) |
|---|---|
| W1 Task 1 (executor) | `LICENSE`, `citri-dashboard.gemspec`, `Gemfile`, `Rakefile`, `lib/citri/dashboard/version.rb`, `lib/citri/dashboard.rb`, `lib/citri/dashboard/recorder.rb`, `test/test_helper.rb`, `test/recorder_test.rb` |
| W2 Task 2 (executor) | `lib/citri/dashboard/middleware.rb`, `lib/citri/dashboard.rb` (add `require_relative 'dashboard/middleware'`), `test/middleware_test.rb`, `test/sse_test.rb` |
| W2 Task 3 (docs) | `examples/config.ru`, `README.md`, `docs/upstream-cache-session.md` |

No other production/test files. `.planning/**` is PM-owned (not touched by
executors). Do not create `Gemfile.lock`, `*.gem`, `build/`, `.bundle/`.

## Wire contract (executor implements exactly)

### `GET /metrics` / SSE `snapshot` JSON (C §6.1)

Top-level keys: `engine`, `live`, `requests`, `requests_kept`, `totals`,
`stats`, `finish_counts`, `time`. Entry keys (all present, nullable cache
fields null without hook): `id, time, duration_s, finish, prompt_tokens,
cached_tokens, output_tokens, prompt_ms, decode_ms, prefill_tok_s,
decode_tok_s, error_class, drafts_offered, drafts_accepted, cache_key,
conversation_id, cache_session, cache_cause`.

Idle example (required baseline):
```json
{"engine":{"model":"MuseGlimmer15/RX7900XTX","max_context":131072,"images":false},
 "live":{"state":"idle","busy":false,"id":null,"elapsed_s":0.0,"prompt_tokens":0,
         "prompt_processed":0,"prompt_total":0,"max_output_tokens":null,
         "output_pieces":0,"tok_s":0.0,"phase":null,"park":null},
 "requests":[],"requests_kept":0,
 "totals":{"requests":0,"prompt_tokens":0,"cached_tokens":0,"output_tokens":0,
           "prompt_ms":0.0,"decode_ms":0.0,"drafts_offered":0,"drafts_accepted":0},
 "stats":{"decode_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},
          "prompt_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},
          "wall_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0}},
 "finish_counts":{},"time":1766419200.123}
```
Decode snapshot: `tok_s` null, `output_pieces` incremented, `prompt_processed ==
prompt_total`. Error entry: `finish: "error"`, `error_class: "RuntimeError"`,
zero output/rates when timings nil, prompt tokens from `:start`.

### `GET /metrics/stream` SSE (C §6.4)

```
retry: 2000

event: snapshot
data: <single-line JSON of the snapshot above>

: keepalive
```
Only event name `snapshot`; keepalive every 15 s idle; coalesced ≤10 Hz;
`data` is exactly the `/metrics` default snapshot (cap 12); every snapshot is
complete and replaces client state. Client reconnect after 2 s gets a fresh
snapshot.

## Wave 1 — Task 1: gem skeleton + `Recorder` (TDD)

Worktree: `.worktrees/phase1-wave1`, branch `phase1-wave1`, created from `main`.
Executor (single-slot) works only on the W1 file map, runs the Docker commands
below.

**1.1 Scaffold (RED setup).** Create `LICENSE` (MIT, 2026 citri-dashboard
contributors), `citri-dashboard.gemspec` (Decision 2), `Gemfile`, `Rakefile`
(`Rake::TestTask` with `libs << 'lib' << 'test'`, `test_files =
FileList['test/*_test.rb']`, `task default: :test`), `lib/citri/dashboard/version.rb`
(`Citri::Dashboard::VERSION = '0.1.0'`), `lib/citri/dashboard.rb` requiring
`dashboard/version` and `dashboard/recorder`, and a **stub**
`lib/citri/dashboard/recorder.rb` exposing the Decision 3 public API returning
empty values (so every test runs and fails on assertions). `test/test_helper.rb`:
`minitest/autorun`, `citri/dashboard`, `rack/mock`, `tmpdir`, `fileutils`;
`FakeEngine` (`model_id`, `context_size`, `properties`, `observe` appends blocks
to `observers`, `emit(event, fields)` calls each with `(event, fields)`,
`observe: false` option for the missing-observe test); `FakeClock`
(`call`, `advance(seconds)`) for deterministic monotonic/wall time; helper to
build a recording app (inner app lambda capturing calls/env).

**1.2 Tests first — `test/recorder_test.rb`** (names are final; write before
implementation; run red and record failing count):

1. `test_engine_envelope_reads_model_context_vision_with_defaults` (FakeEngine
   full, minimal/raising properties, `observe: false` raises ArgumentError).
2. `test_initialization_registers_exactly_one_observer`.
3. `test_start_sets_live_prefill_state` (busy, id, prompt_tokens, limit,
   elapsed advances via FakeClock, phase `prefill`, tok_s 0.0).
4. `test_prefill_progress_uses_first_report_as_baseline` (first report
   processed=cached → tok_s 0.0; later report → fresh delta rate excluding
   cached; processed/total updated; final processed == total).
5. `test_decode_progress_maps_field_to_phase_and_counts_pieces`
   (`reasoning_content→thinking`, `content→writing`, `tool_calls→tool_call`,
   unknown→nil; `output_pieces` increments once per event; `tok_s` null;
   `prompt_processed == prompt_total`; no token count exposed).
6. `test_finish_records_entry_totals_stats_counts_and_resets_live` (usage
   tokens/cached, timings prompt_ms/predicted_ms/prefill/decode tok/s,
   duration from FakeClock, entry keys exact, totals accumulate, stats
   mean/median/p95/min/max/n, finish_counts, live idle retaining prompt tokens,
   drive-by `cache_*` null).
7. `test_drafts_present_and_absent` (`draft_n: 7, draft_n_accepted: 4` →
   entry/totals; absent keys → 0/0, no nil arithmetic).
8. `test_error_finish_before_prompt_records_zero_rates_and_error_class`
   (usage nil/timings nil; finish tokens from `:start`; prompt bytes; cached/
   output 0; rates 0.0; finish `error`; error_class; live idle).
9. `test_error_finish_after_partial_decode_keeps_partial_counters`.
10. `test_disconnect_finish_has_nil_error_class_and_finish_disconnect`.
11. `test_unknown_ids_duplicate_finish_and_progress_after_finish_ignored`.
12. `test_new_start_while_busy_discards_stale_live_without_history`.
13. `test_history_cap_and_snapshot_caps` (505 records → size 500, oldest
    shifted; default 12 newest-first; `limit: 2`; `limit: 0`, `-1`, `'bogus'`
    fallback; `limit: 10_000` clamped to 500; `all_requests: true`; invalid
    non-Integer limit; `requests_kept` full; snapshot entry mutation does not
    mutate stored history; `time` from wall clock).
14. `test_stats_exclude_non_positive_and_empty_history_is_zeroed` (rounding to
    2; original n=count of positive samples; empty all zeros n=0).
15. `test_optional_cache_fields_null_without_hook` (all three cache fields +
    `cache_cause` null, `live.park` null; `cached_tokens == 0` produces no park
    and no cause).
16. `test_optional_cache_fields_surface_when_present` (synthetic hook fields:
    `cache_key`/`conversation_id` on `:start`/`:finish`, `cache_session` on
    prefill `:progress` → `live.park` and on `:finish`; keyless prior hit →
    `prefix_diverged`, keyless first → `cold_start`, keyed prior hit →
    `prefix_diverged`, keyed no prior → `key_changed`; keyed `cache_session`
    null).
17. `test_poisoned_fields_are_whitelisted_sanitized_and_capped` (unknown keys,
    content-like strings, `<script>`, newlines/control chars in id/error/cache
    strings, overlong strings; JSON keys exact; poison never in JSON; error
    length ≤200, strings ≤256, no invalid UTF-8; bad field types do not raise;
    `record` never raises out of `FakeEngine#emit`).
18. `test_concurrent_record_and_snapshot_remain_consistent` (threads emit +
    snapshot + reserve/release; no exceptions, every snapshot parses/valid
    states, subscriber_count returns to 0).

**1.3 Implement `Recorder`** per Decisions 3–8, 13. Keep it boring: one mutex,
private `handle_start/handle_progress/handle_finish`, `snapshot`, helpers
`int_value`, `num_value`, `string_value(value, max)`, `compute_stats`,
`aggregate`, `percentile`. No Prometheus, no error_message, no
requests_rejected, no cache inference. `record` wraps everything in
`rescue StandardError` + warn.

**1.4 Verify (Wave 1).** From the worktree root:
```
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```
GREEN twice (record run/assertion counts); also:
```
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  'find lib test -name "*.rb" -print0 | xargs -0 -n1 ruby -c'
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  'gem build citri-dashboard.gemspec --output /tmp/citri-dashboard.gem'
```
Expect all files syntax OK, gem builds, no `.gem` left in repo. Commit on
`phase1-wave1` (explicit pathspec, includes files only):
`Add citri-dashboard gem skeleton and observe recorder`.
Uncommitted? No. Report RED run, GREEN runs, counts.

## Wave 2 — Task 2: middleware, SSE, static (TDD) + Task 3: docs

Worktree: `.worktrees/phase1-wave2`, branch `phase1-wave2` created from `main`
(after Wave 1 is merged). Shared by Task 2 (executor, `combo-coding-local`) and
Task 3 (docs, after Task 2, same worktree; `examples/config.ru`, `README.md`,
`docs/upstream-cache-session.md` are disjoint from Task 2 files).

**2.1 Tests first — `test/middleware_test.rb` (Task 2, write before impl):**

1. `test_middleware_registers_one_observer_and_requires_observe`
   (`FakeEngine` with observe; `observe: false` → ArgumentError).
2. `test_get_metrics_returns_schema_headers_and_engine_envelope` (host
   `127.0.0.1:8080`; 200; content-type `application/json; charset=utf-8`;
   cache-control `no-store`; nosniff; parsed JSON top-level keys exact; engine
   envelope; empty idle live/stats/totals; `requests` [] ; numeric `time`).
3. `test_head_metrics_returns_headers_with_empty_body`.
4. `test_metrics_rejects_other_methods_without_reading_body` (POST/PUT/DELETE
   → 405, `allow: GET, HEAD`, plain text; env `rack.input` untouched/unread;
   inner app not called).
5. `test_metrics_query_params_all_requests_and_limit` (populate via FakeEngine
   events: default 12 newest-first, `?all_requests=true` all kept,
   `?limit=2`, `limit=0`/`-1`/`bogus` fallback default 12, `requests_kept`
   always full).
6. `test_exact_route_matching_and_passthrough` (`/metricsX`, `/metrics/`,
   `/monitorX`, `/health`, `/v1/...` call inner app with identical env/body
   untouched; middleware response for inner detour; non-loopback Host on
   pass-through not rejected by middleware).
7. `test_loopback_host_check` (Host `example.org`, missing Host, bad port →
   400 on `/metrics`, `/metrics/stream`, `/monitor/`; `localhost`,
   `127.0.0.1:8080`, `[::1]:8080` accepted).
8. `test_monitor_serves_static_build` (tmp build root fixture with
   `index.html`, `_app/immutable/app.abc123.js`, `favicon.ico`, `secret.txt`
   outside root; `/monitor` and `/monitor/` → 200 index.html
   `text/html; charset=utf-8` + `cache-control: no-cache`; hashed asset →
   `public, max-age=31536000, immutable`; other asset → `no-cache`; HEAD works;
   unknown → 404; POST → 405/allow per Rack::Files).
9. `test_monitor_rejects_traversal_and_dot_segments`
   (`/monitor/../secret.txt`, `/monitor/%2e%2e/secret.txt`,
   `/monitor/.hidden`, `/monitor/_app/../../secret.txt` → 404, outside-root
   content never served; valid nested file still 200).
10. `test_middleware_observer_failure_does_not_break_requests` (poison event
    via FakeEngine never raises out of emit; subsequent `/metrics` 200 valid).
11. `test_metrics_json_contains_no_prompt_content_or_unknown_keys` (emit
    events with extra keys/content-like strings; HTTP JSON has only schema keys
    and whitelisted values).

**2.2 Tests first — `test/sse_test.rb` (write before impl):**

1. `test_stream_headers_and_rack3_callable_body` (200; `text/event-stream`;
   `cache-control: no-cache`; `x-accel-buffering: no`; `x-content-type-options:
   nosniff`; `body.respond_to?(:call)` true and `respond_to?(:each)` false; no
   `content-length`).
2. `test_stream_initial_retry_and_snapshot_frames` (FakeStream with write
   log, `flush` tracking, raises `IOError` after N writes to end loop; first
   `retry: 2000\n\n`, then `event: snapshot\ndata: <one-line JSON>\n\n`;
   parsed JSON equals schema incl. engine envelope).
3. `test_stream_emits_changed_snapshot_and_coalesces` (FakeStream `on_write`
   emits `:start`/progress events via FakeEngine; next frame is a snapshot
   with live prefill; with multiple events before the throttled write only
   the latest state is sent; use injected `monotonic_clock` so `min_interval`
   is deterministic).
4. `test_stream_keepalive_comment_after_idle` (`keepalive_interval: 0.05`,
   no events; FakeStream raises after keepalive write so loop exits; frame
   `: keepalive\n\n` received in <2 s; body exits cleanly).
5. `test_stream_disconnect_cleanup` (FakeStream raises `Errno::EPIPE` on a
   later write → `body.call` returns without raising; stream closed;
   `subscriber_count == 0`; a new stream is accepted).
6. `test_stream_subscriber_cap_returns_503_and_recovers` (`max_subscribers:
   1`; first response 200 with callable body (body not yet run → slot held);
   second response 503 JSON `application/json; charset=utf-8` body
   `{"error":"too many subscribers"}`; run first body to completion; third
   request 200).
7. `test_stream_non_get_returns_405` (POST → 405 `allow: GET`, no subscriber
   reserved; body not readable/consumed).
8. `test_slow_subscriber_does_not_block_observer` (subscriber body thread
   blocks in `stream.write` on a Queue; main thread emits events and calls
   `snapshot` within a timeout; observer/recorder return promptly; release
   queue and join).
9. `test_stream_default_snapshot_ignores_query_params` (`?all_requests=true`
   still cap 12).

Use a deterministic `FakeStream` (write/flush/close, `closed?`, write limit
raising, on_write hook) and injected clocks; no long sleeps (keepalive test
uses ~0.05 s and a join timeout). No real HTTP server in these tests.

**2.3 Implement `lib/citri/dashboard/middleware.rb`** (`Citri::Dashboard::Middleware`)
per Decisions 9–13 and C §4.4/§6.4: initialize(app, engine, build_root:
DEFAULT_BUILD_ROOT, **recorder options) → `@recorder =
Recorder.new(engine, **options)`, `@files = Rack::Files.new(@build_root)`;
`call(env)` dispatches loopback check (only recognized routes) → route →
handlers `metrics(env)`, `stream(env)`, `monitor(env)`, else `@app.call(env)`.
SSE writer implements the coalescing loop from Decision 10 using
`@recorder.wait`/`version`/`monotonic`; subscriber slot released in `ensure`.
Add `require_relative 'dashboard/middleware'` to `lib/citri/dashboard.rb`
(only edit to an existing file in Wave 2 Task 2).

**2.4 Verify (Task 2).** Same Docker test + syntax commands from the worktree;
all tests (Wave 1 + Wave 2) GREEN twice; record counts. Commit on
`phase1-wave2` (Task 2 files): `Serve /metrics, SSE stream and /monitor from
Rack middleware`.

**2.5 Task 3 — docs (after Task 2; same worktree, disjoint files).**
- `examples/config.ru`:
  ```ruby
  # config.ru — rackup -o 127.0.0.1 -p 8080 examples/config.ru
  require 'citri/launcher'
  require 'citri/server'
  require 'citri/dashboard'

  engine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new
  use Citri::Dashboard::Middleware, engine
  run Citri::Server.app(engine, host: '127.0.0.1')
  ```
- `README.md` (concise): what it is; requirements (Ruby >= 3.2, citri >= 0.1.4,
  Rack ~> 3.0); install/usage with the config.ru snippet above and an explicit
  note that this is the maintainer snippet adapted to gem `citri-dashboard`
  (`require 'citri/dashboard'`, `Citri::Dashboard::Middleware`); routes
  (`GET /metrics`, HEAD; `GET /metrics/stream`; `/monitor*`; everything else
  passes through); query params (`all_requests=true`, `limit=N`); SSE transport
  (retry 2000 ms, snapshot event, full snapshots, 12-entry cap, coalesced
  <=10 Hz, 15 s keepalive, fallback to `/metrics` polling every 2 s); bounds
  (500 history, 12 default response, 8 subscribers → 503, 256-byte string
  caps); security (loopback Host only, no auth, no prompt/response content,
  only aggregate metadata; no fabricated cache_session/park/cold-cause; cache
  fields null until upstream hook); Phase 2 note (`/monitor` serves
  `lib/citri/dashboard/build`, 404 until the SvelteKit build is committed;
  `paths.base='/monitor'`); what's not included (`/metrics/prometheus`,
  `requests_rejected`, `error_message`); dev/test Docker commands; link
  `docs/upstream-cache-session.md`.
- `docs/upstream-cache-session.md`: header "Draft — NOT published; publication
  is PO-owned"; issue title/body from C §8.3; minimal patch from C §8.4
  (open_ai.rb + prompt_cache.rb hunks) in a diff code block; notes from C §8.4
  end; source pointer to `.planning/research/citri-dashboard-contract.md`
  §8.3/§8.4. Do not open issues/PRs, do not apply the patch.

Task 3 has no executable tests; verification = files exist, `ruby -c`
examples/config.ru (`ruby -c` is syntax-only and does not require citri;
`require` lines are not executed), and `gem build` still succeeds (s.files
picks README). Commit on `phase1-wave2`: `Document usage and draft upstream
cache_session proposal`. PM may squash or keep both commits; merge is ff-only
by PM.

## Worktrees and merge procedure (PM only)

Wave 1 (from repo root, `main` at the plan commit or later):
```
git worktree add -b phase1-wave1 .worktrees/phase1-wave1 main
# executor works in .worktrees/phase1-wave1, commits
git merge --ff-only phase1-wave1
git worktree remove .worktrees/phase1-wave1
git branch -d phase1-wave1
```
Wave 2 (only after Wave 1 merged to `main`):
```
git worktree add -b phase1-wave2 .worktrees/phase1-wave2 main
# Task 2 then Task 3 commit on phase1-wave2
git merge --ff-only phase1-wave2
git worktree remove .worktrees/phase1-wave2
git branch -d phase1-wave2
```
No push. Executors never merge. PM verifies `git worktree list` empty at end.

## Verification commands (exact; Docker only, no Ruby on host)

From repo/worktree root (`$PWD`):
```sh
# full suite — run TWICE, record runs/assertions/failures
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"

# syntax
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  'find lib test -name "*.rb" -print0 | xargs -0 -n1 ruby -c'
docker run --rm -v "$PWD":/src -w /src ruby:3.3 ruby -c examples/config.ru

# gemspec / packaging
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  'gem build citri-dashboard.gemspec --output /tmp/citri-dashboard.gem && gem spec /tmp/citri-dashboard.gem files'
```
No bundler, no writable-bundle path needed (gems install inside the container;
tests create fixtures in `Dir.mktmpdir`). If `gem install` fails (network),
report blocked — never claim green without running. Gate: 0 failures, 0
errors, all test names from this plan present, twice; `gem build` succeeds; no
`.gem` artifact in the repo.

## Artifact order and post-execution review

After both waves are merged into `main` and tests are green there, PM commits
artifacts on `main` (planning only, explicit pathspec) in this order:
1. `01-SECURITY.md` — threat review against C §5: no prompt/content leakage
   (whitelist only), sanitized error class, bounded memory (history/snapshot/
   string caps/subscribers), path traversal & dot-segment guard, loopback Host
   validation on middleware routes, method restrictions without body read,
   SSE no-blocking/cleanup/cap/503, JSON escaping, no fabricated cache values.
   Evidence: file:line references + test names.
2. `01-REVIEW.md` — code review (pm-reviewer `combo-review`): diff vs plan and
   schema exactness (C §6.1/§6.4), TDD RED→GREEN evidence, tests meaningful
   (no tautologies), no over-engineering (no Prometheus/auth/SPA/extra libs),
   file map respected, docs accurate.
3. `01-VERIFY.md` — re-run the exact Docker verification commands on merged
   `main` twice; record actual counts, gem build result, git commits/worktrees
   state, upstream doc unpublished, README/config.ru match. Explicitly record:
   **ui-phase N/A, sketch N/A, browser/visual verification N/A for Phase 1**
   (backend-only; visual light/dark + busy/generating captures are Phase 2
   work). No live Citri engine verification in Phase 1 (PO gate).

Defects found by review/security are fixed by a follow-up executor task (new
worktree or same discipline), then re-verified; artifact order restarts at
security if code changes.

## Acceptance criteria

- `require 'citri/dashboard'` loads `Citri::Dashboard::{VERSION, Recorder,
  Middleware}`; gemspec builds; gemspec files include `lib/**/*.rb` (+ README
  once present); LICENSE MIT.
- `Recorder.new(engine)` registers exactly one `engine.observe` callback;
  `engine.observe` absence raises ArgumentError.
- Event mapping matches Decisions 6–7: prefill/decode/phase inference,
  baseline-based fresh prefill `tok_s`, null decode `tok_s`, `output_pieces`
  not tokens, duration/elapsed from monotonic clock, wall time only for `time`.
- History cap 500 with shift; default snapshot 12 newest-first; `all_requests`
  and `limit` semantics; entries dup-isolated; totals cumulative; stats over
  history; finish_counts over history.
- Entry/top-level JSON exactly C §6.1 (all keys always present, nullables null
  without hook); no `error_message`, no `requests_rejected`, no fabricated
  `cache_session`/`cache_cause`/`park`; optional hook fields plumbed and
  tested with synthetic events; cache_cause rule only with identities.
- `GET /metrics`: 200 JSON headers (`application/json; charset=utf-8`,
  `cache-control: no-store`, nosniff), HEAD supported, non-GET/HEAD 405 with
  `allow` and no body read; exact route match; passthrough unchanged.
- `GET /metrics/stream`: Rack 3 callable body (not enumerable), headers
  (`text/event-stream`, `no-cache`, `x-accel-buffering: no`, nosniff),
  `retry: 2000`, immediate complete snapshot, coalesced snapshots on change
  ≤10 Hz (latest only), 15 s keepalive, EPIPE/ECONNRESET/IOError cleanup,
  bounded subscribers (503 JSON at cap, slot freed after body ends), non-GET
  405, slow subscriber never blocks observer/recorder.
- `/monitor*`: serves build root via `Rack::Files`; `/monitor` & `/monitor/` →
  `index.html`; hashed `_app/immutable/` immutable caching; HTML/other
  `no-cache`; HTML charset; mjs/webmanifest/wasm MIME; HEAD; 404 unknown;
  traversal/dot-segments rejected; other routes untouched; POST handled by
  Rack::Files.
- Loopback Host enforcement on middleware-served routes (400 otherwise),
  pass-through untouched, documented.
- No prompt/response content or unknown event keys in JSON/storage/logs;
  string caps (256/200/64) and control-char stripping.
- Tests written first (RED recorded), Docker `ruby:3.3` + `minitest:5.25.5`,
  suite green twice on merged `main`; `ruby -c` clean; `gem build` succeeds.
- `examples/config.ru` matches maintainer snippet with chosen require path;
  README complete and accurate; `docs/upstream-cache-session.md` exists with
  draft issue + minimal patch, marked NOT published.
- Worktrees created per wave, PM merged serially, removed; no push/PR/issue/tag/
  release; only file map files in code commits.

## Edge cases / failure modes

- Observer raising (bad fields, poisoned types) is rescued in `Recorder#record`
  and never escapes to the engine; core's own rescue stays a backstop.
- Stale/duplicate/out-of-order events: new `:start` drops stale live without
  history; foreign-id `:progress`/`:finish` and duplicate finish ignored; no
  partial history entries.
- `usage`/`timings` nil or partial (error/disconnect): entry still recorded
  with observed values, zero defaults, `finish`/`error_class` as observed.
- `limit` > history, negative, zero, non-numeric: clamped/fallback; never
  uncap beyond 500.
- SSE body never called by server (rare): subscriber slot is reserved at
  dispatch and released in body `ensure`; the cap test drives the body. If a
  streaming body is dropped without `call`, the cap bounds the leak until
  process restart (documented ceiling; same pattern as core streaming).
- WEBrick/rackup support for Rack 3 callable streaming bodies is the same
  mechanism as citri-core `stream_response`; unit tests use fake streams. Real
  server streaming (SSE flush with rackup/WEBrick) is validated at the PO live
  gate / Phase 2 browser check; polling fallback always remains.
- Docker network failure during `gem install`: report blocked; do not claim
  tests passed.
- `build/` absent in Phase 1: `/monitor*` returns 404 (expected); tests use
  tmpdir fixture build root.
- Gemspec `Dir[...]` with missing README in Wave 1: `.select { File.file? }`
  handles it; `gem build` still succeeds.

## Assumptions (explicit)

- Decisions D-01..D-06 and C §6.1/§6.4 schema are authoritative; no PO
  questions block execution.
- `citri >= 0.1.4` provides `engine.observe` and `Citri::Server.app`; Phase 1
  tests use `FakeEngine`, no `citri` gem installed in the container.
- `methods`/field names and YARD-free plain Ruby (no new runtime deps beyond
  rack 3).
- Tests run in Docker `ruby:3.3` with network for gem install; `minitest` pinned
  5.25.5.
- Phase 2 owns the SvelteKit build (`lib/citri/dashboard/build`, base
  `/monitor`, prerendered single page, no fallback); Phase 1 middleware is
  already ready for it.
- PM commits planning artifacts; executors commit only code/docs files in their
  wave worktree.

## PO gates (no design decisions deferred to the executor)

- Publish the upstream issue / open the PR to `kazuho/citri` from
  `docs/upstream-cache-session.md` — PO only; not done in Phase 1.
- Push, merge to remote, tag, release, deploy — PO only.
- Live verification on a real Citri engine (CachyOS, real `/v1/completions`
  with observe events, SSE against actual rackup/WEBrick, engine envelope
  values) — PO only, after Phase 1.
- Publication metadata (gemspec homepage/metadata, authors) — PO amends at
  release time.
- Proceed to Phase 2 (SvelteKit UI, UI-SPEC/sketch/visual captures) after
  Phase 1 verify/review are accepted.
