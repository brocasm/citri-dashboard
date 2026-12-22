# citri-dashboard — contract research (`Citri::OpenAI#observe` → metrics / SSE)

Date: 2026-12-22
Scope: research only; no production code, no sub-repo changes.
Authoritative sources inspected:

- `citri-core` 0.1.4 (`30c9da6`, release of `60fe56b`): `lib/citri/open_ai.rb`,
  `lib/citri/prompt_cache.rb`, `test/open_ai_test.rb`.
- Upstream maintainer answer on `kazuho/citri#2` (quoted in
  `.planning/notes/decision-separate-gem.md`): metrics/monitor belong in a
  separate gem, as Rack middleware added in `config.ru`, fed by
  `engine.observe`.
- Archived reference port: `.planning/archive/pr2-metrics-monitor/`
  (`lib/citri/metrics.rb`, `lib/citri/monitor_page.rb`, `test/metrics_test.rb`,
  `test/open_ai_test.rb`, `CONTRACT.md`, `commits.txt`).
- Prior local implementation of the keyless park id is still recoverable in
  the `citri-core` git object store (commits `086b6c2`, `3a5d73e`; both
  unreachable after the reset). Used only as design evidence; `citri-core`
  was not modified.
- PO decisions already fixed: gem/dir `citri-dashboard` at
  `/root/workspace/citri-project/citri-dashboard`; transports `/metrics/stream`
  (SSE) + `/metrics` JSON polling fallback; never fabricate `cache_session` /
  "park #N" / cold-cache keyless values; request an additional upstream core
  hook rather than inventing heuristics.

---

## 1. Exact `observe` contract (core 0.1.4)

### 1.1 Registration and delivery

- API: `engine.observe { |event, fields| ... }`
  (`lib/citri/open_ai.rb:145-148`). It appends the block to `@observers` and
  returns `self`. There is **no unregister / reset API**. Register once at
  boot (middleware `#initialize`, before the app starts serving). Registering
  the same middleware twice duplicates every record.
- Callback shape: `observer.call(event, fields)` where `event` is a Symbol and
  `fields` is a Hash with Symbol keys (`notify`, `open_ai.rb:282-288`).
- Return value is ignored; the observer only observes. An observer raising
  `StandardError` is logged and skipped for that event:
  `"citri: an observer failed on #{event}: #{e.class}: #{e.message}"`
  (`open_ai.rb:286`). The completion response is not changed or aborted.
- Threading: observer callbacks run **on the request's thread, while that
  thread holds `SLOT`** (`open_ai.rb:238-273`). `SLOT` is the process-wide
  completion mutex. On a single engine instance, at most one completion is in
  flight, so at most one active request's events occur at a time. The
  middleware's own work on the observer path must be very short and must never
  perform network I/O, JSON serialization of large payloads, disk I/O, or wait
  on a client.
- Error isolation: `notify` rescues `StandardError` per observer. Still wrap
  the middleware's own observer body defensively: an unexpected error loses
  that event, and repeated errors spam `warn`.
- Registering after a completion has begun is not supported by the API (a
  request already past `:start` will not be tracked consistently). Register at
  initialization.

### 1.2 Events and fields

`:start` — emitted inside `generate`, after `SLOT` is acquired and before
`complete` (`open_ai.rb:242`):

| Field | Type | Meaning |
|---|---|---|
| `id` | String | Completion id, `"cmpl-"` or `"chatcmpl-"` + 24 random hex chars (`open_ai.rb:234`). |
| `prompt_tokens` | Integer | Total prompt token count from `prepare` (`prepared.prompt_tokens`); includes tokens served from cache. |
| `limit` | Integer | Output token cap after clamping: `[room, requested_limit].min` (room = `context_size - prompt_tokens`). May be `0` for a pre-encode request (`n_predict: 0`). |

`:progress` (prefill) — emitted by the `timings.on_progress` wrapper installed
when observers exist (`open_ai.rb:243-248`, fed by `Timings#report_progress`,
`open_ai.rb:73-76`):

| Field | Type | Meaning |
|---|---|---|
| `id` | String | Same completion id. |
| `processed` | Integer | Tokens processed so far, **including cached tokens**: the first report (from `start_prompt`) has `processed = cache_n`; `advance_prompt(n)` adds `n`; `finish_prompt` sets `processed = cache_n + prompt_n`. |
| `total` | Integer | `cache_n + prompt_n` — the full prompt token count (same value as `:start`'s `prompt_tokens`, barring an engine-specific mismatch). |

No `cache` / `cache_n` key is present in `:progress` in 0.1.4 (the engine's
`on_progress` internal hash has it, but `notify` forwards only `processed` and
`total`).

`:progress` (decode) — emitted in the wrapped `emit` just **before** each piece
of output is handed to the HTTP layer (`open_ai.rb:249-253`):

| Field | Type | Meaning |
|---|---|---|
| `id` | String | Same completion id. |
| `field` | Symbol | One of `:content`, `:reasoning_content`, `:tool_calls`. The output value is **not** passed to observers (privacy by construction). |

Important consequences:

- There is **no token count** in decode progress. One callback corresponds to
  one `emit` invocation, not necessarily one token: `Output#write`
  (`open_ai.rb:115-127`) buffers unfinished UTF-8 bytes and stop-sequence
  suffixes, so emitted pieces can combine or delay tokens; a `tool_calls`
  piece can carry a batch of calls. Callback count is an output-piece count,
  never a token count.
- There is no sub-phase beyond the output field (`:reasoning_content` ≈
  thinking, `:content` ≈ writing, `:tool_calls` ≈ tool call).

`:finish` — emitted in the `ensure` block, still inside `SLOT`
(`open_ai.rb:270-272`):

| Field | Type | Meaning |
|---|---|---|
| `id` | String | Same completion id. |
| `finish` | String | Engine finish reason (`"stop"`, `"length"`, `"tool_calls"`, …) on success; `"error"` when a `StandardError` was raised; `"disconnect"` when `Citri::Cancelled` was raised (client closed stream / EPIPE / ECONNRESET / IOError). |
| `usage` | Hash or nil | `nil` unless `complete` returned normally. Otherwise `{prompt_tokens: Integer, prompt_tokens_details: {cached_tokens: Integer}, completion_tokens: Integer, total_tokens: Integer}` (`open_ai.rb:260-261`). `completion_tokens == timings.predicted_n`. On error/disconnect it is `nil`. |
| `timings` | Hash or nil | `Timings#to_h`; `nil` only if `to_h` itself raises, which happens when generation failed before `start_prompt` initialized `@prompt_n` (the call is wrapped in `rescue nil` at `open_ai.rb:271`). On errors/disconnects after prompt start, partial timings are present. |
| `error` | String or nil | Exception class name (`e.class.name`, e.g. `"RuntimeError"`) for `StandardError`; `nil` on success and on `disconnect` (Cancelled is rescued separately and never reaches the StandardError rescue). No message text. |

Every completion that reaches `generate` emits `:start`, zero or more
`:progress`, and exactly one `:finish`, all with the same `id`. Requests
rejected before generation (invalid JSON, bad arguments in `prepare`, wrong
content-type, 404/405) emit **no** events.

### 1.3 `Timings#to_h` keys (core 0.1.4)

From `open_ai.rb:90-101`:

| Key | Type | Unit / meaning |
|---|---|---|
| `cache_n` | Integer | Number of prompt tokens already cached and reused (`PromptCache` position). |
| `prompt_n` | Integer | Fresh prompt tokens prefilled (`prompt_tokens - cache_n` in the normal PromptCache path; the fresh count passed to `start_prompt`). |
| `prompt_ms` | Float | Prefill time in milliseconds; `0.0` if no fresh prompt tokens. Excludes time spent in `timings.excluded` blocks during prefill. |
| `prompt_per_token_ms` | Float | ms per fresh prompt token; `0.0` if none. |
| `prompt_per_second` | Float | Fresh prefill tokens/second (`1000 * prompt_n / prompt_ms`); `0.0` when `prompt_ms <= 0`. |
| `predicted_n` | Integer | Tokens generated (incremented by `record_token`). |
| `predicted_ms` | Float | Decode time in milliseconds; measured from `finish_prompt` to the last recorded token, with `steps = max(predicted_n - 1, 0)` and excluding `timings.excluded` during decode. `0.0` when `predicted_n <= 1`. |
| `predicted_per_token_ms` | Float | ms per decode step (`decode_ms / steps`); `0.0` if no steps. |
| `predicted_per_second` | Float | Decode tokens/second using `steps / predicted_ms`; `0.0` if `decode_ms <= 0`. The first generated token is excluded from both numerator and denominator. |
| `draft_n` | Integer | **Conditionally present**: only when `@draft_n` is positive (`to_h` merges it only in that case, `open_ai.rb:100`). Speculative draft tokens offered. |
| `draft_n_accepted` | Integer | Present with the same condition as `draft_n`; accepted draft tokens. |

Draft keys are **absent**, not zero, when no drafts were recorded (including
non-drafting engines and `--disable-draft`). Consumers must write
`timings[:draft_n] || 0`, never assume the key exists. Do not confuse these
names with the older pre-PR reference fields `drafts_offered` /
`drafts_accepted`: that was the old core/PR naming. The new gem should expose
the totals under either name as long as it consistently maps `draft_n →
drafts_offered` / `drafts_accepted` (or keeps `draft_n`; decide once in the
schema).

`Timings#to_h` provides nothing about cache identity, cache key, park id,
request id (outside the event), error text, or request wall time.

---

## 2. Reference `Citri::Metrics` features vs. what `observe` can actually feed

Reference features (archived `lib/citri/metrics.rb` + `monitor_page.rb`):

- bounded history of finished requests (`HISTORY_LIMIT = 500`), snapshot cap
  12, `?all_requests=true`, `?limit=N`;
- cumulative totals: `requests`, `prompt_tokens`, `cached_tokens`,
  `output_tokens`, `prompt_ms`, `decode_ms`, `drafts_offered`,
  `drafts_accepted`, `requests_rejected`;
- per-request entry: `id`, `time`, `duration_s`, `finish`, `prompt_tokens`,
  `cached_tokens`, `output_tokens`, `prompt_ms`, `decode_ms`, `decode_tok_s`,
  `prefill_tok_s`, `cache_key`, `conversation_id`, `cache_session`,
  `drafts_offered`, `drafts_accepted`, `error_message`;
- aggregates `stats` over history: mean/median/p95/min/max/n for
  `decode_tok_s`, `prompt_tok_s`, `wall_s`;
- `finish_counts`;
- live state: `state`, `busy`, `elapsed_s`, `prompt_tokens`,
  `prompt_processed`, `prompt_total`, `max_output_tokens`, `generated`,
  `tok_s`, `phase`, `park`;
- `/metrics` JSON envelope including `engine: {model, max_context, images}`;
- `/metrics/prometheus` (and `?format=prometheus` / `Accept: text/plain`
  negotiation) exposition with `llamacpp:*` and `citri:*` metrics;
- `/monitor` standalone HTML page polling `/metrics?all_requests=true` every
  2 s, showing live progress, totals, cold-cache causes, request table, error
  log.

### 2.1 Derivable from `observe`

| Reference feature | Derivation |
|---|---|
| History bounded at 500 | Append one entry on each `:finish`; `shift` while `size > 500`. |
| `requests` total | Increment once per `:finish` (including `error` / `disconnect`). |
| `prompt_tokens` total | `usage[:prompt_tokens]` when present; on error before usage, fall back to `:start`'s `prompt_tokens` (matches old behavior). |
| `cached_tokens` total | `usage[:prompt_tokens_details][:cached_tokens]` when present; fall back to `timings[:cache_n]` when partial timings exist; else `0`. |
| `output_tokens` total | `timings[:predicted_n]` when present; else `0`. |
| `prompt_ms`, `decode_ms` totals | `timings[:prompt_ms]`, `timings[:predicted_ms]`; else `0.0`. |
| drafts totals / per entry | `timings[:draft_n] || 0`, `timings[:draft_n_accepted] || 0`; 0 when keys are absent. |
| `decode_tok_s` per entry | `timings[:predicted_per_second]` (tokens/s; 0.0 if unavailable). |
| `prefill_tok_s` per entry | `timings[:prompt_per_second]` (tokens/s of fresh tokens); equivalent fallback `(prompt_tokens - cached_tokens) / (prompt_ms / 1000.0)` when usage/timings are inconsistent; 0.0 if `prompt_ms <= 0`. |
| `finish` | `:finish`'s `finish` string. |
| `id` | `:start`/`:finish`'s `id`. |
| `time` | Wall-clock epoch seconds at middleware receipt of `:start` (or `Time.now.to_f` rounded); for a request that fails before progress, still available from `:start`. |
| `duration_s` | Monotonic time from receipt of `:start` to receipt of `:finish`. This is generation wall time only: it excludes request parsing, `prepare`, waiting for `SLOT`, and response write after `:finish`. (The old core measured from the same point, after `prepare`.) |
| `error_message` | **Not derivable as text.** Only `error` (class name) is provided; store `error_class` instead. Do not invent a message. |
| `stats` aggregates | Derived over the bounded history exactly like the reference (`decode_tok_s`, `prompt_tok_s`, `wall_s`), skipping non-positive values; empty stats are zeroed with `n: 0`. |
| `finish_counts` | Count `finish` values in history; expose only seen keys (frontend defaults missing to 0). |
| `live.state` / `busy` | Event sequence: `:start` → prefill/busy; first decode `:progress` field → decode/busy; `:finish` → idle/not busy. |
| `live.elapsed_s` | Computed at read time as `monotonic_now - active_started_at`, rounded (e.g. 3 decimals); 0.0 when idle. |
| `live.prompt_tokens`, `prompt_total`, `max_output_tokens` | `:start` gives `prompt_tokens` and `limit`; prefill `:progress` gives `processed`/`total`. |
| `live.prompt_processed` | Prefill `:progress` processed. |
| `live.tok_s` (during prefill) | Approximate live prefill rate from deltas of `processed` over monotonic time, starting from the first prefill report (whose `processed` includes cached tokens). Only valid during prefill; see limitations below. |
| `live.phase` (sub-phase) | From decode `:progress` `field`: `:reasoning_content` → `"thinking"`, `:content` → `"writing"`, `:tool_calls` → `"tool_call"`; during prefill `"prefill"`; null when idle. This replaces the old engine-provided phase argument, which no longer exists. |
| `engine` envelope | At middleware init, read `engine.model_id`, `engine.context_size`, `engine.properties.dig(:modalities, :vision)` (engines expose `model_id`, `context_size`, `properties` per the contract; values are static). Guard missing methods with `respond_to?` and emit `null`/false defaults. |
| `/metrics` / `/metrics/prometheus` routes | Middleware-owned; same JSON/Prometheus shapes minus non-derivable fields; Prometheus text only constant metric names + numeric values. |
| `/monitor` behavior | Reimplemented by the SvelteKit static frontend consuming JSON/SSE; the legacy HTML page is not required to be ported verbatim. |

### 2.2 NOT derivable from `observe` alone (must not be fabricated)

1. **`cache_session` / "park #N"** — `observe` carries no cache session or park
   id. `cache_n` / `usage.cached_tokens` only tells how many prefix tokens
   matched; it does not identify the cache session. Details in §8.1.
2. **Keyless cold-cache detection** — needs to know (a) whether a request was
   keyless and (b) which keyless session it belonged to, to compare with the
   prior request in that session. `observe` provides neither `cache_key` nor
   `cache_session`; `cached_tokens == 0` alone cannot distinguish a true cold
   start from a prefix divergence, a key change, `cache_prompt: false`, an
   engine not using `PromptCache`, or a failure before `start_prompt`.
3. **`cache_key` and `conversation_id`** — the old core passed
   `request.cache_key` and the `X-Conversation-Id` header into `Metrics#record`.
   `observe` events carry neither. They cannot be reliably reconstructed by the
   middleware without reading/replaying `rack.input` and duplicating core's
   defaulting (`prompt_cache_key` falls back to the conversation id) and
   parsing rules — out of scope and fragile.
4. **Exact live decode token count / live decode tok/s** — decode `:progress`
   carries only `field`, no token count and no value. The count of `:progress`
   field events is a count of emitted pieces, which can differ from
   `predicted_n` due to UTF-8/stop buffering, tool-call batching, and empty
   pieces. `predicted_n` and `predicted_per_second` are only known at `:finish`.
   Exposing `output_pieces` is honest; calling it tokens or computing a
   "tok/s" from it is fabricated.
5. **Error message text** — only the exception class name is exposed
   (`error`). The old `error_message` included a sanitized message. The new
   contract is stricter (better); store `error_class` and never claim a message.
6. **Rejected requests / memory-guard 503 (`finish: "rejected"`,
   `requests_rejected`)** — the guard path (PR #25/GRD) ran before `:start` and
   was reverted from upstream 0.1.4; `observe` has no event for refused
   requests. Do not emit a constant-zero `requests_rejected` metric as if it
   were measured; omit it (or clearly label unsupported) until an upstream
   event exists.
7. **Full request wall time including `prepare` / queue** — observe starts
   after `prepare` and after `SLOT` acquisition. `duration_s` is generation wall
   time only. Measuring the HTTP request in the middleware would couple it to
   routing/body streaming; do not pretend it equals the reference field.
8. **`finishing` as a sustained phase** — `:finish` is instantaneous; there is
   no observe event before it that marks a "finishing" interval. Use
   `idle`/`prefill`/`decode` as sustained states; the terminal `:finish`
   transitions directly to idle and appends history.

### 2.3 Optional hook seam

Design the internal recorder so the future upstream cache fields plug in with
no changes to the state machine or frontend contract:

- On `:start`, optionally read `fields[:cache_key]` (String|nil) and
  `fields[:conversation_id]` (String|nil) **if the keys are present**.
- On prefill `:progress` and `:finish`, optionally read
  `fields[:cache_session]` (Integer|nil) **if present**; prefill progress sets
  `live.park` while busy; `:finish` stores it in the history entry.
- Always emit the schema keys with `null` when the hook is absent. Never
  derive them from `cached_tokens`/`timings[:cache_n]`.
- Compute `cache_cause` only when real identity fields exist (rule in §6).
- No feature flag is strictly required: a non-null `cache_key` or
  `cache_session` means the hook is active for that request. If all values are
  null, the frontend must display "unavailable", not "keyless"/"cold".
- This seam matches the exact fields proposed in §8.4.

---

## 3. Lifecycle, concurrency, and safety constraints

### 3.1 Observer path (hot path)

- The observer runs on the request thread while `SLOT` is held. The completion
  cannot progress until the observer returns, and `/slots` reports the engine
  as busy. Budget: a few microseconds per event; prefill/decode events can be
  frequent (one per output piece).
- Allowed on the observer path: acquire one short `Mutex`, update a few
  integers/floats/strings (length-capped), increment a version counter, signal
  a `ConditionVariable`, release. Nothing else.
- Forbidden on the observer path: JSON generation, socket/SSE writes, disk,
  logging on the happy path, calling `engine` metadata methods, waiting on
  subscriber queues, sleeping, spawning threads, or taking a second lock.
- Wrap the whole observer body in `rescue StandardError` (log once/throttle if
  desired) so a bug cannot repeatedly hit core's warning path. Core still
  protects the response either way.
- No prompt/response output reaches the observer; never capture `field`'s
  value (there is none), request bodies, or `rack.input`.

### 3.2 Shared state and thread safety

- One `Mutex` guards: active live state, bounded history array, totals, stats
  inputs (derived from history), version counter, and the SSE subscriber set.
- Readers (`/metrics`, SSE body) take the lock only to copy a snapshot
  (history entries `dup`, live hash `dup`, totals `dup`), then format/serialize
  outside the lock. Snapshot entries must be isolated from stored history.
- `ConditionVariable` broadcast on state change wakes SSE writer threads; the
  observer does not wait for them.
- History cap: 500 entries, `shift` on append. Default response cap 12. No
  other unbounded collections. String fields (id, cache key, conversation id,
  error class) capped in length (e.g. 256 bytes) before storage to bound memory
  from hostile client keys.
- Monotonic clock for elapsed/durations/rates (`Process.clock_gettime(Process::CLOCK_MONOTONIC)`);
  wall clock only for the display timestamp (`Time.now.to_f`). Never compute
  durations from wall time (NTP/clock jumps).
- `observe` callbacks for an engine are serialized by `SLOT`, but still guard
  with the mutex: `/metrics` and SSE threads read concurrently, and an engine
  could call observers from other paths/tests.
- Multiple middleware instances observing the same engine would duplicate
  records (no unregister API). Construct exactly one per engine per process.
- Metrics are per-process and per-engine instance. WEBrick is threaded but
  single-process here; do not claim cross-process aggregation.

### 3.3 Event ordering, ids, and defensive handling

- Normal sequence: `:start` → (prefill `:progress` reports)* → (decode
  `:progress` field)* → `:finish`, all same id, one request at a time.
- Track `active_id`. On `:start`: if there is an existing active request with
  a different id (should be impossible with `SLOT`), drop the stale live state
  **without** appending fabricated history, log a warning, then start the new
  request. On `:progress` / `:finish` with an id different from `active_id`
  (or no active request): ignore and log (never mutate another request's
  state, never append partial history).
- Duplicate `:finish` for an already-finished id: ignore.
- Id collisions: ids are random per completion; collisions are negligible.
  History entries are independent; do not key state solely by id beyond the
  active request.
- On `:finish`: append entry with its `id` (the event's id), reset live to idle
  (retain last prompt tokens for display, as the reference did), clear
  park/phase/output-piece state, clear active id.
- If a request fails before usage exists (`usage == nil`, `timings == nil`):
  still record one history entry from `:start` data (`prompt_tokens`,
  `limit`), `finish: "error"`, `error_class`, zero output/cached, zero
  rates/durations except `duration_s` from start→finish. That is what the old
  core did for failures before/inside generation. Do not drop the request.

### 3.4 SSE subscriber lifecycle

- Subscribers are tracked in a bounded set (e.g. max 8 concurrent SSE
  connections) under the same mutex. Over the cap: respond `503` (JSON/text)
  so the client falls back to `/metrics` polling; do not silently hang.
- Registration happens when the streaming body starts (or at request dispatch
  once headers are accepted); unregister in `ensure` on any exit path
  (disconnect, write error, server shutdown, body close).
- The SSE writer thread never holds the state mutex while writing to the
  socket. It copies the latest snapshot and writes outside the lock.
- Slow subscribers cannot affect the observer: there is no per-event queue;
  each writer only reads the latest snapshot. Coalescing means a slow or
  stalled client skips intermediate states, never builds an unbounded backlog.
  If a design ever adds a queue, it must be bounded with non-blocking
  push/drop and never block the observer; the latest-snapshot design is
  simpler and preferred.
- No background broadcaster thread is required; each connection's body thread
  waits on the condition variable and writes its own snapshots. A dead
  connection consumes at most one WEBrick thread until its keepalive write
  fails; subscriber cap bounds that exposure.
- On write error rescue `Errno::EPIPE`, `Errno::ECONNRESET`, `IOError` (and
  similar closed-stream errors), exit quietly; always `stream.close` (rescue
  nil) and unregister.

---

## 4. Rates, phase inference, clocks, and SSE mechanics

### 4.1 Per-request state and phase inference

State on `:start`:

- `id = fields[:id]`
- busy = true; state = `"prefill"`; phase = `"prefill"`
- `started_at = monotonic_now`; `wall_time = Time.now.to_f`
- `prompt_tokens = fields[:prompt_tokens]` (total)
- `total = fields[:prompt_tokens]`; `processed = 0`
- `max_output_tokens = fields[:limit]`
- prefill baseline unset until first prefill `:progress`; output pieces = 0;
  park = `fields[:cache_session]` if the optional hook is present (normally
  unavailable at `:start`).

On prefill `:progress` (`fields.key?(:processed)` and no `:field`):

- state remains prefill; if current state was decode, ignore/log (out of order).
- If this is the first prefill report: `prefill_t0 = monotonic_now`,
  `prefill_base = fields[:processed]` (equals cached token count),
  `processed = fields[:processed]`, `total = fields[:total]`, and
  `live.tok_s = ((processed - prefill_base) / (monotonic_now - prefill_t0)).round(2)`
  → 0.0 on the first report. On subsequent reports use the same formula with
  current monotonic time. This measures fresh prefill rate; it excludes cached
  tokens because the baseline starts at `processed = cache_n`. It does not
  include time before the first report (negligible).
- `live.prompt_tokens = total` (or keep `:start` value; they should match).
- Optional `cache_session`: if present and non-nil, set `live.park`.

On decode `:progress` (`fields.key?(:field)`):

- Transition state to `"decode"` (if first such event); set `phase`:
  `:reasoning_content → "thinking"`, `:content → "writing"`,
  `:tool_calls → "tool_call"`, unknown → nil; keep last `field` if desired.
- Increment `output_pieces += 1`.
- Set `prompt_processed = prompt_total` (prefill is done); keep
  `prompt_tokens`/`total`.
- **`live.tok_s = nil`** during decode (not derivable). Do not use output-piece
  count / elapsed as tokens/s.
- `live.generated` is not exposed (or is explicitly `null` / unavailable);
  only `output_pieces` is real. `max_output_tokens` is still known from
  `:start` for the denominator.

On `:finish`:

- Record entry: see §6. Use `usage` and `timings` when present.
  - `prompt_tokens`: `usage[:prompt_tokens]` if usage, else `:start` total.
  - `cached_tokens`: `usage[:prompt_tokens_details][:cached_tokens]` if usage,
    else `timings[:cache_n]` if timings, else 0.
  - `output_tokens`: `timings[:predicted_n]` if timings else 0.
  - `prompt_ms`: `timings[:prompt_ms]` or 0.0.
  - `decode_ms`: `timings[:predicted_ms]` or 0.0.
  - `prefill_tok_s`: `timings[:prompt_per_second]` if timings else 0.0 (or
    fallback formula from prompt_tokens/cached/prompt_ms when `timings` is
    partial).
  - `decode_tok_s`: `timings[:predicted_per_second]` or 0.0.
  - `drafts_offered`: `timings[:draft_n] || 0`; `drafts_accepted`:
    `timings[:draft_n_accepted] || 0`.
  - `duration_s = (monotonic_now - started_at).round(3)`.
  - `finish`: `fields[:finish]`; `error_class`: `fields[:error]` (nil on
    success/disconnect); optional cache fields from `fields`.
- Reset live to idle: busy false, state `"idle"`, phase nil, id nil,
  elapsed_s 0.0, prompt_tokens = last request's prompt tokens (reference kept
  the previous context while idle), prompt_processed 0, prompt_total 0,
  max_output_tokens nil, output_pieces 0, tok_s 0.0, park nil.
- `finishing` is not a stored sustained state: the `:finish` handler atomically
  records and returns to idle.

Error states: an `:finish` with `finish: "error"` or `"disconnect"` follows the
same path; `live` returns to idle and the entry carries the error finish and,
for `error`, the class name. There is no separate persistent "error" live
state (the reference also ended idle after errors).

### 4.2 Rate summary

- **Prefill (finished):** `prompt_per_second` = fresh prefill tokens/s; uses
  `prompt_n` / `prompt_ms` (cached excluded, `excluded` blocks excluded).
- **Decode (finished):** `predicted_per_second` = generated decode steps/s;
  first token excluded (`predicted_n - 1` over `predicted_ms`). If
  `predicted_n <= 1` or `predicted_ms <= 0`, it is `0.0`.
- **Live prefill:** delta of `processed` over monotonic time since first
  prefill report, as above; safe and useful for the live progress card.
- **Live decode:** unavailable (null). `live.output_pieces` is an event count,
  not a token count. Polling/SSE clients should render decode progress without
  a tok/s number (or "—") until a future core hook exposes token progress.
- **Total aggregate stats:** computed from stored per-request rates over the
  500-entry history; skip values `<= 0`; percentile via linear interpolation
  like the reference. Empty → `{mean:0.0, median:0.0, p95:0.0, min:0.0, max:0.0, n:0}`.
- Use a single arithmetic style consistently (round rates to 2 decimals in
  entries/stat means, as the reference did for stats; document rounding in
  schema). Do not round raw totals.

### 4.3 Clock strategy

- `Process.clock_gettime(Process::CLOCK_MONOTONIC)` (float seconds) for:
  live elapsed, `duration_s`, live prefill rate deltas, SSE wait deadlines and
  keepalive scheduling, subscriber timeouts.
- `Time.now.to_f` (epoch seconds, float) only for the history `time` field and
  optional snapshot `time`. Wall clock is never used for durations/rates.
- No timers per request; no threads on the observer path. SSE wait uses the
  existing connection thread with `ConditionVariable#wait(mutex, timeout)`.
- Snapshot generation timestamp is taken at read time; live `elapsed_s` and
  `tok_s` are recomputed from monotonic timestamps when the snapshot is built
  (so values keep advancing between events).

### 4.4 SSE transport: Rack 3 streaming body vs. hijack

**Pick Rack 3 callable streaming body** (`body.respond_to?(:call)`), not
`rack.hijack`.

- Rack 3 SPEC: a body that responds to `call` is a streaming body; the server
  calls `body.call(stream)` once after writing status/headers; the stream
  responds to `write`/`flush`/`close`/etc. Rack 3's upgrade guide explicitly
  says streaming replaces the old `rack.hijack` response header pattern.
- Citri core already uses this exact pattern for its own SSE completions
  (`stream_response`, `open_ai.rb:291-341`), returning a `proc { |stream| ... }`
  and closing `stream` in `ensure`. Using the same mechanism keeps
  rackup/WEBrick behavior consistent and testable with the same fake-stream
  technique.
- Return `[200, {'content-type' => 'text/event-stream', 'cache-control' =>
  'no-cache', 'x-accel-buffering' => 'no'}, body_proc]` (lowercase header names
  per Rack 3). The body proc must **not** respond to `each`; a `Proc` responds
  to `call` only, so Rack treats it as streaming.
- Do not use `rack.hijack`/partial hijack: it is optional server-specific,
  more error-prone, and unnecessary for one-way SSE.
- In the body proc:
  - Register the subscriber under mutex; write an initial `retry: 2000\n\n`
    and an immediate `event: snapshot\ndata: {...}\n\n`; flush if the stream
    supports `flush`.
  - Loop: note current version; wait on the condition variable with a timeout
    until either version changes or the keepalive deadline passes. On version
    change, throttle to a minimum interval (e.g. 100 ms / 10 Hz) and coalesce:
    always send only the latest snapshot. On timeout/no change and keepalive
    interval elapsed (e.g. 15 s), write `: keepalive\n\n`. Use monotonic
    deadlines.
  - Each payload is `JSON.generate(snapshot)` — single line, no raw newlines
    — sent as one `data:` line. SSE event name fixed `snapshot`.
  - Rescue disconnect/write errors (`Errno::EPIPE`, `Errno::ECONNRESET`,
    `IOError`) and exit without raising; ensure unregister + `stream.close`
    (rescue nil). Do not remove a live subscriber entry while still writing.
- Cadence contract: event-driven, coalesced snapshots at up to 10 Hz plus a
  keepalive comment every 15 s; initial snapshot immediately. Clients must
  treat every snapshot as a complete replacement, not a delta, and must not
  assume one event per state change. Polling `/metrics` every 2 s remains the
  fallback and the way to fetch `?all_requests=true` / `?limit=`.

---

## 5. Security and data-pollution constraints

1. **No prompt or response content, ever.** `observe` never passes output
   values, only field names. The recorder must copy only whitelisted numeric
   fields, the id, the finish reason, the exception class, and (after the
   future hook) cache identities. Never dump the raw `fields` hash into JSON
   or logs; ignore unknown keys. Unit-test that a poisoned event carrying extra
   keys/strings cannot reach the JSON.
2. **Sanitized error class only.** `error` is already a class name; still cap
   it (e.g. 200 bytes), strip control characters/newlines, and store as
   `error_class`. Never synthesize or store exception messages; never log
   stack traces through the metrics API.
3. **Bounded memory.** History 500 (`shift`), response cap 12 by default,
   `all_requests=true` capped at 500, positive `limit` capped (e.g. ≤500),
   invalid/non-positive `limit` falls back to default rather than uncapping.
   Bound subscriber count (e.g. 8) and each subscriber holds no queue (latest
   snapshot only). Cap id/cache-key/conversation-id string lengths before
   storing. No per-event backlog, no unbounded logs.
4. **No untrusted HTML injection.** SSE and `/metrics` are JSON; the SvelteKit
   frontend must render all dynamic strings with text interpolation (Svelte
   escapes by default; never `{@html}`), especially error class, ids, cache
   keys, conversation ids. If a legacy `/monitor` page is kept, all dynamic
   values must go through `textContent`, never `innerHTML`.
5. **SSE/CSP headers.** Same-origin by default; do not enable permissive CORS.
   Headers: `content-type: text/event-stream`, `cache-control: no-cache`,
   `x-accel-buffering: no` (if behind a proxy), `x-content-type-options:
   nosniff`. For the static dashboard HTML, a strict CSP (e.g. `default-src
   'self'; connect-src 'self'; script-src 'self'; style-src 'self'
   'unsafe-inline'` if Svelte inline styles require it) and no inline
   third-party scripts. JSON is escaped by `JSON.generate`; never interpolate
   user strings into Prometheus text (metric names are constants, values
   numbers).
6. **HTTP method/route restrictions.** `/metrics`, `/metrics/prometheus`,
   `/metrics/stream` GET (and HEAD for JSON if desired); reject other methods
   with 405 without reading the body. Exact route match, not loose prefixes.
7. **Host/exposure.** Metrics/SSE are unauthenticated like `/health` and
   `/slots`; the core server binds loopback by default and validates the Host
   header for loopback listeners (`Citri::Server.local_authority?`). Because a
   Rack middleware mounted with `use` runs **before** `Citri::Server.app`, it
   would bypass that Host check if it serves `/metrics` itself. Either
   replicate the loopback Host validation for the metrics routes (using the
   same rule) or clearly document loopback-only use and bind to loopback; do
   not expose the middleware on an untrusted interface without operator
   opt-in. Keep the same no-auth posture as core (auth is out of scope).
8. **Subscriber/thread exhaustion.** SSE holds a WEBrick connection thread per
   client; cap concurrent subscribers and close dead streams on keepalive write
   failure. Slow subscribers are coalesced and cannot apply backpressure to
   the observer. No file reads, no SSRF, no server-side fetches.
9. **No cross-request leakage.** Only aggregate/observed metadata; the
   observer never receives content; `usage` only counts; `timings` numeric.
   `cache_key`/`conversation_id` (future hook) are client-controlled metadata
   and must be treated as untrusted display strings, escaped in JSON and
   rendered as text.

---

## 6. Wire schema for the SvelteKit frontend

### 6.1 `GET /metrics` (JSON)

Response `200`, `content-type: application/json`. Query:

- `all_requests=true`: include up to the 500 kept entries (newest first).
- `limit=N`: positive integer caps returned entries; non-positive/invalid falls
  back to the default cap of 12. `requests_kept` is always the full stored
  history size.
- Without `all_requests`, return at most 12 entries, newest first.

Top-level shape:

```json
{
  "engine": {"model": "MuseGlimmer15/RX7900XTX", "max_context": 131072, "images": false},
  "live": {
    "state": "idle",
    "busy": false,
    "id": null,
    "elapsed_s": 0.0,
    "prompt_tokens": 1234,
    "prompt_processed": 0,
    "prompt_total": 0,
    "max_output_tokens": null,
    "output_pieces": 0,
    "tok_s": 0.0,
    "phase": null,
    "park": null
  },
  "requests": [],
  "requests_kept": 0,
  "totals": {
    "requests": 0,
    "prompt_tokens": 0,
    "cached_tokens": 0,
    "output_tokens": 0,
    "prompt_ms": 0.0,
    "decode_ms": 0.0,
    "drafts_offered": 0,
    "drafts_accepted": 0
  },
  "stats": {
    "decode_tok_s": {"mean": 0.0, "median": 0.0, "p95": 0.0, "min": 0.0, "max": 0.0, "n": 0},
    "prompt_tok_s": {"mean": 0.0, "median": 0.0, "p95": 0.0, "min": 0.0, "max": 0.0, "n": 0},
    "wall_s": {"mean": 0.0, "median": 0.0, "p95": 0.0, "min": 0.0, "max": 0.0, "n": 0}
  },
  "finish_counts": {},
  "time": 1766419200.123
}
```

Field definitions:

- `engine.model`: String or null (from `engine.model_id`).
- `engine.max_context`: Integer or null (from `engine.context_size`).
- `engine.images`: Boolean (from `engine.properties.dig(:modalities, :vision)`;
  false when unknown).
- `live.state`: `"idle" | "prefill" | "decode"`. (`finishing` is not a
  sustained state; `:finish` transitions to idle. `error` is represented in a
  history entry, not as a live state.)
- `live.busy`: Boolean, true during prefill/decode.
- `live.id`: String or null, active completion id.
- `live.elapsed_s`: Number seconds, monotonic since `:start`; 0.0 when idle.
- `live.prompt_tokens`: Integer total prompt tokens for the active request;
  while idle, the last request's prompt token count (display context).
- `live.prompt_processed`: Integer prefill tokens processed (includes cached);
  0 when idle.
- `live.prompt_total`: Integer total prompt tokens during prefill/decode
  (`cache_n + prompt_n`); 0 when idle.
- `live.max_output_tokens`: Integer or null; `:start` `limit`; null when idle.
- `live.output_pieces`: Integer count of decode `:progress` field events for
  the active request; 0 when idle. **Not a token count.**
- `live.tok_s`: Number tokens/s while prefill (delta-based fresh prefill
  estimate) or 0.0 when idle; **null during decode** (not observable).
- `live.phase`: `"prefill"` during prefill; `"thinking" | "writing" |
  "tool_call"` during decode from the last output `field`; null when idle.
- `live.park`: Integer or null; optional future hook (`cache_session` for
  keyless sessions), null until then.
- `requests_kept`: Integer, number of entries stored (≤500), regardless of
  response cap.
- `totals`: cumulative since process start (not persisted across restarts):
  - `requests` Integer; `prompt_tokens`/`cached_tokens`/`output_tokens`
    Integers; `prompt_ms`/`decode_ms` Numbers milliseconds; `drafts_offered`/
    `drafts_accepted` Integers. No `requests_rejected` (not observable in
    0.1.4).
- `stats`: aggregate over bounded history for `decode_tok_s` (tokens/s),
  `prompt_tok_s` (tokens/s), `wall_s` (seconds); each `{mean, median, p95,
  min, max, n}` numbers, `n` Integer count of positive samples; all zeros and
  n=0 when empty.
- `finish_counts`: Object mapping finish string → Integer count (only seen
  keys; frontend treats missing as 0).
- `time`: Number, Unix epoch seconds when snapshot was produced.

Per-request entry (`requests[]`, newest first):

```json
{
  "id": "chatcmpl-0123456789abcdef01234567",
  "time": 1766419200.123,
  "duration_s": 2.345,
  "finish": "stop",
  "prompt_tokens": 1234,
  "cached_tokens": 1000,
  "output_tokens": 42,
  "prompt_ms": 250.0,
  "decode_ms": 1000.0,
  "prefill_tok_s": 936.0,
  "decode_tok_s": 41.0,
  "error_class": null,
  "drafts_offered": 0,
  "drafts_accepted": 0,
  "cache_key": null,
  "conversation_id": null,
  "cache_session": null,
  "cache_cause": null
}
```

Entry field definitions:

- `id` String; `time` Unix epoch seconds (float); `duration_s` seconds,
  monotonic from `:start` receipt to `:finish` receipt (generation only).
- `finish` String: engine finish reason or `"error"`/`"disconnect"`.
- `prompt_tokens`/`cached_tokens`/`output_tokens` Integers (token counts).
- `prompt_ms`/`decode_ms` Numbers milliseconds (0.0 when unavailable).
- `prefill_tok_s`/`decode_tok_s` Numbers tokens/s (0.0 when unavailable).
- `error_class` String or null: exception class name only.
- `drafts_offered`/`drafts_accepted` Integers (0 if absent in timings).
- Optional cache identity fields, **all null until the upstream hook**:
  - `cache_key`: String or null — effective cache key (`prompt_cache_key`, or
    conversation id fallback); null for keyless **and** while hook absent.
  - `conversation_id`: String or null — raw `X-Conversation-Id` header.
  - `cache_session`: Integer or null — PromptCache "park #N" for keyless
    sessions; null for keyed requests **and** while hook absent.
  - `cache_cause`: null normally (cache hit or unknown). With the hook,
    computed as in §6.2: `"cold_start" | "prefix_diverged" | "key_changed"`.
    Without the hook it stays null — never call cached=0 "cold".

### 6.2 Future cache-cause derivation (only when hook fields exist)

Mirror the reference `coldCause` logic, but require real identity fields:

- If `cached_tokens > 0` → `null` (no cause).
- If `cache_key == null` and `cache_session != null` (keyless with identity):
  find the previous (older) history entry with the same `cache_session`; if it
  exists and its `cached_tokens > 0` → `"prefix_diverged"`, else
  `"cold_start"`.
- If `cache_key != null` (keyed): find the previous entry with the same
  `cache_key`; if it exists and its `cached_tokens > 0` →
  `"prefix_diverged"`, else `"key_changed"`.
- Otherwise (hook absent, both null) → `null` (unavailable). This is the only
  way to satisfy the PO constraint not to fabricate cache values.

### 6.3 Examples by state

Idle (empty):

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

Prefill (live busy; `tok_s` is the delta-based fresh prefill estimate):

```json
{"live":{"state":"prefill","busy":true,"id":"cmpl-aaaaaaaaaaaaaaaaaaaaaaaa",
         "elapsed_s":1.2,"prompt_tokens":2048,"prompt_processed":512,
         "prompt_total":2048,"max_output_tokens":256,"output_pieces":0,
         "tok_s":426.67,"phase":"prefill","park":null}}
```

Decode (no token count / no live tok/s; `output_pieces` is an event count):

```json
{"live":{"state":"decode","busy":true,"id":"cmpl-aaaaaaaaaaaaaaaaaaaaaaaa",
         "elapsed_s":2.5,"prompt_tokens":2048,"prompt_processed":2048,
         "prompt_total":2048,"max_output_tokens":256,"output_pieces":37,
         "tok_s":null,"phase":"writing","park":null}}
```

After a successful finish (with drafts and (hypothetically) hook fields
present; hook fields are `null` in the actual first release):

```json
{"live":{"state":"idle","busy":false,"id":null,"elapsed_s":0.0,
         "prompt_tokens":2048,"prompt_processed":0,"prompt_total":0,
         "max_output_tokens":null,"output_pieces":0,"tok_s":0.0,
         "phase":null,"park":null},
 "requests":[{"id":"chatcmpl-aaaaaaaaaaaaaaaaaaaaaaaa","time":1766419200.123,
              "duration_s":2.345,"finish":"stop","prompt_tokens":2048,
              "cached_tokens":1000,"output_tokens":42,"prompt_ms":250.0,
              "decode_ms":1000.0,"prefill_tok_s":4192.0,"decode_tok_s":41.0,
              "error_class":null,"drafts_offered":7,"drafts_accepted":4,
              "cache_key":null,"conversation_id":null,"cache_session":12,
              "cache_cause":"cold_start"}],
 "requests_kept":1,"stats":{"decode_tok_s":{"mean":41.0,"median":41.0,
   "p95":41.0,"min":41.0,"max":41.0,"n":1},"prompt_tok_s":{"mean":4192.0,
   "median":4192.0,"p95":4192.0,"min":4192.0,"max":4192.0,"n":1},
   "wall_s":{"mean":2.35,"median":2.35,"p95":2.35,"min":2.35,"max":2.35,"n":1}},
 "finish_counts":{"stop":1},"totals":{"requests":1,"prompt_tokens":2048,
   "cached_tokens":1000,"output_tokens":42,"prompt_ms":250.0,"decode_ms":1000.0,
   "drafts_offered":7,"drafts_accepted":4}}
```

Note: in the actual first release `cache_session`/`cache_key`/
`conversation_id`/`cache_cause` are always `null`; the example above shows the
shape once the hook lands. Note also that `prompt_tokens` is the total prompt
(2048), not just fresh tokens (1048); prefill throughput is computed over the
1048 fresh tokens.

Error after finish (history entry; live is idle):

```json
{"live":{"state":"idle","busy":false,"id":null,"elapsed_s":0.0,
         "prompt_tokens":1234,"prompt_processed":0,"prompt_total":0,
         "max_output_tokens":null,"output_pieces":0,"tok_s":0.0,
         "phase":null,"park":null},
 "requests":[{"id":"cmpl-bbbbbbbbbbbbbbbbbbbbbbbb","time":1766419201.5,
              "duration_s":0.8,"finish":"error","prompt_tokens":1234,
              "cached_tokens":0,"output_tokens":0,"prompt_ms":0.0,
              "decode_ms":0.0,"prefill_tok_s":0.0,"decode_tok_s":0.0,
              "error_class":"RuntimeError","drafts_offered":0,
              "drafts_accepted":0,"cache_key":null,"conversation_id":null,
              "cache_session":null,"cache_cause":null}],
 "finish_counts":{"error":1}}
```

(`usage` is nil and `timings` may be nil for a failure before prompt start;
prompt tokens come from `:start`. For an error after partial decode, partial
`output_tokens`/timings may be present and are recorded as observed, while
`finish` stays `"error"`.)

### 6.4 `GET /metrics/stream` (SSE) event schema

Response: `200`, `content-type: text/event-stream`, `cache-control: no-cache`,
`x-accel-buffering: no`. Only GET; other methods 405. Body is a Rack 3
streaming body (`call(stream)`), flushed after each event when supported.

Wire format: SSE lines separated by `\n\n`; JSON is one line (no embedded raw
newlines). Event names are fixed strings. Example stream:

```text
retry: 2000

event: snapshot
data: {"engine":{"model":"MuseGlimmer15/RX7900XTX","max_context":131072,"images":false},"live":{"state":"idle","busy":false,"id":null,"elapsed_s":0.0,"prompt_tokens":0,"prompt_processed":0,"prompt_total":0,"max_output_tokens":null,"output_pieces":0,"tok_s":0.0,"phase":null,"park":null},"requests":[],"requests_kept":0,"totals":{"requests":0,"prompt_tokens":0,"cached_tokens":0,"output_tokens":0,"prompt_ms":0.0,"decode_ms":0.0,"drafts_offered":0,"drafts_accepted":0},"stats":{"decode_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},"prompt_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},"wall_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0}},"finish_counts":{},"time":1766419200.123}

event: snapshot
data: {"engine":{"model":"MuseGlimmer15/RX7900XTX","max_context":131072,"images":false},"live":{"state":"prefill","busy":true,"id":"cmpl-aaaaaaaaaaaaaaaaaaaaaaaa","elapsed_s":1.2,"prompt_tokens":2048,"prompt_processed":512,"prompt_total":2048,"max_output_tokens":256,"output_pieces":0,"tok_s":426.67,"phase":"prefill","park":null},"requests":[],"requests_kept":0,"totals":{"requests":0,"prompt_tokens":0,"cached_tokens":0,"output_tokens":0,"prompt_ms":0.0,"decode_ms":0.0,"drafts_offered":0,"drafts_accepted":0},"stats":{"decode_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},"prompt_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},"wall_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0}},"finish_counts":{},"time":1766419201.223}

event: snapshot
data: {"engine":{"model":"MuseGlimmer15/RX7900XTX","max_context":131072,"images":false},"live":{"state":"decode","busy":true,"id":"cmpl-aaaaaaaaaaaaaaaaaaaaaaaa","elapsed_s":2.5,"prompt_tokens":2048,"prompt_processed":2048,"prompt_total":2048,"max_output_tokens":256,"output_pieces":37,"tok_s":null,"phase":"writing","park":null},"requests":[],"requests_kept":0,"totals":{"requests":0,"prompt_tokens":0,"cached_tokens":0,"output_tokens":0,"prompt_ms":0.0,"decode_ms":0.0,"drafts_offered":0,"drafts_accepted":0},"stats":{"decode_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},"prompt_tok_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0},"wall_s":{"mean":0.0,"median":0.0,"p95":0.0,"min":0.0,"max":0.0,"n":0}},"finish_counts":{},"time":1766419202.5}

event: snapshot
data: {"engine":{"model":"MuseGlimmer15/RX7900XTX","max_context":131072,"images":false},"live":{"state":"idle","busy":false,"id":null,"elapsed_s":0.0,"prompt_tokens":2048,"prompt_processed":0,"prompt_total":0,"max_output_tokens":null,"output_pieces":0,"tok_s":0.0,"phase":null,"park":null},"requests":[{"id":"chatcmpl-aaaaaaaaaaaaaaaaaaaaaaaa","time":1766419200.123,"duration_s":2.345,"finish":"stop","prompt_tokens":2048,"cached_tokens":1000,"output_tokens":42,"prompt_ms":250.0,"decode_ms":1000.0,"prefill_tok_s":4192.0,"decode_tok_s":41.0,"error_class":null,"drafts_offered":7,"drafts_accepted":4,"cache_key":null,"conversation_id":null,"cache_session":null,"cache_cause":null}],"requests_kept":1,"totals":{"requests":1,"prompt_tokens":2048,"cached_tokens":1000,"output_tokens":42,"prompt_ms":250.0,"decode_ms":1000.0,"drafts_offered":7,"drafts_accepted":4},"stats":{"decode_tok_s":{"mean":41.0,"median":41.0,"p95":41.0,"min":41.0,"max":41.0,"n":1},"prompt_tok_s":{"mean":4192.0,"median":4192.0,"p95":4192.0,"min":4192.0,"max":4192.0,"n":1},"wall_s":{"mean":2.35,"median":2.35,"p95":2.35,"min":2.35,"max":2.35,"n":1}},"finish_counts":{"stop":1},"time":1766419202.6}

: keepalive
```

SSE schema summary:

- `retry: 2000` — optional first line; browser reconnect delay (ms).
- `event: snapshot` — the only event type; `data` is exactly the JSON object
  documented for `GET /metrics` (default cap 12 entries; clients needing the
  full history poll `/metrics?all_requests=true`). Every snapshot is complete
  and self-contained; replace client state, do not merge deltas.
- `: keepalive` — SSE comment every 15 s of no data (invisible to
  EventSource handlers).
- Error state is a snapshot whose `live.state` is `idle` and whose newest
  `requests[0].finish` is `"error"`/`"disconnect"` with `error_class`
  (or null for disconnect); there is no persistent `"error"` live state.
- Cadence: immediate initial snapshot; then coalesced on change at up to
  10 Hz; keepalive every 15 s. Coalescing may drop intermediate `prefill`/
  `decode` snapshots when updates are faster than the cadence.
- On disconnect, the server stops writing and removes the subscriber; the
  client's EventSource retries after 2 s and receives a fresh full snapshot.

Optional `/metrics/prometheus` (parity route): `200`,
`content-type: text/plain; version=0.0.4`; metric names constant; only
observed counters/gauges: `llamacpp:prompt_tokens_total` (non-cached read =
prompt - cached, as reference), `llamacpp:prompt_tokens_cached_total`,
`llamacpp:tokens_predicted_total`, `llamacpp:prompt_tokens_seconds` (avg fresh
prefill tokens/s), `llamacpp:predicted_tokens_seconds` (avg decode tokens/s),
`llamacpp:requests_processing` (1 while busy), `citri:requests_total`,
`citri:drafts_offered_total`, `citri:drafts_accepted_total`,
`citri:model_loaded` (1; static engine-loaded fact). Omit
`citri:requests_rejected_total` until an observable rejected path exists.
Support `/metrics/prometheus`, `?format=prometheus`, and
`Accept: text/plain` (and optionally `application/openmetrics-text`) as in the
reference; tests should pin whichever negotiation is kept.

---

## 7. Test strategy (Docker `ruby:3.3`, minitest 5.25.5, TDD RED→GREEN)

Environment (no Ruby on host):

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

Pin minitest to 5.25.5: minitest 6 drops `minitest/mock` and breaks existing
patterns (STATE.md). If the gem install needs network and fails, report
blocked; never claim a green run without running it. Make tests runnable with
that exact command without installing `citri`: the library should treat the
engine duck-typed (`observe`, `model_id`, `context_size`, `properties`) and
tests use a `FakeEngine` that implements `observe` and lets tests inject
`(event, fields)` directly. Optionally add a separate contract test that loads
citri-core 0.1.4 from a mounted sibling path when available; do not make the
gate command depend on it. Run `rake test` twice; TDD means write the test,
run red, implement, run green.

Key test cases (write in this order, red → green):

**A. Recorder / observer mapping (unit, no HTTP)**

1. `:start` creates live prefill state: busy true, id, prompt_tokens, limit,
   elapsed_s advances via monotonic time; phase `"prefill"`.
2. Prefill `:progress` updates `processed`/`total`; first report sets baseline
   and `tok_s` 0.0; later report computes fresh prefill rate excluding cached
   tokens; processed can start at cached count; final processed == total.
3. Decode `:progress` changes state to `"decode"`, maps
   `reasoning_content`→`"thinking"`, `content`→`"writing"`,
   `tool_calls`→`"tool_call"`, increments `output_pieces` once per event, keeps
   `tok_s` null and never exposes a token count.
4. Successful `:finish` records one entry: usage tokens, cached, output,
   prompt_ms/decode_ms, prefill/decode tok/s from timings, duration_s, finish,
   drafts defaults 0 when keys absent; totals accumulate; live resets idle and
   retains last prompt tokens; finish_counts increments.
5. Draft fields: `draft_n: 7, draft_n_accepted: 4` map to totals/entry; absence
   yields 0/0 (no nil arithmetic).
6. Error `:finish` before prompt: usage nil, timings nil → entry finish
   `"error"`, error_class, prompt_tokens from `:start`, cached/output 0, rates
   0; live idle; no prompt/response content invented.
7. Error after partial decode with timings partial: partial counters retained
   while finish/error stay as observed; live idle.
8. Disconnect `:finish`: finish `"disconnect"`, error_class nil, live idle.
9. Out-of-order/unknown id events ignored; duplicate finish ignored; new
   `:start` while busy discards stale live without adding fake history;
   cleanup is complete.
10. History cap 500 (`505` records → oldest shifted); default snapshot 12,
    newest-first; `requests_kept` full; limit caps/invalid/negative/zero
    fallbacks; snapshot entries isolated from mutation (dup).
11. Stats math: mean/median/p95/min/max/n; excludes non-positive rates; empty
    history all zeros/n=0; wall_s from duration_s; finish_counts.
12. Optional cache fields seam: absent → all null placeholders and
    `live.park` null; present on `:start`/`:progress`/`:finish` → stored and
    surfaced; cached_tokens==0 alone does not set park/cause; cold-cause rule
    only applied when identity fields exist.
13. Content whitelist: injecting events with unknown keys or embedded
    strings/HTML does not place them in JSON unless they are the whitelisted
    id/finish/error_class/cache identity fields; lengths are capped; JSON is
    generated with escaping.

**B. HTTP middleware (Rack::MockRequest)**

14. `GET /metrics` 200 `application/json`; top-level keys/engine envelope
    match schema; `HEAD` if supported; `POST` 405 without body read.
15. Query params: `all_requests=true`, `limit=2`, `limit=0`/`-1`/`bogus`
    fallback, `requests_kept` remains full.
16. `GET /metrics/prometheus` 200 `text/plain; version=0.0.4`; HELP/TYPE and
    values for all derivable metrics; `?format=prometheus` and
    `Accept: text/plain`; busy gauge 1 during prefill/decode; no fabricated
    rejected metric.
17. `GET /metrics/stream`: status 200 and SSE headers; response body is
    callable (not enumerable; `respond_to?(:call)` and not `each`), receives a
    fake stream via `body.call(stream)`; starts with `retry:` and immediate
    `event: snapshot` with idle JSON; an injected request yields subsequent
    `event: snapshot` JSON matching schema; JSON parses and has one line.
18. SSE keepalive: with a short configured keepalive interval (injectable
    option for tests), a fake stream receives `: keepalive\n\n` while idle;
    no busy loop.
19. SSE disconnect cleanup: fake stream raises `Errno::EPIPE` (or
    `IOError`/`ECONNRESET`) on a later write → body proc returns without
    raising, subscriber removed, stream closed, no leak (subscriber count 0).
20. Subscriber cap: max concurrent streams allowed, next gets 503; after close
    a new stream is accepted. Slow/blocking subscriber does not delay
    observer/recorder calls (thread test with a deliberately blocking write).
21. Non-GET on `/metrics/stream` 405; exact route matching (`/metricsX`
    should not match metrics routes unless explicitly routed); loopback Host
    check behavior pinned if implemented.
22. Concurrency: concurrent snapshot reads while observer updates (and
    concurrent subscribe/unsubscribe) do not raise or corrupt snapshots;
    state transitions remain consistent (single mutex, no deadlock).
23. Middleware initialization registers exactly one observer on the engine;
    a middleware observer that encounters bad input/exception does not abort a
    request simulation.
24. `ruby -c` all lib files; `rake test` twice with the Docker command;
    record actual run/assertion counts.

SSE tests use a deterministic fake stream object implementing `write`,
`flush`, `close`, and optional `closed?`; to end a body loop, make `write`
raise after N writes or expose a stop flag in tests. Avoid real `sleep` in
tests: keepalive/cadence intervals should be overridable options so tests use
tiny values. Never test by asserting real wall-clock sleeps in CI.

Optional integration check (when citri-core is mounted and available): build a
real 0.1.4 fake/in-process engine including `Citri::OpenAI`, register the
middleware engine observer, issue a `/v1/completions` request, and assert the
observer receives `:start` / `:progress` / `:finish` with the exact fields in
§1. This is the only way to detect upstream contract drift; keep it separate
from the gate command if citri is not installed in the test container.

---

## 8. Upstream core hook proposal (`cache_session` / keyless cache detection)

### 8.1 Evaluation (a): can `cached_tokens` / `timings[:cache_n]` infer the missing values?

No. `usage.prompt_tokens_details.cached_tokens` and `Timings#to_h[:cache_n]`
both report the same primitive: how many prompt tokens were already in the
PromptCache sequence and reused (`PromptCache#generate` sets `@cached_tokens =
@target.position`, passes it to `timings.start_prompt(fresh, @cached_tokens)`,
and `complete` returns it as `cached`). From that number alone:

- `cached_tokens > 0` proves some prefix was reused, but says nothing about
  **which** cache session/park it belonged to, and nothing about whether the
  client was keyed or keyless.
- `cached_tokens == 0` is ambiguous: it can be a genuinely cold first request,
  a prefix divergence past the reuse threshold, a changed explicit key, a
  request with `cache_prompt: false` (`reuse: false`), an engine not using
  `PromptCache`, or a failure before `start_prompt`. There is no way to tell
  those apart from the event stream.
- The `observe` events do not include `cache_key` or `conversation_id` either,
  so the middleware cannot even group keyed requests by identity or detect
  "keyless" without parsing the HTTP request body/header and replicating core
  defaulting rules.
- Therefore a "park #N" or a cold-cache classification derived from
  `cached_tokens` would be invented, not observed. It must stay absent/null
  until the upstream hook exists.

### 8.2 Evaluation (b): wrapping / prepending `PromptCache#generate` from the gem

Current 0.1.4 signature (`prompt_cache.rb:112`):

```ruby
def generate(ids, limit, sampling:, seed:, reuse:, key: nil, timings: nil, &emit)
```

Inside it, `position = select_session(key, ids, boundary, reuse)` (line 119),
then `@key = key`, `@cached_tokens = @target.position`, and
`timings&.start_prompt(fresh, @cached_tokens)` (lines 125-128). The public/private
surface available to a wrapper:

- `key:` is available (nil means keyless); `timings` is available; `position` /
  `@cached_tokens` is available after the call (or by wrapping `start_prompt`).
- There is **no park/session id** in 0.1.4: `Parked = Struct.new(:key, :tokens,
  :kv, :state, :checkpoints, :bytes)` has no id, `@parked` entries have no
  identity, and `select_session` (private, lines 247-270) returns only a token
  position, not an entry. `resume` (private, 273-290) moves entries and forks
  them; `park` (306-341) creates entries; trimming discards them. A stable
  "park #N" would have to be reconstructed by tracking entries/prefixes across
  park/resume/fork/trim with private ivars (`@parked`, `@key`, `@target`,
  `@checkpoints`) and private methods (`select_session`, `park`, `resume`).
- The prior local branch (`086b6c2` / `3a5d73e`, now unreachable in git
  objects) implemented this inside core with `@next_park/@park`, `Parked#park`,
  and `timings.cache_session`. Recreating that in an external prepend would
  duplicate the state machine and would be a monkeypatch of core's internals.

Why not ship it in the gem:

- **Fragility:** any upstream refactor of `PromptCache` (method signature, park
  entry struct, storage modes, checkpoint thinning, deferred snapshots, engine
  subclasses overriding `generate`/`select_session`) silently breaks or
  misattributes sessions. The method also takes `&emit` and runs on the
  request thread under `SLOT`; a wrapper adding work or calling private
  methods risks interfering with cache state.
- **Attribution correctness:** without a real id, assigning an index to
  `@parked` entries is unstable (`@parked.delete_if`, `resume` pushes forked
  entries, `trim_parked` shifts). A wrong id is worse than null because it
  makes cold-cause detection lie.
- **Maintainer direction:** kazuho explicitly asked that metrics/monitor live
  in the separate gem, "the core gives it what it needs to observe" via
  `observe`. Patching `PromptCache` internals from the metrics gem works
  against that boundary and would be hard to maintain across core releases.
- **Scope:** some engines may not use `PromptCache` at all or may wrap it;
  a monkeypatch only covers the subclass call path, producing inconsistent
  values across engines.

Verdict: **do not implement a prepend/monkeypatch workaround as the default.**
Keep the optional field seam (null until present) and request the upstream
fields. If the PO ever wants an experimental shim, it must be explicit opt-in,
version-pinned, clearly labeled unreliable, and covered by tests — not part of
the v1 contract. The minimal correct path is the upstream hook below.

### 8.3 Draft 1 — GitHub issue for `kazuho/citri`

Title: **Expose cache identity and keyless park id on `observe` events**

Body:

> Hi, thanks for `Citri::OpenAI#observe` in 0.1.4 — I'm building a separate
> Rack middleware gem (`citri-dashboard`) for metrics and the monitor, using
> `engine.observe` from `config.ru`.
>
> To keep the monitor's cache view working on 0.1.4, the observer events are
> missing a little request-side cache metadata that the old core-side metrics
> had:
>
> - `cache_key` (String or nil): the effective cache key used for the request
>   (`prompt_cache_key`, falling back to the conversation id). Needed to tell a
>   keyed request from a keyless one and to group history by key.
> - `conversation_id` (String or nil): the raw `X-Conversation-Id` header, for
>   display/history parity.
> - `cache_session` (Integer or nil): a stable id for a keyless PromptCache
>   session ("park #N"), assigned when a keyless request starts from position 0
>   (`key.nil? && position.zero?` in `PromptCache#generate`), carried across
>   park/resume, and nil for keyed requests (which already have `cache_key`)
>   and for engines that don't use `PromptCache`.
>
> Could these be exposed on the existing events?
>
> - `:start`: `cache_key:`, `conversation_id:` (both known before generation).
> - `:progress` for prefill: `cache_session:` (PromptCache sets it before
>   `start_prompt`, so the first progress callback already knows it; this lets
>   the monitor show the active park while busy).
> - `:finish`: `cache_key:`, `conversation_id:`, `cache_session:` (also for
>   failed/disconnected requests where usage/timings are nil).
>
> Why the park id matters: `cached_tokens`/`cache_n` only gives the matched
> prefix length. Without a session id, a keyless request with `cached_tokens
> == 0` cannot be classified as a cold start vs. a prefix divergence, and
> keyless requests in general cannot be grouped. I don't want to infer or
> fabricate that in the middleware, so I'd rather ask for the real values.
>
> The change is additive and should not alter behavior when unused: a
> `Timings#cache_session` accessor, the PromptCache park id (~10 lines), and
> forwarding the fields in `notify`. I'm happy to send a PR if you'd prefer;
> exact small patch below / can share it. Thanks!

Keep the posted issue concise; the patch can be attached or referenced. Avoid mentioning forks/private history in the public issue.

### 8.4 Draft 2 — minimal concrete patch against citri 0.1.4

The main diff is against `lib/citri/open_ai.rb`; the required companion hunk in
`lib/citri/prompt_cache.rb` is what actually produces the keyless park id
(otherwise `cache_session` stays nil). This is a draft only; do not apply it to
`citri-core` locally or upstream from the PM role. Verified against 0.1.4
(`30c9da6`) source in-memory (no repo files modified).

```diff
--- a/lib/citri/open_ai.rb
+++ b/lib/citri/open_ai.rb
@@ -34,6 +34,9 @@
       attr_reader :predicted_n
       # Called with llama.cpp's prompt_progress fields during prefill.
       attr_accessor :on_progress
+      # The keyless PromptCache park the request used; set by
+      # PromptCache#generate. Nil for keyed requests and other engines.
+      attr_accessor :cache_session
 
       def start_prompt(fresh, cached)
         @prompt_n, @cache_n = fresh, cached
@@ -136,12 +139,15 @@
     # thread while it holds SLOT, so observers must be quick. They only
     # observe: the return value is ignored, and an observer that raises is
     # logged and skipped. Events, with the request's id in fields:
-    #   :start    prompt_tokens:, limit:
-    #   :progress processed:, total: while the prompt fills; field: (:content,
-    #             :reasoning_content or :tool_calls) for each piece of output
+    #   :start    prompt_tokens:, limit:, cache_key:, conversation_id:
+    #   :progress processed:, total:, cache_session: while the prompt fills;
+    #             field: (:content, :reasoning_content or :tool_calls) for each
+    #             piece of output
     #   :finish   finish: (the finish reason, 'error' or 'disconnect'), usage:
     #             (nil unless it finished), timings: (Timings#to_h, nil if it
-    #             failed before the prompt), error: (the exception's class name)
+    #             failed before the prompt), error: (the exception's class name),
+    #             cache_key:, conversation_id:, cache_session: (an integer only
+    #             for keyless PromptCache sessions)
     def observe(&observer)
       (@observers ||= []) << observer
       self
@@ -239,12 +245,14 @@
         SLOT.synchronize do
           finish, usage, error = 'error', nil, nil
           begin
-            notify(:start, id: id, prompt_tokens: prompt_tokens, limit: limit)
+            notify(:start, id: id, prompt_tokens: prompt_tokens, limit: limit,
+                   cache_key: request.cache_key, conversation_id: conversation_id)
             if @observers
               progress_report = timings.on_progress
               timings.on_progress = lambda do |fields|
                 progress_report&.call(fields)
-                notify(:progress, id: id, processed: fields[:processed], total: fields[:total])
+                notify(:progress, id: id, processed: fields[:processed], total: fields[:total],
+                       cache_session: timings.cache_session)
               end
               observed = emit
               emit = lambda do |field, value|
@@ -268,7 +276,9 @@
             error = e.class.name
             raise
           ensure
-            notify(:finish, id: id, finish: finish, usage: usage, timings: (timings.to_h rescue nil), error: error) if @observers
+            notify(:finish, id: id, finish: finish, usage: usage, timings: (timings.to_h rescue nil),
+                   error: error, cache_key: request.cache_key, conversation_id: conversation_id,
+                   cache_session: timings.cache_session) if @observers
           end
         end
       end
--- a/lib/citri/prompt_cache.rb
+++ b/lib/citri/prompt_cache.rb
@@ -90,7 +90,7 @@
   class PromptCache
     Cancelled = Citri::Cancelled
     SPACING = 8192
-    Parked = Struct.new(:key, :tokens, :kv, :state, :checkpoints, :bytes)
+    Parked = Struct.new(:key, :tokens, :kv, :state, :checkpoints, :bytes, :park)
     attr_reader :cached_tokens
 
     def initialize(capacity, sessions: 4, ram_mib: 1024, storage: :ram)
@@ -99,6 +99,9 @@
       @file_backed = storage == :file
       @session_limit, @budget = sessions, ram_mib*1024**2
       @parked = []
+      # Passive observability id for keyless sessions: park 0 is the initial
+      # identity; each later one gets the next integer, carried through park/resume.
+      @next_park, @park = 0, 0
       @checkpoints = {}
       @capacity = capacity
     end
@@ -123,6 +126,12 @@
       end
       trim_parked(@session_limit-1, @checkpoints.size*state_bytes)
       @key = key
+      # A keyless request starting from position 0 is a new session identity:
+      # it gets the next park id. Continuations and resumes keep the current one.
+      if key.nil? && position.zero?
+        @park, @next_park = @next_park, @next_park + 1
+      end
+      timings&.cache_session = key.nil? ? @park : nil
       @cached_tokens = @target.position
       fresh = ids.size - @cached_tokens - (limit.zero? ? 1 : 0)
       timings&.start_prompt(fresh, @cached_tokens)
@@ -277,6 +286,7 @@
       # re-prefilling tens of thousands of tokens.
       fork = position < entry.tokens.size
       park unless entry.key && entry.key == @key
+      @park = entry.park if entry.park
       @target.transfer_kv(position,entry.kv,entry.tokens.size)
       @target.tokens.replace(entry.tokens.first(position))
       restore(position, position == entry.tokens.size ? entry.state : entry.checkpoints.fetch(position))
@@ -338,7 +348,7 @@
         kv.close if @file_backed
         raise
       end
-      @parked << Parked.new(@key,tokens.dup,kv,state,points,bytes)
+      @parked << Parked.new(@key,tokens.dup,kv,state,points,bytes,@key.nil? ? @park : nil)
     end
 
     # The gap between neighboring checkpoints may grow with their distance from
```

Notes for the upstream PR (not part of the code diff, mention in the PR):

- The `:start` event does not carry `cache_session` because PromptCache
  selects the session inside `complete` (`PromptCache#generate`), after
  `:start`; it arrives on the first prefill `:progress` (where
  `start_prompt` reports immediately) and on `:finish`.
- `cache_session` is nil for keyed requests by design; keyed requests are
  tracked by `cache_key`.
- Add tests: observer receives `cache_key`/`conversation_id` on `:start` and
  `:finish`; keyless `PromptCache` session carries a stable park id across
  park/resume; keyed sessions have nil `cache_session`; keyless and keyed
  requests emit the right `cache_session` on prefill `:progress` and `:finish`.
- No engine changes are required: engines that call
  `@cache.generate(..., timings: timings)` get this automatically through
  `Citri::PromptCache`; engines with custom caches simply leave
  `cache_session` nil.
