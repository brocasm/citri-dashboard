# ROADMAP — citri-dashboard

## Milestone v1.0 — Live dashboard

### Phase 1: Metrics & Dashboard (Completed ✅)

- [x] R-01: JSON `/metrics` + SSE `/metrics/stream`
- [x] R-02: Static `/monitor*` with Host authority guard

### Phase 2: Engine Controls & Process Split (Completed ✅ 2026-12-23)

- [x] R-03: Split engine/dashboard processes — Publisher (engine-side, loopback) + proxy dashboard process; dashboard survives engine restart
- [x] R-04: Control daemon — unix socket + token, sudoers-restricted systemctl; start/stop engine, hot-switch backend via per-backend systemd units (hardcoded .ru files in V1)
- [x] R-05: Controls UI — new "Controls" tab: backend selector, Start/Stop/Restart, engine state, confirmation + audit log
- [x] R-06: Deploy on gpu-box — second systemd service + control daemon, PO gate (deployed; UAT browser checks remain PO)

### Phase 3: CI Release Automation (Completed ✅ 2026-12-24)

PO-approved 2026-12-23: CI builds frontend + gem at release time so the
published artifact is ready for `gem install` with no local build step.

- [x] R-07: Build uncommitted — `lib/citri/dashboard/build/` gitignored +
  untracked (purges the 10 stale orphan assets); frontend tree rebuilt by CI
- [x] R-08: Gitea Actions — test gate on PRs to `dev` (Ruby Docker + frontend);
  release workflow on push to `main`: auto patch bump → commit → tag `vX.Y.Z`
  → sync mirror (main + tag) to GitHub
- [x] R-09: GitHub Actions release on tag `v*` — npm ci → tests → build →
  copy into build root → `gem build` → GitHub Release with `.gem` artifact
  (RubyGems.org optional later add-on, one-line publish step)
- [x] R-10: README restructure — Installation = one-liner release-URL install;
  build recipe moved to Development; new Release section
- [x] R-11: Verification — workflow dry-runs, clean-tree gem build, PO manual
  gate: first merge on main → bump → tag → mirror → Release artifact installs

### Phase 4: Configuration sans variables d'environnement (Completed ✅ 2026-12-24)

PO-approved 2026-12-23 after the Phase 2 production incident (DASHBOARD_DIR
passed via systemd Environment= and silently defaulted to a wrong path).
Direction: no environment variables for configuration. Three classes:
1. Engine params → hardcoded in each `.ru` (edit the file = edit the config).
2. Installation values → single shared conf file (source-able by bash,
   require-able by ruby), written by `citri-control install`.
3. Paths → auto-derived from script location (BASH_SOURCE / __dir__), zero config.

- [x] R-12: Shared install conf — `citri-control install` writes one conf file
   (user, dir, allowed_host, token path, socket, audit log); all scripts and
   control.rb read it instead of ENV; templates lose all `Environment=` lines.
- [x] R-13: Engine params hardcoded — `.ru` files carry engine values directly
   (model paths, ctx, reasoning, cache); run_citri.sh drops ENV forwarding.
- [x] R-14: Path auto-derivation — run_citri.sh computes DASHBOARD_DIR from its
   own location; config.ru uses `__dir__`; no DASHBOARD_DIR/HOME defaults.
- [x] R-15: control.rb — CLI reads conf file instead of ENV (socket, token,
   audit); daemon unchanged internally; ENV fallbacks removed or last-resort.
- [x] R-16: Redeploy cachyos — regenerate units via install, verify monitor/engine
   200; PO gate on live verification.

Plans:
- [ ] 04-PLAN.md — 3 waves / 9 tasks (W1 conf core, W2 consumers, W3 verify
+ PO redeploy gate). Research skipped (scope = Phase 2 incident + config audit).
Context: 04-CONTEXT.md

### Phase 5: Routeur unifié & management de modèles (Captured — explore 2026-12-23)

PO direction (explore 2026-12-23): reverse proxy type llama.cpp router devient
l'entrée unique sur 8080 ; moteurs sur 127.0.0.1 port aléatoire ; routage OpenAI par
champ `model` du body ; mapping modèle→backend lu dans les `.ru` et maintenu par le
routeur ; spawn enfants Ruby directs (pas de systemd, pas de sudo — portabilité
Alpine) ; fallback = backend monté ; auto-switch configurable (défaut false) ;
Bearer token partout (API + `/dashboard*`).

- [ ] R-17: Reverse proxy unifié 8080 — entrée unique API + dashboard ; `/dashboard*`
  vers le dashboard, reste routé vers le bon moteur (port aléatoire 127.0.0.1).
- [ ] R-18: Routage par `model` du body (contrat OpenAI) ; mapping modèle→backend→port
  lu dans les `.ru`, maintenu en mémoire par le routeur (démon monolithique).
- [ ] R-19: Spawn des engines en enfants Ruby directs (`Process.spawn`, ports
  aléatoires bind `:0`) — pas de systemd, pas de sudo ; aucun modèle démarré au boot.
- [ ] R-20: Fallback = backend monté (modèle inconnu) ; switch strict par défaut ;
  auto-switch configurable (défaut false) = unload/load automatique.
- [ ] R-21: Bearer token sur toutes les requêtes (API + dashboard), dans la conf
  d'install partagée (cohérent Phase 4 — pas de variable d'environnement).
- [ ] R-22: Un seul service monolithique (contrôleur + routeur + dashboard) sur
  socket/port unique 8080 ; auto-up configurable au lancement ; helper CLI
  optionnel systemd/openrc pour boot du contrôleur ; cascade kill des enfants
  si le contrôleur down (pas de doublons fantômes).

Details: `.planning/notes/router-phase5-architecture.md`, R-17..R-21 dans
`.planning/REQUIREMENTS.md`, questions ouvertes dans `.planning/research/questions.md`.
Ordre d'arrivée vs Phases 3/4 à trancher (PO).

Plans:
- [ ] TBD (run /gsd-plan-phase 5 to break down)

### Phase 6: Hotfix backlog — contrôles, UI polish, cookbook (Completed ✅ 2026-12-25)

Transcription du backlog 2026-12-24 (`.planning/BACKLOG-HOTFIXES.md`) en phase
GSD. Exécution **sérielle mono-slot** (`omniroute/combo-coding-local`), un
enfant à la fois, merge dev par le PM à chaque livraison. HF8 (timeout bridge)
est déjà en vol hors phase (hotfix direct) — la phase commence à HF11.

- [x] R-23: HF11 — rename `CITRI_BEARER_TOKEN`→`CITRI_API_KEY` + `install.conf`→`server.conf` (+ fix bug latent `--api-key` CLI ignoré).
- [x] R-24: HF12 — header badges: alignement droite + parité avec badge carte (source unique derive.js).
- [x] R-25: HF13 — page login SvelteKit au design system (remplace HTML brut session.rb).
- [x] R-26: HF14 — settings busy_strict + auto_switch: toggles Controls, changement à chaud + persistance conf.
- [x] R-27: HF15 — page controls: IP/port + requêtes totales + uptime par engine.
- [x] R-28: HF16 — refacto dashboard Live (impeccable + ui-ux-pro-max): cartes multi-valeurs, RAM dashboard.
- [x] R-29: HF18 — WIP panel: rename pieces→tokens + distinction couleur phase citron.
- [x] R-30: HF19 — stats: abréviations Mio/Kio/Bio/Tio partout.
- [x] R-31: HF17 — queue/pending requests: investigation routeur vs issue upstream, puis implémentation si validée.
- [x] R-32: HF21 — cookbook installation multi-distro (ruby:3.3/3.4, fedora, ubuntu, alpine) + mock engine.

Gate PO: validation visuelle light/dark + busy à chaque tâche UI ; déploiement
cachyos (avec migration conf HF11) = gate final.

Details: `.planning/phases/06-hotfix-backlog/06-PLAN.md`, backlog source
`.planning/BACKLOG-HOTFIXES.md`.
