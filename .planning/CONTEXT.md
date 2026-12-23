# CONTEXT — PO decisions

| ID | Decision | Date | Rationale |
|----|----------|------|-----------|
| D-01 | Repo + gem named `citri-dashboard` at `/root/workspace/citri-project/citri-dashboard` (own git repo) | 2026-12-22 | PO choice over `citri-metrics`. |
| D-02 | Transport: SSE `/metrics/stream` with `/metrics` JSON polling fallback | 2026-12-22 | PO choice for real-time live monitor. |
| D-03 | `cache_session` ("park #N") / cold-cache keyless: seek workaround in recent Citri update; if none, prepare an issue on kazuho/citri and a simple PR proposal adding missing observe fields. Do NOT fabricate values or invent heuristics. | 2026-12-22 | PO follow-up. Upstream 0.1.4 (60fe56bf) has no such fields. |
| D-04 | Frontend = SvelteKit static build (`adapter-static`), served by the Ruby gem | 2026-12-22 | PO architecture. |
| D-05 | Ruby gem = backend + Citri liaison via `engine.observe` events | 2026-12-22 | PO architecture; respects maintainer directive. |
| D-06 | Visual verification via browser captures (light/dark + busy/generating) | 2026-12-22 | PO standing preference. |
| D-07 | Dashboard organized as bits-ui Tabs views: **Live / Requests / Stats**, with one `gsd-sketch` per view before implementation | 2026-12-22 | PO directive. |
| D-08 | Frontend stack: bits-ui (headless) + Tailwind v4 + SvelteKit 3 static + reuse the citron/Lemon SVG component from the rejected PR #2 forks | 2026-12-22 | PO directive; lemon geometry/a11y preserved in `.planning/archive/pr2-metrics-monitor/lib/citri/monitor_page.rb` and `.planning/sketches/001-token-counter/index.html`. |
| D-09 | Phase 2 visual theme: layout A + **Blueprint Signal** (`sketches/themes/orch-free-2/`, combo-orchestrator `orch-free-2`), chosen 2026-12-22 after A/B/C layout and 7 theme proposals; the original dark/light palette in 02-UI-SPEC §1 is superseded. **Dark theme is the default**: pre-paint maps anything not stored as `light` to dark — no `prefers-color-scheme` override that could start light. | 2026-12-22 | PO directive (theme + "dark par défaut"). |
| D-10 | Upstream PR/issue publication deferred until the project and gem are validated in real conditions; PO will decide on the PR afterwards. | 2026-12-23 | PO directive after Phase 2 PASS; no push/tag/release/PR by PM. |

## Scope boundaries

- PM never pushes, merges, tags, releases, opens PR or issues without PO authorization.
- Reference implementation: `.planning/archive/pr2-metrics-monitor/` in parent workspace (read-only).
