# citri-server

Rack middleware for [Citri](https://github.com/kazuho/citri) (>= 0.1.4) that
observes a running engine and serves live metrics and a monitoring dashboard.

Citri serves an LLM engine (e.g. Qwen4 on the Radeon RX 7900 XTX, a Vulkan
backend) over an OpenAI-compatible HTTP API plus a chat UI. `citri-server`
sits in front of that server: it registers one observer on the engine, records
every request, and exposes the results as JSON, SSE and a static SvelteKit
dashboard — all on the same port as the API.

## What it serves

- `GET /metrics` — JSON snapshot (polling fallback), optional
  `?all_requests=true` and `?limit=N`.
- `GET /metrics/stream` — SSE stream of the same snapshot shape (Rack 3
  streaming body, coalesced updates <= 10 Hz, 15 s keepalive, `retry: 2000`).
  503 when the subscriber cap (default 8) is reached.
- `GET /monitor` and `/monitor/*` — static dashboard build shipped in the
  release gem (rebuilt by CI from `frontend/`) (default `build_root:
  lib/citri/dashboard/build`; absent build yields 404).

Everything else passes through to `Citri::Server.app` untouched. No
`cache_session`, park or cold-cache values are fabricated: those keys stay
`null` until the optional upstream hook lands (see
`docs/upstream-cache-session.md`).

## Two-process topology (Phase 2)

The dashboard runs as a separate process from the engine, so it stays up
while the engine is stopped or restarted:

| Process | Port | Serves |
|---------|------|--------|
| Engine (`examples/config_qwen4.ru`, `config_muse.ru` with `Citri::Dashboard::Publisher`) | 8080 | OpenAI API + chat UI; `/metrics` and `/metrics/stream` for loopback peers only |
| Dashboard (`examples/run_dashboard.sh` → `examples/config_dashboard.ru`) | 8082 | `/monitor*` static UI, `/metrics` + `/metrics/stream` proxied from the publisher, `/control/*` |

The dashboard never imports `citri` and never holds a Recorder; it forwards
`/metrics` and relays the SSE stream from `CITRI_PUBLISHER_URL` (default
`http://127.0.0.1:8080`). Engine down → `/metrics` on the dashboard answers
`503 {"error":"engine unavailable"}` and `/monitor` keeps serving.

Rollback to the Phase-1 single-process shape is one line per engine
`config.ru`: `use Citri::Dashboard::Publisher` → `use Citri::Dashboard::Middleware`
restores `/metrics`, `/metrics/stream` and `/monitor` on the engine port;
`llm-lab.service` still runs the old shape unchanged.

## Control daemon

`citri-control` is the stdlib-only control daemon (Phase 2, Wave 3): a 0600
unix socket, newline-delimited JSON requests, sudoers-restricted `systemctl`
calls and a JSONL audit log.

```sh
# Provision the token out of band (never commit it):
install -m 600 /dev/null ~/.config/citri-control/token
openssl rand -hex 32 > ~/.config/citri-control/token

# Render the systemd units + sudoers drop-in, and write the install conf
# ~/.config/citri-control/install.conf (root, on the target host):
sudo citri-control install --allowed-host 100.144.33.185,cachyos-ia.netbird.grevire

# Run it by hand (development) — paths come from the install conf:
citri-control serve
```

- Socket: `/run/citri-control/control.sock` (mode 0600, `RuntimeDirectory`).
- Audit log: `/var/lib/citri-control/audit.jsonl` (JSONL, one line per attempt,
  mirrored to stderr; the token is never logged).
- Actions: `status`, `start`, `stop`, `restart`, `switch` (the last three need
  `"confirm": true`). Only the eight enumerated `systemctl` commands are
  reachable through sudo; `is-active` needs no sudo.
- `citri-control remove` disables the units and deletes the five installed
  files but keeps the token.

## Installation

```sh
gem install https://github.com/brocasm/citri-server/releases/latest/download/citri-server.gem
```

Version-pinned form (same asset name in every release):

```sh
gem install https://github.com/brocasm/citri-server/releases/download/v0.1.0/citri-server.gem
```

Requires Ruby >= 3.2 and `rack ~> 3.0`. The gem ships the dashboard static
build; no local Node build step is needed. The gem is not published to
RubyGems.org (yet), so a Gemfile `gem 'citri-server'` will not resolve
from RubyGems.

## Usage

Mount the middleware in front of the Citri server in a Rack `config.ru`:

```ruby
require 'citri'
require 'citri/dashboard'

engine = Citri::Engine.new # your engine (citri >= 0.1.4)

use Citri::Dashboard::Middleware, engine
run Citri::Server.app(engine, host: '127.0.0.1')
```

The middleware registers exactly one observer (`engine.observe`) and never
blocks it: observer updates only take a mutex, bump a version and broadcast.

### Full production example

Engine processes are launched through the launcher script with positional
arguments — engine and mode are both required:

```sh
examples/run_citri.sh qwen4 production    # normal `gem install` of the engine gem
examples/run_citri.sh muse development    # build the local engine repo, `gem install --local`
```

`examples/config_qwen4.ru` is the production-style config used in deployment:
it loads a concrete engine via the launcher, mounts the dashboard on the same
port as the API, and pins the allowed Host authorities from the install conf.
Engine parameters (model, draft, mmproj, context size, reasoning, cache) are
literals in the `.ru` files — edit the `.ru` to change them; the launchers
forward nothing.

To switch engines, use a dedicated `.ru` per engine — `examples/config_muse.ru`
does the same for `MuseGlimmer15/RX7900XTX` (its preset `meta:int4` brings its
own DFlash drafter and mmproj, so draft/vision default to ON).

### Middleware options

| Option | Default | Meaning |
|--------|---------|---------|
| `allowed_host:` | loopback only | Comma-separated list of exact Host authorities to accept beside loopback: IP literals (IPv4/IPv6, optional brackets) or exact DNS FQDNs. No wildcards, ports, CIDR or schemes; malformed lists raise `ArgumentError` at startup. |
| `build_root:` | `lib/citri/dashboard/build` | Directory served under `/monitor`. |

Without `allowed_host:`, only loopback `Host` values (`localhost`, `127.0.0.1`,
`::1`, optional port) are served on dashboard routes; anything else gets 400.

### Install configuration (`~/.config/citri-control/install.conf`)

`citri-control install` writes one conf file with exactly these seven keys:

```sh
CITRI_USER='kirosbr'
CITRI_DIR='/home/kirosbr/citri-dashboard-live'
CITRI_ALLOWED_HOST='100.144.33.185,cachyos-ia.netbird.grevire'
CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
CITRI_CONTROL_SOCKET='/run/citri-control/control.sock'
CITRI_CONTROL_TOKEN_FILE='/home/kirosbr/.config/citri-control/token'
CITRI_CONTROL_AUDIT_LOG='/var/lib/citri-control/audit.jsonl'
```

- **Who writes it:** `sudo citri-control install` only (root, mode 0644). To
  change an installation value, re-run `install` with the new option.
- **No secrets:** `CITRI_CONTROL_TOKEN_FILE` is the token's *path*; the token
  itself stays 0600 and never appears in the conf.
- The launchers (`examples/run_citri.sh`, `examples/run_dashboard.sh`) and the
  control daemon read this file; the `.ru` files read it through
  `Citri::Dashboard::Config.load`. A missing conf, or one whose `CITRI_DIR`
  does not match the checkout, stops startup loudly with the remedy.
- Engine parameters are not in the conf and not in the environment: they are
  literals in `examples/config_*.ru` (model, draft, mmproj, context size,
  reasoning, cache, mode). Edit the `.ru` to change them.

### Routes and query parameters

| Route | Method | Notes |
|-------|--------|-------|
| `/metrics` | GET, HEAD | JSON snapshot; `?all_requests=true` returns full history, `?limit=N` caps the request list (invalid values fall back to the default cap of 12). |
| `/metrics/stream` | GET | SSE; first frame `retry: 2000`, then `event: snapshot` frames. Ignores query parameters. |
| `/monitor`, `/monitor/*` | GET, HEAD, OPTIONS | Static files; immutable assets under `/monitor/_app/immutable/` get `cache-control: public, max-age=31536000, immutable`, everything else `no-cache`. 304 responses carry no `content-type` (Rack::Lint). |

### Wire schema (summary)

`GET /metrics` returns one JSON object with top-level keys `engine`, `live`,
`requests`, `requests_kept`, `totals`, `stats`, `finish_counts`, `time`:

- `engine`: `{model, max_context, images}` envelope read from the engine.
- `live`: current request state (`state`, `busy`, `id`, `elapsed_s`,
  `prompt_tokens`, `prompt_processed`, `prompt_total`, `max_output_tokens`,
  `output_pieces`, `tok_s`, `phase`, `park`).
- `requests`: recent finished entries (default newest 12), each with exactly
  `id, time, duration_s, finish, prompt_tokens, cached_tokens, output_tokens,
  prompt_ms, decode_ms, prefill_tok_s, decode_tok_s, error_class,
  drafts_offered, drafts_accepted, cache_key, conversation_id, cache_session,
  cache_cause` — the cache-identity keys are `null` until the upstream hook
  lands.
- `totals`: cumulative counters; `stats`: mean/median/p95/min/max/n for
  `prompt_tok_s`, `decode_tok_s`, `wall_s`; `finish_counts`: counts per finish
  reason.

The SSE stream emits the identical snapshot shape, so polling and streaming
never drift.

## Dashboard frontend

The SvelteKit app lives in `frontend/` (private; not published to npm). Its
static build is **not committed** (gitignored under
`lib/citri/dashboard/build/`); `/monitor` answers 404 until you build it.
The build recipe:

```sh
cd frontend
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
cp -R build/. ../lib/citri/dashboard/build/
```

`NPM_CONFIG_CACHE` points at a writable cache (required where `/root/.npm` is
read-only). The release gem packages whatever build is present under
`lib/citri/dashboard/build/` (`lib/**/*`).

For browser captures, run the test-only visual harness (never packaged) from
the repository root; it serves the real Middleware with a synthetic engine on
port 18080:

```sh
docker run --rm -p 127.0.0.1:18080:18080 -v "$PWD":/repo -w /repo \
  ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && \
                  ruby -Ilib test/support/visual_harness.rb"
```

Open `http://127.0.0.1:18080/monitor`. The harness rewrites `Host` to loopback
for delegated requests only; production Host validation is unchanged. Control
routes: `GET /__harness/reset`,
`GET /__harness/state?name=idle|populate|prefill|thinking|writing|tool_call|error`,
`GET /__harness/mode?stream=live|delayed|closed&metrics=ok|fail`.

## Development

Prerequisite: the Ruby contract tests (`test/dashboard_build_test.rb`,
`test/proxy_test.rb`, visual harness) read `lib/citri/dashboard/build/`, so
run the frontend build recipe first (or `cd frontend && npm ci && npm run
build` + copy).

No Ruby on the host is required; run the suite via Docker:

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

## Release

Merge to `main` **is** the publish authorization: a PO merge produces a public
release. On every push to `main`, the Gitea Actions release workflow bumps the
patch version automatically, commits `chore(release): vX.Y.Z [skip ci]`, tags
`vX.Y.Z`, and pushes both to Gitea and mirrors `main` + the tag to GitHub.
GitHub Actions, triggered by the tag, runs `npm ci` + `npm test` + `npm run
build` on `frontend/`, copies `frontend/build/.` into
`lib/citri/dashboard/build/`, runs `gem build citri-server.gemspec`, and
creates the GitHub Release with the asset `citri-server.gem`. Every push to
`main` creates a release; there is no "merge without release".

Production (cachyos-ia) keeps building from source in the `live` checkout —
`git pull` no longer brings the build, so run the frontend build before
`gem build` (Node >= 20.19 required on cachyos; R-6):

```sh
cd citri-server            # live branch checkout
cd frontend && npm ci && npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
cp -R build/. ../lib/citri/dashboard/build/
cd .. && gem build citri-server.gemspec && gem install --local citri-server-*.gem --no-document
```

## Upstream proposal

`docs/upstream-cache-session.md` holds the drafted GitHub issue and minimal
patch proposing `cache_session` / cache-identity fields on observe events.
**NOT PUBLISHED** — publication is a PO gate.

## License

MIT — see [LICENSE](LICENSE).
