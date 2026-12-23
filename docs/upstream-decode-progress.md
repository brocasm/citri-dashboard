# Upstream proposal: live decode token count and tok/s on `observe` events

> **STATUS: NOT PUBLISHED — PO GATE.** Publication of the GitHub issue (and the
> later PoC PR) is an irreversible PO-owned action. Nothing in this document has
> been sent upstream or applied to `citri-core`. Source: investigation 2026-12-23
> against citri 0.1.4 (`30c9da6`); reviewed by combo-review 2026-12-23
> (APPROVE WITH CHANGES → all findings applied below).

## Why

`citri-dashboard` (a separate Rack middleware gem) records per-request history
from `engine.observe` (citri >= 0.1.4). During decode the observer only gets
`:progress` with `field:` (one event per output piece), so the monitor cannot
show a live tokens/s: pieces are not tokens (`Output` splits UTF-8 characters
and buffers stop sequences, and output emission lags token generation), and a
pieces-based estimate would be a fabricated value, which the dashboard refuses
to emit. The real rate only appears at `:finish` via
`timings.predicted_per_second`.

The data already exists inside the core — `Timings#record_token` increments
`predicted_n` and stamps `@last_token` on every token, and `finish_prompt`
stamps `@decode_start` — it is simply never notified to observers during decode.

Note: the `timings_per_token` SSE option (open_ai.rb:322) is not an
alternative — it serves the HTTP client stream, not `engine.observe` hooks,
which is what an external monitor uses.

## Proposal (minimal, additive)

Emit the decode progress the core already tracks, on the existing `:progress`
event:

- `:progress` gains optional `predicted_n:` (Integer, tokens decoded so far —
  current per piece, since engines call `record_token` before emitting) and
  `predicted_ms:` (Float, ms of decode measured exactly like `Timings#to_h`
  measures it — 0 until the second token).
- Observers with no use are unaffected: the fields are additive, emitted only
  when observers are registered (same guard as today), and the event shape is
  unchanged for anyone ignoring them.

A monitor can then compute the live rate as
`(predicted_n - 1) / (predicted_ms / 1000)` — the same rate `to_h` reports at
`:finish` as `predicted_per_second` — so the live tok/s matches the final one.

## Draft 1 — GitHub issue for `kazuho/citri`

Title: **Expose live decode token count on `observe` events**

Body:

> Hi, thanks for `Citri::OpenAI#observe` in 0.1.4 — I'm building a separate
> Rack middleware gem (`citri-dashboard`) for metrics and a monitor, using
> `engine.observe` from `config.ru`.
>
> During decode the observer only gets `:progress` with `field:` (one event per
> output piece), so a monitor cannot show a live tokens/s: pieces are not
> tokens (UTF-8 splitting and stop-sequence buffering in `Output`, plus output
> emission lagging token generation), and I don't want to fabricate an
> estimate. The real rate only appears at `:finish` via
> `timings.predicted_per_second`.
>
> The core already tracks everything needed — `Timings#record_token` stamps
> `predicted_n` and `@last_token` per token, `finish_prompt` stamps
> `@decode_start`. Could the decode `:progress` event carry them?
>
> - `predicted_n:` (Integer) — tokens decoded so far (current per piece, since
>   engines call `record_token` before emitting).
> - `predicted_ms:` (Float) — ms of decode measured the same way `to_h`
>   measures it (0 until the second token).
>
> Additive and inert when unused: same `:progress` event, two extra keys, only
> emitted when observers are registered. A monitor computes
> `(predicted_n - 1) / (predicted_ms / 1000)` — the same rate `to_h` reports at
> `:finish` — and the live tok/s then matches the final one.
>
> The change is a few lines in `lib/citri/open_ai.rb` (a `decode_progress`
> helper on `Timings`, and the two fields in the decode `:progress` notify); no
> engine changes are required. I'm happy to send a PR if you'd prefer; exact
> small patch below / can share it. Thanks!

## Draft 2 — minimal concrete patch against citri 0.1.4

Draft only; do not apply locally or upstream from the PM role. Two hunks
against `lib/citri/open_ai.rb`. Diff counts verified with `git apply --check`
against a clean 0.1.4 checkout.

```diff
diff --git a/lib/citri/open_ai.rb b/lib/citri/open_ai.rb
index 71f6568..f3d4a95 100644
--- a/lib/citri/open_ai.rb
+++ b/lib/citri/open_ai.rb
@@ -55,6 +55,16 @@ module Citri
         report_progress
       end
 
+      # Decode progress for observers: tokens decoded so far and ms of decode,
+      # measured exactly like Timings#to_h does. predicted_ms is 0 until the
+      # second token (steps = predicted_n - 1 is 0 at the first token).
+      def decode_progress
+        return { predicted_n: 0, predicted_ms: 0.0 } unless @decode_start
+        steps = [@predicted_n - 1, 0].max
+        { predicted_n: @predicted_n,
+          predicted_ms: steps.positive? ? @last_token - @decode_start - @excluded_decode : 0.0 }
+      end
+
       # Runs the block, whose time counts as neither prefill nor decode: an
       # engine's work that is neither, such as moving weights in and out
       # of GPU memory.
@@ -248,7 +258,7 @@ module Citri
               end
               observed = emit
               emit = lambda do |field, value|
-                notify(:progress, id: id, field: field)
+                notify(:progress, id: id, field: field, **timings.decode_progress)
                 observed.call(field, value)
               end
             end
```

Verified against pristine 0.1.4 (`30c9da6`), Docker ruby:3.3:
`git apply --check` clean, `ruby -c` passes, and a behavioral test (observer
receives `predicted_n`/`predicted_ms` on decode `:progress`; live rate
`1000 * (n - 1) / ms` equals the final `predicted_per_second`) passes — see
the test below.

Why this shape:

- `predicted_ms` reuses the exact `to_h` semantics (`steps = predicted_n - 1`,
  `@last_token - @decode_start - @excluded_decode`, 0 until the second token),
  so the live rate computed by an observer equals the final
  `predicted_per_second`. The `- @excluded_decode` term matters: `excluded`
  blocks (e.g. weight swap-in/out mid-decode) accumulate during decode and are
  subtracted from the final `decode_ms`.
- The engine loop calls `timings.record_token` **before** emitting each piece
  (verified in `citri-qwen4-rx7900xtx` `lib/citri/engine/qwen4/rx7900xtx.rb`),
  so `predicted_n` is already current when the wrapped `emit` fires.
- No engine changes: engines keep calling `record_token` as today; the fields
  ride on the core's existing observer wrap.
- Cost per token: one small hash + one `notify` — the same call that already
  happens per piece, so no new per-token work beyond what observers already do.

Notes for the upstream PR (mention in the PR, not in the diff):

- **Covers every engine, verified**: the change lives in the core, not in any
  engine. `citri-qwen4-rx7900xtx` (`record_token` first in its decode loop) and
  `citri-museglimmer15-rx7900xtx` (`4c4688d`, `record_token` first at
  rx7900xtx.rb:195) both benefit with zero engine changes. The
  `- @excluded_decode` term exists so that any mid-decode `excluded` block (an
  engine's weight swaps, for instance) is measured exactly the way `to_h`
  measures it — Muse's own `excluded` calls all run before `finish_prompt`, so
  they route to `@excluded_prompt` and leave `@excluded_decode` at 0, but the
  term keeps `decode_progress` a faithful mirror of `to_h` for any engine.
- Add a test in `test/open_ai_test.rb` next to `test_observers_see_each_completion`:
  observer receives `predicted_n`/`predicted_ms` on decode `:progress`
  (`predicted_n` current per piece, `predicted_ms` 0 until the second token),
  and the live rate matches the final `timings.predicted_per_second`. Tested
  patch below.
- **Existing test to adjust**: `test_observers_see_each_completion` (line 258)
  asserts the exact hash `{id:, field:}` on decode `:progress` events, which the
  added fields break. One-line fix in the PR: compare
  `f.slice(:id, :field)` instead of `f`.
- `predicted_ms` is 0 until the second token (`steps = predicted_n - 1` is 0 at
  the first token); monitors should treat 0 as "no rate yet" (same rule as
  `to_h`).
- Non-streaming completions get the same fields — the wrap is shared.
- Engines that never call `record_token` (custom engines) simply report
  `predicted_n: 0` — harmless.

Test for the PR (verified green against the patched 0.1.4, Docker ruby:3.3):

```ruby
def test_observers_see_live_decode_progress
  engine = Engine.new(pieces: %w[a b c])
  events = []
  engine.observe { |event, fields| events << [event, fields] }
  quiet do
    post(engine, "/v1/completions", {"prompt" => "abcd"})
  end
  decodes = events.select { |event, f| event == :progress && f.key?(:field) }.map(&:last)
  assert_equal [1, 2, 3], decodes.map { |f| f[:predicted_n] }, "predicted_n current per piece"
  finish = events.last.last
  assert_equal 3, finish.dig(:timings, :predicted_n)
  # live rate formula matches the final one: 1000 * (n-1) / ms
  n, ms = decodes.last.values_at(:predicted_n, :predicted_ms)
  refute_equal 0.0, ms, "decode time measured"
  assert_in_delta finish.dig(:timings, :predicted_per_second),
                  1000.0 * (n - 1) / ms, 0.01
end
```

## Follow-up (this repo, after upstream lands)

- `citri-dashboard` recorder: compute live `tok_s` during decode as
  `(predicted_n - 1) / (predicted_ms / 1000)` instead of `nil`; frontend
  `decodeInfo` shows the rate instead of `—`.
- Keep the null-safe rule: if the fields are absent (older citri), stay `nil`.