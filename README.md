# citri-dashboard

Rack middleware for [Citri](https://github.com/kazuho/citri) (>= 0.1.4) that
observes a running engine and serves live metrics and a monitoring dashboard:

- `GET /metrics` — JSON snapshot (polling fallback), with optional
  `?all_requests=true` and `?limit=N` query parameters.
- `GET /metrics/stream` — SSE stream of the same snapshot shape (Rack 3
  streaming body, coalesced updates <= 10 Hz, 15 s keepalive comments).
- `GET /monitor` and `/monitor/*` — committed SvelteKit static dashboard build
  (served from `build_root:`, default `lib/citri/dashboard/build`; an absent
  build directory simply yields 404).

Everything else passes through to `Citri::Server.app` untouched. No `cache_session`,
park or cold-cache values are fabricated: those schema keys are always present
and `null` until the optional upstream hook fields appear on observe events
(see `docs/upstream-cache-session.md`).

## Installation

```ruby
gem 'citri-dashboard'
```

## Usage

The maintainer's illustrative snippet for the abandoned core-side metrics used
`require 'citri/metrics'` / `Citri::Metrics::Middleware`. That name belongs to
the abandoned work and is **not** aliased here. This gem follows the RubyGems
convention `citri-dashboard` -> `citri/dashboard`:

```ruby
require 'citri'
require 'citri/dashboard'

engine = Citri::Engine.new # your engine (citri >= 0.1.4)

use Citri::Dashboard::Middleware, engine # add allowed_host: '100.144.33.185' to serve a private Netbird IP
run Citri::Server.app(engine, host: '127.0.0.1')
```

See `examples/config.ru` for a runnable snippet. The middleware registers
exactly one observer on the engine (`engine.observe`) and never blocks it:
observer updates only take a mutex, bump a version and broadcast.

### Routes and query parameters

| Route | Method | Notes |
|-------|--------|-------|
| `/metrics` | GET, HEAD | JSON snapshot; `?all_requests=true` returns full history, `?limit=N` caps the request list (invalid values fall back to the default cap of 12). |
| `/metrics/stream` | GET | SSE; first frame `retry: 2000`, then `event: snapshot` frames. Ignores query parameters. 503 when the subscriber cap (default 8) is reached. |
| `/monitor`, `/monitor/*` | GET, HEAD, OPTIONS | Static files from `build_root:` (default `lib/citri/dashboard/build`); immutable assets under `/monitor/_app/immutable/` get `cache-control: public, max-age=31536000, immutable`, everything else `no-cache`. |

Only loopback `Host` values (`localhost`, `127.0.0.1`, `::1`, optional port)
are served on these routes; anything else gets 400. To expose the routes on a
private network interface (e.g. a Netbird VPN IP or hostname), pass a
comma-separated list of exact authorities:

```ruby
use Citri::Dashboard::Middleware, engine,
    allowed_host: '100.144.33.185,cachyos-ia.netbird.grevire'
```

Each entry is either an IP literal (IPv4/IPv6, bracketed IPv6 Host form also
accepted, no port or CIDR) or an exact DNS FQDN — no wildcards, underscores,
ports or schemes. Malformed or empty lists raise `ArgumentError` at startup.
Each listed authority (case-insensitive, optional port) plus loopback is then
accepted; anything else still gets 400. Requests to other paths
pass through to the inner app.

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

The SSE stream emits the identical snapshot shape as `event: snapshot` frames,
so polling and streaming never drift.

## Dashboard frontend

The SvelteKit app lives in `frontend/` (private; not published to npm). Its
static build is committed under `lib/citri/dashboard/build/` and served by
`Citri::Dashboard::Middleware` at `/monitor` with the default
`build_root = lib/citri/dashboard/build` (override with `build_root:`).
Rebuilding must reproduce the committed tree.

Install dependencies, test, build and copy the output into the gem:

```sh
cd frontend
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
cp -R build/. ../lib/citri/dashboard/build/
```

`NPM_CONFIG_CACHE` points at a writable cache (required where `/root/.npm` is
read-only). The committed build is packaged in the gem (`lib/**/*`).

For browser captures, run the test-only visual harness (never packaged) from
the repository root; it serves the real Middleware with a synthetic engine on
port 18080:

```sh
docker run --rm -p 100.144.94.151:18080:18080 -v "$PWD":/repo -w /repo \
  ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && \
                  ruby -Ilib test/support/visual_harness.rb"
```

Use `-p 127.0.0.1:18080:18080` when the tailscale address is unavailable, then
open `http://127.0.0.1:18080/monitor` (or the bound address). The harness
rewrites `Host` to loopback for delegated requests only; production Host
validation is unchanged. Control routes: `GET /__harness/reset`,
`GET /__harness/state?name=idle|populate|prefill|thinking|writing|tool_call|error`,
`GET /__harness/mode?stream=live|delayed|closed&metrics=ok|fail`.

## Development

No Ruby on the host is required; run the suite via Docker:

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

## Upstream proposal

`docs/upstream-cache-session.md` holds the drafted GitHub issue and minimal
patch proposing `cache_session` / cache-identity fields on observe events.
**NOT PUBLISHED** — publication is a PO gate.
