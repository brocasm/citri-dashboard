# Sketch visual verification (PO gate D-06, 2026-12-22)

Captured via browse relay (`brave-legion-kirosbr-2`) from the local sketch server
(`python3 -m http.server 8123 --directory .planning/sketches`), 1793×1209 JPEG.

| File | View | Theme / state |
|---|---|---|
| `01-light-idle.jpg` | 002-live | light / idle |
| `02-dark-prefill.jpg` | 002-live | dark / prefill (25%, juice drops running) |
| `03-dark-decode-writing.jpg` | 002-live | dark / decode · writing (`— tok/s`, `37 pieces / —`) |
| `04-dark-requests.jpg` | 003-requests | dark / populated table (stop, error, disconnect) |
| `05-dark-stats.jpg` | 004-stats | dark / totals, drafts, finish counts, distributions |
| `06-variant-b-dark-decode.jpg` | 005-variant-b (instrument panel) | dark / decode · writing |
| `07-variant-b-light-idle.jpg` | 005-variant-b | light / idle |
| `08-variant-c-dark-decode.jpg` | 006-variant-c (editorial notebook) | dark / decode · writing |
| `09-variant-c-light-idle.jpg` | 006-variant-c | light / idle |

Verified: 3 tabbed views load, tabs/state buttons/filters/toggles work, theme
persists across reload, no console errors. Citron/Lemon SVG verbatim from the
rejected PR #2 widget (25% juice on prefill, full green on decode, fixed 1.5s
drops, `role=progressbar`). Contract fidelity: decode `tok_s` and decode `%`
are `—`, `output_pieces` labeled "pieces", no `cache_session`/park/cold-cause
columns, `—` for every null.
