---
phase: 05-routeur-unifie
plan: 01
status: ready
waves: 4
depends_on: [04-configuration-sans-variables-d-environnement]
requirements: [R-17, R-18, R-19, R-20, R-21, R-22]
ui_phase: false
sketch: null
autonomous: false
user_setup:
- "PO: auth design is frozen by the PO (2026-12-24): Bearer everywhere (R-21 maintained) + session cookie for the dashboard. G1 is a review of the implemented cookie flow before the Wave 3 merge - no open arbitration"
  - "PO: cachyos-ia deployment + real smoke tests at Wave 4 (root, systemd/openrc, GPU, Netbird) - no agent SSH, no agent deploy"
  - "PO: open and merge the PR of each wave branch into `dev` (PM never pushes/merges)"
files_modified:
  - lib/citri/router/catalog.rb (new)
  - lib/citri/router/ports.rb (new)
  - lib/citri/router/supervisor.rb (new)
- lib/citri/router/forwarder.rb (new)
- lib/citri/router/session.rb (new)
- lib/citri/router.rb (new)
  - lib/citri/dashboard.rb
  - lib/citri/dashboard/config.rb
  - lib/citri/dashboard/control.rb
  - lib/citri/dashboard/templates/citri-server.service (rewritten)
  - lib/citri/dashboard/templates/citri-qwen4.service (deleted)
  - lib/citri/dashboard/templates/citri-muse.service (deleted)
  - lib/citri/dashboard/templates/citri-control.service (deleted)
  - lib/citri/dashboard/templates/citri-control.sudoers (deleted)
  - examples/config_qwen4.ru
  - examples/config_muse.ru
  - examples/config_dashboard.ru
  - examples/run_dashboard.sh
  - examples/run_citri.sh
  - exe/citri-control
  - test/router_catalog_test.rb (new)
  - test/router_ports_test.rb (new)
- test/router_supervisor_test.rb (new)
- test/router_test.rb (new)
- test/router_session_test.rb (new)
  - test/config_test.rb
  - test/control_test.rb
  - test/launchers_test.rb
  - test/proxy_test.rb
  - README.md
must_haves:
  truths:
    - "One process, one public port 8080: `/monitor*`, `/control/*`, `/metrics`, `/metrics/stream` and `/v1/*` all answer from `citri-control serve`"
    - "`curl -s localhost:8080/v1/models` lists the union of every `MODELS` array found in `$CITRI_DIR/examples/config_*.ru` without loading any engine"
    - "A `/v1/chat/completions` whose body has `\"model\":\"<alias>\"` is served by the engine holding that alias; the engine was spawned on a 127.0.0.1 ephemeral port the router reserved, and never on 8080"
    - "`stream:true` responses are relayed byte-for-byte: concatenating the relayed chunks reproduces the engine's SSE frames including `: keepalive` and `data: [DONE]`, with no added buffering or re-framing"
    - "Killing the router (TERM) leaves no `zig`/`ruby` engine child alive; `pgrep -f config_qwen4.ru` prints nothing 2 s after the router's pid is gone"
    - "An engine child that aborts at boot (missing `.gguf`) is reported as `code:\"engine_exited\"` with its log tail - not as `timeout`, not as `spawn_failed` - and is not restarted more than 3 times"
    - "With `CITRI_AUTOUP_BACKENDS='qwen4,muse'` in install.conf, `citri-control serve` has both engines `active` 30 s after launch; with the key absent, zero engines are started"
- "An install.conf written by Phase 4 (7 keys, no Phase-5 key) still boots the router and the dashboard: every Phase-5 key is optional with a documented default"
- "`POST /dashboard/login` with the bearer sets `citri_session`, `HttpOnly`, `SameSite=Strict`, `Path=/`, `Max-Age` - and the value is not the bearer itself"
- "`GET /monitor` without a cookie answers `302 /dashboard/login` (browser) or `401` (non-HTML); with the cookie it answers `200` and `/metrics/stream` streams through `EventSource` (the browser sends the cookie automatically, so no frontend change)"
- "`/v1/*` without `Authorization: Bearer` from a non-loopback peer is `401`, and a wrong bearer is `401` on every route - the token is required everywhere, with a loopback exemption on `/v1/*` only"
    - "No configuration value reaches the router through an environment variable: `grep -rn 'ENV\\[' lib/citri/router lib/citri/router.rb` matches nothing"
    - "The commit-charged frontend build under `lib/citri/dashboard/build/` is unchanged and `frontend/src/**` is untouched: the wire vocabulary of `/control/status` keeps `state: active|activating|inactive|failed`"
  artifacts:
- "lib/citri/router/catalog.rb (~40 lines), ports.rb (~50), supervisor.rb (~200), forwarder.rb (~90), session.rb (~70), router.rb (~170)"
- "5 new test files, ~50 new tests; the pre-existing 193 runs still green in Docker ruby:3.3"
---

# Phase 5 — Routeur unifié : plan d'exécution

## 1. Goal & verifiable success criteria

**Goal.** One Ruby process (`citri-control serve`) becomes the single public entry
point on port 8080. It terminates the dashboard surface, the control surface and
the OpenAI API; it spawns engine children (`rackup … config_<backend>.ru`) on
loopback ephemeral ports and routes each API request to the engine that declares
the requested `model`. No systemd unit per engine, no sudo, no env var.

Mapped to the roadmap requirements:

| Req | How this plan satisfies it | Verifiable by |
| --- | --- | --- |
| **R-17** | Router dispatch: `/monitor*` → `Proxy` (unchanged), `/dashboard*` → 302 `/monitor`, `/control/*`, `/metrics*` → in-process, `/v1/*` → engine. One port. | W2-T2/T4 |
| **R-18** | `Citri::Router::Catalog` reads `MODELS = [...]` from each `.ru` read-only (no eval, no Ripper); supervisor holds `backend → {ru, models, pid, port, state}` in memory. | W1-T1/T3, W2-T1 |
| **R-19** | `Process.spawn(rackup …, pgroup: true)` on a reserved `127.0.0.1` port; nothing started at boot unless `CITRI_AUTOUP_BACKENDS` says so. | W1-T2, W2-T1, W3-T3 |
| **R-20** | Unknown model or known-but-not-loaded: fallback to the mounted engine; `CITRI_BUSY_STRICT=true` → 409; `CITRI_AUTO_SWITCH=true` → unload+load. | W2-T2, W3-T1 |
| **R-21** | `CITRI_BEARER_TOKEN` inline in the shared install.conf, required on **every** route: `Authorization: Bearer` for `/v1/*` (loopback exempt), session cookie raised from the same bearer for `/dashboard*`, `/monitor*`, `/metrics*`, `/control/*` (SSE included, since `EventSource` sends cookies automatically). Constant-time compares; host guard on every route. | W2-T3, W3-T1 |
| **R-22** | Single monolith (`serve` = router + supervisor + dashboard), auto-up at launch, cascade kill at exit, optional systemd/openrc helper for the controller only. | W2-T1/T3, W3-T2/T3, W4 |

**Success criteria (all must pass before the phase is "verified").**

1. `rake test` in Docker `ruby:3.3` is green with ≥ 230 runs and 0 failures (baseline: **193 runs / 1515 assertions**, measured 2026-12-24).
2. W4 smoke on `cachyos-ia`: single port 8080 answers `/monitor`, `/control/status`, `/metrics`, `/v1/models` **once authenticated** (cookie from the login route, or the Bearer header for `/v1/*`).
3. Order matters: `/v1/models` returns the catalog union **before** any engine is loaded (proves read-only parsing); then a `stream:true` completion reproduces the engine's frames byte-for-byte; then `TERM` to the router leaves no child.
4. An engine whose `.gguf` is missing surfaces `engine_exited` with the log tail within 5 s (not a 600 s timeout).
5. Phase-4 install.conf (7 keys, no Phase-5 key) still boots: `citri-control serve` with `CITRI_AUTOUP_BACKENDS` absent starts zero engines and answers `/control/status`.
6. **Auth holds on every route**: no credential → `401` (`302` to the login page for an HTML `/monitor`); a wrong Bearer → `401`; the login route sets an `HttpOnly` cookie that yields `200` on `/monitor` and a live `/metrics/stream`; nothing is served unauthenticated except when `CITRI_BEARER_TOKEN` is empty (warned at startup).

## 2. Locked decisions (do not re-derive)

| # | Decision | Consequence |
| --- | --- | --- |
| **P5-D1** | `MODELS` is a literal one-line array of **quoted** strings next to `Citri::Launcher.load_engine` in each `.ru`. Parsed by anchored regex `/^[ \t]*MODELS[ \t]*=[ \t]*\[(.*?)\]/m` then a **quoted-string scan** `scan(/'([^']*)'\|"([^"]*)"/)` — never `split(',')` (a comma inside a name would split it). No `eval`, no `Ripper`, no second conf file. | A `# MODELS = …` comment never matches (anchored). A model name may contain spaces and commas. A non-quoted token is a load error. |
| **P5-D2** | Absent `MODELS` → that backend is unroutable: `warn` once at scan, keep the backend startable by name. Empty array → same. | `examples/config.ru`, `examples/config_dashboard.ru` stay untouched and never break startup. |
| **P5-D3** | Duplicate alias across two `.ru` files = **fatal at scan** (exit 1, message naming both files). `Dir.glob` order is not guaranteed, so a silent pick would be non-deterministic. | Startup fails loudly on a copy-pasted alias. |
| **P5-D4** | Port reservation: `TCPServer.new('127.0.0.1', 0)` → `addr[1]` → `close` → spawn child with `-p PORT`. Guard against the TOCTOU window = 3 attempts; each failed attempt sends `TERM` to the process group and re-reserves. | **Verified in Docker ruby:3.3**: returned 39469, and `TCPServer.new('127.0.0.1', 39469)` succeeded after close. Resolves research's only `[ASSUMED]`. |
| **P5-D5** | Child argv is fixed: `rackup -s webrick -o 127.0.0.1 -p PORT <abs path to .ru>`, `pgroup: true`, `out: '/dev/null'`, `err:` a per-backend log file under `~/.local/state/citri-server/` (falling back to `Dir.tmpdir` when unwritable). `-s webrick` is mandatory (bare `rackup` picks puma/falcon and changes SSE behaviour per machine). | Readiness, SSE shape and the log tail are deterministic. |
| **P5-D6** | **Wire vocabulary of `/control/status` is frozen**: `state ∈ active\|activating\|inactive\|failed`, `active` boolean, `unit`, `pid`, `port`, `models`, `busy`, `recent`, `publisher_reachable`. Internal supervisor states (`stopped\|starting\|ready\|restarting\|failed`) are mapped on the way out. | The committed frontend build (`frontend/src/lib/derive.js:43-54`, `ControlsView.svelte:16`) keeps working with **zero** frontend work and zero rebuild. `unit` carries the `.ru` basename (cosmetic text in the confirm dialog only). |
| **P5-D7** | **Auth matrix - Bearer everywhere, one cookie for the browser** (PO decision 2026-12-24, R-21 maintained). `CITRI_BEARER_TOKEN` inline in install.conf (P5-D16). **`/v1/*`**: `Authorization: Bearer <token>`, constant-time compare, **loopback peer exempt**. **Dashboard surface** (`/dashboard*`, `/monitor*`, `/metrics*`, `/control/*`): a valid **session cookie** *or* a valid Bearer header - **no peer-address exemption**. Login: `GET /dashboard/login` (one Rack-served HTML form, no build asset), `POST /dashboard/login` (`token` form field or Bearer) → `Set-Cookie: citri_session=<v>; Path=/; HttpOnly; SameSite=Strict; Max-Age=86400` + `302 /monitor`. Cookie value = `OpenSSL::HMAC.hexdigest('SHA256', token, 'citri-session-v1')` (never the token itself), verified with `fixed_length_secure_compare`. `POST /dashboard/logout` clears it. Unauthenticated `GET /monitor*` with `accept: text/html` → `302 /dashboard/login`; anything else → `401 {"error":"unauthorized","code":"unauthorized"}`. Empty token = auth disabled with one `warn` at startup (a Phase-4 conf still boots, P5-D11). | `EventSource` and same-origin `fetch` send cookies automatically → `/metrics/stream` and `/control/*` keep working with **zero** frontend change and no rebuild. CSRF covered by `SameSite=Strict` + `/control/action` requiring `content-type: application/json` (a cross-site form cannot send it without a preflight). Stateless: changing the token invalidates every cookie; no per-device revocation (marked `ponytail:` in the code, upgrade path = random session id + in-memory TTL table). |
| **P5-D8** | **Busy / switch semantics** (two optional conf booleans, both default `false`, both global to the server): `CITRI_BUSY_STRICT=true` → requesting a model while a *different* engine is mounted returns `409 {"error":"busy","code":"busy"}`; else `CITRI_AUTO_SWITCH=true` → unload the mounted engine, load the requested one, then serve (long request, no 409); else → serve with the **mounted** engine (fallback, `warn`). | Matches CONTEXT "opt-in OFF → redirect, ON → strict" and the R-20 auto-switch, with no frontend change (`ControlsView` already has Start/Stop/Switch buttons). |
| **P5-D9** | `/metrics` and `/metrics/stream` are terminated by the **router**, relayed to the active engine's port. `Proxy`'s own `/metrics*` routes stay as dead code behind the router (not deleted: 31 proxy tests still cover them). | The frozen `CITRI_PUBLISHER_URL` stops mattering for the browser (`open decision #3` dissolved instead of resolved). `publisher_reachable` = "the active engine's supervisor state is `ready`" - no TCP probe, no loopback self-probe false positive. |
| **P5-D10** | `citri-control serve` **is** the router process: it serves the HTTP port *and* keeps the existing unix-socket daemon (`Control::Daemon`) alive in-process, both delegating to the same `Supervisor`. Socket, token read-per-request, JSONL audit, `busy` try_lock, confirm rules = unchanged. | R-6 respected: the CLI↔daemon contract and its 45 tests keep their shape; one engine table. |
| **P5-D11** | New install.conf keys are **optional** (`CITRI_AUTOUP_BACKENDS`, `CITRI_BEARER_TOKEN`, `CITRI_BUSY_STRICT`, `CITRI_AUTO_SWITCH`). `Config.load` accepts a conf with or without them; the installer writes them. Unknown key still raises. | Upgrade order `gem install` → `citri-control install` can never brick a machine: absent = documented default. |
| **P5-D12** | Query-string/body routing rule: the `model` field is read from the JSON body for `POST /v1/chat/completions`, `/v1/completions`, `/v1/responses`, `/v1/embeddings`. `/v1/models` is answered by the router from the catalog. Any other `/v1/*` (and any unparsable/non-JSON body, or a missing `model`) goes to the **mounted** engine. | One routing table, no path heuristics. Body ≤ 8 MiB buffered for parsing; larger bodies are streamed to the mounted engine without routing (documented in the code). |
| **P5-D13** | Supervisor is the **sole** `Process.wait2` caller (one thread per child, or one reap loop). Engine actions never call `wait`. Restart policy: max 3 attempts, backoff 2 s / 5 s / 10 s, and **never** for a `.gguf`/`abort`-class exit (detected from the log tail `model not found` / `draft not found`). | No zombies, no respawn loop on a missing file, no `ECHILD` races. |
| **P5-D14** | Frontend (`frontend/src/**`, `lib/citri/dashboard/build/**`) is **out of scope**; `ui_phase: false`. The two new behaviours (strict busy, auto-switch) are conf-file only in v1. | No rebuild, no committed-build churn, no `dashboard_build_test.rb` change. Skipped by YAGNI; add a Controls-tab toggle when the PO wants runtime toggling. |
| **P5-D15** | systemd/openrc helper manages the **controller only** (`citri-control install --service systemd\|openrc` renders one unit/script). Engine units, `citri-control.sudoers`, `SystemctlRunner`, `SYSTEMCTL`, `SUDO`, `resolve_binaries!`, `reset_failed`, `visudo` validation are deleted. | No sudo path anywhere in the gem: the Phase-2 weak point disappears. `.ru` files stay the engine contract. |
| **P5-D16** | The installer **generates** `CITRI_BEARER_TOKEN` (32 random hex, `SecureRandom.hex(16)`) when the conf has none, and **never overwrites** an existing one; it prints the value once and the README says where to read it. | A fresh install is authenticated by default instead of silently open; re-running `install` never invalidates a browser cookie. |

## 3. Verified repo facts (as of `dev`, 2026-12-24)

**Config & conf file**

- `lib/citri/dashboard/config.rb:13-14` — `KEYS = %w[CITRI_USER CITRI_DIR CITRI_ALLOWED_HOST CITRI_PUBLISHER_URL CITRI_CONTROL_SOCKET CITRI_CONTROL_TOKEN_FILE CITRI_CONTROL_AUDIT_LOG]` (7).
- `config.rb:41-43` — an unknown key **raises** `Error, "unknown key #{key} on line …"`; `config.rb:50-53` — a missing key raises listing all of them. No eval, no YAML, no Shellwords.
- `lib/citri/dashboard/control.rb:749-754` — the installer writes exactly those 7 values, with `'CITRI_PUBLISHER_URL' => 'http://127.0.0.1:8080'` (line 751) and `CITRI_DIR => dir`.
- `control.rb:756-759` — a value containing `'`, `\r` or `\n` is refused before anything is written.
- `control.rb:763` — generated conf comment: `# No secrets here: CITRI_CONTROL_TOKEN_FILE is the path of the token, never the token.`; `control.rb:765` renders from `Config::KEYS`.
- `test/config_test.rb:47,73` — `assert_equal SEVEN, values.keys` (exact key set, will break by design); `test/config_test.rb:163-170` — the "conf holds no *control* token value" invariant: it keeps holding as written, scoped to the control token; the bearer is the inline key R-21 asks for (P5-D7).

**Proxy / dashboard (reuse, do not rewrite)**

- `lib/citri/dashboard/proxy.rb:41-44` — `initialize(publisher_url:, build_root:, allowed_host:, connect_timeout: 1, read_timeout: 30, action_timeout: 30, http_factory:, socket_factory:, probe:, control_socket:, token_file:)`.
- `proxy.rb:36-39` — `STRIP_RESPONSE_HEADERS` (hop-by-hop + `date`/`server`).
- `proxy.rb:107-108` — `/control/status` and `/control/action` dispatch; `:121-124` — `route_for` = `/metrics`, `/metrics/stream`, `/monitor*`.
- `proxy.rb:143` — `payload = reply.merge('publisher_reachable' => reachable)` (the loopback self-probe problem under P5-D9).
- `proxy.rb:350-390` — the SSE relay pattern to copy verbatim (`Kernel.proc` body, `read_body { write; flush }`, `@upstreams` + mutex, `http.finish` in `ensure`).
- `proxy.rb:79-85` — `@http_factory` with `open_timeout`/`read_timeout`; `proxy.rb:315-348` — buffered relay + single error shape `{"error":"engine unavailable"}` for upstream `>= 500`.
- `lib/citri/dashboard/rack_support.rb:19,77` — `RackSupport::HostGuard` (`local_authority?`) and `StaticBuild::DEFAULT_BUILD_ROOT`; `lib/citri/dashboard/shutdown.rb:14-46` — chained INT/TERM traps that only spawn a thread (no mutex in trap context).
- `lib/citri/dashboard/build/index.html` — every asset URL is **based at `/monitor`** (`href="/monitor/_app/immutable/…"`). Therefore the dashboard surface is `/monitor*`; `/dashboard*` cannot be served by prefix-rewriting without a frontend rebuild → 302 to `/monitor`.

**Control daemon (reuse, R-6)**

- `control.rb:22` — `BACKENDS = { 'qwen4' => 'citri-qwen4.service', 'muse' => 'citri-muse.service' }`; `:23-25` — `ACTIONS`, `MUTATING`, `CONFIRM_REQUIRED = %w[stop restart switch]`.
- `control.rb:29-31` — `CODES` (to extend with `engine_exited model_not_loaded port_exhausted`), `AUDIT_KEYS`.
- `control.rb:240-248` — `@mutex.try_lock` → `busy`; `:266-282` — token read per request + `OpenSSL.fixed_length_secure_compare`; `:454-514` — JSONL audit + 10-entry ring + 500-char truncation; `:423-452` — `ActionGuard` worker-thread deadline.
- `control.rb:516-521` — `error_reply` shape; `:529-543` — traps/cleanup; `:548-576` — `USAGE` + `cli` dispatch (`serve|install|remove`).
- `exe/citri-control:1-6` — `require 'citri/dashboard'` + `exit Citri::Dashboard::Control.cli(ARGV)`.
- `test/control_test.rb` — 45 tests, 42 references to an injected `runner`, 14 to `systemctl`: the runner interface is the seam to keep.

**Engines & launchers**

- `examples/config_qwen4.ru:15-27` — `MODEL`/`DRAFT`/`MMPROJ` literals, `abort "model not found: …" unless File.file?(MODEL)` (`:18-19`), `Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(model:, mmproj:, draft:, context_size: 262_144, reasoning: 'high', cache_size: 6144)`, `use Citri::Dashboard::Publisher, engine, allowed_host: Config.load['CITRI_ALLOWED_HOST'], mode: 'production'`, `run Citri::Server.app(engine, host: nil)`.
- `examples/config_muse.ru:17-24` — same shape with `model: 'meta:int4'`.
- `examples/config_dashboard.ru:12-19` — reads the conf and constructs `Citri::Dashboard::Proxy` (publisher_url, build_root, control_socket, token_file, allowed_host).
- `examples/run_dashboard.sh:29` — `exec rackup -s webrick -o 0.0.0.0 -p 8082 "$DIR/examples/config_dashboard.ru"` (this is the shape the supervisor reproduces with `127.0.0.1` + an ephemeral `-p`).
- `examples/run_citri.sh:36-42` — sources the conf and enforces `CITRI_DIR == DIR`.

**Frontend contract (frozen, P5-D6)**

- `frontend/src/lib/controls.js:7-8` — `statusUrl = '/control/status'`, `actionUrl = '/control/action'`; `:85` — body `{action, backend, confirm: true}`.
- `frontend/src/lib/live.js:14-15` — `streamUrl: '/metrics/stream'`, `pollUrl: '/metrics?limit=100'` (same origin ⇒ all four now hit the router).
- `frontend/src/lib/derive.js:43-54` — `engineState()` reads `b.state === 'failed'`, `b.active === true || b.state === 'active'`, `b.state === 'activating'`; `frontend/src/lib/ControlsView.svelte:16` — `publisherReachable: data.publisher_reachable === true`.

**Auth / cookies (nothing exists yet — the whole brick is new)**

- `grep -rn 'cookie' lib/` → **no match**; `grep -rn 'Set-Cookie' lib/` → **no match**. No session, no login, no auth header handling anywhere in the gem today.
- `frontend/src/lib/controls.js:10` and `live.js:40` — `fetchImpl = (url, init) => fetch(url, init)` (no `credentials` option ⇒ same-origin cookies are sent by default); `live.svelte.js:14` — `new EventSource(url)` (same-origin `EventSource` sends cookies; `withCredentials` only matters cross-origin).
- `frontend/src/lib/controls.js:7-8` + `live.js:14-15` — all four browser calls (`/control/status`, `/control/action`, `/metrics`, `/metrics/stream`) are **same-origin**, so one cookie covers the whole dashboard surface.
- `lib/citri/dashboard/proxy.rb` — no auth of its own: it relies on `RackSupport::HostGuard` (`local_authority?`) and the loopback assumption. The session check therefore lives in the **router**, in front of the dashboard branch, not in Proxy.

**Harness facts**

- Baseline (measured in this session): `gem install minitest:5.25.5 rake rack rackup webrick --no-document -q && rake test` in `ruby:3.3` → **193 runs, 1515 assertions, 0 failures, 0 errors, 0 skips**, 46.9 s.
- No Ruby on the host; Docker 29.1.3 available; `docker run` needs network for `gem install` (`--network none` breaks it).
- `.planning/config.json` currently has `"use_worktrees": false` and `"commit_docs": false` → **the executor must create the wave worktree and branch by hand** (§4.0), and the PM commits `.planning/**` (not the executor).
- `[ASSUMED]` items from `05-RESEARCH.md` are now **verified in Docker**: ephemeral port reservation + rebind, and the `MODELS` regex + quoted scan against a commented line, aliases, an internal comma, an empty array and an absent array.

## 4. Waves and tasks

**Execution model.** `omniroute/combo-coding-local` is **single-slot**: one wave at a
time, never two dispatches in parallel. One wave = one worktree = one branch cut
from `dev`, named `feat/p5-routeur-<N>`. The PM merges serially once per wave and
removes the worktree. **Every task starts with its failing test (TDD RED), and the
task is not "done" until the RED was observed.**

### 4.0 Verification harness (used by every task; do not improvise)

```bash
# Shell setup (worktree root)
cd /root/workspace/citri-project/citri-dashboard   # or the wave worktree path
export DCK='docker run --rm -v "$PWD":/w -w /w ruby:3.3'
export GEMS="gem install minitest:5.25.5 rake rack rackup webrick --no-document -q"

# Full suite (the gate for every wave)
eval $DCK bash -lc "\"$GEMS\" && rake test"

# One file (fast RED/GREEN loop)
eval $DCK bash -lc "\"$GEMS\" && ruby -Ilib -Itest test/router_catalog_test.rb"
```

Wave worktree (manual, because `use_worktrees: false`):

```bash
git -C /root/workspace/citri-project/citri-dashboard worktree add \
  /root/workspace/citri-project/wt-p5-<N> -b feat/p5-routeur-<N> dev
```

---

### Wave 1 — Foundation bricks: `MODELS` catalog + ephemeral ports

Isolatable, no router yet, no behaviour change for the user. Everything here is
pure stdlib and testable without spawning anything.

**Files:** `lib/citri/router/catalog.rb` (new), `lib/citri/router/ports.rb` (new),
`lib/citri/dashboard.rb`, `examples/config_qwen4.ru`, `examples/config_muse.ru`,
`test/router_catalog_test.rb` (new), `test/router_ports_test.rb` (new).

**W1-T1 — `Citri::Router::Catalog.models_in` (TDD).**
1. Write `test/router_catalog_test.rb` **first**, covering exactly: a fixture with
   `# MODELS = ['commented']` above a real `MODELS = ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'] # 2 alias`
   → `['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b']`; the same list with a comma inside a
   quoted name (`'a,b'`) → `['a,b']`; `MODELS = []` → `[]`; no `MODELS` at all →
   `nil`; a leading-space/leading-tab assignment → parsed; a duplicate name → `uniq`;
   a `.ru` whose `MODELS` spans two lines → `nil` (documented single-line limit).
   Use `Dir.mktmpdir` fixtures (no new fixture directory).
2. `ruby -Ilib -Itest test/router_catalog_test.rb` → RED (NameError/NoMethodError).
3. Implement `models_in(path)` ≈ 6 lines: `File.read`, `RE.match(text) or return nil`,
   `m[1].scan(/(?:'([^']*)'|"([^"]*)")/).flatten.compact.reject { |s| s.strip.empty? }.uniq`.
   `RE = /^[ \t]*MODELS[ \t]*=[ \t]*\[(.*?)\]/m`. No `eval`, no `Ripper`, no shelling out.
4. Add `discover(dir)` → `Hash[backend => {ru:, models:}]` from
   `Dir.glob(File.join(dir, 'examples', 'config_*.ru')).sort` (sort = deterministic
   despite `Dir.glob`; `config_dashboard.ru`/`config.ru` naturally excluded by the
   `config_*.ru` glob… note `config_dashboard.ru` **does** match it → skip it by name
   and `warn` when `models` is nil, per P5-D2). Raise `Catalog::Error` naming both
   files on a duplicate alias (P5-D3).
5. GREEN + full suite green.

**W1-T2 — `Citri::Router::Ports` (TDD).**
1. Test first: `reserve` returns an Integer in `1024..65535`; after `reserve`,
   `TCPServer.new('127.0.0.1', port)` succeeds and closes (the binding contract,
   not the numeric range — the range in the research was `[ASSUMED]`, keep the
   assertion portable); `free?(port)` true after close, false while a listener is open.
2. RED → implement `reserve` (`TCPServer.new('127.0.0.1', 0)`, `addr[1]`, `close`,
   `ensure`-close) and `free?(port)` (bind, close, `rescue Errno::EADDRINUSE → false`).
3. GREEN + full suite green.

**W1-T3 — declare `MODELS` in the two engine `.ru` files + smoke the two bricks.**
1. `examples/config_qwen4.ru`: add, immediately above `engine = Citri::Launcher…` (line 20),
   ```ruby
   # Models this engine serves (read read-only by Citri::Router::Catalog; no eval).
   MODELS = ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'] # 2 alias → même .gguf
   ```
2. `examples/config_muse.ru`: same, above line 17, `MODELS = ['MuseGlimmer15', 'muse']`.
   (Two aliases in each file exercises R-18's alias requirement without a second `.ru`.)
3. Confirm the files stay loadable-by-rackup in shape: they are only strings on a
   constant line — no `require`, no call.
4. Verification (the two `[ASSUMED]` bricks, executable):
   ```bash
   eval $DCK bash -lc "\"$GEMS\" && ruby -Ilib -Itest test/router_catalog_test.rb test/router_ports_test.rb"
   eval $DCK ruby -Ilib -e "require 'citri/router/catalog'; p Citri::Router::Catalog.discover(Dir.pwd)"
   # expected: {"qwen4"=>{...2 models}, "muse"=>{...2 models}}
   ```

**Done when:** both new test files green, full suite green, and the `discover`
one-liner prints 2 backends with 2 aliases each. No engine spawned, no port 8080
touched.

---

### Wave 2 — The router: spawn, kill, route, relay

**Files:** `lib/citri/router/supervisor.rb` (new), `lib/citri/router/forwarder.rb`
(new), `lib/citri/router/session.rb` (new), `lib/citri/router.rb` (new),
`lib/citri/dashboard.rb`, `test/router_supervisor_test.rb` (new),
`test/router_test.rb` (new), `test/router_session_test.rb` (new).

**W2-T1 — `Citri::Router::Supervisor` (TDD, stubbed spawn).**
1. Test first. Inject `spawner:` and `prober:` lambdas so no real child is needed for
   the state machine. Cover: `start('qwen4')` → state `starting` then `ready` once the
   prober succeeds; `status` returns a **copy** (mutating it does not corrupt the table);
   `stop` → `TERM` to `-pid` then state `stopped`; `switch` stops the active engine before
   starting the target (`CONFIRM_REQUIRED` still applies at the daemon layer, not here);
   concurrent `start` while `starting` → `busy`; a spawner that dies immediately →
   `failed` with `engine_exited` + log tail; a live child whose port never accepts
   within the deadline → `failed` + `code: timeout`, the child is killed and the port
   is not reused; three spawn/`EADDRINUSE` failures → `code: port_exhausted`;
   restart policy caps at 3 attempts with the backoff schedule; a restart is **refused**
   when the log tail matches `model not found` / `draft not found`.
2. RED → implement: `@engines[backend] = {ru:, models:, pid:, port:, state:, attempts:, log:}`,
   one `@mutex`; `spawn_engine` uses `Process.spawn(*argv, pgroup: true, out: '/dev/null', err: log_io)`
   with argv per P5-D5; readiness = `Process.waitpid(pid, Process::WNOHANG)` (death wins)
   else TCP connect to `port` every 0.5 s up to 600 s; the supervisor is the sole
   `wait2` caller (P5-D13) via a reaper thread; `reserve` retried 3× per P5-D4;
   `shutdown!` sends `TERM` to `-pid` for every live child then `wait`s, guarded so it
   is idempotent and safe from `at_exit`.
3. GREEN + full suite green.

**W2-T2 — `Citri::Router::Forwarder` + `Citri::Router` dispatch (TDD).**
1. Test first (`test/router_test.rb`, `Rack::MockRequest` like `proxy_test.rb`):
   `/monitor` and `/monitor/_app/...` → delegated to the dashboard app (assert the
   delegate received the **unmodified** `PATH_INFO`); `/dashboard` → `302` with
   `location: /monitor`; bad `Host` → `400` on every route (HostGuard);
   `/v1/models` → catalog union JSON `{"object":"list","data":[{"id": …}]}` with no
   engine loaded; `/v1/chat/completions` with `{"model":"muse"}` → forwarded to the
   `muse` engine (fake forwarder records host/port/path/body bytes); unknown model →
   forwarded to the mounted engine; unknown model with nothing mounted → `503`
   `{"error":"model_not_loaded","code":"model_not_loaded"}`; `CITRI_BUSY_STRICT` fake-on
   + mounted-and-different-model → `409 busy`; `stream:true` → the relayed body
   concatenation equals the fake upstream frame list exactly (including
   `: keepalive\n\n` and `data: [DONE]\n\n`); a `stream:false` upstream `500` →
   the single `{"error":"engine unavailable"}` shape; `/metrics` and `/metrics/stream`
   → relayed to the active engine port; client write `EPIPE` closes the upstream and
   does not raise.
2. RED → implement `Router#call` in this order: `HostGuard` → `Session` (auth, see
W2-T3) → `/dashboard/login` `/dashboard/logout` → `/monitor*` →
`/dashboard*` (302) → `/control/status` `/control/action` → `/metrics*` →
`/v1/*` → `404 {"error":"not found"}`. `Forwarder` is the
`proxy.rb:350-390` pattern parameterised by `(port, path, method, headers, body)`
with **two** timeouts (open 5 / stream read 60, buffered read 600) per research R-4.
Reuse `STRIP_RESPONSE_HEADERS`; add `x-accel-buffering: no`; never compute
`content-length`.
3. GREEN + full suite green.

**W2-T3 — `Citri::Router::Session` : Bearer everywhere + dashboard cookie (TDD).**
This is the task the PO decision of 2026-12-24 (P5-D7) turns into code: the token is
required on **every** route; the browser gets a cookie so `EventSource` and
same-origin `fetch` keep working with no frontend change.
1. Test first (`test/router_session_test.rb`, `Rack::MockRequest`, `clock:` injected):
`GET /dashboard/login` → `200`, `content-type: text/html`, **no** `Set-Cookie`, no
token echoed back; `POST /dashboard/login` with the correct Bearer → `302`
`location: /monitor` + `Set-Cookie` containing `citri_session=`, `Path=/`,
`HttpOnly`, `SameSite=Strict`, `Max-Age=86400`, and the value is a 64-char hex string
**different from the token**; the same POST with the token in a `token=` form field →
identical; a wrong token → `401`, no `Set-Cookie`; `POST /dashboard/logout` →
`Set-Cookie` with `Max-Age=0`; `/monitor` without a cookie and
`accept: text/html` → `302 /dashboard/login`; without a cookie and
`accept: application/json` → `401 {"error":"unauthorized","code":"unauthorized"}`;
with a valid cookie → the request reaches the dashboard app (`200`);
`/metrics/stream` with the cookie → the body streams and the fake upstream is opened,
without the cookie → `401` and **no** upstream connection is created;
`/control/action` with the cookie but `content-type: text/plain` → `415`
(CSRF rule, P5-D7); with `content-type: application/json` → handled;
a Bearer header works in place of the cookie on the dashboard surface;
an empty `CITRI_BEARER_TOKEN` → every route passes with one `warn`;
a forged cookie value → `401`; a cookie minted for token A → `401` once the token is B.
2. RED → implement `lib/citri/router/session.rb` (~70 lines): `SESSION_COOKIE`,
`MAX_AGE`, `Session.new(token:, clock:)`, `dashboard_allowed?(env)` (cookie **or**
Bearer, `fixed_length_secure_compare`), `api_allowed?(env)` (Bearer, loopback peer
exempt via `RackSupport::HostGuard`'s `local_authority?`-style peer check),
`login_response` / `logout_response`, `self.cookie_value(token)` =
`OpenSSL::HMAC.hexdigest('SHA256', token, 'citri-session-v1')`, plus the tiny HTML
form (one `<form method="post">`, `<input type="password" name="token">`, a submit
button, no JS, no asset). Add the `ponytail:` comment on the stateless/no-revocation
ceiling.
3. GREEN + full suite green. Keep it stdlib only: `openssl`, `rack`, `cgi`-free string
handling (escape the one interpolated value by hand).

**W2-T4 — wire the monolith: `citri-control serve` runs the router (TDD).**
1. Test first: `Control.cli(%w[serve --conf <fixture> --port 0])` builds a router whose
dispatch answers `/control/status` from the supervisor (fake supervisor injected) and
starts the unix-socket daemon in a thread; `USAGE` mentions `--port`; a missing conf
exits 1 with the existing message shape.
2. RED → `Control.serve` constructs `Citri::Router.new(supervisor:, dashboard:, conf:)`
and serves HTTP with `Rackup::Handler::WEBrick` on `127.0.0.1` or the conf's allowed
host, port from `--port` (default `8080`); `Control::Daemon` keeps its socket, with
its `runner` being a `SupervisorRunner` adapter (`is_active(backend)` → state == ready,
`apply(action, backend)` → supervisor call) so the daemon's 45 tests keep their shape.
3. `require 'citri/router'` from `lib/citri/dashboard.rb`; keep the gem's `require`
graph working under `rake test`.
4. GREEN + full suite green.

**Done when:** full suite green; a manual `docker run` on the repo mounts nothing and
starts nothing at boot (proves R-19's "no model at boot"); `test/router_test.rb`
proves byte-for-byte SSE and the `409`/`503` shapes; `test/router_session_test.rb`
proves login → cookie → dashboard/SSE, and that **no** route is reachable without the
token (or, on `/v1/*` only, from loopback).

---

### Wave 3 — Integration: conf, installer, CLI, auto-up, cleanup

**Files:** `lib/citri/dashboard/config.rb`, `lib/citri/dashboard/control.rb`,
`lib/citri/dashboard/templates/*`, `examples/config_dashboard.ru`,
`examples/run_dashboard.sh`, `examples/run_citri.sh`, `exe/citri-control`,
`test/config_test.rb`, `test/control_test.rb`, `test/launchers_test.rb`,
`test/proxy_test.rb`, `README.md`.

**W3-T1 — conf keys (TDD).**
1. Update `test/config_test.rb` first: the exact-key assertion becomes "the 7 + the 4
   optional keys when present"; a Phase-4 conf **without** any of the 4 loads and yields
   `''` for each; `CITRI_BUSY_STRICT=true` parses to the string `'true'` (booleans are
   parsed at the consumer, one helper `Config.truthy?(value)`); a typo'd key still raises.
The "conf holds no secret" test keeps holding as written, scoped to the **control**
token (`CITRI_CONTROL_TOKEN_FILE`, a path); a new assertion pins that
`CITRI_BEARER_TOKEN` is the one inline credential (P5-D7/R-21) and that the control
token value still never appears.
2. RED → add to `Config::KEYS` the 4 new names **after** the existing 7 (generated-file
   order matters for the installer), drop them from the `missing` computation
   (`KEYS.reject` must only consider the 7 required), add
   `OPTIONAL = %w[CITRI_AUTOUP_BACKENDS CITRI_BEARER_TOKEN CITRI_BUSY_STRICT CITRI_AUTO_SWITCH]`
   and `truthy?`.
3. GREEN.

**W3-T2 — installer + CLI + templates (TDD).**
1. Update `test/control_test.rb` first: `install` writes a conf with 11 keys in order;
`CITRI_BEARER_TOKEN` is **generated** when absent (`SecureRandom.hex(16)`, printed once)
and **preserved** when the conf already has one (P5-D16);
`--service systemd|openrc --autoup a,b` renders only the controller unit/script;
   no `citri-qwen4.service`, `citri-muse.service`, `citri-control.service` or
   `citri-control.sudoers` is rendered or removed any more;
   `remove` deletes the controller unit and keeps the token + conf;
   `SupervisorRunner` adapter maps `start/stop/restart/switch` onto supervisor calls and
   yields `engine_exited`/`model_not_loaded`/`port_exhausted` codes.
2. RED → rewrite `Control::install` (no sudoers, no `visudo`, no engine units, conf with
   11 keys, `systemd`/`openrc` renderer), `Control::remove`, `USAGE`; delete the dead
   templates and the `SystemctlRunner`/`SYSTEMCTL`/`SUDO`/`resolve_binaries!` block;
   extend `CODES`.
3. GREEN. Watch for: `test/launchers_test.rb` and `test/proxy_test.rb` reference
   `CITRI_PUBLISHER_URL`/8082 - update only what the assertions actually pin.

**W3-T3 — auto-up, launcher scripts, README (TDD).**
1. Test first: with `CITRI_AUTOUP_BACKENDS='qwen4,muse'` the router starts both
   (fake supervisor records calls, order preserved); an unknown name → `warn` + skip,
   never a boot failure; empty/absent → nothing started; `run_dashboard.sh` no longer
   starts a second public port (its `-p 8082` becomes loopback-only or the script is
   reduced to a compatibility wrapper that execs `citri-control serve`).
2. RED → implement auto-up in `Supervisor#autoup!` (called once from `serve`, after the
   HTTP listener is up, in a thread so a slow weight load cannot delay the port);
   adjust `examples/config_dashboard.ru` (Proxy still constructed, still valid),
   `examples/run_citri.sh` (engine runs are now internal: keep the file working for
   manual single-engine debugging, do not delete), README port/auth/conf tables.
3. GREEN. Then the **whole suite** + a Docker smoke:
   ```bash
   eval $DCK bash -lc "\"$GEMS\" && rake test"
   ```
4. **PO gate (blocking):** present the auth flow as implemented (P5-D7: Bearer on
every route, login page → `HttpOnly` cookie for the dashboard surface, SSE included)
plus the installer's token generation (P5-D16). PO answers before the wave is merged.

**Done when:** full suite green; `citri-control install --root /tmp/x --allowed-host h
--service systemd --autoup qwen4` produces a conf with the 11 keys and one unit whose
`ExecStart` runs **only** the controller; `grep -rn 'systemctl\|sudo' lib/` matches nothing.

---

### Wave 4 — Deployment on cachyos-ia (PO gate) + verification sweep

**Files:** `.planning/phases/05-routeur-unifie/05-VERIFICATION.md` (new, PM writes it),
README final pass.

**W4-T1 — PM prepares the deployment runbook** (no cluster access, no deploy):
exact command list for the PO (gem build/install, `citri-control install --service
openrc|systemd --autoup qwen4 --port 8080`, conf diff of the 11 keys, the 11 smoke
assertions from §1 - including the auth flow, the rollback:
`gem install citri-server-<previous>.gem` + `CITRI_AUTOUP_BACKENDS=''`).
One file, copy-pasteable, all values verified in Docker first. The auth block is:
```bash
T=$(grep -oP "(?<=CITRI_BEARER_TOKEN=')[^']*" ~/.config/citri-control/install.conf)
curl -s -o /dev/null -w '%{http_code}\n' http://HOST:8080/control/status          # 401
curl -s -c /tmp/jar -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $T" \
  -d "token=$T" http://HOST:8080/dashboard/login                                  # 302 + cookie
curl -s -b /tmp/jar -o /dev/null -w '%{http_code}\n' http://HOST:8080/monitor     # 200
curl -sN -b /tmp/jar --max-time 5 http://HOST:8080/metrics/stream | head -2        # SSE frames
curl -s -H "Authorization: Bearer $T" http://HOST:8080/v1/models                   # union
curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer nope" \
  http://HOST:8080/v1/models                                                      # 401
```

**W4-T2 — PO executes** and PM records results in `05-VERIFICATION.md`:
the login → cookie → `/monitor` → `/metrics/stream` flow in a real browser (SSE with
`EventSource`, which is the whole point of P5-D7); `/v1/models` union before any load;
a `stream:true` completion byte-compared against a direct engine call; `TERM` to the
controller leaves no child (`pgrep -f config_`); missing-`.gguf` → `engine_exited`;
auto-up; `409` with `CITRI_BUSY_STRICT=true`; a Phase-4 conf still booting. Every red
result becomes a new task in a Wave 5, not a "known issue".

**Done when:** the PO's runbook executed, `05-VERIFICATION.md` filled with the command
outputs, and the PO decides merge/release (PM never merges).

---

## 5. Edge cases & failure modes

| Case | Trigger | Behaviour | Covered by |
| --- | --- | --- | --- |
| Port race (TOCTOU) | another process grabs the reserved port between `close` and the child's `bind` | child exits `EADDRINUSE`; the supervisor re-reserves and retries, max 3; then `port_exhausted` | W1-T2, W2-T1 |
| Slow but legitimate readiness | 35B, 262k ctx: weights load **before** Rack binds | 600 s deadline, 0.5 s poll, `warn` at spawn; never reported as `failed` before the deadline | W2-T1 |
| Engine aborts at boot | `.gguf` / draft missing (`config_qwen4.ru:18-19`) | `WNOHANG` sees the death → `failed` + `code: engine_exited` + last 500 chars of the log; **no restart** | W2-T1 |
| Respawn loop | engine crashes repeatedly | backoff 2/5/10 s, cap 3 attempts, then `failed` and stay failed | W2-T1 |
| Zombie children | child dies, nobody waits | the supervisor's reaper is the single `wait2` caller; actions never `wait` | W2-T1 |
| Router `SIGKILL` | operator `kill -9` | orphans survive (no `PR_SET_PDEATHSIG` without Fiddle): `status` exposes `pid`s and the supervisor **warns** on startup when an engine child with `ppid == 1` runs `config_*.ru`, naming the pids | W2-T1, W3-T3 |
| SSE client disconnect | browser closes the tab | `Errno::EPIPE`/`ECONNRESET` on write → `http.finish` upstream, no raise, GPU generation stops via the engine's own `Cancelled` | W2-T2 |
| Buffered completion takes minutes | `stream:false` on 262k ctx | buffered path uses a 600 s read timeout (the stream path keeps 60 s) | W2-T2 |
| Body not JSON / no `model` | `/v1/chat/completions` with garbage or a missing model | forwarded to the mounted engine, no 400 introduced by the router | W2-T2 |
| Body > 8 MiB | huge prompt array | not parsed for routing: streamed straight to the mounted engine | W2-T2 |
| Unknown model, nothing mounted | first request after boot with `CITRI_AUTOUP_BACKENDS=''` | `503 {"error":"model_not_loaded","code":"model_not_loaded"}` (no auto-start of an arbitrary backend) | W2-T2 |
| Busy opt-in | `CITRI_BUSY_STRICT=true`, other engine mounted | `409 {"error":"busy","code":"busy"}`, nothing stopped | W2-T2, W3-T1 |
| Auto-switch | `CITRI_AUTO_SWITCH=true`, other engine mounted | unload + load + serve; the request waits (no 409); if the load fails → `engine_exited` with the log tail | W2-T1/T2 |
| Duplicate alias | copied `MODELS` between two `.ru` | fatal at scan: exit 1 naming both files | W1-T1 |
| `.ru` without `MODELS` | `config_dashboard.ru`, `config.ru` | backend startable by name, absent from `/v1/models`, `warn` once | W1-T1 |
| install.conf without the new keys | Phase-4 machine, `gem install` before `citri-control install` | all 4 optional, defaults `''`/false; router and dashboard boot normally | W3-T1 |
| `/dashboard` requested | bookmark / old link | `302` → `/monitor` (assets are based at `/monitor`, no frontend rebuild) | W2-T2 |
| Token set, no credential | any dashboard route without cookie or header | `302 /dashboard/login` for `accept: text/html`, `401 {"code":"unauthorized"}` otherwise | W2-T3 |
| Login with a wrong token | typo, expired token | `401`, **no** `Set-Cookie`, the form is re-served with a generic message (never echoing the input) | W2-T3 |
| Cookie after a token change | `citri-control install` regenerated the bearer | HMAC mismatch → `401` → redirect to the login page; one paste, no server state | W2-T3 |
| Cookie expiry | `Max-Age` elapsed (24 h) | `401`/redirect to login; no refresh token, no silent renewal | W2-T3 |
| Cookie on SSE | page opens `/metrics/stream` | allowed: `EventSource` sends the cookie automatically (same-origin), the stream is relayed unchanged | W2-T2/T3 |
| Empty `CITRI_BEARER_TOKEN` | Phase-4 conf, key absent or blank | auth disabled, one `warn` at startup, all routes open (documented); the installer (P5-D16) closes this as soon as it runs | W2-T3, W3-T1 |
| CSRF attempt | cross-site form POST to `/control/action` | blocked twice: `SameSite=Strict` drops the cookie, and a non-JSON `content-type` is refused (`415`) | W2-T3 |
| Brute force on `/dashboard/login` | public port, scripted guesses | 32-hex token, constant-time compare, no echo; no rate limiter in v1 (`ponytail:` ceiling, add when the port is exposed beyond the PO's Netbird) | W2-T3 |

## 6. Risks & mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| `rackup` child behaviour differs by image (handler resolution, `-o`/`-p` precedence) | readiness and SSE vary per host | `-s webrick` pinned in argv (P5-D5); W4 smoke runs the exact deployed command |
| Rewriting `Control::install` touches 45 existing tests and the sudoers path | wave 3 churn, possible half-install | install the conf **last** (existing order at `control.rb:745-771` is preserved); `test/control_test.rb` is updated test-first; no sudo path remains to half-write |
| Two front-ends (HTTP `/control/*` + unix socket) drift apart | dashboard shows a state the CLI disagrees with | both delegate to one `Supervisor`; no state duplicated (P5-D10); a test asserts the same reply shape from both |
| 600 s readiness × 3 attempts blocks an action thread 30 min | control daemon looks hung | actions run through `ActionGuard` with its own deadline (504 `timeout`), children are killed on guard expiry |
| Loopback-exempt Bearer on `/v1/*` | a local unprivileged process could call the API | the exemption is `/v1/*`-only; the dashboard surface has none (cookie/bearer required); host guard still applies on every route |
| Session cookie is stateless (HMAC of the token) | no per-device logout, no revocation short of changing the token | accepted ceiling, `ponytail:` comment in the code; upgrade path = random session id + in-memory TTL table (only if multi-device access is asked for) |
| Bearer sits inline in a `0644` install.conf | any local user can read it | PO decision (R-21, CONTEXT D-2); `CITRI_BEARER_TOKEN_FILE` (0600) is a 3-line swap if the PO ever reverses |
| Cookie + `EventSource` regressions are invisible to the Rails-free test suite | a browser-only break slips past `rake test` | W2-T3 asserts the cookie path through `Rack::MockRequest` (Set-Cookie parsing + a cookie-carrying SSE request); W4-T2 does a real browser `EventSource` check |
| Removing engine systemd units breaks an existing deployment | engines don't come back after a reboot | auto-up covers boot; the runbook (W4-T1) includes the `CITRI_AUTOUP_BACKENDS` step and the rollback gem |
| Zombie/orphan engines after a `SIGKILL` of the router | duplicate GPU users | startup orphan detection + `status` pids + a documented `pkill -f config_*.ru` remedy |

## 7. PO checkpoints (irreversible gates — PM prepares, PO decides)

| Gate | When | What the PO does | Blocking |
| --- | --- | --- | --- |
| **G1 — auth flow review** | end of Wave 3, before the merge | walk the implemented P5-D7 flow (login page → `HttpOnly` cookie → `/monitor` → SSE) and the generated bearer (P5-D16); PO decision of 2026-12-24 is already recorded (Bearer everywhere, no peer-address exemption) | yes: no merge of `feat/p5-routeur-3` until confirmed |
| **G2 — PR/merge per wave** | after each wave | open the PR `feat/p5-routeur-<N>` → `dev` and merge it. The PM never pushes, never opens a PR, never merges, never runs `/gsd-ship` or `/gsd-complete-milestone` | yes |
| **G3 — cachyos-ia deployment** | Wave 4 | run the W4-T1 runbook on the host (root, real systemd/openrc, GPU, Netbird); no agent SSH | yes |
| **G4 — live smoke & acceptance** | Wave 4 | execute the 11 assertions of the W4-T1 runbook (auth block included: `401` without cookie, `302`+cookie at login, `200` on `/monitor`, SSE frames with the cookie) plus the `pgrep` checks, then accept or reject | yes |
| **G5 — release / tag** | after G4 | tag and publish the gem; PM only reports | yes |

## 8. Ponytail scope notes (deliberately skipped)

- **No new dependency.** `socket`, `json`, `net/http`, `openssl`, `webrick` (already a
  dev dep) only. No `puma`, no `falcon`, no supervisor gem, no parser gem.
- **No `Ripper`/AST parsing, no `eval`.** One anchored regex + one quoted-string scan
  (~6 lines), verified against 5 fixtures in Docker.
- **No FD passing / custom accept handler** for the port race: upstream llama.cpp
  accepts the same TOCTOU; our 6-line retry is the pragmatic cover.
- **No frontend work, no rebuild.** The wire vocabulary is frozen (P5-D6), so the
  committed build keeps working; the Controls-tab toggle for strict-busy/auto-switch is
  deferred until the PO asks for runtime toggling.
- **Browser auth is a session cookie, nothing more.** One Rack-served login form, one
`HttpOnly`/`SameSite=Strict` cookie whose value is an HMAC of the bearer: no session
store, no cookie database, no refresh token, no CSRF token (the JSON content-type rule
does that job), no rate limiter. Skipped by YAGNI; add a session store / limiter when
multi-device access or a wider exposure is requested (P5-D7).
- **Proxy is reused, not rewritten.** Its `/metrics*` and `/control/*` routes become
  unreachable behind the router but stay (31 tested behaviours, zero cost to keep).
- **No `PR_SET_PDEATHSIG`/Fiddle** for orphan-proofing: documented remedy + startup
  detection instead.
- **No new conf file, no env var.** The four new keys live in the Phase-4 conf (R-21).
- **One runnable check per brick, not a suite**: `test/router_catalog_test.rb` (7 tests)
  and `test/router_ports_test.rb` (3) are the minimum that fails if the brick breaks;
  the router and supervisor get the fuller behavioural tests they need.
