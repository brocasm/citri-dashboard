# ROADMAP — citri-dashboard

## Milestone v1.0 — Live dashboard

### Phase 1: Metrics & Dashboard (Completed ✅)

- [x] R-01: JSON `/metrics` + SSE `/metrics/stream`
- [x] R-02: Static `/monitor*` with Host authority guard

### Phase 2: Engine Controls & Process Split (Completed ✅ 2026-12-23)

- [x] R-03: Split engine/dashboard processes — Publisher (engine-side, loopback) + proxy dashboard process; dashboard survives engine restart
- [x] R-04: Control daemon — unix socket + token, sudoers-restricted systemctl; start/stop engine, hot-switch backend via per-backend systemd units (hardcoded .ru files in V1)
- [x] R-05: Controls UI — new "Controls" tab: backend selector, Start/Stop/Restart, engine state, confirmation + audit log
- [x] R-06: Deploy on cachyos-ia — second systemd service + control daemon, PO gate (deployed; UAT browser checks remain PO)

### Phase 3: CI Release Automation (Planned)

PO-approved 2026-12-23: CI builds frontend + gem at release time so the
published artifact is ready for `gem install` with no local build step.

- [ ] R-07: Build uncommitted — `lib/citri/dashboard/build/` gitignored +
  untracked (purges the 10 stale orphan assets); frontend tree rebuilt by CI
- [ ] R-08: Gitea Actions — test gate on PRs to `dev` (Ruby Docker + frontend);
  release workflow on push to `main`: auto patch bump → commit → tag `vX.Y.Z`
  → sync mirror (main + tag) to GitHub
- [ ] R-09: GitHub Actions release on tag `v*` — npm ci → tests → build →
  copy into build root → `gem build` → GitHub Release with `.gem` artifact
  (RubyGems.org optional later add-on, one-line publish step)
- [ ] R-10: README restructure — Installation = one-liner release-URL install;
  build recipe moved to Development; new Release section
- [ ] R-11: Verification — workflow dry-runs, clean-tree gem build, PO manual
  gate: first merge on main → bump → tag → mirror → Release artifact installs

### Phase 4: Configuration sans variables d'environnement (Planned)

PO-approved 2026-12-23 after the Phase 2 production incident (DASHBOARD_DIR
passed via systemd Environment= and silently defaulted to a wrong path).
Direction: no environment variables for configuration. Three classes:
1. Engine params → hardcoded in each `.ru` (edit the file = edit the config).
2. Installation values → single shared conf file (source-able by bash,
   require-able by ruby), written by `citri-control install`.
3. Paths → auto-derived from script location (BASH_SOURCE / __dir__), zero config.

- [ ] R-12: Shared install conf — `citri-control install` writes one conf file
   (user, dir, allowed_host, token path, socket, audit log); all scripts and
   control.rb read it instead of ENV; templates lose all `Environment=` lines.
- [ ] R-13: Engine params hardcoded — `.ru` files carry engine values directly
   (model paths, ctx, reasoning, cache); run_citri.sh drops ENV forwarding.
- [ ] R-14: Path auto-derivation — run_citri.sh computes DASHBOARD_DIR from its
   own location; config.ru uses `__dir__`; no DASHBOARD_DIR/HOME defaults.
- [ ] R-15: control.rb — CLI reads conf file instead of ENV (socket, token,
   audit); daemon unchanged internally; ENV fallbacks removed or last-resort.
- [ ] R-16: Redeploy cachyos — regenerate units via install, verify monitor/engine
   200; PO gate on live verification.

Plans:
- [ ] 04-PLAN.md — 3 waves / 9 tasks (W1 conf core, W2 consumers, W3 verify
+ PO redeploy gate). Research skipped (scope = Phase 2 incident + config audit).
Context: 04-CONTEXT.md
