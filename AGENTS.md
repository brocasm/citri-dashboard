# AGENTS.md — citri-server

- Autonomous Ruby gem + SvelteKit static dashboard for Citri (kazuho/citri >= 0.1.4).
- Full GSD pipeline per phase: discuss → research → ui-phase → sketch → plan →
  execute → verify → review. Shortcuts ONLY on explicit PO request.
- PM doctrine: delegate implementation to child agents, never write production
  code directly. PO holds irreversible gates: deploy, live verification,
  merge / PR / push / tag / release / upstream issue publication. No `git push` by PM.
- Execution serial on `omniroute/combo-coding-local`; one worktree per wave,
  PM merges serially and cleans up worktrees.
- No Ruby on host: run Ruby tests via Docker `ruby:3.3` with
  `gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q`.
  Never claim a test passes without running it.
- TDD RED → GREEN. Artifact order: security → review → verification.
- Visual browser verification: light/dark themes + busy/generating state.
- Never fabricate `cache_session` / cold-cache keyless values; upstream hook
  requested separately.
- `.planning/` is versioned only on the `dev` branch; `main` excludes it via
  `.gitignore` + `git rm -r --cached .planning` so delivery branches stay clean.
- CHANGELOG.md (Keep a Changelog) lives on dev and main; every PR adds an entry under `## Unreleased`; released sections are written only by the release workflow.
- Branching model (main + dev + live, set 2026-12-23):
  - `main` = delivery. Never committed directly; changes land via PRs from `dev`.
    Mirrored to GitHub (`brocasm/citri-dashboard`) on `main` only.
  - `dev` = integration. All feature work branches from `dev`; work merges back
    to `dev`, then `dev` → `main` via PR when validated. `dev` is Gitea-only.
  - `live` = deployment marker for gpu-box production. Points at a validated
    `main` commit (fast-forward); cachyos pulls it to deploy. Gitea-only, never
    pushed to GitHub.
  - Feature branches: cut from `dev`, PR back to `dev` (merge/PR gates stay PO).
