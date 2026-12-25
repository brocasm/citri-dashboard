# Upstream issue draft — kazuho/citri (queue observability)

> **STATUS: NOT PUBLISHED — PO GATE.** Nothing here has been sent upstream.
> Target: `kazuho/citri` (citri-core, 0.1.4). Format mirrors the consolidated
> drafts in `docs/upstream-issues-draft.md` (title + body + minimal patch).
> Context: HF17 (Phase 6) — the dashboard shows a router-side approximation of
> the queue (`.planning` T9); the number the PO actually wants (requests waiting
> in the engine queue) only exists where the queue does: engine-side.

---
## Issue — Expose `queued` (requests waiting for the slot) on `/slots`
### Title
Expose the number of requests waiting for the inference slot

### Body
> Hi — I maintain `citri-dashboard`, a Rack middleware gem that monitors a
> citri engine through `engine.observe` and the metrics snapshot, served over
> a unified router (`citri-server`).
>
> The monitor shows "requests in flight", but with one slot (`SLOT` in
> `Citri::OpenAI`) there is a second, distinct number the dashboard cannot see:
> **requests that were accepted but are still waiting for the slot** — the
> queue. Today the router can only count its own accepted-but-unserved
> completions, which is an approximation: the real queue lives in the engine,
> behind `SLOT.synchronize`, and no endpoint exposes it. `/slots` answers
> `is_processing` (the slot is busy) but never how many requests are queued
> behind it.
>
> Could the engine expose the queue depth? Concretely:
>
> - Count requests at entry of `completion` (before `SLOT.synchronize`) and
>   decrement when the slot is acquired (or when the request fails before it).
> - Expose it on the existing `/slots` endpoint, e.g.
>   `[{id: 0, is_processing: …, n_ctx: …, queued: N}]` — additive, inert when
>   unused.
>
> With it, a monitor can distinguish "engine busy" from "engine busy and N
> requests behind it", which is what an operator actually wants to see. The
> router-side approximation is a stopgap; when `queued` lands, the dashboard
> drops its own counter.
>
> Happy to send a PR if the direction works; the sketch below is indicative,
> not a tested patch. Thanks!

### Minimal patch sketch (draft — not verified against 0.1.4)
```diff
diff --git a/lib/citri/open_ai.rb b/lib/citri/open_ai.rb
@@ -27,6 +27,9 @@ module Citri
     SLOT = Mutex.new
+    # Requests waiting for the slot (queue depth); incremented at completion
+    # entry, decremented once the slot is acquired or the request fails first.
+    @queued_requests = QueueCounter.new
     ...
@@ -159,7 +162,7 @@ module Citri
-      when '/slots' then [{id: 0, is_processing: SLOT.locked?, n_ctx: context_size}]
+      when '/slots' then [{id: 0, is_processing: SLOT.locked?, n_ctx: context_size, queued: @queued_requests.count}]
     ...
@@ -238,6 +241,9 @@ module Citri
       generate = proc do |&emit|
+        @queued_requests.increment
+        begin
         SLOT.synchronize do
           ...
         end
+        ensure
+        @queued_requests.decrement
+        end
```
*(Sketch only — real patch needs a `QueueCounter` or a mutex-protected Integer
plus tests; do not publish as-is.)*

---
## Notes for the PO (not part of the issue)
- **Why here and not the router**: T9 investigation confirmed the router sees
  only its own synchronous forwards; the engine-side queue is invisible to it.
  The router counter shipped in HF17 is explicitly labelled an approximation
  (LiveView card side-line: "router approximation (engine queue is upstream)").
- **Retirement path**: once `queued` lands upstream, the router counter can be
  removed (T9 recommendation).
- **Gate**: NOT published. PO review + publication later.