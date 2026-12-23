# Phase 4 — CONTEXT (Configuration sans variables d'environnement)

**Status:** PO decisions locked 2026-12-23. Research deliberately skipped (see below).
Plan: [04-PLAN.md](04-PLAN.md)

## Why this phase exists

Phase 2 was deployed on cachyos-ia with `DASHBOARD_DIR` passed through a
systemd `Environment=` line. The generated units omitted it for the engine
services, so `examples/run_citri.sh` fell back to
`$HOME/citri-project/citri-dashboard` — a path that does not exist on the
host — and the engine crash-looped. Two fixes went in live (commits `15e36ec`,
`a444e29` on `dev`), but the *mechanism* that produced the outage is intact:
configuration is delivered as environment variables with silent defaults, so a
missing or mistyped value degrades into a wrong value instead of a loud
failure.

Root cause, stated as a design rule: **configuration must be either explicit
in a file that exists, or derived from something that cannot be wrong. Never a
silent default.**

## PO decision (2026-12-23, "mini-phase complète")

No environment variables for configuration. Three classes:

1. **Engine params → hardcoded in each `.ru`.** Editing the file *is* editing
   the config. Model path, draft, mmproj, ctx, reasoning, cache, mode.
2. **Installation values → one shared conf file.** Written by
   `citri-control install`, readable by `bash source` *and* by Ruby. Holds
   user, dir, allowed_host, publisher url, socket, token path, audit log path.
   Systemd templates keep only `User=`, `Group=`, `WorkingDirectory=`,
   `ExecStart=` — zero `Environment=` lines.
3. **Paths → auto-derived from the script's own location** (`BASH_SOURCE`,
   `__dir__`). No `DASHBOARD_DIR`, no `$HOME` defaults for the repo tree.

Consequences the PO accepted:

- Changing an engine parameter means editing a file on the host and restarting
  the unit (no `systemctl set-environment`, no drop-in).
- Changing an installation value means re-running `citri-control install`.
- The cachyos-ia redeploy is a **PO gate** (live systemd, real host): the plan
  ends with a `checkpoint:human-verify` task, not executor work.

## Research decision (recorded, per the dispatch)

No `04-RESEARCH.md` is produced for this phase. The scope is fully
characterised by (a) the Phase 2 production incident documented in
[02-VERIFICATION.md](../02-engine-controls/02-VERIFICATION.md) and (b) a
complete config-surface audit performed 2026-12-23: four systemd templates
(~9 `Environment=` lines each), three `.ru` files (`ENV.fetch` with
`Dir.home` defaults), three launcher scripts, and `control.rb`
(lines 580-582, 612, 620). Nothing in the phase needs an unknown-technology
investigation; every file to change is already enumerated. Adding a research
step would restate the audit.

## Backwards compatibility — recommendation

**Replace ENV outright for configuration values; no documented ENV fallback.**

One line of justification: an ENV fallback preserves exactly the failure mode
that caused the outage — a stale or absent variable silently winning over the
conf file, or vice versa, with no way to tell which value took effect.

Two narrow exceptions, both non-configuration:

- `SUDO_USER` / `USER` remain the source for *who the install runs as* when
  `--user` is not given. That is process identity discovery, not a knob, and
  removing it would break `sudo citri-control install` on every host.
- `LLM_LAB=1` moves from the unit templates to `examples/run_citri.sh` as a
  plain `export`. It is an engine marker consumed outside this repo, not a
  configuration value; deleting it would change engine behaviour we cannot
  verify from here.

## Non-goals

- No config file format library, no YAML/TOML/JSON dependency. The conf is
  shell assignments, parsed by ~30 lines of Ruby.
- No `citri-control config` subcommand, no migration tool, no versioned schema.
- No change to the control daemon protocol, the sudoers grant, the token
  format, the metrics wire schema, or the frontend.
- Ports (`8080` engine, `8082` dashboard) stay literal in the launchers — they
  are not in the conf. Revisit only if a host ever needs two dashboards.
