# Roadmap — citri-dashboard v1

| Phase | Goal | Pipeline | Status |
|-------|------|----------|--------|
| 1 | Ruby gem backend: observe collector, `/metrics` JSON, `/metrics/stream` SSE, static hosting, config.ru, README, minitest TDD + upstream cache_session workaround/issue/PR proposal | discuss ✅ → research 🔄 → ui-phase N/A → sketch N/A → plan → execute → verify → review | In progress |
| 2 | SvelteKit static dashboard frontend: bits-ui Tabs (Live / Requests / Stats) + Tailwind v4 + citron/Lemon component, one gsd-sketch per view, Svelte 5 implementation, SSE + polling fallback, light/dark, browser captures | discuss ✅ → research ✅ → ui-phase ✅ → sketch (3 views) 🔄 → plan → execute → verify → review | In progress |

PO-only gates: upstream issue/PR publication, push, tag, release, deploy, live verification on CachyOS.
