# Phase 1 — Security audit (`01-SECURITY.md`)

Date: 2026-12-22 · Auditor: `gsd-security-audit` (delegated, read-only) ·
Scope: all Phase 1 production files (`citri-dashboard.gemspec`, `Gemfile`,
`Rakefile`, `lib/citri/dashboard.rb`, `lib/citri/dashboard/version.rb`,
`lib/citri/dashboard/recorder.rb`, `lib/citri/dashboard/middleware.rb`,
`examples/config.ru`, `README.md`, `docs/upstream-cache-session.md`), tests,
`01-PLAN.md` and `.planning/research/citri-dashboard-contract.md`.

**Re-audit revision (2026-12-22).** Original audit at `adef18d` (production
surface identical to `8e6fb5b`) found three LOW issues (F1–F3). The fix
branch `phase1-hardening` (RED `3a041a2`, GREEN `c879c6d`, merged to `main`)
addressed them and its verification pass exposed one LOW regression (F8),
fixed by RED `2585655` / GREEN `1467a33` on `main`. Every fix is verified
against source and against the full adversarial probe set re-run under both
rack 3.2.9 and rack 3.0.11 (fresh container per version). No LOW findings
remain.

## Verdict: PASS

F1–F3 and F8 all verified FIXED at `1467a33`. Remaining residuals are
INFO/NIT only (F4–F7). No blocking issues.

Audit evidence (untracked scratch, PM may keep or delete):
`.planning/audit/probe.rb`, `.planning/audit/symlink_probe.rb` and their
`.out`/`.err` files — original-audit outputs were overwritten by re-audit
runs; the probe vectors themselves are unchanged, so the original findings
and this re-audit are reproducible from the scripts plus the fresh `.out`
files.

## Verification actually executed (final re-audit at `1467a33`)

1. Full suite, Docker `ruby:3.3`, exact command from 01-PLAN (rack 3.2.9
   pulled): `42 runs, 483 assertions, 0 failures, 0 errors, 0 skips` —
   GREEN (cumulative new tests across the two fix commits:
   `test_metrics_nested_limit_params_fall_back_to_default_cap`,
   `test_monitor_options_request_does_not_crash`,
   `test_monitor_symlink_escaping_build_root_returns_404`,
   `test_monitor_null_byte_paths_never_raise`).
2. Full adversarial probe set re-run under **both** rack 3.2.9 and
   rack 3.0.11, each in a fresh container with only that version installed
   (an initial combined-container run was rejected as invalid — `require
   'rack'` had activated 3.2.9 — and repeated cleanly; `Rack version` line
   in each `.out` file confirms the activated version).
3. `git diff adef18d..1467a33` touches only
   `lib/citri/dashboard/middleware.rb` and `test/middleware_test.rb`
   (plus planning/sketch docs in earlier commits); README/docs/examples
   untouched.
4. `gem build` verified in the original audit (unchanged files); gemspec
   file whitelist unchanged.

## Fix verification (original audit findings + regression)

### F1 — FIXED: nested `limit` params no longer raise
- `middleware.rb:78` — `limit = limit.to_i if limit.is_a?(String) && limit.match?(/\A[+-]?\d+\z/)`.
- Probe (rack 3.2.9 **and** 3.0.11): `/metrics?limit[]=1` and
  `/metrics?limit[a]=1` now return **200** with the default cap (both were
  `NoMethodError` → 500 pre-fix). Test:
  `test_metrics_nested_limit_params_fall_back_to_default_cap`.
- Semantics correct: non-String `limit` falls through to the default cap of
  12, `requests_kept` still full (13 in the populated fixture).

### F2 — FIXED: `OPTIONS /monitor/*` no longer crashes
- `middleware.rb:161` — `mime = MIME_OVERRIDES[File.extname(target)] || headers['content-type'] || 'application/octet-stream'`.
- Probe (both racks): `OPTIONS /monitor/index.html` now returns **200**
  `content-type: application/octet-stream` (was `NoMethodError` → 500).
  POST/PUT/DELETE still 405 with `allow: GET, HEAD, OPTIONS`. Test:
  `test_monitor_options_request_does_not_crash`.
- Doc note: README:51 was not updated by the fix branch; its `OPTIONS` row
  is now behaviorally accurate (200, empty body) rather than a 500, so no
  doc change is required, though PM may prefer to keep the row explicit.

### F3 — FIXED: symlink containment works, but introduced F8
- `middleware.rb:148` + `middleware.rb:167-173` (`contained_in_build_root?`):
  decoded target resolved via `File.realpath` and required to stay inside
  `File.realpath(@build_root)`; `Errno::ENOENT`/`Errno::ENOTDIR` → 404.
- Probe (both racks): `symlink.txt → ../outside-secret.txt` served via
  `/monitor/symlink.txt` now returns **404 "File not found"**, outside-root
  content never served (was 200 with `leaked=true`). Normal files inside the
  root still serve (`/monitor/index.html` → 200 in the test's post-guard
  assertion). Test: `test_monitor_symlink_escaping_build_root_returns_404`.
- Missing build root (`Errno::ENOENT` on the root realpath) still yields the
  documented Phase 1 404 — no behavior change there.

### F8 — FIXED: null-byte paths no longer raise
- `middleware.rb:172` —
  `rescue Errno::ENOENT, Errno::ENOTDIR, ArgumentError` →
  `contained_in_build_root?` returns false → clean 404 for any decoded
  null-byte path.
- Probe (rack 3.2.9 **and** 3.0.11, fresh containers): `/monitor/%00`,
  `/monitor/sub%00.txt`, `/monitor/x%00y` all return **404** with no
  outside-root content (were `ArgumentError` → 500 at `c879c6d`, clean 400
  before the F3 fix). Symlink containment untouched
  (`/monitor/symlink.txt` → 404). Test:
  `test_monitor_null_byte_paths_never_raise` (asserts 400-or-404 and no
  leak for all three vectors).

## Findings (current, ranked)

### F4 — INFO (unchanged): `warn` lines may embed unsanitized engine exception text
- **Where:** `lib/citri/dashboard/recorder.rb:107` —
  `warn "citri-dashboard: observer failed on #{event}: #{e.class}: #{e.message}"`.
  `e.message` (e.g. `NoMethodError` with an inspected fields hash) may contain
  engine-supplied content and newlines → log-forging into stderr. The
  drop-stale warning (`recorder.rb:156`) is safe (uses the sanitized id).
- **Smallest fix:** reuse `string_value(e.message, 200)` (or strip
  `[[:cntrl:]]`) before interpolating. Cosmetic-to-low; stderr only.

### F5 — INFO (unchanged): version bumps on ignored events cause redundant SSE frames
- **Where:** `lib/citri/dashboard/recorder.rb:103` bumps `@version` for
  every record call, including events the recorder ignores (unknown event,
  foreign id); `middleware.rb` SSE writer writes a fresh snapshot whenever
  the version changed. A chatty ignored-event stream yields extra
  full-snapshot frames (still throttled ≤10 Hz). Not a security issue.

### F6 — INFO (unchanged): immutable cache policy evaluated on the undecoded path
- **Where:** `middleware.rb` static-handler cache-control selection —
  `target.include?('/immutable/')` misses percent-encoded spellings
  (`/monitor/_app/%69mmutable/app.js` → served 200 from the immutable dir
  with `cache-control: no-cache` in the probe, both racks). Fails safe
  (under-caching, never over-caching).

### F7 — NIT (unchanged): 400/405/404 plain-text responses lack `x-content-type-options: nosniff`
- Constant server-authored content, no reflection — no realistic sniffing
  risk; add the header for uniformity if desired.

## Threat table (STRIDE-ish, re-verified at `1467a33`)

| # | Threat | Vector | Mitigated by (code line) | Residual risk |
|---|--------|--------|--------------------------|---------------|
| T1 | Spoofing — Host header to reach dashboard from non-loopback | Crafted `HTTP_HOST` (decimal/octal/short IPv4, IPv4-mapped IPv6, zone id, bad port) | `middleware.rb:194-208` regex + `IPAddr#loopback?`; 24-vector probe re-run: `127.1`/`0177.0.0.1`/`2130706433`/`999.999.1.1`/`[::1%eth0]`/`0.0.0.0`/`::1`/bad ports → 400; missing/empty Host → 400. Test: `test_loopback_host_check` | Middleware trusts `HTTP_HOST` by design; behind a rewriting reverse proxy the check is void — documented loopback-only posture (README:53-55, contract §5.7) |
| T2 | Info disclosure — prompt/response content in JSON/storage/logs | Poisoned observe fields | Whitelist-only reads (`recorder.rb:152-258`), `string_value` sanitize+cap (`recorder.rb:366-372`); `error_message` never emitted (`recorder.rb:207-208`); `JSON.generate` only (`middleware.rb:64,83,116,123`). Tests: `test_poisoned_fields_are_whitelisted_sanitized_and_capped`, `test_metrics_json_contains_no_prompt_content_or_unknown_keys`. Probe F: `finish "err\ninj"`→`"errinj"`, `error "Evil\nHeader"`→`"EvilHeader"`, null byte stripped from id, `Float::INFINITY`→`0.0`, JSON generates | None material |
| T3 | Info disclosure — fabricated cache identity (false telemetry) | Inference from `cached_tokens` | `cache_cause` computed only from real hook fields (`recorder.rb:260-272`); cache fields null on 0.1.4. Tests: `test_optional_cache_fields_null_without_hook`, `test_optional_cache_fields_surface_when_present` | None |
| T4 | DoS — unbounded memory via query params | `?limit=`, `?all_requests=` | Strict String-only parse + clamp `[limit, history_limit].min` (`middleware.rb:78`, `recorder.rb:126-133`); `all_requests` exact `'true'` (`middleware.rb:76`); history capped at 500 with shift (`recorder.rb:246-247`); `parse_query` rescues malformed query strings (`middleware.rb:169-173`). Tests: `test_history_cap_and_snapshot_caps`, `test_metrics_nested_limit_params_fall_back_to_default_cap` | None material (F1/F8 closed: nested params and all probe vectors → 200) |
| T5 | DoS — path traversal / dot segments / symlinks / null bytes on `/monitor*` | `%2e%2e`, `%252e%252e`, `..%2f`, `./`, `//`, `%00`, planted symlinks | Middleware dot-segment guard on decoded path (`middleware.rb:146-147`) + realpath containment with `ArgumentError` rescue (`middleware.rb:148, 167-173`, F3/F8) + Rack::Files `clean_path_info` backstop. Probe (both racks): all traversal vectors → 404, null-byte vectors → 404, zero outside-root leakage, symlink → 404; `Rack::Files` direct also 404s (`/../x`, `/%2e%2e/x`). Tests: `test_monitor_rejects_traversal_and_dot_segments`, `test_monitor_symlink_escaping_build_root_returns_404`, `test_monitor_null_byte_paths_never_raise` | None material |
| T6 | DoS — SSE subscriber exhaustion / slow clients | Many or slow `GET /metrics/stream` | Cap 8 → 503 JSON `no-store`; slot released in body `ensure` incl. on write errors; per-connection writer loop, no queue, observer never blocked; coalesced ≤10 Hz + 15 s keepalive. Tests: `test_stream_subscriber_cap_returns_503_and_recovers`, `test_slow_subscriber_does_not_block_observer`, `test_stream_disconnect_cleanup`, `test_stream_keepalive_comment_after_idle` | Slot leaks if a Rack server never invokes the callable body — bounded by the cap of 8, documented ceiling (01-PLAN edge cases) |
| T7 | DoS — thread-safety violation under concurrent record/snapshot | Parallel events + readers | One `Mutex` + one `ConditionVariable` guard all state (`recorder.rb:42-43, 97-105`); snapshot dups state under lock and computes outside it (`recorder.rb:117-133`); SSE writer never holds the recorder lock during writes/serialization. Test: `test_concurrent_record_and_snapshot_remain_consistent` | None observed |
| T8 | Info disclosure — secrets, credentials, environment | Repo/config inspection | No `ENV` reads, no network code, no credentials in any Phase 1 file (grep clean); `/metrics` → `cache-control: no-store` + nosniff; SSE `no-cache`; static immutable/no-cache policy; `docs/upstream-cache-session.md:3-5` marked **"STATUS: NOT PUBLISHED — PO GATE"**; `git remote -v` empty, no push/issue/PR in history | Publication of the upstream draft remains a PO gate |
| T9 | Dependency/packaging hygiene | Supply chain | `add_dependency 'rack', '~> 3.0'` only (gemspec); no `citri` runtime dep (duck-typed); gemspec file whitelist verified by `gem spec files` (LICENSE, README, 4 lib files). No `eval`/`Open3`/`system`/backticks in `lib/` | gemspec emits a rubygems warning about unbounded **dev** deps (`rake`/`rackup`/`webrick`) — dev-only, cosmetic |
| T10 | Tampering — cache-control/policy bypass on static assets | Encoded path trickery | Immutable check runs on the undecoded target | **F6**: percent-encoded `i` in the immutable dir gets `no-cache` — under-caching only, fails safe |

## Host-check probe record (24 vectors, re-run on both rack versions, unchanged)

Accepted (200): `127.0.0.1:8080`, `localhost`, `LOCALHOST`, `localhost.`,
`[::1]:8080`, `127.0.0.1:0080`, `[::ffff:127.0.0.1]:80` (IPv4-mapped
loopback — semantically loopback, acceptable). Rejected (400): missing,
empty, `example.org`, `127.1`, `0177.0.0.1` (octal), `2130706433` (decimal),
`999.999.1.1`, ports `0/99999/65536`, `[::1]:` (empty port), `[::2]`,
`0.0.0.0`, bare `::1`, zone id `[::1%eth0]`, trailing garbage
(`localhost:8080:90`), newline-terminated host. No bypass found.

## PO / PM decision items

1. **No blocking items remain.** F1–F3 and F8 are closed at `1467a33`; the
   remaining findings are INFO/NIT only.
2. **F4 log sanitization** — optional hardening
   (`recorder.rb:107`, control-char strip on the interpolated `e.message`);
   not required for Phase 1.
3. **F5/F6/F7** — record, no action needed for Phase 1; revisit with review.
4. **README** — no change required after F2 (OPTIONS now returns 200 empty
   instead of 500); PM may still prefer to annotate the row.
5. **Upstream draft gate.** `docs/upstream-cache-session.md` remains marked
   NOT PUBLISHED with no remote configured; publication stays PO-owned.
6. **Verify note for `01-VERIFY.md`:** the final re-audit ran the suite once
   GREEN (42/483) on `main` (`1467a33`); the verify gate still owns the
   twice-run protocol and `ruby -c` sweep.
