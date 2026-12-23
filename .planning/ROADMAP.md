# ROADMAP — citri-dashboard

## Milestone v1.0 — Live dashboard

### Phase 1: Metrics & Dashboard (Completed ✅)

- [x] R-01: JSON `/metrics` + SSE `/metrics/stream`
- [x] R-02: Static `/monitor*` with Host authority guard

### Phase 2: Engine Controls & Process Split (Planned)

- [ ] R-03: Split engine/dashboard processes — Publisher (engine-side, loopback) + proxy dashboard process; dashboard survives engine restart
- [ ] R-04: Control daemon — unix socket + token, sudoers-restricted systemctl; start/stop engine, hot-switch backend via per-backend systemd units (hardcoded .ru files in V1)
- [ ] R-05: Controls UI — new "Controls" tab: backend selector, Start/Stop/Restart, engine state, confirmation + audit log
- [ ] R-06: Deploy on cachyos-ia — second systemd service + control daemon, PO gate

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
