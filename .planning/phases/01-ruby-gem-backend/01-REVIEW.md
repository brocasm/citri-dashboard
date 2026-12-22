# Phase 1 Code Review — citri-dashboard (Ruby gem backend)

- **Reviewed at:** `1467a33` (Phase 1 code; HEAD has since moved to `59aef39` with Phase 2 docs only — no `lib/`/`test/` changes)
- **Scope:** Wave 1 (gem skeleton + recorder) and Wave 2 (middleware + SSE + static + docs) per `01-PLAN.md`
- **Reviewer:** delegated `gsd-code-reviewer` (read-only; no code modified)

## Verdict: APPROVE WITH NOTES

No blocking issues. Spec conformance is complete across all 15 plan Decisions; the two
Docker test runs are GREEN; the security-audit fixes (F1–F3, F8) are in place and
covered by tests. Remaining findings are non-blocking nits (quality/shrink) plus the
two already-documented INFO residuals from `01-SECURITY.md` (F4, F5).

## Verification executed (Docker `ruby:3.3`, commands from 01-PLAN §Verification)

1. Full suite, run twice (`gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test`; rack 3.2.9 pulled both times):
   - Run 1: `42 runs, 483 assertions, 0 failures, 0 errors, 0 skips`
   - Run 2: `42 runs, 483 assertions, 0 failures, 0 errors, 0 skips`
   (42 = 18 recorder + 12 middleware + 10 SSE test methods — matches the plan's test list plus the four audit-driven tests; matches `01-SECURITY.md`'s 42/483.)
2. Syntax sweep: `find lib test -name "*.rb" | xargs -n1 ruby -c` → all 22 files `Syntax OK`; `ruby -c examples/config.ru` → `Syntax OK`.
3. `gem build citri-dashboard.gemspec` → built; `gem spec` files: exactly `LICENSE`, `README.md`, `lib/citri/dashboard.rb`, `lib/citri/dashboard/{middleware,recorder,version}.rb`. No `docs/`, `examples/`, or lockfile leakage. (Build artifact deleted from the working tree afterwards; tree is clean.)
4. RED→GREEN provenance in git history: `1d3eaa5` RED recorder → `f8dd8c1` GREEN; `dd249c0` RED middleware/SSE → `73f295e` GREEN; `3a041a2` RED audit F1–F3 → `c879c6d` fix; `2585655` RED F8 → `1467a33` fix.

## Spec conformance (01-PLAN Decisions 1–15)

| # | Decision | Status | Evidence |
|---|----------|--------|----------|
| 1 | Name `citri-dashboard`, require `citri/dashboard`, no `Citri::Metrics` alias | ✅ | `lib/citri/dashboard.rb`; grep: no `Citri::Metrics`/`citri/metrics` outside README:26–29 + `examples/config.ru:5–14` (both are the documented mapping note, as planned) |
| 2 | Ruby ≥ 3.2; runtime dep only `rack ~> 3.0`; dev deps; no lockfile; files filter; MIT | ✅ | `citri-dashboard.gemspec` (`required_ruby_version '>= 3.2'`, `add_dependency 'rack', '~> 3.0'`, minitest pinned `5.25.5`); gem build file list above; no `Gemfile.lock` |
| 3 | Recorder API: options, ArgumentError w/o `observe`, one Mutex + one CV, `record` rescue + warn, whitelisting | ✅ | `recorder.rb:28–54`, `94–108`, `42–43`; test `test_initialization_registers_exactly_one_observer`, `test_middleware_registers_one_observer_and_requires_observe` |
| 4 | Top-level schema C §6.1 exactly; live keys; decode `tok_s` null; prefill `tok_s` delta-based | ✅ | `recorder.rb:138–147`, `17–21`, `283–289`; `test_helper.rb:11–21` exact-key sets asserted in every schema test |
| 5 | Entry 18 keys always present; no `error_message`; cache fields null w/o hook; cache_cause rules | ✅ | `recorder.rb:233–244` (18 keys), `compute_cache_cause` `260–272` implements all three branches in order (cached>0 → nil; keyless+session → prior-session rule; keyed → prior-key rule); tests `test_optional_cache_fields_null_without_hook`, `test_optional_cache_fields_surface_when_present` |
| 6 | Event mapping: start-guard, stale-start warn+discard, progress dispatch, finish id-mismatch/duplicate guards | ✅ | `recorder.rb:152–156` (non-String id rejected; stale active discarded without history), `171–194` (`field?`→decode else `processed?`→prefill else ignore; id mismatch ignored), `197–202` (finish guards) |
| 7 | Numeric guards, derivations, rounding, sample skipping, linear p95 | ✅ | `int_value`/`num_value` (Integer / finite-Numeric) throughout; `prefill_tok_s` `(prompt−cached)/(prompt_ms/1000)` `recorder.rb:222`; `decode_tok_s` from `predicted_per_second` `223–224`; rounds: duration/elapsed 3 (`235`, `292`), rates 2, stats 2, `time` wall 3 (`146`); stats skip ≤0 (`310`) and linear interpolation `percentile` `325–332` |
| 8 | Query params: `all_requests` exact `'true'`, strict Integer `limit`, `requests_kept` full, SSE ignores params | ✅ | `middleware.rb:75–79`; `recorder.rb:126–133`, `142`; tests `test_metrics_query_params_all_requests_and_limit`, `test_metrics_nested_limit_params_fall_back_to_default_cap`, `test_stream_default_snapshot_ignores_query_params` |
| 9 | Routing: exact matches, `/metrics` GET/HEAD + 405 w/o reading body, stream 405, monitor 405 via Rack::Files, passthrough unchanged | ✅ | `middleware.rb:34–56`, `68–90`; tests `test_exact_route_matching_and_passthrough` (also asserts `rack.input` untouched and PATH_INFO unchanged), `test_metrics_rejects_other_methods_without_reading_body`, `test_stream_non_get_returns_405` |
| 10 | SSE: Rack 3 callable body, slot at dispatch → 503, retry/initial frames, throttled coalescing ≤10 Hz, keepalive, EPIPE/ECONNRESET/IOError rescue, ensure close+release, no broadcast thread | ✅ | `middleware.rb:86–139`; tests `test_stream_headers_and_rack3_callable_body` (asserts `call` yes / `each` no), `test_stream_initial_retry_and_snapshot_frames`, `test_stream_emits_changed_snapshot_and_coalesces`, `test_stream_keepalive_comment_after_idle`, `test_stream_disconnect_cleanup`, `test_stream_subscriber_cap_returns_503_and_recovers`, `test_slow_subscriber_does_not_block_observer` |
| 11 | Static: Rack::Files + default build root, index for `/monitor{,/}`, strip prefix, unescape + dot-segment/dotfile rejection, `env.merge` no mutation, cache policies, MIME overrides, charset | ✅ | `middleware.rb:141–164`, `17`; default `File.expand_path('dashboard/build', __dir__)` = `lib/citri/dashboard/build` (matches README:51); tests `test_monitor_serves_static_build`, `test_monitor_rejects_traversal_and_dot_segments` |
| 12 | Loopback-only Host check on recognized routes, 400 plain text, other paths untouched | ✅ | `middleware.rb:38–42`, `189–203`; 24-vector audit probe re-run PASS; test `test_loopback_host_check` (missing Host, port 0/99999 → 400; `localhost`/`127.0.0.1:8080`/`[::1]:8080` → 200) |
| 13 | Whitelist reads, string sanitize `[[:cntrl:]]` + UTF-8 scrub + byte caps (256/200/64), NaN/Infinity ignored, never `rack.input`, `JSON.generate` only | ✅ | `recorder.rb:366–372`, `349–364`; test `test_poisoned_fields_are_whitelisted_sanitized_and_capped`; `test_metrics_json_contains_no_prompt_content_or_unknown_keys` |
| 14 | Waves 1/2 as planned | ✅ | Commit sequence above |
| 15 | `docs/upstream-cache-session.md` draft, NOT published, PO gate | ✅ | Doc header "STATUS: NOT PUBLISHED — PO GATE"; README:88–92 repeats the gate |

Security audit fixes verified in code + tests: F1 (`middleware.rb:78` String-only limit guard, test `test_metrics_nested_limit_params_fall_back_to_default_cap`), F2 (`middleware.rb:161` nil-safe content-type, `test_monitor_options_request_does_not_crash`), F3 (`middleware.rb:168–174` realpath containment, `test_monitor_symlink_escaping_build_root_returns_404`), F8 (`rescue ArgumentError` in containment, `test_monitor_null_byte_paths_never_raise`).

## Findings

### Blocking
None.

### Notes (non-blocking)

1. **`recorder.rb:103–104` — version bumps on ignored/unknown events.** An event that matches no handler (e.g. `:bogus_event`) still increments `@version` and broadcasts, so every SSE subscriber emits a full snapshot frame with unchanged state (throttled to ≤10 Hz). This is `01-SECURITY.md` F5 (INFO). Minimal fix if desired: make the `case` return whether a handler ran and only bump/broadcast then. Already documented; harmless for a loopback observability endpoint.
2. **`recorder.rb:107` — `warn` embeds raw `e.message` (F4, INFO).** A poisoned fields hash inspected into an exception message reaches the server log unsanitized. Optional hardening: `string_value(e.message, 200)` in the warn. PO decision; log-only exposure on loopback.
3. **Subscriber-slot leak ceiling (planned, documented).** If a server dispatches `/metrics/stream` but never runs the body, the slot is held until the cap is reached. Bounded by `max_subscribers: 8`, documented in the plan; no action for Phase 1.
4. **`middleware.rb:151` — Rack::Files' own 404/304 responses pass through without `x-content-type-options: nosniff` (F7, NIT).** Constant server-authored content; add for uniformity if touched again.
5. **`middleware.rb:155` — immutable cache policy matched on the undecoded path (F6, INFO).** Percent-encoded `/immutable/` spellings get `no-cache` (under-caching, fails safe). Acceptable pre-Phase 2.

### Nits (quality — from `ponytail-review`)

- `middleware.rb:78`: shrink — `match?(/\A[+-]?\d+\z/)` + `to_i` is a hand-rolled `Integer()`. `limit = Integer(limit, exception: false)` handles nil, signs, overflow and bogus input in one line (nil → default cap, same behavior).
- `middleware.rb:58–66`: delete — `json_response` has exactly one caller (the 503 at `:92`); inline it and drop the helper.
- `recorder.rb:276`: shrink — `find_prior` manual loop; `@history.reverse_each.find { |e| e[key] == value }` says the same in one line.
- `.gitignore`: add `*.gem` so a local `gem build` artifact can't be committed accidentally.

net: ~−8 lines possible. Lean overall — the codebase has no speculative abstractions; `PHASES`, `IDLE_LIVE`, `EMPTY_STATS` constants and the injected clocks all earn their keep.

## Test-quality observations

- Assertions are schema-exact (sorted key-set comparisons against C §6.1 constants), not presence checks — good drift protection.
- Concurrency test (`test_concurrent_record_and_snapshot_remain_consistent`) exercises 3 producers + reader + subscriber churn under one quiet window and asserts both invariants (cap, key sets) and zero leaked subscribers.
- `test_slow_subscriber_does_not_block_observer` genuinely proves the observer is never blocked by a stuck writer (gate + threads, asserts emit completes while write #1 is parked).
- Snapshot mutation-isolation is asserted by tampering (`test_history_cap_and_snapshot_caps:382–390`).
- No test asserts the SSE throttle *floor* (that two changes < `min_interval` apart never produce two frames closer than `min_interval`); the coalescing test covers the aggregate behavior. Acceptable; not worth the flaky timing test.

## Summary

Phase 1 ships what the plan promised, nothing more. The wire contract is enforced by exact-schema tests, the observe bridge never blocks the engine or fabricates cache identity, all four security-audit fixes are present with RED→GREEN provenance, and packaging is clean. Approve; the notes above are optional hardening, not merge conditions.
