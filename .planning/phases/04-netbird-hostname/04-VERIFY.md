# 04 — Verification (FQDN `allowed_host`)

**Verdict: PASS** — 2026-12-23.

## Test suite (Docker ruby:3.3)
`gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test`
- RED (tests first): `64 runs, 832 assertions, 1 failure, 3 errors` (FQDN/comma list rejected; CIDR `/24` accepted)
- GREEN (after implementation): **`64 runs, 903 assertions, 0 failures, 0 errors, 0 skips`**
- Reproduced independently in `04-REVIEW.md`.

## Standalone gem
`gem build citri-dashboard.gemspec` → rebuilt `0.1.0`, uninstalled previous, `gem install --user-install --local` on CachyOS Ruby 3.4.13; `FQDN_RE` present at `lib/citri/dashboard/middleware.rb:23,49`.

## Live real-engine Qwen4 on Netbird DNS + IP
`/home/kirosbr/citri-dashboard-live/real/config.ru` sets
`allowed_host: ENV.fetch('CITRI_ALLOWED_HOST', '100.144.33.185,cachyos-ia.netbird.grevire')`.
Restarted `rackup -o 100.144.33.185 -p 8787 -s webrick config.ru` (pid 22015, Maya stopped, ~18.6 GB VRAM):
- `REAL_ENGINE_READY model=Qwen4 35B A3B GSQ-RCO ctx=8192`, WEBrick port 8787
- `Host: 100.144.33.185:8787` → `/monitor` 200, `/metrics` 200 (`max_context: 8192`, `images: false`)
- `Host: cachyos-ia.netbird.grevire:8787` → `/monitor` 200, `/metrics` 200, `/metrics/stream` SSE 771 B (`retry: 2000` + `event: snapshot`)
- `Host: cachyos-ia.netbird.grevire.evil.example` → 400; `Host: cachyos-ia.netbird.grevire:99999` → 400
- Netbird client `100.144.10.179` served `/monitor/_app/version.json` 200.

Standing operational note: `/v1` on `Citri::Server.app(engine, host: nil)` has no built-in auth on the Netbird interface (`04-SECURITY.md` I3 / `03-SECURITY.md` F1).
