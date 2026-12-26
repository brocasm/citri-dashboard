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

## One-process topology (Phase 5)

`citri-control serve` runs the unified monolith: the router (OpenAI-compatible
API + `/v1/*` engine forwarding), the static dashboard, the metrics proxy and
the control daemon are ONE process on ONE port. Engine runs are internal
children supervised by the router — no systemd units, no sudo, no second
process.

| Surface | Port | Serves |
|---------|------|--------|
| Monolith (`citri-control serve`, default) | 8080, or `CITRI_PORT` from the conf, or `--port` | OpenAI API + chat UI forwarded to the mounted engine, `/monitor*` static UI, `/metrics` + `/metrics/stream` (proxied or served), `/control/*` |

**Bind address (P5 hotfix 9):** the server derives its bind address from
`CITRI_ALLOWED_HOST` — `0.0.0.0` when at least one entry is non-loopback,
`127.0.0.1` otherwise (loopback-only or absent). The Host guard stays the
security boundary either way.

**Listen port (P5 hotfix 10):** precedence is CLI > conf > default —
`--port N` beats the conf's `CITRI_PORT`, which beats the 8080 default:

```sh
CITRI_PORT='8081'          # in ~/.config/citri-server/server.conf
citri-control serve                      # listens on 8081
citri-control serve --port 9090          # CLI wins: listens on 9090
```

`CITRI_PORT` must be an integer in 1-65535; anything else fails startup with
a clear error. Service units stay conf-driven — no port flag in systemd/openrc
templates; `citri-control install --port N` writes `CITRI_PORT` into the
generated conf instead.

**Per-invocation overrides (`--set`):** `citri-control serve --set KEY=VALUE`
(repeatable) overrides ANY conf key for that one invocation — all 7 required
keys plus the 6 optional ones (`CITRI_AUTOUP_BACKENDS`, `CITRI_API_KEY`,
`CITRI_BUSY_STRICT`, `CITRI_AUTO_SWITCH`, `CITRI_PORT`, `CITRI_CONFIG_DIR`). Precedence:
`--set`/`--port` CLI > conf file > defaults. An unknown key errors and lists
the valid ones; a key given twice via `--set` — the last one wins.

```sh
citri-control serve --set CITRI_PORT=9090
citri-control serve --set CITRI_BUSY_STRICT=true --set CITRI_CONTROL_SOCKET=/run/citri-dev/control.sock
```

- Engine down → `/metrics` answers `503 {"error":"engine unavailable"}` and
  `/monitor` keeps serving; the dashboard survives engine stop/start.
- `CITRI_AUTOUP_BACKENDS='qwen4,muse'` starts the listed engines right after
  the port is up, in a background thread (slow weight loads never delay the
  port); unknown names warn and are skipped, never a boot failure.
- `examples/run_dashboard.sh` is a compatibility wrapper that execs
  `citri-control serve` (no second public port); `config_dashboard.ru` in the
  config dir remains for manual debugging only.
- `examples/run_citri.sh <engine> <mode>` is kept for manual single-engine
  debugging outside the monolith.

## Control daemon

`citri-control` is the control daemon and installer (Phase 5): a 0600 unix
socket, newline-delimited JSON requests, a JSONL audit log, and one
unprivileged service unit — the controller process itself. Engine control goes
straight to the router supervisor; nothing calls `systemctl` or `sudo`.

```sh
# Render the controller unit (systemd or openrc) + write the install conf
# (root, on the target host). The api key (CITRI_API_KEY) is generated and printed
# exactly once when absent — no manual token provisioning step.
# The rendered unit derives the real ruby + binstub paths, exports GEM_HOME,
# and creates the RuntimeDirectory for the control socket.
sudo citri-control install --user deploy \
  --allowed-host 203.0.113.10,gpu-box.example.com \
  --dir /home/deploy/citri-server-live \
  --conf /home/deploy/.config/citri-server/server.conf \
  --service systemd --autoup qwen4,muse

# Run it by hand (development) — paths come from the install conf:
citri-control serve
```

`CITRI_ALLOWED_HOST` pins the accepted Host authorities (besides loopback)
and `CITRI_API_KEY` gates auth: loopback peers are exempt on `/v1/*`
only; every other route requires the Bearer or the session cookie.

- Socket: `/run/citri-control/control.sock` (mode 0600, `RuntimeDirectory`).
- Audit log: `/var/lib/citri-control/audit.jsonl` (JSONL, one line per attempt,
  mirrored to stderr; the token is never logged).
- Actions: `status`, `start`, `stop`, `restart`, `switch` (the last three need
  `"confirm": true`).
- `citri-control remove` deletes the controller unit; token and conf are kept.
- Auth: every monolith route requires `Authorization: Bearer <token>`
  (`CITRI_API_KEY`); the dashboard surface uses the `HttpOnly` session
  cookie after login, SSE included.

## Installation

Primary (published to RubyGems by the release workflow):

```sh
gem install citri-server
```

Fallback — GitHub release assets (same gem, pinned to the latest release or a
version):

```sh
gem install https://github.com/brocasm/citri-server/releases/latest/download/citri-server.gem
```

Version-pinned form (same asset name in every release):

```sh
gem install https://github.com/brocasm/citri-server/releases/download/v0.1.0/citri-server.gem
```

Requires Ruby >= 3.2 and `rack ~> 3.0`. The gem ships the dashboard static
build; no local Node build step is needed.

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

### Install configuration (`~/.config/citri-server/`)

All productive configuration lives in `~/.config/citri-server/` — OUTSIDE the
repo checkout — so a plain `git pull` never modifies or clobbers it:
`server.conf`, the daemon `token` (0600), and one `config_*.ru` per backend
(`examples/config_*.ru` in the repo stay the stock templates; the installer
copies them here, never overwriting an edited `.ru`). Runtime config discovery
reads the `.ru` from this dir, not from `CITRI_DIR/examples`. Optional override:
`CITRI_CONFIG_DIR` in the conf points elsewhere.

`citri-control install` writes one conf file: seven required keys, then six
optional ones:

```sh
CITRI_USER='deploy'
CITRI_DIR='/home/deploy/citri-server-live'
CITRI_ALLOWED_HOST='203.0.113.10,gpu-box.example.com'
CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
CITRI_CONTROL_SOCKET='/run/citri-control/control.sock'
CITRI_CONTROL_TOKEN_FILE='/home/deploy/.config/citri-server/token'
CITRI_CONTROL_AUDIT_LOG='/var/lib/citri-control/audit.jsonl'
CITRI_AUTOUP_BACKENDS='qwen4,muse'   # optional: engines to start at boot
CITRI_API_KEY='...'                  # optional: the ONE inline credential
CITRI_BUSY_STRICT=''                 # optional: strict busy handling
CITRI_AUTO_SWITCH=''                 # optional
CITRI_PORT='8081'                    # optional: listen port (default 8080)
CITRI_CONFIG_DIR='...'               # optional: config dir (default ~/.config/citri-server)
```

| Key | Required | Meaning |
|-----|----------|---------|
| `CITRI_USER` | yes | Service user (unit `User=`, conf/token ownership). |
| `CITRI_DIR` | yes | Checkout root; launchers verify it matches theirs. |
| `CITRI_ALLOWED_HOST` | yes | Comma-separated Host authorities accepted beside loopback. |
| `CITRI_PUBLISHER_URL` | yes | Engine-side metrics publisher the dashboard proxies. |
| `CITRI_CONTROL_SOCKET` | yes | Control unix socket path (0600). |
| `CITRI_CONTROL_TOKEN_FILE` | yes | Path to the daemon token (path, never the value). |
| `CITRI_CONTROL_AUDIT_LOG` | yes | JSONL audit log path. |
| `CITRI_AUTOUP_BACKENDS` | no | Comma-separated backends started after the port is up. |
| `CITRI_API_KEY` | no | Bearer token for every monolith route; empty = routes pass. |
| `CITRI_BUSY_STRICT` | no | `true` = strict busy handling on `/v1/*`. |
| `CITRI_AUTO_SWITCH` | no | Reserved. |
| `CITRI_PORT` | no | Listen port (integer 1-65535); default 8080. CLI `--port`/`--set CITRI_PORT=` overrides it. |
| `CITRI_CONFIG_DIR` | no | Config dir holding `server.conf`, `token`, `config_*.ru`; default `~/.config/citri-server`. |

- **Who writes it:** `citri-control install` only (root, mode 0644). To change
  an installation value, re-run `install` with the new option.
- **No secrets:** `CITRI_CONTROL_TOKEN_FILE` is the token's *path*; the daemon
  token stays 0600. `CITRI_API_KEY` is the one inline credential.
- The monolith and the launchers read this file; the `.ru` files read it
  through `Citri::Dashboard::Config.load`. A missing conf, or one whose
  `CITRI_DIR` does not match the checkout, stops startup loudly with the remedy.
- Engine parameters are not in the conf and not in the environment: they are
  literals in the config dir's `config_*.ru` (model, draft, mmproj, context
  size, reasoning, cache, mode). Edit the `.ru` to change them.

### Migrating from `~/.config/citri-control` (pre cfg-dir installs)

Older installs put the conf under `~/.config/citri-control/`. Re-running
`citri-control install` after the update would regenerate the token and the API
key instead, so migrate by hand:

```sh
mkdir -p ~/.config/citri-server
mv ~/.config/citri-control/server.conf ~/.config/citri-control/token ~/.config/citri-server/
cp -n <checkout>/examples/config_*.ru ~/.config/citri-server/  # copy-only: never clobbers prod-edited .ru
# then in ~/.config/citri-server/server.conf update:
#   CITRI_CONTROL_TOKEN_FILE='<home>/.config/citri-server/token'
#   CITRI_CONFIG_DIR='<home>/.config/citri-server'
sudo systemctl restart citri-server
```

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
release. On every push to `main`, the Gitea Actions release workflow is the
single release path: it bumps the patch version, promotes `## Unreleased` to
`## vX.Y.Z — YYYY-MM-DD` in `CHANGELOG.md` in the same `chore(release): vX.Y.Z
[skip ci]` commit, tags `vX.Y.Z`, and mirrors `main` + the tag to GitHub. It
builds the frontend and the gem in Docker and publishes the same release notes
and assets on Gitea and on the GitHub mirror: `citri-server.gem` +
`SHA256SUMS`. Verify a download with `sha256sum -c SHA256SUMS`. `CHANGELOG.md`
lives on `dev` and `main`; every PR adds an entry under `## Unreleased` and
release bodies are promoted from it, never model-generated. GitHub Apps/Actions
are not involved: GitHub release objects are mirrored via the GitHub API by the
Gitea workflow. Every push to `main` creates a release; there is no "merge
without release".

After the Gitea/GitHub release assets are published, the same workflow pushes
`citri-server.gem` to RubyGems using the Gitea Actions secret `RUBYGEMS_TOKEN`
as `GEM_HOST_API_KEY` inside an ephemeral `ruby:3.3` container; the push is
idempotent per version (already-published versions are skipped) and the token
is CI-only, never stored on servers. The first merge after the secret exists
is the RubyGems publish gate — an irreversible public version.

Production (gpu-box) keeps building from source in the `live` checkout —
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
