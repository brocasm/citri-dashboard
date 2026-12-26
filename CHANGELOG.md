# Changelog

All notable changes to this project are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

## v0.1.9 — 2026-12-26

### Changed
- Executable renamed `citri-control` → `citri-server`: the `exe/citri-server`
  binstub, the `Citri::Dashboard::Server` module (was `Control`), `CITRI_SERVER_*`
  conf keys (was `CITRI_CONTROL_*`), and all `citri-control` paths (runtime
  dir, socket, audit log). Existing installs re-run `citri-server install` to
  regenerate the unit/conf with the new names and paths.

### Fixed
- `install` creates the audit log's parent directory (default
  `/var/lib/citri-server`) and hands it to the install user — the daemon
  previously hit ENOENT on every audit write and lost history.
- `install` preserves `CITRI_API_KEY` from a legacy conf (pre-rename
  `CITRI_CONTROL_*` keys) the new parser rejects, instead of silently
  generating a fresh key and rotating the live credential.
- Update action no longer reports `install_failed` on engine gems: per-gem
  install budget raised 180 s → 900 s and `UPDATE_TIMEOUT` to outlive the
  whole gem list (engine gems compile llama.cpp from source on install).
  Installed versions are now visible to the running process (gem cache
  refresh after each install).

## v0.1.8 — 2026-12-26

## v0.1.7 — 2026-12-26

### Added
- Info tab update button: manually install available updates for the
  dashboard, `citri` and catalog backends from RubyGems (SHA-256 verified), then
  restart the service; no background auto-update.
- Release workflow pushes `citri-server` to RubyGems (idempotent,
  token only as `GEM_HOST_API_KEY` in an ephemeral container).

### Fixed
- Gem build now hard-requires `lib/citri/dashboard/build/index.html` (build stays gitignored; the gate prevents shipping a dashboard-less gem).
- Engine gem versions/update badges resolve gems whose extension lives
  under `ext/citri/engine/`; dashboard update status now uses RubyGems instead
  of the rate-limited GitHub API.

## v0.1.6 — 2026-12-26

### Fixed
- `Supervisor#stop`/`#switch`/`#restart` now wait for the engine child's real exit (TERM, grace, then KILL): a dying engine can hold its GPU memory tens of seconds past TERM, and the next engine's boot-time memory plan (muse 0.3.2) aborted with "GPU memory is full" when switch booted it too early.

## v0.1.5 — 2026-12-26

## v0.1.4 — 2026-12-26

### Added
- Gitea release workflow publishes `citri-server.gem` + `SHA256SUMS` on Gitea and the GitHub mirror; Keep a Changelog notes promoted by CI.
- Release scripts: `scripts/release-notes.mjs` (changelog promotion + commit fallback) and `scripts/publish-release.mjs` (idempotent Gitea + GitHub Release publishing).

### Fixed
- Update check uses numeric version comparison, follows redirects and targets the `citri-server` repo.
