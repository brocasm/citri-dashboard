# Plan 04-01 — Wave 3 verification summary

**Date:** 2026-12-23
**Branch:** `phase4-w3-verify` (based on `dev` @ `ca629cc`, Waves 1+2 merged)
**Task:** W3-T1 (full-suite verification and static gates). W3-T2 is a PO
checkpoint (`checkpoint:human-verify`) — executor did NOT execute it; the
checklist below is prepared for the PO on cachyos-ia.

## 1. Docker suite (W3-T1 step 1)

Command:

```
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

Result: **exit 0 — 193 runs, 1515 assertions, 0 failures, 0 errors, 0 skips**

(Plan expected "165 baseline + ~15 new" per wave; the merged Waves 1+2+… tree
reports 193 runs total after the review-fix additions. Suite is fully green —
verified twice in a row on `phase4-review-fixes` for determinism.)

## 1a. Review fixes (04-REVIEW.md: APPROVE, 3 MINOR) applied on `phase4-review-fixes`

- **InfoTest environmental failure (MINOR, confirmed reproducible)**: on a
  directory checkout whose root has `.git`, `Recorder#local_head(:dashboard)`
  resolved the real checkout and compared its HEAD to the fake remote sha →
  `available: true`, failing `assert_nil entry[:available]`. Fixed
  test-side only: one `define_singleton_method(:local_head) { nil }` stub on
  the recorder instance (same injection style as `http_get`/`wall_clock` in
  the file). `recorder.rb` production behavior unchanged.
- **MINOR-2** (`test/no_env_test.rb`): allowlist tightened from substring
  match to exact-line regex `ENV\[['"](?:SUDO_USER|USER)['"]\]` in
  `control.rb`; template gate now anchored `line.match?(/^Environment=/)`.
- **MINOR-3** (`lib/citri/dashboard/control.rb`): conf value rejection regex
  widened from `/['\n]/` to `/['\r\n]/` (bash and Ruby disagree on a lone
  `\r`); new test `test_install_rejects_values_with_carriage_return` (written
  red-first, then green).
- Suite re-run: 192→193 runs, 1511→1515 assertions, 0 failures (twice).

## 2. Static gates (W3-T1 step 2)

### Gate A — no `Environment=` in systemd templates

```
grep -rn "Environment=" lib/citri/dashboard/templates/
```

Output: **(empty, exit 1)** — PASS.

### Gate B — `ENV[` only in control.rb (SUDO_USER/USER allowlist)

```
grep -rn "ENV\[" lib examples
```

Output:

```
lib/citri/dashboard/control.rb:637:        user = opts['user'] || ENV['SUDO_USER'] || ENV['USER'] || login_name
lib/citri/dashboard/control.rb:652:        ENV['USER'] || 'root'
```

Only `SUDO_USER`/`USER` in `control.rb` — PASS.

### Gate C — no `DASHBOARD_DIR` anywhere

```
grep -rn "DASHBOARD_DIR" lib examples README.md
```

Output: **(empty, exit 1)** — PASS.

### Gate D — `bash -n` on the three launchers

```
bash -n examples/run_citri.sh && bash -n examples/run_dashboard.sh && bash -n examples/run_control.sh
```

Output: **(silent, exit 0)** — PASS.

### Gate E — `ruby -c` on the three `.ru` files (run in ruby:3.3 container; host has no ruby)

```
ruby -c examples/config_qwen4.ru      → Syntax OK
ruby -c examples/config_muse.ru       → Syntax OK
ruby -c examples/config_dashboard.ru  → Syntax OK
```

PASS.

### Gate F — `gem build citri-dashboard.gemspec` (run in ruby:3.3 container)

```
gem build citri-dashboard.gemspec
  Name: citri-dashboard
  Version: 0.1.0
  File: citri-dashboard-0.1.0.gem        (exit 0; warnings only: no homepage,
                                          open-ended dev dependencies — cosmetic)
```

Built gem file list check:

```
gem_files=33
["lib/citri/dashboard/config.rb"]
```

`lib/citri/dashboard/config.rb` is present in the built gem — PASS. (Built
`.gem` artifact deleted after the check; no repo files touched.)

## 3. Fixes applied

None. No source changes were needed; no typos found. All gates passed as-is.

## 4. W3-T2 — PO checklist (checkpoint:human-verify, cachyos-ia, host-side)

**Executor stopped here; the PO performs these steps on cachyos-ia, in order,
and records outputs (journal excerpts for steps 7 and 10 go into
`04-VERIFICATION.md`):**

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
    `gem build` + `gem install --local`, `sudo citri-control install …`, restart.

**Done condition:** PO confirms `/monitor` 200, engine `/metrics` 200, Controls
tab functional, zero `Environment=` in units, and the missing-conf negative
check failing loudly.

## 5. Files touched

None (no source changes). Only this SUMMARY file added. No git commit made —
PM commits on merge.