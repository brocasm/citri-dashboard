# Roadmap — citri-dashboard v1

Status: **v1 phases complete** at `main` @ `fefdb7a` (2026-12-23). No push, tag, release, PR or issue publication by PM.

| Phase | Goal | Pipeline | Status |
|-------|------|----------|--------|
| 1 | Ruby gem backend: observe collector, `/metrics` JSON, `/metrics/stream` SSE, static hosting, config.ru, README, minitest TDD + upstream cache_session workaround/issue/PR proposal | discuss ✅ → research ✅ → ui-phase N/A → sketch N/A → plan ✅ → execute ✅ → verify ✅ → review ✅ | Complete |
| 2 | SvelteKit static dashboard frontend: bits-ui Tabs (Live / Requests / Stats) + Tailwind v4 + citron/Lemon component, one gsd-sketch per view, Svelte 5 implementation, SSE + polling fallback, light/dark, browser captures | discuss ✅ → research ✅ → ui-phase ✅ → sketch (3 views) ✅ → plan ✅ → execute ✅ → verify ✅ → review ✅ | Complete |

## Phase 1 — artifacts and gates

- [01-PLAN.md](phases/01-ruby-gem-backend/01-PLAN.md) (`3a3b2ce`); ui-phase/sketch/browser verification N/A (backend-only).
- [01-SECURITY.md](phases/01-ruby-gem-backend/01-SECURITY.md) — **PASS** at `1467a33` (artifact `ce040a0`); F1–F3/F8 fixed, F4–F7 INFO/NIT residuals.
- [01-REVIEW.md](phases/01-ruby-gem-backend/01-REVIEW.md) — **APPROVE WITH NOTES** at `1467a33` (artifact `2a2d0a8`).
- [01-VERIFY.md](phases/01-ruby-gem-backend/01-VERIFY.md) — **PASS** (artifact `44108df`); Docker suite 42 runs / 483 assertions ×2 at `2a2d0a8`, then 43 runs / 489 assertions ×2 at final HEAD after `a19e227` (`DEFAULT_BUILD_ROOT` fix; RED `18e4841`).

## Phase 2 — artifacts and gates

- [02-PLAN.md](phases/02-sveltekit-dashboard/02-PLAN.md) and [02-UI-SPEC.md](phases/02-sveltekit-dashboard/02-UI-SPEC.md) (`59aef39`; PO D-09 Blueprint Signal, dark default).
- [02-SECURITY.md](phases/02-sveltekit-dashboard/02-SECURITY.md) — **PASS** after re-audit at `a3f0aa4` (artifact `bfeeb0e`; initial PASS WITH NOTES `a1728dc`); F1 SSE defect fixed (`47feaab` RED → `a3f0aa4` GREEN), F4/F5 INFO residuals.
- [02-REVIEW.md](phases/02-sveltekit-dashboard/02-REVIEW.md) — **APPROVE** at `cfde075` after S1–S3 fixes (artifact `0f5f1ef`; initial APPROVE WITH NOTES `924b618`; S1 `43c15eb`, S2 `f83fcd5`, S3 `c9aebcd`, rebuild `cfde075`).
- [02-VERIFICATION.md](phases/02-sveltekit-dashboard/02-VERIFICATION.md), [02-CAPTURE-LOG.md](phases/02-sveltekit-dashboard/02-CAPTURE-LOG.md) and [captures/](phases/02-sveltekit-dashboard/captures/) (18 PNGs) — **PASS** at `85054ea` (artifact `cfde499`); V-1 fixed `85054ea`; npm 43/43, Docker 55 runs / 785 assertions ×2, browser 54/54 checks, build reproducible zero diff, standalone gem validation 26/26 (report `/tmp/citri-gem-check-report.md`).
- D-10 (`fefdb7a`): upstream issue/PR deferred until project/gem validation; D-01..D-10 in [CONTEXT.md](CONTEXT.md).

## PO-only gates (still open)

- Real-engine validation on CachyOS
- Final visual sign-off on `captures/`
- Upstream issue/PR publication (deferred per D-10)
- Push / tag / release
- Upstream README link
