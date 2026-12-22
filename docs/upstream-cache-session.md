# Upstream proposal: `cache_session` / cache-identity fields on observe events

> **STATUS: NOT PUBLISHED — PO GATE.** Publication of the GitHub issue and the
> PR is an irreversible PO-owned action. Nothing in this document has been sent
> upstream or applied to `citri-core`. Source: research contract §8.3/§8.4.

## Why

The `citri-dashboard` middleware records per-request history from
`engine.observe` (citri >= 0.1.4). The observe events lack request-side cache
metadata the old core-side metrics had: which cache key was used, the
conversation id, and — for keyless `PromptCache` sessions — a stable park id
(`cache_session`). Without it, a keyless request with `cached_tokens == 0`
cannot be classified as a cold start vs. prefix divergence, and keyless
requests cannot be grouped. The gem never fabricates these values; they stay
`null` until upstream exposes them.

## Draft 1 — GitHub issue for `kazuho/citri`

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

## Draft 2 — minimal concrete patch against citri 0.1.4

Draft only; do not apply locally or upstream from the PM role. Main diff
against `lib/citri/open_ai.rb`; the companion hunk in `lib/citri/prompt_cache.rb`
is what actually produces the keyless park id (otherwise `cache_session` stays
nil). Verified against 0.1.4 (`30c9da6`) source in-memory.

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

Notes for the upstream PR (mention in the PR, not in the diff):

- The `:start` event does not carry `cache_session` because PromptCache
  selects the session inside `complete` (`PromptCache#generate`), after
  `:start`; it arrives on the first prefill `:progress` and on `:finish`.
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