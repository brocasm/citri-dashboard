# Upstream issue drafts — kazuho/citri

> **STATUS: NOT PUBLISHED — PO GATE.** Nothing here has been sent upstream.
> Both issues target `kazuho/citri` (citri-core, 0.1.4 = `30c9da6`). Each is
> reviewed by omnisleev/combo-review; the review verdict is stated per issue.
> Source docs: `docs/upstream-cache-session.md` and
> `docs/upstream-decode-progress.md`.

---

## Issue 1 — Expose cache identity and keyless park id on `observe` events

**Target**: `kazuho/citri`
**Review status**: body reviewed and accurate against 0.1.4; patch block below
restored from the verified standalone diff (`docs/upstream-cache-session.md`)
after the consolidated version was found corrupted — re-run `git apply --check`
before publishing.

### Title

Expose cache identity and keyless park id on `observe` events

### Body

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

### Minimal patch (draft, verified standalone diff — `open_ai.rb` + `prompt_cache.rb`)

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

Note for the issue body (one line, from the review): a keyless fork keeps the
original parked entry, so two live branches of one keyless lineage can share
the same park id while both exist — common ancestry, acceptable for grouping.

---

## Issue 2 — Expose live decode token count on `observe` events

**Target**: `kazuho/citri`
**Review status**: **APPROVE WITH CHANGES → all findings applied** (combo-review
× 2, 2026-12-31). Diff block verified `git apply --check` clean against
pristine 0.1.4; behavioral test green (Docker ruby:3.3).

### Title

Expose live decode token count on `observe` events

### Body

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

### Minimal patch (draft, verified)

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

### Test for the PR (verified green, Docker ruby:3.3)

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
  n, ms = decodes.last.values_at(:predicted_n, :predicted_ms)
  refute_equal 0.0, ms, "decode time measured"
  assert_in_delta finish.dig(:timings, :predicted_per_second),
                  1000.0 * (n - 1) / ms, 0.01
end
```

### PR notes

- Existing test to adjust: `test_observers_see_each_completion` — the exact-hash
  assertion at line 258 breaks; fix with `f.slice(:id, :field)`.
- Covers every engine, verified: change lives in core, not engines.
  `citri-qwen4-rx7900xtx` and `citri-museglimmer15-rx7900xtx` (`4c4688d`) both
  call `record_token` first in their decode loop. The `- @excluded_decode`
  term keeps `decode_progress` a faithful mirror of `to_h` for any engine with
  a mid-decode `excluded` block (Muse's own `excluded` calls all run before
  `finish_prompt`, routing to `@excluded_prompt`).
- `predicted_ms` is 0 until the second token; monitors treat 0 as "no rate yet".
- Non-streaming completions get the same fields (shared wrap).

---

## Sequencing note

Issue 2 (decode progress) is the one the live tok/s needs and is fully
reviewed/verified. Issue 1 (cache identity) has a sound body but its patch
block was restored from the standalone verified diff — re-run `git apply
--check` before publishing. Both are additive and inert when unused, and their
hunks don't overlap (issue 1 touches open_ai.rb ~34-39/~136-145/~239-254/
~268-272 + prompt_cache.rb; issue 2 touches ~55-64 and ~248-254), so they can
be published independently or folded into one issue without conflict.