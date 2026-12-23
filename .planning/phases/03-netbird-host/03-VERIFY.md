# 03 — Verification (Netbird `allowed_host`)

**Verdict: PASS** — 2026-12-23.

## Test suite (Docker ruby:3.3)
`gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test`
- RED (tests first): 60 runs, 794 assertions, 0 failures, 3 errors (`unknown keyword: :allowed_host`)
- GREEN (after implementation): **60 runs, 827 assertions, 0 failures, 0 errors, 0 skips**
- Reproduced independently in `03-REVIEW.md`.

## Standalone gem validation
`gem build citri-dashboard.gemspec` → `citri-dashboard-0.1.0.gem`; installed `--user-install` on CachyOS Ruby 3.4.13 (replaces prior 0.1.0), `allowed_host` present at `lib/citri/dashboard/middleware.rb:35,37`.

## Live bind + Host guard (CachyOS, synthetic SmokeEngine, no VRAM)
`rackup -o 100.144.33.185 -p 8787 -s webrick smoke_netbird.ru` with `allowed_host: '100.144.33.185'`:
- `ss -ltnp`: LISTEN `100.144.33.185:8787` (Netbird `wt0`, not 0.0.0.0)
- `GET http://100.144.33.185:8787/monitor` → 200 `text/html; charset=utf-8` 13285 B
- `GET /metrics` → 200; `GET /metrics/stream` → 200 `retry: 2000` + `event: snapshot`
- `Host: evil.example` → 400; `Host: 100.144.33.185:99999` → 400
- `http://127.0.0.1:8787` → connection refused (bound strictly to Netbird IP)
- Smoke server stopped; port 8787 free; Maya untouched on :8080.

## Real-engine command (not executed here; Maya holds 24.6 GB VRAM)
`/home/kirosbr/citri-dashboard-live/real/start_netbird.sh` →
`/home/kirosbr/.local/share/gem/ruby/3.4.0/bin/rackup -o 100.144.33.185 -p 8787 -s webrick /home/kirosbr/citri-dashboard-live/real/config.ru`
with `config.ru` wiring `Qwen4/RX7900XTX` + `use Citri::Dashboard::Middleware, engine, allowed_host: '100.144.33.185'` + `run Citri::Server.app(engine, host: nil)`.
Operational note: stop Maya first to free VRAM; `/v1` on the Netbird interface has no built-in auth (see `03-SECURITY.md` F1).
