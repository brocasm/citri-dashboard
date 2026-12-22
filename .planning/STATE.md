# STATE — citri-dashboard

- 2026-12-22: project created; PO decisions D-01..D-06 recorded in CONTEXT.md.
- Upstream kazuho/citri HEAD = 0.1.4 (30c9da62), `observe` added in 60fe56bf; no `cache_session` in observe contract.
- Model-aware init applied (PO correction 2026-12-22): `.planning/config.json` now has 32-role `model_overrides` baseline + `model_profile: inherit`, `resolve_model_ids: omit`, `context_window: 128000`, `granularity: standard`. Research roles = `omniroute/combo-coding-local` (local mono-slot → sequential dispatch only), planning = `omniroute/combo-reasoning`, review = `omniroute/combo-review`, UI research = `omniroute/combo-ui`, docs = `omniroute/combo-coding-fast`.
- Initial two research agents were mistakenly dispatched in parallel on `omnisleev/combo-reasoning` (off-baseline). Their outputs will be treated as unvalidated inputs and re-checked sequentially on `omniroute/combo-coding-local` before planning.
- No production code yet. No pushes/PRs/issues/tags.
