---
phase: 04-configuration-sans-variables-d-environnement
plan: 01
type: execute
waves: 3
depends_on: []
autonomous: false
requirements: [R-12, R-13, R-14, R-15, R-16]
user_setup:
- "PO: cachyos-ia redeploy gate at the end of Wave 3 (root, real systemd, Netbird reachability) - no agent SSH"
- "PO: confirm the conf-file location (~/.config/citri-control/install.conf) before Wave 1 starts - it is the one decision every other task depends on"
files_modified:
- lib/citri/dashboard/config.rb (new)
- lib/citri/dashboard.rb
- lib/citri/dashboard/control.rb
- lib/citri/dashboard/templates/citri-qwen4.service
- lib/citri/dashboard/templates/citri-muse.service
- lib/citri/dashboard/templates/citri-dashboard.service
- lib/citri/dashboard/templates/citri-control.service
- examples/run_citri.sh
- examples/run_dashboard.sh
- examples/config_qwen4.ru
- examples/config_muse.ru
- examples/config_dashboard.ru
- test/config_test.rb (new)
- test/launchers_test.rb (new)
- test/no_env_test.rb (new)
- test/control_test.rb
- README.md
must_haves:
  truths:
  - "No configuration value reaches the running system through a process environment variable: `grep -rn 'ENV\\[' lib examples` matches only SUDO_USER/USER (install identity) and nothing else"
  - "`citri-control install` writes one conf file containing exactly seven shell assignments (user, dir, allowed_host, publisher_url, socket, token path, audit log path); the same file parses identically through `bash source` and through Citri::Dashboard::Config.load"
  - "Every systemd unit template contains zero Environment= lines; the four units carry only User=, Group=, WorkingDirectory=, ExecStart= plus their existing lifecycle directives"
  - "A missing, malformed, incomplete or directory-mismatched conf file stops the launchers and the control daemon with a non-zero exit and a message naming the file and the remedy - never a silent default"
  - "Engine parameters (model, draft, mmproj, ctx, reasoning, cache, mode) are literals in examples/config_*.ru; the launchers forward nothing"
  - "Repository paths derive from the script's own location (BASH_SOURCE / __dir__): no DASHBOARD_DIR, no $HOME/citri-project default anywhere"
  - "The conf file never contains a secret: it holds the token *path*; the token stays 0600 and its value never appears in the conf"
  - "The pre-existing Ruby suite (165 runs / 1363 assertions) still passes in Docker ruby:3.3, and the control daemon protocol, sudoers grant, metrics wire schema and frontend are unchanged"
  artifacts:
  - lib/citri/dashboard/config.rb
  - lib/citri/dashboard/control.rb
  - lib/citri/dashboard/templates/citri-qwen4.service
  - lib/citri/dashboard/templates/citri-muse.service
  - lib/citri/dashboard/templates/citri-dashboard.service
  - lib/citri/dashboard/templates/citri-control.service
  - examples/run_citri.sh
  - examples/run_dashboard.sh
  - examples/config_qwen4.ru
  - examples/config_muse.ru
  - examples/config_dashboard.ru
  - test/config_test.rb
  - test/launchers_test.rb
  - test/no_env_test.rb
  key_links:
  - from: examples/run_citri.sh
    to: ~/.config/citri-control/install.conf
    via: "bash source of the generated conf, then a hard equality check of CITRI_DIR against the BASH_SOURCE-derived repo root"
  - from: examples/config_qwen4.ru
    to: lib/citri/dashboard/config.rb
    via: "Config.load['CITRI_ALLOWED_HOST'] passed to Citri::Dashboard::Publisher instead of ENV.fetch"
  - from: examples/config_dashboard.ru
    to: lib/citri/dashboard/config.rb
    via: "Config.load supplies publisher_url, control_socket, token_file and allowed_host to Citri::Dashboard::Proxy"
  - from: lib/citri/dashboard/control.rb
    to: ~/.config/citri-control/install.conf
    via: "serve_paths reads socket/token/audit from the conf; the daemon class itself is untouched"
  - from: lib/citri/dashboard/control.rb
    to: lib/citri/dashboard/templates/citri-qwen4.service
    via: "install renders the unit with %{engine_exec} + literal 'qwen4 production' argv and writes the conf in the same transaction"
estimate:
  tokens: 95000
  raw_tokens: 48000
  tasks: 9
  confidence: low
---

# Phase 4 — Configuration sans variables d'environnement

**Research: intentionally skipped.** The dispatch records the decision, and
[04-CONTEXT.md](04-CONTEXT.md) states the reason: the scope is fully
characterised by the Phase 2 production incident plus the 2026-12-23 config
audit (four unit templates, three `.ru` files, three launchers, five ENV reads
in `control.rb`). No unknown technology is involved, so a RESEARCH.md would
only restate the audit.

**PO decisions already locked (do not re-ask):** no environment variables for
configuration; three classes (engine params in `.ru`, installation values in
one shared conf, paths auto-derived); systemd templates keep no `Environment=`;
production cachyos redeploy is a PO gate.

---

## 1. Goal & success criteria

Goal: configuration becomes a file that exists plus paths that cannot be
wrong. Nothing about the running system depends on a process environment
variable, so a missing value fails loudly at startup instead of degrading into
a wrong path.

Success criteria (all checkable by the executor; the last one is the PO gate):

1. `citri-control install --allowed-host H --dir D --user U` writes
   `~U/.config/citri-control/install.conf` with exactly seven `KEY='value'`
   assignments, mode 0644, owner U (best effort), and no secret value.
2. The same file yields identical values through
   `bash -c 'source "$1"; …'` and through `Citri::Dashboard::Config.load`.
3. All four unit templates contain no `Environment=` line; engine units invoke
   `/usr/bin/bash <dir>/examples/run_citri.sh <engine> production`.
4. `examples/run_citri.sh <engine> <mode>` and `examples/run_dashboard.sh`
   resolve their repo root from `BASH_SOURCE`, refuse to start when the conf is
   missing or its `CITRI_DIR` disagrees with that root, and forward zero
   `CITRI_*` variables.
5. `examples/config_*.ru` carry their engine values as literals and take
   `allowed_host` / `publisher_url` / control paths from `Config.load`;
   `Dir.home` survives only to locate model files.
6. `citri-control serve` reads socket, token path and audit path from the conf;
   a missing conf exits 1 with a message naming the file and the remedy.
7. `grep -rn 'ENV\[' lib examples` matches only `SUDO_USER`/`USER` in
   `control.rb` (install identity) — enforced by a test, not by review.
8. Docker suite green: baseline 165 runs / 1363 assertions plus ~15 new tests.
9. PO gate: cachyos-ia units regenerated, services restarted, `/monitor` and
   engine `/metrics` answer 200, Controls tab starts/stops the engine.

---

## 2. Locked decisions (planner, final — executors implement, never re-decide)

| ID | Decision | Rationale |
|----|----------|-----------|
| D-01 | Conf lives at `~<install-user>/.config/citri-control/install.conf` | Same directory as the token that already exists there; owned by the unit's `User=`; one path, no lookup order. `--conf PATH` exists only for `install`/`serve` (tests, prefixes). Launchers use the fixed `$HOME/.config/...` path and never read a path from ENV/argv. |
| D-02 | Format is shell assignments, `KEY='value'`, single-quoted, one per line | `source`-able by bash with zero escaping logic; a hand-written Ruby parser is ~30 lines and never `eval`s. |
| D-03 | Exactly seven keys, names unchanged from today: `CITRI_USER`, `CITRI_DIR`, `CITRI_ALLOWED_HOST`, `CITRI_PUBLISHER_URL`, `CITRI_CONTROL_SOCKET`, `CITRI_CONTROL_TOKEN_FILE`, `CITRI_CONTROL_AUDIT_LOG` | Keeps the bash diff to "source instead of export"; every consumer reads the same names it read before. |
| D-04 | Unknown key → error with line number; missing key → error listing all missing keys | A typo must not silently drop a value — that is the incident class. |
| D-05 | Writer rejects any value containing `'` or a newline | No escaping code path, no way to produce a conf that sources differently than it parses. `allowed_host` and paths never contain quotes. |
| D-06 | ENV is removed for configuration, not kept as a fallback | A fallback preserves the outage mechanism: stale ENV silently beating the conf with no way to tell which won. Exceptions: `SUDO_USER`/`USER` (install identity) and `LLM_LAB` (engine marker, moves to `run_citri.sh`). |
| D-07 | `run_citri.sh` takes two required positional args: `<qwen4|muse> <production|development>` | No default engine, no default mode. Units pass them explicitly; a bare invocation prints usage and exits 2. |
| D-08 | Backend repo root is `$(dirname "$DIR")` | The dashboard checkout lives at `~/citri-project/citri-dashboard`, so its parent *is* the backend dir. Derived, not configured. |
| D-09 | Ports stay literal (`8080` engine, `8082` dashboard) and out of the conf | Not installation values today; adding them would need a template placeholder and a flag for zero present benefit. |
| D-10 | `install` chowns the token and the conf to the install user (best effort, rescue on unknown user) | The live incident included a root-owned token → EACCES. Fixing it in code, not only on the host, prevents the same crash-loop on the next deploy. |
| D-11 | `citri-control remove` keeps the conf (like the token) | It is the user's configuration, not an installed unit; re-running `install` regenerates it. |
| D-12 | `mode: 'production'` stays a literal in the `.ru` files | `Publisher` does not read it; behaviour is unchanged and it is not a knob. |

---

## 3. The conf contract (single source of truth for both readers)

Written by `install`, read by bash and Ruby. Generated content, in this order:

```sh
# citri-control install.conf — generated by `citri-control install`.
# Read by examples/*.sh (bash source) and by citri-dashboard (Ruby).
# No secrets here: CITRI_CONTROL_TOKEN_FILE is the path of the token, never the token.
CITRI_USER='kirosbr'
CITRI_DIR='/home/kirosbr/citri-project/citri-dashboard'
CITRI_ALLOWED_HOST='100.144.33.185,cachyos-ia.netbird.grevire'
CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
CITRI_CONTROL_SOCKET='/run/citri-control/control.sock'
CITRI_CONTROL_TOKEN_FILE='/home/kirosbr/.config/citri-control/token'
CITRI_CONTROL_AUDIT_LOG='/var/lib/citri-control/audit.jsonl'
```

Reader semantics (`Citri::Dashboard::Config`):

- `default_path` → `File.join(Dir.home, '.config', 'citri-control', 'install.conf')`.
- `load(path = nil)` → `Hash[String => String]` keyed by the seven names.
- Blank lines and `#` lines skipped; `\A([A-Z][A-Z0-9_]*)=(.*)\z` matched;
  a value wrapped in a single pair of `'` loses that pair, otherwise it is kept
  verbatim (tolerates hand-edited unquoted values).
- Unknown key → `Config::Error` `"unknown key X on line N (allowed: …)"`.
- Any other non-blank line → `Config::Error` `"malformed line N: …"`.
- Missing file → `Config::Error` naming the path plus
  `"run: sudo citri-control install --allowed-host <hosts>"`.
- Missing keys → one `Config::Error` listing them all.
- No `eval`, no `YAML`, no `Shellwords`, no interpolation.

Writer semantics (`Control.install`):

- Renders the seven lines from the same `values` hash used for the templates.
- `File.chmod(0o644, conf_path)`; `FileUtils.mkdir_p` the directory.
- Best-effort `FileUtils.chown(user, nil, conf_path)` and on the token
  (`rescue ArgumentError, Errno::EPERM, Errno::ENOENT` → warn, never abort).
- Written **after** the sudoers validation and the token step, **before**
  `reload_units`, so a failed install leaves no half-conf (the units are
  written before it, exactly as today).

---

## 4. Implementation by subsystem

### 4.1 `lib/citri/dashboard/config.rb` (new, R-12 foundation)

Stdlib only (`File`, `Dir`). `module Citri::Dashboard::Config` with
`KEYS`, `Error`, `default_path`, `load`. `require_relative 'dashboard/config'`
added to `lib/citri/dashboard.rb` **before** `control` (control uses it) and
before `proxy` is irrelevant. Keep it a module with module functions, matching
`Control`'s style.

### 4.2 `lib/citri/dashboard/control.rb` (R-12, R-15)

- `serve(argv, stdout:, stderr:)` gains the argv parameter; `cli` passes it.
- New `serve_paths(conf_path = nil)` → `{ socket_path:, token_path:,
  audit_path: }` built from `Config.load(conf_path)`. `serve` rescues
  `Config::Error`, prints `citri-control serve failed: <msg>`, returns 1.
- `serve` parses `--conf PATH` via the existing `parse_options`.
- `install_cmd`: `allowed_host = opts['allowed-host']` only — the
  `ENV['CITRI_ALLOWED_HOST']` fallback and its "or set …" message are deleted.
  `--conf` option accepted and passed through. `SUDO_USER`/`USER`/`login_name`
  unchanged (identity, D-06).
- `install(...)` gains `conf_path: nil` (default derived like `token_file`,
  with the same `rescue ArgumentError` fallback) and writes the conf per §3.
- `Daemon` class: **no change**. Protocol, token check, audit, sudoers
  validator: untouched.
- `USAGE`: `serve [--conf PATH]`, `install [--user U] [--dir D]
  [--allowed-host H] [--conf P] [--root R]`, drop the `env:` line.

### 4.3 Templates (R-12)

| Template | Removed | Kept / changed |
|----------|---------|----------------|
| `citri-qwen4.service` | all 7 `Environment=` lines | `ExecStart=/usr/bin/bash %{engine_exec} qwen4 production` |
| `citri-muse.service` | all 7 `Environment=` lines | `ExecStart=/usr/bin/bash %{engine_exec} muse production` |
| `citri-dashboard.service` | all 4 `Environment=` lines | `ExecStart=/usr/bin/bash %{dir}/examples/run_dashboard.sh` |
| `citri-control.service` | all 3 `Environment=` lines | keep `RuntimeDirectory*`, `StateDirectory*`, `ExecStart=… run_control.sh`, `Restart=`, `StartLimit*` |

`render_template`'s values hash keeps its current keys (unused placeholders are
a no-op); the leftover-`%{` guard still holds because only `%{user}`,
`%{dir}`, `%{engine_exec}` remain.

### 4.4 `examples/run_citri.sh` (R-13, R-14)

Rewrite; exact order matters because the guard tests depend on it:

1. `set -euo pipefail`; `PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"`.
2. `ENGINE="${1:-}"; MODE="${2:-}"`; require both, allowlist
   `qwen4|muse` and `production|development`, else print
   `usage: run_citri.sh <qwen4|muse> <production|development>` and `exit 2`.
3. `DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`;
   `BACKEND_DIR="$(dirname "$DIR")"`.
4. `CONF="$HOME/.config/citri-control/install.conf"`; if not readable →
   `echo "missing $CONF - run: sudo citri-control install --allowed-host <hosts>" >&2; exit 1`.
5. `source "$CONF"`; if `"${CITRI_DIR:-}" != "$DIR"` → `echo "install.conf CITRI_DIR=$CITRI_DIR but this checkout is $DIR - re-run citri-control install" >&2; exit 1`.
6. Existing gem-missing branch (`ENGINE_GEM` case, `MODE` production/development,
   `REPO_DIR="$BACKEND_DIR/$ENGINE_GEM"`).
7. `export LLM_LAB=1` (marker for the engine gem, not configuration).
8. `CONFIG="$DIR/examples/config_${ENGINE}.ru"`; `cd "$DIR"`;
   `exec rackup -o 0.0.0.0 -p 8080 "$CONFIG"`.

Deleted: `DASHBOARD_DIR`, `BACKEND_DIR`/`HOST`/`PORT`/`ENGINE`/`MODE` env
defaults, all `CITRI_*` exports, the local model/draft `-f` checks (they move
into the `.ru` files where the paths now live).

### 4.5 `examples/run_dashboard.sh` (R-12, R-14)

`DIR` from `BASH_SOURCE`; same conf preflight + `CITRI_DIR` equality check;
`exec rackup -s webrick -o 0.0.0.0 -p 8082 "$DIR/examples/config_dashboard.ru"`.
Deleted: `HOST`, `PORT`, `CITRI_DASHBOARD_PORT`, the publisher echo (it would
need the conf; the `.ru` prints nothing and the journal already carries the
rackup line).

### 4.6 `.ru` files (R-13, R-14)

`examples/config_qwen4.ru`:

```ruby
require 'citri'
require 'citri/launcher'
require 'citri/server'
require 'citri/dashboard'
home    = Dir.home
MODEL   = File.join(home, 'llm-lab/Strata-data/models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf')
DRAFT   = File.join(home, 'draft/Qwen4-35B-A3B-DFlash2-BF16.gguf')
MMPROJ  = File.join(File.dirname(MODEL), 'mmproj-BF16.gguf')
abort "model not found: #{MODEL} (edit #{__FILE__})" unless File.file?(MODEL)
abort "draft not found: #{DRAFT} (edit #{__FILE__})" unless File.file?(DRAFT)
engine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(
  model: MODEL, mmproj: MMPROJ, draft: DRAFT,
  context_size: 262_144, reasoning: 'high', cache_size: 6144
)
warn "REAL_ENGINE_READY model=#{engine.model_id} ctx=#{engine.context_size}"
use Citri::Dashboard::Publisher, engine,
    allowed_host: Citri::Dashboard::Config.load['CITRI_ALLOWED_HOST'], mode: 'production'
run Citri::Server.app(engine, host: nil)
```

`examples/config_muse.ru`: same shape; `model: 'meta:int4'`, **no** `draft:`
keyword (the preset's DFlash drafter stays ON, as today when `CITRI_DRAFT` is
unset), no mmproj, `262_144` / `'high'` / `6144`. Comment records the
`false/off/0` semantics that used to be env-driven.

`examples/config_dashboard.ru`:

```ruby
require 'citri/dashboard'
conf = Citri::Dashboard::Config.load
run Citri::Dashboard::Proxy.new(
  publisher_url: conf['CITRI_PUBLISHER_URL'],
  build_root: File.expand_path('../lib/citri/dashboard/build', __dir__),
  control_socket: conf['CITRI_CONTROL_SOCKET'],
  token_file: conf['CITRI_CONTROL_TOKEN_FILE'],
  allowed_host: conf['CITRI_ALLOWED_HOST']
)
```

### 4.7 README (documentation of the new contract)

- §"Control daemon": `sudo citri-control install --allowed-host …` stays; add
  that it now also writes `~/.config/citri-control/install.conf`.
- §"Full production example": drop `ENGINE=`/`MODE=`/`CITRI_*` prose; document
  `examples/run_citri.sh qwen4 production`.
- Replace §"Environment variables (production config.ru)" with
  **"Install configuration (`~/.config/citri-control/install.conf`)"**: the
  seven-key block, who writes it, that it is not secrets, and that editing an
  engine parameter means editing the `.ru`.

---

## 5. Public API and data-flow changes

| Surface | Before | After |
|---------|--------|-------|
| `Citri::Dashboard::Config` | — | `.default_path`, `.load(path=nil) -> Hash`, `::KEYS`, `::Error` |
| `Control.serve` | `(stdout:, stderr:)`, paths from ENV | `(argv, stdout:, stderr:)`, paths from conf |
| `Control.serve_paths` | — | `(conf_path=nil) -> {socket_path:, token_path:, audit_path:}` |
| `Control.install` | kwargs incl. `token_file:` | adds `conf_path:` (default derived) |
| `run_citri.sh` | `ENGINE`/`MODE`/… env | positional `<engine> <mode>`, both required |
| `run_dashboard.sh` | `PORT`/`CITRI_DASHBOARD_PORT`/`CITRI_PUBLISHER_URL` env | none |
| `install.conf` | — | seven shell assignments, bash- and Ruby-readable |
| Daemon protocol / sudoers / metrics schema / frontend | — | unchanged |

Data flow after the phase:

```
citri-control install --allowed-host H --dir D --user U
  ├─ writes ~U/.config/citri-control/install.conf   (7 keys, 0644)
  ├─ creates ~U/.config/citri-control/token          (0600, unchanged)
  └─ renders 4 units (no Environment=) + sudoers

systemd → run_citri.sh qwen4 production
  ├─ DIR from BASH_SOURCE, BACKEND_DIR = dirname DIR
  ├─ source install.conf → check CITRI_DIR == DIR
  ├─ ensure engine gem (MODE)
  └─ rackup config_qwen4.ru → Config.load['CITRI_ALLOWED_HOST'] → Publisher

systemd → run_control.sh → citri-control serve
  └─ Config.load → socket / token path / audit path → Daemon (unchanged)
```

---

## 6. Edge cases and failure modes

| # | Case | Required behaviour |
|---|------|--------------------|
| E-1 | conf absent | launchers exit 1 naming the file + the install command; `serve` exits 1, same remedy |
| E-2 | conf present, `CITRI_DIR` ≠ script root (repo moved or wrong host) | exit 1: `install.conf CITRI_DIR=… but this checkout is … - re-run citri-control install` |
| E-3 | `run_citri.sh` with 0/1 args or a bad engine/mode | usage on stderr, exit 2, nothing else executed |
| E-4 | conf value contains `'` or a newline | `install` raises `Control::Error` before writing anything |
| E-5 | conf has an unknown key (typo) | `Config::Error` with line number, before any daemon/engine work |
| E-6 | conf missing one of the seven keys | one error listing every missing key |
| E-7 | install run as root, `--user` target unknown to the system | chown warns and continues; install still succeeds (containers, prefixes) |
| E-8 | token file pre-exists | never overwritten (existing test); conf is regenerated |
| E-9 | model/draft file missing at engine start | `.ru` aborts with `model not found: <path> (edit <file>)` — loud, before the engine loads |
| E-10 | `allowed_host` malformed | unchanged: `init_allowed_hosts` raises `ArgumentError` at startup (validation not duplicated in the conf reader) |
| E-11 | `CITRI_PUBLISHER_URL` malformed | unchanged `ArgumentError`, message keeps the `CITRI_PUBLISHER_URL` token so `test/proxy_test.rb:482` stays valid |
| E-12 | `install --root <prefix>` (tests) | conf goes to `--conf` or the derived home under the prefix; never to the real `/home` |
| E-13 | `remove` then `install` | conf is kept by `remove`, rewritten by `install`; no leftover `Environment=` anywhere |
| E-14 | dashboard started with no control daemon | unchanged: `/control/*` degrades to 503 |

---

## 7. Tests (TDD: RED commit, then GREEN commit, per behaviour task)

New `test/config_test.rb`:

1. `load` parses a generated conf → exactly the seven keys and values.
2. unknown key → `Config::Error` whose message carries the line number.
3. missing keys → one error listing all of them.
4. missing file → error names the path and the `citri-control install` remedy.
5. **bash/Ruby parity** — write a conf through `Control.install`, then for each
   key compare `Open3.capture3('bash','-c','source "$1"; printf %s "${%s}"' …)`
   with `Config.load(...)`; this is the PO-mandated same-file contract.
6. no secret: the token's contents (read from the token file) never appear in
   the conf; the conf holds `CITRI_CONTROL_TOKEN_FILE` as a path.
7. not executed: a hand-written conf line `X=$(touch <marker>)` raises
   `Config::Error` and the marker file is absent (no `eval`).
8. writer rejects `'` and newline in a value.

New `test/launchers_test.rb` (guard paths only — never reaches `gem install`):

9. `bash -n` on `run_citri.sh`, `run_dashboard.sh`, `run_control.sh`.
10. `run_citri.sh` no args → exit 2, usage on stderr.
11. `run_citri.sh qwen4 bogus` → exit 2, usage.
12. `run_citri.sh qwen4 production` with `HOME=<empty tmp>` → exit 1, stderr
    matches `/install\.conf/`.
13. `run_citri.sh qwen4 production` with a conf whose `CITRI_DIR` is another
    path → exit 1, stderr matches `/re-run citri-control install/`.
14. `run_dashboard.sh` with `HOME=<empty tmp>` → exit 1, stderr
    `/install\.conf/`.

New `test/no_env_test.rb` (the phase's regression gate):

15. no `ENV[` / `ENV.fetch` in `examples/*.ru` or `examples/*.sh`.
16. in `lib/**/*.rb` the only `ENV[` / `ENV.fetch` occurrences are
    `SUDO_USER` and `USER` in `control.rb` (explicit allowlist; any new read
    fails the test).
17. no `Environment=` in any of the four templates.

Updates to `test/control_test.rb` (legitimate consequences of the ENV removal):

- `test_control_service_template_matches_research_43`: drop the three
  `Environment=` assertions; add `refute_match(/^Environment=/m, text)`.
- `test_units_contain_substituted_values_and_no_placeholders`: assert
  `WorkingDirectory=/home/kirosbr/citri-dashboard-live` and
  `ExecStart=…/run_citri.sh qwen4 production`; the allowed-host assertion moves
  to the conf-file test.
- `install()` helper gains `conf_path: File.join(@dir, 'install.conf')`.
- new: install writes the conf, 0644, seven keys, values match the kwargs.
- new: install chowns to `user: 'root'` (exists in the image) → owner `root`;
  with an unknown user it still returns true.
- new: `serve_paths(conf)` returns the conf values while
  `ENV['CITRI_CONTROL_SOCKET']` is set to a bogus path (ENV ignored).
- new: `cli(['serve','--conf','/nonexistent'])` → 1, stderr matches
  `/citri-control install/`.
- `test_missing_allowed_host_exits_2_with_usage`: drop the ENV save/restore;
  assert stderr matches `/--allowed-host/` and does **not** match
  `/CITRI_ALLOWED_HOST/`.
- new: `remove` keeps the conf.

Untouched: `test/middleware_test.rb`, `test/proxy_test.rb`,
`test/publisher_test.rb`, `test/sse_test.rb`, `test/recorder_test.rb`,
`test/shutdown_test.rb`, `test/dashboard_build_test.rb`, `test/info_test.rb`,
and every frontend test.

Docker command (all tasks, verbatim):

```bash
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

---

## 8. Threat model

Trust boundaries in scope:

| Boundary | Description |
|----------|-------------|
| root install → user-owned conf | `install` runs as root and writes a file the unprivileged unit user later `source`s |
| conf file → bash `source` | file content becomes shell code in the launcher's process |
| conf file → Ruby parser | file content becomes engine/dashboard configuration |
| repo checkout → systemd unit | the unit's `ExecStart` argv and `WorkingDirectory` name paths on disk |
| `~/.config/citri-control/` → token | directory holds both the public conf and the 0600 secret |

| Threat ID | Category | Component | Severity | Disposition | Mitigation Plan |
|-----------|----------|-----------|----------|-------------|-----------------|
| T-04-01 | Tampering | `install.conf` → `source` in `examples/*.sh` | high | mitigate | The launchers source exactly one fixed path (`$HOME/.config/citri-control/install.conf`), never a path from ENV/argv; `install` writes it as root with 0644 in a root-created directory, so an unprivileged third party cannot inject content. A user editing their own conf only executes code as themselves — no privilege boundary crossed. |
| T-04-02 | Elevation of privilege | `Citri::Dashboard::Config.load` | high | mitigate | Hand-written `KEY='value'` parser: no `eval`, no `YAML.load`, no `Shellwords.split`, no backticks. Unknown keys and malformed lines raise instead of being interpreted. `test/config_test.rb` case 7 proves a `$(…)` line stays inert. |
| T-04-03 | Information disclosure | conf file contents | high | mitigate | Schema is paths and hostnames only; the token is referenced by path. `test/config_test.rb` case 6 asserts the token value never appears in the conf. Token stays 0600 (`install` unchanged) and is now chowned to the unit user (D-10). |
| T-04-04 | Denial of service | units + launchers (the Phase 2 incident) | critical | mitigate | Zero `Environment=` in templates removes the stale-injection channel; launchers fail fast with the remedy when the conf is missing or `CITRI_DIR` disagrees with the derived root; `test/launchers_test.rb` covers both guards; `test/no_env_test.rb` prevents reintroduction. |
| T-04-05 | Tampering | `CITRI_DIR` vs `BASH_SOURCE` root | high | mitigate | Two independent derivations compared with a hard equality check before any engine work; mismatch exits 1 naming both paths. |
| T-04-06 | Repudiation | audit log path relocation | medium | mitigate | `CITRI_CONTROL_AUDIT_LOG` comes only from the root-written conf; `serve` has no ENV/CLI override for it, so the log cannot be silently redirected by an unprivileged caller. `remove` keeps the conf, so the path survives uninstall/reinstall. |
| T-04-07 | Elevation of privilege | `install --user` / chown target | low | accept | `install` requires root (or `--root` for a prefix); anyone able to pass `--user` already holds root, so the parameter adds no capability. Chown is best effort and never aborts. |
| T-04-08 | Information disclosure | conf reveals `allowed_host` list and layout | low | accept | Readable by local users of the host only; the same values already appear in `systemctl cat` output and the README. Not a secret by design. |
| T-04-SC | Tampering | gem/toolchain installs | high | mitigate | No new dependency is introduced: `config.rb` is stdlib only (`File`, `Dir`), tests use the existing minitest/rake/rack/rackup/webrick set, Docker image `ruby:3.3` is unchanged. Any proposed new gem is a blocking human checkpoint. |

---

## 9. Waves and tasks

Single-slot execution model: waves run in order, one task at a time, each task
in its own worktree branched from the previous wave's merge.

| Wave | Worktree | Starts after | Est. | Contents |
|------|----------|--------------|------|----------|
| W1 | `phase4-w1-conf-core` | `dev` @ `a444e29` | 30k | conf reader + install writer + serve reader |
| W2 | `phase4-w2-consumers` | W1 merged | 45k | templates, launchers, `.ru`, README |
| W3 | `phase4-w3-verify` | W2 merged | 20k | full suite + gates, then the PO checkpoint |

**Serialization constraints.** W1 → W2 (every consumer imports
`Config.load`; the conf writer defines the file they read). Inside W2:
W2-T1 (templates) and W2-T2 (launchers) are independent but share
`test/control_test.rb` ownership with W1-T2 — merge W1 before touching it.
W2-T3 (`.ru`) depends on W2-T2 only for the `run_citri.sh <engine> <mode>`
contract, so run it after. W2-T4 (README) documents the final argv, so it runs
last in W2. W2 → W3 (verification measures the merged tree).

---

<wave number="1" name="Conf core: reader, writer, daemon reader (R-12, R-15)">

<task id="W1-T1" name="Add Citri::Dashboard::Config reader with strict parsing" tdd="true">
<files>lib/citri/dashboard/config.rb (new), lib/citri/dashboard.rb, test/config_test.rb (new)</files>
<action>
RED first: create `test/config_test.rb` with cases 1-4 and 7 of §7 (parse,
unknown key, missing keys, missing file, no-eval) using a tmpdir fixture and
`assert_raises(Citri::Dashboard::Config::Error)`. Run the Docker suite and
confirm the new tests fail with `NameError` for the missing constant. Then
implement `lib/citri/dashboard/config.rb` per §3 exactly: `KEYS` (the seven
names in file order), `Error < StandardError`, `default_path`,
`load(path = nil)` returning a `Hash` of `String => String`. Parsing rules:
skip blank/`#` lines, match `\A([A-Z][A-Z0-9_]*)=(.*)\z`, strip one wrapping
pair of single quotes, keep anything else verbatim, raise on unknown key
(with line number and the allowed list) and on any other non-blank line, then
raise once listing every missing key. No `eval`, no `YAML`, no `Shellwords`.
Add `require_relative 'dashboard/config'` to `lib/citri/dashboard.rb` before
`dashboard/control`. Document at the top of the file that the conf is
root-written, non-secret, and parsed without evaluation.
</action>
<verify>
Docker suite: the five new tests pass and the pre-existing 165 runs stay green.
`ruby -Ilib -e "require 'citri/dashboard'; p Citri::Dashboard::Config::KEYS"` prints the seven names.
</verify>
<done>`Config.load` reads a generated conf, rejects unknown/malformed/incomplete files loudly, never executes content, and is required from `citri/dashboard`.</done>
</task>

<task id="W1-T2" name="install writes the conf, chowns it, drops the allowed-host ENV fallback" tdd="true">
<files>lib/citri/dashboard/control.rb, test/control_test.rb, test/config_test.rb</files>
<action>
RED: extend `test/control_test.rb` first — `install()` helper gains
`conf_path: File.join(@dir, 'install.conf')`; new tests for the conf (0644,
seven keys, values match kwargs), for chown (`user: 'root'` → owner root;
unknown user → still returns true), for `test_missing_allowed_host_exits_2_with_usage`
without any ENV manipulation (stderr matches `--allowed-host`, does not match
`CITRI_ALLOWED_HOST`), and `remove` keeping the conf. Add §7 case 5 (bash/Ruby
parity over all seven keys via `Open3.capture3`) and case 6 (token value absent
from the conf) to `test/config_test.rb`. Confirm RED.
Then implement: `install(...)` gains `conf_path: nil` with the same
`Dir.home(user)` + `rescue ArgumentError` derivation as `token_file`;
render the seven `KEY='value'` lines per §3, `mkdir_p`, write, `chmod 0644`,
best-effort `chown(user, nil, …)` on the conf **and** the token (rescue
`ArgumentError, Errno::EPERM, Errno::ENOENT` → warn, continue); raise
`Error` if any value contains `'` or a newline (D-05); write the conf after the
sudoers validation and the token step, before `reload_units`. In `install_cmd`,
delete the `ENV['CITRI_ALLOWED_HOST']` fallback and the "or set …" message, and
accept `--conf PATH`. Update `USAGE` for `install … [--conf P]`.
</action>
<verify>
Docker suite green including the parity test (bash `source` of the generated
conf yields byte-identical values to `Config.load`). No test in the file
touches `ENV` anymore: `grep -n "ENV" test/control_test.rb` returns nothing.
</verify>
<done>`citri-control install` writes one non-secret, user-owned conf that bash and Ruby read identically, and `allowed_host` no longer comes from the environment.</done>
</task>

<task id="W1-T3" name="serve reads socket/token/audit from the conf" tdd="true">
<files>lib/citri/dashboard/control.rb, test/control_test.rb</files>
<action>
RED: in `test/control_test.rb` add — `serve_paths(conf)` returns the conf's
socket/token/audit while `ENV['CITRI_CONTROL_SOCKET']` points at a bogus path
(assert the bogus path is absent from the result), and
`cli(['serve','--conf','/nonexistent'])` returns 1 with stderr matching
`/citri-control install/`. Confirm RED (no `serve_paths`).
Then implement `Control.serve_paths(conf_path = nil)` per §5, change
`serve(argv, stdout:, stderr:)` to parse `--conf` with the existing
`parse_options`, build the `Daemon` from `serve_paths`, and rescue
`Config::Error` → `stderr.puts("citri-control serve failed: #{e.message}")`,
return 1. Update `cli` to pass argv to `serve`. Remove the three `ENV[...]`
reads at lines 580-582. Leave the `Daemon` class untouched — no protocol, token
validation, audit or sudoers change.
</action>
<verify>
Docker suite green. `grep -n "CITRI_CONTROL_SOCKET\|CITRI_CONTROL_TOKEN_FILE\|CITRI_CONTROL_AUDIT_LOG" lib/citri/dashboard/control.rb` returns only USAGE/doc text, no `ENV` read.
</verify>
<done>The control daemon's three paths come from the conf file, a missing conf exits 1 with the install remedy, and the daemon itself is unchanged.</done>
</task>

</wave>

---

<wave number="2" name="Consumers: templates, launchers, .ru files, docs (R-12, R-13, R-14)">

<task id="W2-T1" name="Strip every Environment= line from the four unit templates" tdd="true">
<files>lib/citri/dashboard/templates/citri-qwen4.service, lib/citri/dashboard/templates/citri-muse.service, lib/citri/dashboard/templates/citri-dashboard.service, lib/citri/dashboard/templates/citri-control.service, test/control_test.rb</files>
<action>
RED: in `test/control_test.rb`, replace the three `Environment=` assertions in
`test_control_service_template_matches_research_43` with
`refute_match(/^Environment=/m, text)`, and change
`test_units_contain_substituted_values_and_no_placeholders` to assert
`WorkingDirectory=/home/kirosbr/citri-dashboard-live` and
`ExecStart=/usr/bin/bash /home/kirosbr/citri-dashboard-live/examples/run_citri.sh qwen4 production`
(drop the `CITRI_ALLOWED_HOST` assertion — it moves to the conf tests). Confirm
RED against the current templates.
Then edit the four templates per §4.3: delete every `Environment=` line; engine
`ExecStart` gains the literal ` qwen4 production` / ` muse production` argv;
keep `User=`, `Group=`, `WorkingDirectory=`, `ExecStart=`, and the existing
lifecycle directives (`Restart*`, `StartLimit*`, `TimeoutStopSec`, `Wants=`,
`Conflicts=`, `RuntimeDirectory*`, `StateDirectory*`, the
"NoNewPrivileges" comment on the control unit). Do not touch
`Control.render_template` or the values hash.
</action>
<verify>
Docker suite green. `grep -rn "Environment=" lib/citri/dashboard/templates/` returns nothing. Rendering all four templates still raises on a leftover `%{` (covered by the existing install tests).
</verify>
<done>Generated units carry zero environment configuration; the engine unit's argv names its engine and mode explicitly.</done>
</task>

<task id="W2-T2" name="Launchers derive their root, source the conf, take positional args" tdd="true">
<files>examples/run_citri.sh, examples/run_dashboard.sh, test/launchers_test.rb (new)</files>
<action>
RED: create `test/launchers_test.rb` with §7 cases 9-14, driving the scripts
through `Open3.capture3({'HOME' => tmpdir}, 'bash', script, *args)` and
asserting exit status plus stderr patterns. Cases 12-14 use an empty `HOME`
(no conf) or a conf with a foreign `CITRI_DIR`. Confirm RED.
Then rewrite `examples/run_citri.sh` in the exact order of §4.4 (argv
validation → `DIR`/`BACKEND_DIR` derivation → conf preflight → `CITRI_DIR`
equality → gem handling → `export LLM_LAB=1` → `exec rackup -o 0.0.0.0 -p 8080 "$DIR/examples/config_${ENGINE}.ru"`),
deleting `DASHBOARD_DIR`, `HOST`, `PORT`, `ENGINE`/`MODE` env defaults, every
`CITRI_*` export, and the model/draft `-f` checks. Rewrite
`examples/run_dashboard.sh` per §4.5. Keep `run_control.sh` unchanged (the
daemon reads the conf itself) but keep it in the `bash -n` test. Update the
header comments: what the script derives, what it sources, and that engine
parameters live in the `.ru`.
</action>
<verify>
Docker suite green with the six launcher tests. Manual in-container:
`HOME=$(mktemp -d) bash examples/run_citri.sh` exits 2 with the usage line;
`bash examples/run_citri.sh qwen4 production` with a valid conf exits only when
`gem`/`rackup` are missing, never with a conf or path error.
</verify>
<done>Both launchers locate their own checkout, refuse to run without a matching conf, take engine/mode as arguments, and forward no configuration variables.</done>
</task>

<task id="W2-T3" name="Hardcode engine params in the .ru files and read the conf" tdd="true">
<files>examples/config_qwen4.ru, examples/config_muse.ru, examples/config_dashboard.ru, test/no_env_test.rb (new)</files>
<action>
RED: create `test/no_env_test.rb` with §7 cases 15-17 (no `ENV[`/`ENV.fetch`
in `examples/*.ru` and `examples/*.sh`; `lib/**/*.rb` allowlist = `SUDO_USER`
and `USER` in `control.rb` only; no `Environment=` in templates). Confirm RED
(the `.ru` files and templates still violate it).
Then rewrite the three `.ru` files per §4.6: literal engine constants with
`Dir.home` used only to locate model files, `abort` when a model/draft path
does not exist, `allowed_host`/`publisher_url`/control paths from
`Citri::Dashboard::Config.load`, `mode: 'production'` literal. Muse keeps no
`draft:` keyword. Keep the `REAL_ENGINE_READY` warn line and the final
`run Citri::Server.app(engine, host: nil)`.
</action>
<verify>
Docker suite green, including the no-env gate. `ruby -c` on each `.ru` file
succeeds (`ruby -c examples/config_qwen4.ru`). `grep -rn "ENV" examples/` returns only comment text, if any.
</verify>
<done>Engine configuration is visible and editable in the `.ru` files, `allowed_host` comes from the conf, and a test prevents environment configuration from creeping back.</done>
</task>

<task id="W2-T4" name="Document the install conf and the new launcher contract" tdd="false">
<files>README.md</files>
<action>
Per §4.7: in "Control daemon", state that `install` also writes
`~/.config/citri-control/install.conf`; in "Full production example", replace
the `ENGINE=`/`MODE=`/`CITRI_*` prose with `examples/run_citri.sh qwen4 production`
and a sentence that engine parameters are literals in the `.ru`; replace
"Environment variables (production config.ru)" with "Install configuration
(`~/.config/citri-control/install.conf`)" showing the seven-key block, who
writes it, that it holds no secrets, and that changing an installation value
means re-running `install`. Remove every remaining claim that a `CITRI_*`
variable configures the deployment (the metrics query-parameter and route
tables stay untouched).
</action>
<verify>
`grep -n "CITRI_MODEL\|CITRI_CTX\|CITRI_DASHBOARD_PORT\|CITRI_PUBLISHER_URL" README.md` returns only the conf-file block and the proxy error-message context — no "set this variable" instruction remains.
</verify>
<done>The README describes one conf file plus literals in `.ru`, with no instruction to export anything.</done>
</task>

</wave>

---

<wave number="3" name="Verification and PO gate (R-16)">

<task id="W3-T1" name="Full-suite verification and static gates" tdd="false">
<files>(no source changes expected)</files>
<action>
Run the Docker suite command from §7 and record run/assertion counts. Then run
each gate and paste the output into the SUMMARY:
1. `grep -rn "Environment=" lib/citri/dashboard/templates/` → empty.
2. `grep -rn "ENV\[" lib examples` → only `SUDO_USER`/`USER` in `control.rb`.
3. `grep -rn "DASHBOARD_DIR" lib examples README.md` → empty.
4. `bash -n` on the three launchers.
5. `ruby -c` on the three `.ru` files.
6. `gem build citri-dashboard.gemspec` succeeds and the built gem's file list
   includes `lib/citri/dashboard/config.rb` (the gemspec globs `lib/**/*`, so
   this is a check, not a change).
If any gate fails, fix forward in this task only for typos/wording; anything
structural returns to the owning task's wave.
</action>
<verify>
Docker suite green with 165 + ~15 runs; all six gates produce the expected
output. Record exact numbers in `04-01-SUMMARY.md`.
</verify>
<done>Every static and dynamic gate passes on the merged tree, with the evidence recorded.</done>
</task>

<task id="W3-T2" name="PO gate: redeploy cachyos-ia and verify live" type="checkpoint:human-verify">
<files>(host-side only; no repo changes)</files>
<action>
Executor prepares the checklist and STOPS. PO performs, on cachyos-ia, in
order:
1. `cd /home/kirosbr/citri-project/citri-dashboard && git checkout dev && git pull`.
2. Reinstall the gem from the checkout (`gem build` + `gem install --local`,
   the Phase 3 flow) so `exe/citri-control` is the new build.
3. `sudo citri-control install --allowed-host 100.144.33.185,cachyos-ia.netbird.grevire --dir /home/kirosbr/citri-project/citri-dashboard`.
4. `cat ~/.config/citri-control/install.conf` → seven keys, `0644`,
   owner `kirosbr`; `ls -l ~/.config/citri-control/token` → `0600`.
5. `systemctl cat citri-qwen4.service citri-muse.service citri-dashboard.service citri-control.service | grep -c Environment=` → `0`.
6. `sudo systemctl restart citri-control citri-dashboard && sudo systemctl restart citri-qwen4`,
   then `systemctl is-active` on all four → `active`.
7. `journalctl -u citri-qwen4 -n 20` shows `REAL_ENGINE_READY`; no
   `model not found`, no `install.conf` error.
8. `curl -fsS -o /dev/null -w '%{http_code}\n' -H 'Host: 100.144.33.185' http://127.0.0.1:8082/monitor` → `200`;
   `curl -fsS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/metrics` → `200`.
9. Browser: Controls tab starts/stops the engine; `/monitor` live data moves.
10. Negative check (proves the phase's point): `sudo mv ~/.config/citri-control/install.conf{,.bak}` then
    `sudo systemctl restart citri-qwen4` → unit fails with
    `missing …/install.conf - run: sudo citri-control install …` in the journal;
    restore the file and restart.
11. Rollback if needed: `git checkout a444e29 -- lib examples`,
    `gem build`+`gem install --local`, `sudo citri-control install …`, restart.
</action>
<verify>
All eleven steps recorded by the PO with their outputs; the journal excerpts
for steps 7 and 10 pasted into `04-VERIFICATION.md`.
</verify>
<done>PO confirms `/monitor` 200, engine `/metrics` 200, Controls tab functional, zero `Environment=` in units, and the missing-conf negative check failing loudly.</done>
</task>

</wave>

---

## 10. Verification loop

Per task: write the failing test, run the Docker suite, commit
`test(04-01): add failing test for <behaviour>`, implement, run the suite,
commit `feat(04-01): <behaviour>`. A task is done only when the whole suite is
green — never just the new test.

Per wave: merge the worktree into `dev`, re-run the Docker suite on `dev`, then
start the next wave from that merge. `dev` must never contain a red suite
between waves.

After Wave 3: `04-01-SUMMARY.md` (run/assertion counts, gate outputs, files
touched) and, after the PO gate, `04-VERIFICATION.md` (the eleven checklist
items with their evidence).

## 11. Acceptance criteria

1. `citri-control install` produces a seven-key conf; bash and Ruby read the
   same values (test-enforced).
2. Zero `Environment=` in the four templates; zero `CITRI_*` configuration
   reads anywhere except the conf reader.
3. Launchers: derived root, conf preflight, `CITRI_DIR` equality check,
   positional `<engine> <mode>`, no forwarded variables.
4. `.ru` files hold their engine values as literals; `Dir.home` only for model
   locations; missing model/draft aborts loudly.
5. `serve` reads socket/token/audit from the conf; missing conf → exit 1 with
   the remedy; daemon class untouched.
6. No secret in the conf; token 0600 and chowned to the unit user.
7. Docker suite green (165 baseline + ~15 new tests); the untouched test files
   listed in §7 stay untouched.
8. PO gate passed on cachyos-ia, including the missing-conf negative check.

## 12. Assumptions

- **A-1** `Dir.home` inside a `.ru` is acceptable: systemd sets `HOME` from
  `User=`, and the model files genuinely live in that user's home. It locates
  data; it is not a configuration knob. If the models ever move, the path is a
  literal in the file, one edit away.
- **A-2** `LLM_LAB=1` is consumed outside this repo (no consumer here); it is
  preserved as an `export` in `run_citri.sh`. If the PO gate shows the engine
  no longer needs it, delete that one line.
- **A-3** The control daemon runs as the same user as the dashboard and the
  engine units, so one conf in that user's `~/.config` serves all three.
- **A-4** `~/.config` is the conventional location and no host in scope sets
  `XDG_CONFIG_HOME`; the path is literal in both readers, never resolved from
  the environment.
- **A-5** Ports 8080/8082 are stable for this deployment (D-09).
- **A-6** The executor has no SSH to cachyos-ia: the redeploy is a PO
  checkpoint, and the plan never assumes host access.
- **A-7** `ruby:3.3` in Docker runs as root and has `bash`, `Open3` and
  `visudo`-less install paths already handled by the existing test suite; the
  launcher tests only exercise guard paths that exit before `gem install`.
