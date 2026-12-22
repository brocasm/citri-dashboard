# Project — citri-dashboard

Autonomous Ruby gem + SvelteKit static dashboard for Citri metrics and monitoring.

## Maintainer directive (kazuho/citri#2)

> "We'd rather keep metrics and the monitor out of the core, though, and let them
> grow as a separate gem. A Rack middleware is the natural shape: the server
> starts from a config.ru that adds it, and the core gives it what it needs to
> observe. That's now in the core (60fe56b, released in citri 0.1.4). [...] We'd
> be happy to link the gem from the README once it's out."

## Goals (v1)

- Standalone repo `/root/workspace/citri-project/citri-dashboard`, gem `citri-dashboard`.
- Rack middleware attached to `engine.observe` (citri-core >= 0.1.4): bounded history,
  cumulative totals, live state, `/metrics` JSON, `/metrics/stream` SSE.
- Serves a static SvelteKit build for `/monitor` (light/dark themes, Lemon SVG widget,
  progressbar a11y, reduced-motion), SSE with `/metrics` polling fallback.
- Example `config.ru`, README with maintainer snippet, minitest TDD suite (RED → GREEN).
- No fabricated `cache_session` / cold-cache signals; evaluate upstream workaround,
  then issue/PR proposal for kazuho/citri if none.

## Non-goals (v1)

- No changes to citri-core / engine forks.
- No PR, issue publication, push, tag, release, deploy or live verification by PM.
- No bundler inside the Ruby gem; frontend build is static and prebuilt.

## Constraints

- Full GSD pipeline per phase: discuss → research → ui-phase → sketch → plan →
  execute → verify → review; shortcuts only on explicit PO request.
- Execution serial on `omniroute/combo-coding-local`; worktree per wave; PM merges.
- No Ruby on host: Docker `ruby:3.3` with `gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q`.
- Visual browser verification: light/dark + busy/generating states.
- Artifact order: security → review → verification.
