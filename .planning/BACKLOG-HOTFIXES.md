# Backlog hotfixes Phase 5 — exécution SÉRIELLE (mono-slot combo-coding-local)

Règle PO (2026-12-24) : **un seul enfant coding-local à la fois** ; toute demande = tâche dans ce backlog (ou micro-phase), jamais de dispatch parallèle. Ordre ci-dessous à suivre strictement, un enfant terminé → dispatch du suivant.

## File d'attente (ordre d'exécution)

### HF8 — DaemonBridge timeout 30s → 300s (PRIORITÉ)
- `action_timeout: 30` (control.rb ~809) < boot moteur 40-60s → start après stop répond `start_failed` à 30s alors que le daemon continue et réussit. Masque aussi `engine_exited` (gguf manquant).
- Fix: timeout 30→300s. Symptôme observé PO: page controls, backend `starting` + `start_failed` historique.

### HF10 — CITRI_PORT conf + `--set KEY=VALUE` CLI override
- **Worktree `.agents/worktrees/wt-p5-hotfix10` déjà en cours** (branche `feat/p5-hotfix10`, modifications `test/config_test.rb` en cours au moment du freeze). L'enfant p5-hotfix10-exec a été autorisé à terminer seul (il était seul sur le slot au lancement).
- `CITRI_PORT` clé OPTIONAL (précédence CLI `--port` > conf > défaut 8080) + `--set KEY=VALUE` répétable by-passant toute clé de conf + README.
- Attendu: commit `feat(conf): CITRI_PORT conf key + generic --set KEY=VALUE CLI override`.

### HF11 — Rename `CITRI_BEARER_TOKEN` → `CITRI_API_KEY` + `install.conf` → `server.conf`
- **TRUVE HF11 (abort propre)**: bug latent `parse_options` stocke les flags avec dash (`opts["api-key"]`) mais `install_cmd` lit `opts["api_key"]` → `--api-key TOK` CLI silencieusement ignoré (install générait toujours une clé fraîche). Corriger le lookup (ou normaliser les dashes) + test CLI niveau, sinon le rename embarque un flag mort. Worktree `wt-p5-hotfix11` propre réutilisable (baseline re-confirmée 278/1798).
- Terminologie IA standard. Header `Authorization: Bearer …` inchangé. `CITRI_CONTROL_TOKEN_FILE` reste « token » (socket interne).
- Migration prod au déploiement: `mv install.conf server.conf` + clé renommée dedans (valeur bonsai reportée).

### HF12 — Header badges: alignement droite + parité avec badge carte
- **TRUVE HF12 (abort propre)**: approche RED→GREEN fonctionnelle avant annulation: `phaseBadge()`/`phaseVariant()` ajoutés à derive.js comme source unique, header = copie du badge carte, CSS `.head > .ui-btn { margin-left: auto }`, 85/85 tests JS verts, build OK, Ruby 278/1798. Ne restait que la validation visuelle. Worktree supprimé, branche deleted — rejouer depuis zéro avec cette approche.
- Badge header (stateValue/STATE_VARIANT) ≠ badge carte (phaseBadge, `live.busy ? warning : success`). Doivent être copies (même variante + même texte).
- Badges header non poussés à droite: `.head` flex sans justify-content, Theme button sans `margin-left: auto`.

### HF13 — Page login SvelteKit au design system
- **TRUVE HF13 (abort propre)**: exploration faite avant annulation — cartographie session.rb login_form L126-138, tests router_session L144+, pattern tests node --test frontend, app.css palette Blueprint Signal. Rien appliqué. Worktree supprimé.
- Remplacer le HTML brut de `session.rb#login_form` par une page Svelte: `frontend/src/routes/login/+page.svelte`, form POST `/dashboard/login`, dark theme par défaut, layout minimal, accessible.
- DaisyUI 5 ou Tailwind natif cohérent (arbitrage enfant, documenter). POST backend inchangé (pas de breaking change).

### HF14 — Settings: busy_strict + auto_switch (mémoire + persistance)
- **TRUVE HF14 (abort propre)**: worktree vierge supprimé, rien appliqué.
- Page Controls: toggles `CITRI_BUSY_STRICT` + `CITRI_AUTO_SWITCH`. Changement à chaud (endpoint `/control/settings` GET/PUT, état mutable runtime) + sauvegarde dans le fichier conf.

### HF21 — Cookbook installation multi-distro (fedora/ubuntu/alpine) + mock engine
- **Demande PO**: cookbook testant le flux d'installation citri-server sur d'autres containers Linux (fedora, ubuntu, alpine) + adapter scripts selon distribution. Avec mock engine/serveur d'inférence pour simuler le passage.
- **Base**: cookbook actuel `.planning/phases/05-routeur-unifie/05-CONTAINER-COOKBOOK.md` (ruby:3.4 + archlinux:base, séquence prouvée).
- **Points à creuser**:
  - Fedora/Ubuntu: images avec ruby préinstallé (`ruby:3.3`/`ruby:3.4` sont debian-based = proche ubuntu; fedora = `fedora` + `dnf install ruby`). Différences gem native extensions (gcc/make presence).
  - Alpine: `apk add ruby` — musl vs glibc, extensions natives (nokogiri etc. si dépendances), user-local gem path.
  - Mock engine: faux backend OpenAI (rack simple ou script ruby) qui répond /v1/models + /v1/chat/completions + /metrics — pour valider le flux complet sans GPU ni vrai moteur.
  - systemd: pas de systemd dans containers — garder test render par grep + test serve manuel.
- **Attendu**: cookbook étendu avec matrice d'images (ruby:3.3, ruby:3.4, fedora, ubuntu, alpine), script mock engine, adaptation scripts selon distro, validation par run réel de chaque image.

### HF19 — Stats: abréviations Mio/Kio/Bio/Tio partout
- **Demande PO** (screenshot Cumulative Tokens): les chiffres des statistiques doivent être en Mio/Kio/Bio/Tio, pas en pleins chiffres.
- **État actuel**: `fmtCount` existe (M/K) mais `prefilled`/`cached`/`decoded` utilisent `fmtInt` (pleins chiffres). `total` utilise déjà `fmtCount`.
- **Fix**: utiliser `fmtCount` partout (ou nouveau formateur avec Mio/Kio/Bio/Tio) pour prefilled, cached, decoded, et autres stats.
- **Attendu**: commit atomique `fix(ui): stats abbreviations Mio/Kio/Bio/Tio`.

### HF18 — WIP panel: rename pieces→tokens + phase color citron
- **Demande PO** (screenshot): (1) label decode dit "pieces" au lieu de "tokens" (LiveView L160); (2) couleur citron n'a pas de différence visible entre thinking et writing.
- **Cause**:
  1. `suffix={` pieces / ${EM_DASH}`}` → devrait être "tokens".
  2. `phaseColor` mappe thinking→warning, writing→success, mais Citron utilise `--citron-juice: var(--juice)` (jaune #FFD447) et `--citron-juice-dark: var(--warning)` hardcodé — la phaseColor n'est pas appliquée visuellement.
- **Fix**:
  1. Renommer "pieces" en "tokens" dans le suffix decode.
  2. Appliquer phaseColor au Citron (juice/peel) ou ajouter des couleurs distinctes par phase.
- **Attendu**: commit atomique `fix(ui): WIP panel pieces→tokens and phase color distinction`.

### HF17 — Queue/pending requests tracking (routeur ou upstream)
- **Demande PO** (screenshot live): afficher le nombre de requêtes en attente dans la queue sur la page Live.
- **État actuel**: citri ne tracke qu'un' requête active (`@active`, state idle/decode). Pas de queue/pending exposé.
- **Options**:
  1. **Côté routeur**: compter les requêtes reçues mais non commencées (file d'attente avant le premier observe). Ajouter `pending` au snapshot.
  2. **Upstream citri-core**: demander une issue pour exposer `queue_length` ou `pending_requests`.
- **Attendu**: investigation + proposition (routeur ou issue), puis implémentation si validée PO.

### HF16 — Refacto dashboard Live (impeccable + ui-ux-pro-max)
- **Demande PO** (screenshot): cartes multi-valeurs chargées (mean/last/p95), ajouter RAM dashboard (2e process).
- **Skill**: impeccable v4.10.0 + ui-ux-pro-max (chargés, lecture seule faite).
- **Attendu**: rapport critique + propositions layout/code/screenshots (pas de commit, validation PO).

### HF15 — Page controls: IP/port + requêtes totales + uptime par engine
- Pour chaque backend afficher: adresse IP locale (127.0.0.1), port utilisé (le port réservé du child), requêtes totales traitées, uptime.
- Backend: `supervisor.status` expose déjà pid/port/state; ajouter uptime (start time) + compteur requêtes par backend (recorder ou supervisor). Extension du payload `/control/status` backends[].

### HF-LOGIN-FIX — Router L56 intercepte /dashboard/login (bug bloquant PO, URGENT)
- **Bug confirmé container e2e** : `lib/citri/router.rb` L56 `return not_implemented if path == '/dashboard/login' || path == '/dashboard/logout'` tue la Session.
- Avec token : Session renvoie Array → L54 catch → L56 mort. **Token vide** (dev/test) : Session nil → L56 → **501 Unsupported method ('POST')** = erreur vue par PO.
- HF13 a ajouté `login_response` Session sans voir que L56 bloquait la route.
- **Fix** : supprimer L56, la Session owns la route. Tests GET/POST container.
- **Dispatché** : `hf-login-fix-exec` (arrêt pour mono-slot, à rejouer après T4). Cartographie conservée.

### HF22 — PWA + service worker (SvelteKit statique)
- **Demande PO** (2026-12-25) : PWA avec service worker pour l'app SvelteKit build statique — possible ?
- **Réponse PM** : oui — SvelteKit adapter-static + option `serviceWorker` (ou `vite-plugin-pwa`). Shell applicatif cacheable (offline/réseau lent), données live restent serveur (SSE/metrics).
- **Points à creuser** :
  - Scope du cache : shell statique (JS/CSS/HTML) seulement, PAS les données live (SSE + /metrics doivent rester fraîche).
  - Manifest PWA (nom, icônes, theme-color dark par défaut) + installabilité.
  - Stratégie cache : cache-first pour les assets hashés, network-first pour /monitor HTML.
  - Monorepo : le build est copié dans `lib/citri/dashboard/build/` — le SW doit être émis par le build SvelteKit et copié avec.
- **Attendu** : investigation (options SvelteKit vs vite-plugin-pwa) + implémentation si validée PO. Tâche non planifiée (backlog, à dispatcher en série après T10).

### HF23 — Rotation des logs engine (`engine-*.log`)
- **Constat** (2026-12-26, incident muse switch) : le supervisor ouvre `CITRI_DIR/logs/engine-<backend>.log` en append sans limite — `engine-muse.log` 31 Mo / 381 k lignes, `engine-qwen4.log` 22 Mo. Chaque boot moteur redump le loader GGUF complet (~10 k lignes de tokens). Disque cachyos-ia à 98 % (55 Go libres sur 1,9 To) — pas urgent, mais croissance non bornée.
- **Pistes** :
  - Rotation au spawn : `log_io` lambda renomme l'ancien `.log` en `.log.1` (ou `.log.<ts>`) avant d'ouvrir le nouveau, garde N=2 rotations, supprime au-delà.
  - Ou copytruncate périodique côté systemd-tmpfiles/logrotate (mais logrotate enverrait SIGHUP au ruby : à éviter).
  - Alternative gem: `logger-rotate` — non, stdlib `Logger` avec `shift_age`/`shift_size` suffit (rung 3-4 : `Logger.new(path, 5, 10*1024**2)`).
- **Attendu** : rotation native dans `production_supervisor#log_io` (rung stdlib, zéro dépendance) + test (fakes : fichier ouvert, renommé, purgé). À dispatcher en série après HF22.

## Arbitrages PO 2026-12-24 (voir 06-PLAN.md pour le détail)

- HF14: implémenter auto-switch (~20 lignes) — pas de toggle fantôme.
- HF15: compteur = requêtes routées vers ce backend (~5 lignes).
- HF16: carte RAM Dashboard+Router combined (VmRSS process serveur — donnée existe).
- HF19: abréviations partout sauf contexte.
- HF17: compteur routeur + issue upstream.

## Procédure de dispatch (rappel)
1. Vérifier qu'aucun enfant `combo-coding-local` n'est `running` (`list_agents`).
2. Dispatcher UN enfant avec le prompt du backlog.
3. À la livraison: vérifier RED, gate Docker (baseline 278/1798 + nouveaux tests), merge dev, push, nettoyer le worktree.
4. Dispatcher le suivant.

## Règles permanentes (doctrine PO)
- Monotâche: jamais 2 enfants coding-local en parallèle.
- Toute nouvelle demande PO → ajouter au backlog ici (pas de dispatch immédiat).