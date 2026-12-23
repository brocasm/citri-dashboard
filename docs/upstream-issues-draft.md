# Upstream issue drafts — kazuho/citri

> **STATUS: NOT PUBLISHED — PO GATE.** Nothing here has been sent upstream.
> Both issues target `kazuho/citri` (citri-core, 0.1.4 = `30c9da6`). Each is
> reviewed by omnisleev/combo-review; the review verdict is stated per issue.
> Source docs: `docs/upstream-cache-session.md` and
> `docs/upstream-decode-progress.md`.

---

## Issue 1 — Expose keyless cache-lineage id on `observe` events

**Target**: `kazuho/citri`
**Review status**: REWORKED after final double review (combo-reasoning REJECT
as written → narrowed to the genuinely non-observable piece; combo-review
APPROVE WITH CHANGES → test-impact note added). Body rewritten to drop the
cold-start/prefix-divergence claim (it does not hold with this patch) and to
drop `cache_key`/`conversation_id` (request-side data the middleware already
has). Patch below still needs `git apply --check` re-run before publishing.

### Title

Expose keyless cache-lineage id on `observe` events

### Body

> Hi, thanks for `Citri::OpenAI#observe` in 0.1.4 — I'm building a separate
> Rack middleware gem (`citri-dashboard`) for metrics and a monitor, using
> `engine.observe` from `config.ru`.
>
> For keyless requests, the events give me `cached_tokens`/`cache_n` (the
> matched prefix length) but nothing that says which keyless `PromptCache`
> lineage a request belongs to. Keyed requests carry `cache_key`, but a
> keyless request has no identity at all: requests that continue one cached
> prompt cannot be grouped, and the monitor cannot show which park is active
> while the prompt fills. `cached_tokens == 0` alone can't tell a cold start
> from a prefix divergence either — but I won't ask for that classification,
> since the lineage id below is what actually unlocks grouping.
>
> Could `PromptCache` expose an opaque lineage id for keyless sessions?
>
> - An integer per `PromptCache` instance, assigned when a keyless request
>   starts from position 0 (`key.nil? && position.zero?` in `PromptCache#generate`),
>   kept across park/resume, and nil for keyed requests (which already have
>   `cache_key`) and for engines that don't use `PromptCache`.
> - Process-local and reset on restart; a partial resume may share the id with
>   the parked branch it forked from (common ancestry).
>
> Where to expose it:
>
> - `:progress` for prefill: the id (PromptCache sets it before `start_prompt`,
>   so the first progress callback already knows it; this lets the monitor show
>   the active park while busy).
> - `:finish`: the id (also for failed/disconnected requests, where it is nil
>   if the failure happened before session selection).
>
> The `:start` event cannot carry it, because PromptCache selects the session
> inside `complete`, after `:start`.
>
> The change is additive and inert when unused: a `Timings` accessor, the
> PromptCache bookkeeping (~10 lines), and forwarding the field in `notify`.
> I'm happy to send a PR if this direction works; the draft patch is below.
> Thanks!

### Minimal patch (draft, verified standalone diff — `open_ai.rb` + `prompt_cache.rb`)

```diff
diff --git a/lib/citri/open_ai.rb b/lib/citri/open_ai.rb
index 71f6568..6f7bcf6 100644
--- a/lib/citri/open_ai.rb
+++ b/lib/citri/open_ai.rb
@@ -34,6 +34,9 @@ module Citri
       attr_reader :predicted_n
       # Called with llama.cpp's prompt_progress fields during prefill.
       attr_accessor :on_progress
+      # The keyless PromptCache lineage id the request used; set by
+      # PromptCache#generate. Nil for keyed requests and other engines.
+      attr_accessor :cache_session
 
       def start_prompt(fresh, cached)
         @prompt_n, @cache_n = fresh, cached
@@ -137,11 +140,13 @@ module Citri
     # observe: the return value is ignored, and an observer that raises is
     # logged and skipped. Events, with the request's id in fields:
     #   :start    prompt_tokens:, limit:
-    #   :progress processed:, total: while the prompt fills; field: (:content,
-    #             :reasoning_content or :tool_calls) for each piece of output
+    #   :progress processed:, total:, cache_session: while the prompt fills;
+    #             field: (:content, :reasoning_content or :tool_calls) for each
+    #             piece of output
     #   :finish   finish: (the finish reason, 'error' or 'disconnect'), usage:
     #             (nil unless it finished), timings: (Timings#to_h, nil if it
-    #             failed before the prompt), error: (the exception's class name)
+    #             failed before the prompt), error: (the exception's class name),
+    #             cache_session: (an integer only for keyless PromptCache sessions)
     def observe(&observer)
       (@observers ||= []) << observer
       self
@@ -244,7 +249,8 @@ module Citri
               progress_report = timings.on_progress
               timings.on_progress = lambda do |fields|
                 progress_report&.call(fields)
-                notify(:progress, id: id, processed: fields[:processed], total: fields[:total])
+                notify(:progress, id: id, processed: fields[:processed], total: fields[:total],
+                       cache_session: timings.cache_session)
               end
               observed = emit
               emit = lambda do |field, value|
@@ -268,7 +274,8 @@ module Citri
             error = e.class.name
             raise
           ensure
-            notify(:finish, id: id, finish: finish, usage: usage, timings: (timings.to_h rescue nil), error: error) if @observers
+            notify(:finish, id: id, finish: finish, usage: usage, timings: (timings.to_h rescue nil),
+                   error: error, cache_session: timings.cache_session) if @observers
           end
         end
       end
diff --git a/lib/citri/prompt_cache.rb b/lib/citri/prompt_cache.rb
index c24ec86..415028f 100644
--- a/lib/citri/prompt_cache.rb
+++ b/lib/citri/prompt_cache.rb
@@ -90,7 +90,7 @@ module Citri
   class PromptCache
     Cancelled = Citri::Cancelled
     SPACING = 8192
-    Parked = Struct.new(:key, :tokens, :kv, :state, :checkpoints, :bytes)
+    Parked = Struct.new(:key, :tokens, :kv, :state, :checkpoints, :bytes, :park)
     attr_reader :cached_tokens
 
     def initialize(capacity, sessions: 4, ram_mib: 1024, storage: :ram)
@@ -99,6 +99,9 @@ module Citri
       @file_backed = storage == :file
       @session_limit, @budget = sessions, ram_mib*1024**2
       @parked = []
+      # Passive observability id for keyless sessions: park 0 is the initial
+      # identity; each later one gets the next integer, carried through park/resume.
+      @next_park, @park = 0, 0
       @checkpoints = {}
       @capacity = capacity
     end
@@ -123,6 +126,12 @@ module Citri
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
@@ -277,6 +286,7 @@ module Citri
       # re-prefilling tens of thousands of tokens.
       fork = position < entry.tokens.size
       park unless entry.key && entry.key == @key
+      @park = entry.park if entry.park
       @target.transfer_kv(position,entry.kv,entry.tokens.size)
       @target.tokens.replace(entry.tokens.first(position))
       restore(position, position == entry.tokens.size ? entry.state : entry.checkpoints.fetch(position))
@@ -338,7 +348,7 @@ module Citri
         kv.close if @file_backed
         raise
       end
-      @parked << Parked.new(@key,tokens.dup,kv,state,points,bytes)
+      @parked << Parked.new(@key,tokens.dup,kv,state,points,bytes,@key.nil? ? @park : nil)
     end
 
     # The gap between neighboring checkpoints may grow with their distance from
```

### PR notes

- Existing test to adjust: `test_observers_see_each_completion` — the exact
  start-hash assertion at line 257 now also sees `cache_session:`; add
  `cache_session: nil` to the expected hash (or slice on `:id`/`:prompt_tokens`/`:limit`).
- The `:start` event does not carry `cache_session` because PromptCache selects
  the session inside `complete`, after `:start`; it arrives on the first prefill
  `:progress` and on `:finish`.
- `cache_session` is nil for keyed requests by design; keyed requests are
  tracked by `cache_key`.
- A keyless fork keeps the original parked entry, so two live branches of one
  keyless lineage can share the same id while both exist — common ancestry,
  acceptable for grouping.
- Add tests: observer receives `cache_session` on prefill `:progress` and
  `:finish`; a keyless session carries a stable id across park/resume; keyed
  sessions have nil `cache_session`.

---

## Issue 2 — Expose live decode token count on `observe` events

**Target**: `kazuho/citri`
**Review status**: **APPROVE** (combo-review final gate) with minor wording
fixes applied from combo-reasoning (title, zero-guard, ordering premise,
closing). Diff block verified `git apply --check` clean against pristine 0.1.4;
behavioral test green (Docker ruby:3.3).

### Title

Expose live decode progress on `observe` events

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
> - `predicted_n:` (Integer) — tokens decoded so far at the event.
> - `predicted_ms:` (Float) — ms of decode measured the same way `to_h`
>   measures it (0 until the second token).
>
> Additive and inert when unused: same `:progress` event, two extra keys, only
> emitted when observers are registered. A monitor computes
> `(predicted_n - 1) / (predicted_ms / 1000)` once `predicted_ms > 0` (0 means
> no rate yet) — the same rate `to_h` reports at `:finish` — so the live tok/s
> matches the final one.
>
> The change is a few lines in `lib/citri/open_ai.rb` (a `decode_progress`
> helper on `Timings`, and the two fields in the decode `:progress` notify); no
> engine changes are required. I'm happy to open a PR if this direction works;
> the draft patch and test are below. Thanks!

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
- Covers the engines we ship, verified: change lives in core, not engines.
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
reviewed/verified — publish first. Issue 1 (keyless cache-lineage id) was
reworked after the final double review (narrowed to the lineage id, dropped
the cold-start/divergence claim and the request-side fields); its patch still
needs a `git apply --check` re-run before publishing. Both are additive and
inert when unused, and their edits don't conflict (they touch adjacent lines
of the same region; both apply cleanly in either order, verified with
`git apply --check`), so they can be published independently or folded into
one issue.