---
gsd_state_version: "1.0"
milestone: v1.0
milestone_name: Live dashboard
current_phase: 1
current_phase_name: Metrics & Dashboard
status: completed
stopped_at: Phase 1 completed
last_updated: "2026-12-23T10:20:00.000Z"
last_activity: 2026-12-23
last_activity_desc: GSD state bootstrapped for quick tasks
progress:
  total_phases: 1
  completed_phases: 1
  total_plans: 0
  completed_plans: 0
---

# STATE.md — citri-dashboard

## Quick Tasks Completed

| Date | Slug | Summary |
|------|------|---------|
| 2026-12-23 | 261223-eei | Clean dashboard shutdown with active SSE subscribers (`dcefb24`, 77 runs / 1009 assertions green; PO gate pending: deploy + live verification) |
| 2026-12-24 | 261224-hf14-settings | HF14 settings busy_strict + auto_switch hot-toggle with conf persistence (`d1b88e5`, 310 runs / 1949 assertions green; auto_switch behavioral, toggles UI; PO gate: live deploy) |
| 2026-12-24 | q-hf15 | HF15 controls IP/port/requests/uptime per engine (`30b587d`, 322 runs / 1998 assertions green; option b enrichissement direct Router::Server, table frontend) |
| 2026-12-24 | q-hf16 | HF16 refacto proposal report-only (`da93a62`, 190 lignes; P1 hiérarchie cartes + P2 rename RAM Server; PO gate avant implémentation) |
| 2026-12-25 | q-hf16-impl | HF16 impl cards hierarchy + Server/Engine RAM split (`4219029`, 325 runs / 2002 assertions green; engine_rss_reader child .ru, 2 cartes RAM) |
| 2026-12-25 | q-hf18 | HF18 WIP pieces→tokens + phase color peel/juice-dark (`1cf4b02`, 107 frontend / 325 ruby green; color-mix dérivé phaseColor) |
| 2026-12-25 | q-hf19 | HF19 stats Mio/Kio/Bio/Tio (`2604d4a`, 111 frontend / 325 ruby green; totalsView+RequestsView, contextInfo exact) |
| 2026-12-25 | q-hf17 | HF17 queued counter routeur + draft issue upstream (`36a49ed`, 329 runs / 2008 assertions green; carte Queued, draft non publié gate PO) |
| 2026-12-25 | q-hf21 | HF21 cookbook multi-distro + mock engine + fix autoup logger (`4965878`, 334 runs / 2023 assertions green; 9/9 images, 5 images validées run réel) |

## Phase 3 — CI Release Automation (Planned 2026-12-23)
- ROADMAP Phase 3 added (R-07..R-11): CI builds frontend+gem at release; GitHub Releases artifact primary, RubyGems optional later.
- Decisions: merge on main = publish gate (PO); gpu-box stays `gem build --local` from repo; Gitea Actions enabled.
- Planner dispatched (combo-reasoning) for `.planning/phases/ci-release-automation/PLAN.md`.
- PO decisions confirmed 2026-12-23: ui-phase/sketch steps OMITTED for Phase 3 (no UI surface); patch bump AUTOMATIC on every merge to main; Phase 3 launches only AFTER Phase 2 is fully complete (R-04..R-06 pending).

## Phase 2 — Engine Controls (Completed 2026-12-23)
- Waves 1-4 merged (dev f1502f1); review REQUEST-CHANGES corrected; deployed on gpu-box.
- Post-install incident 2026-12-23: engine units lacked DASHBOARD_DIR (crash-loop) + token root-owned (EACCES) + StartLimit in [Service]. Fixed live on cachyos; repo follow-up commits 15e36ec + a444e29 on dev. Incident documented in 02-VERIFICATION.md.

## Phase 4 — Configuration sans variables d'environnement (Completed 2026-12-24)
- ROADMAP Phase 4 added (R-12..R-16), PO-approved direction: no env vars for config.
- Three classes: (1) engine params hardcoded in .ru, (2) shared install conf file for installation values (bash-sourceable + ruby-readable), (3) paths auto-derived from script location.
- Planner dispatched (omnisleev/combo-reasoning); research skipped — scope fully characterized by incident audit.
- Waves 1-3 merged on dev (d2b962c), review APPROVE (3 MINOR fixed), suite 193 runs / 1515 assertions green.
- Deployed on gpu-box 2026-12-24: gem citri-server-0.1.0 installed, install.conf written, units regenerated; /monitor 200, /metrics 200, chat inference verified end-to-end (PO gate closed by PM verification on cachyos).

## Rename gem citri-dashboard → citri-server (2026-12-24)
- PO validated; merged on dev (9b36a12): gemspec, README, AGENTS.md, messages, systemd template, frontend build version. Suite green on dev (193/1515).
- Repos renamed by PO on Gitea (Grevire/citri-server) + GitHub (brocasm/citri-server); local remotes updated; dev pushed to Gitea.
- gpu-box: /home/deploy/citri-server-live, units updated, gem reinstalled.

## Phase 3 — CI Release Automation (Completed 2026-12-24)
- Waves 1-3 merged on dev (ce6734a): build untracked + README release docs (854dd9a), Gitea Actions ci.yml + release.yml (45b8fd9), GitHub Actions release.yml + local sim (ce6734a).
- Suite green on dev with rebuilt build (193 runs / 1515 assertions). Frontend 79 tests. YAML parses verified. Local release sim passed (gem contains build/index.html, guard fails correctly without build).
- PO checkpoints remaining: P3 real tag run on main (first merge), P4 real PR gate run, P5 main branch protection. Secrets in place: CI_GITEA_TOKEN (=RELEASE_TOKEN) + GH_MIRROR_TOKEN on Gitea repo.
