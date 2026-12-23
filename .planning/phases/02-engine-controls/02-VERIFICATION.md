# 02-VERIFICATION.md — Phase 2 Engine Controls: deploy runbook & verification

**Target:** cachyos-ia (kirosbr@cachyos-ia.netbird.grevire, fish shell → wrap in `bash -lc`)
**Deploy dir:** `/home/kirosbr/citri-dashboard-live` (git checkout, remote GitHub `brocasm/citri-dashboard`)
**Branch:** `live` @ `1b70729` (Phase 2 Waves 1-4 merged)

> PO gate — no agent runs remote commands. Execute each step, record output below.

---

## Pre-flight

```bash
# 0. Confirm branch state
cd /home/kirosbr/citri-dashboard-live && git fetch origin && git log --oneline -1 origin/live
# expect: 1b70729 merge dev: Phase 2 Engine Controls (Waves 1-4)
git checkout -B live origin/live

# 1. systemctl path matches sudoers template
readlink -f $(command -v systemctl)
# expect: /usr/bin/systemctl
```

## Step 1 — Build & install gem

```bash
cd /home/kirosbr/citri-dashboard-live
gem build citri-dashboard.gemspec          # no --no-cache
gem install --local citri-dashboard-0.1.0.gem --no-document -q
citri-control --version                     # expect: 0.1.0
```

## Step 2 — Install units + sudoers (root)

```bash
sudo citri-control install \
  --user kirosbr \
  --dir /home/kirosbr/citri-dashboard-live \
  --allowed-host 100.144.33.185,cachyos-ia.netbird.grevire
```

Writes: `citri-qwen4.service`, `citri-muse.service`, `citri-dashboard.service`, `citri-control.service` (0644), `/etc/sudoers.d/citri-control` (0440), token (0600, 64 hex).

## Step 3 — Verify sudoers

```bash
sudo visudo -cf /etc/sudoers.d/citri-control        # expect: parsed successfully
sudo -l -U kirosbr                                  # expect: exactly 8 CITRI_SYSTEMCTL commands
sudo -n systemctl stop sshd                         # expect: denied (not in alias)
```

## Step 4 — Enable control + dashboard (keep llm-lab running)

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now citri-control.service citri-dashboard.service
systemctl is-active citri-control citri-dashboard   # expect: active active
```

Dashboard reachable at `http://100.144.33.185:8082/monitor` (NetBird). Verify `/metrics` proxies from engine 8080 and `/control/status` answers.

## Step 5 — Point engine units at the real launcher

```bash
systemctl cat citri-qwen4.service citri-muse.service
# Fix ExecStart to the real launcher (~/llm-lab/scripts/start_llm.sh or
# examples/run_citri.sh with MODE that does NOT gem install). Re-install if needed:
sudo citri-control install --user kirosbr --dir /home/kirosbr/citri-dashboard-live \
  --allowed-host 100.144.33.185,cachyos-ia.netbird.grevire
sudo systemctl daemon-reload
```

## Step 6 — Migrate from llm-lab (gate)

```bash
sudo systemctl disable --now llm-lab.service
sudo systemctl enable --now citri-qwen4.service
systemctl is-active citri-qwen4                      # expect: active
curl -s http://127.0.0.1:8080/metrics | head -c 80   # engine API alive on 8080
curl -s http://127.0.0.1:8082/metrics | head -c 80   # dashboard proxies it
```

## Step 7 — UAT (Controls tab)

Open `http://100.144.33.185:8082/monitor` → **Controls** tab. For each action, confirm the audit + journal:

| Action | Expected |
|---|---|
| Start (qwen4) | state → starting → running; `/metrics` live |
| Stop (confirm) | state → stopping → stopped; dashboard stays live; `/metrics` 503 |
| Restart (confirm) | state → running |
| Switch to muse (confirm) | qwen4 stops, muse starts; dashboard never drops |
| Engine stop w/ live browser | dashboard survives, badge → offline/stale, SSE reconnects on start |
| Dashboard SIGTERM w/ live SSE | exits ≤ 5 s, no trap-context error |

Audit equality:
```bash
tail -1 /var/lib/citri-control/audit.jsonl
journalctl -u citri-control -n 5 --no-pager
# content must match
```

## Rollback

```bash
sudo citri-control remove                 # removes 5 files, keeps token
sudo systemctl enable --now llm-lab.service
# Phase-1 shape: git checkout 94e296b -- examples/config_qwen4.ru examples/config_muse.ru
# (restores `use Citri::Dashboard::Middleware`)
```

---

## Evidence (fill during deploy)

- Step 0 output: _
- Step 1 output: _
- Step 2 output: _
- Step 3 output: _
- Step 4 output: _
- Step 5 output: _
- Step 6 output: _
- Step 7 UAT results: _
- Rollback reviewed: _

## Incident 2026-12-23 — post-install production (cachyos)
- Symptom: `citri-qwen4.service` crash-looping with `config not found`.
- Root cause (two repo-level defects):
  1. Engine units did not receive `Environment=DASHBOARD_DIR`, so `run_citri.sh`
     fell back to `~/citri-project/citri-dashboard` (does not exist on cachyos).
  2. `citri-control install` run via sudo created the token at
     `~/.config/citri-control/token` owned by root 0600; the dashboard runs as
     `%{user}` and got EACCES.
- Fix applied live: `Environment=DASHBOARD_DIR=/home/kirosbr/citri-dashboard-live`
  added to both engine units; token + its directory chowned to `kirosbr`, mode 0600.
- Repo follow-up (branch `phase2-dashboard-dir-fix`):
  - `Environment=DASHBOARD_DIR=%{dir}` in engine templates + test asserts (15e36ec).
  - `StartLimitIntervalSec`/`StartLimitBurst` moved from `[Service]` to `[Unit]`
    in both engine templates (systemd ignores them in `[Service]`).
  - `Control.ensure_token_owned`: when installer runs as root, chown token and its
    directory to the target user (skip if user unknown). Daemon owner-only check unchanged.
- Standing rule: NEVER include sshd stop/restart in remote verification commands.
  Verify via separate SSH sessions and `systemctl` states only.
