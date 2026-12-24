---
phase: 06-hotfix-backlog
status: planned
date: 2026-12-24
author: PM
---

# PLAN Phase 6 — hotfix backlog (exécution sérielle)

## Règles d'exécution (doctrine PO)

- **Mono-slot** : un seul enfant `omniroute/combo-coding-local` à la fois.
- Worktree par tâche, branche `feat/p6-hfNN` depuis `dev`.
- TDD RED→GREEN obligatoire, gate Docker ruby:3.3 (baseline 293 runs/1883 assertions + nouveaux tests).
- Merge dev par le PM à chaque livraison ; push dev OK PM ; merge dev→main = gate PO.
- Chaque tâche UI : validation visuelle navigateur light/dark + busy avant livraison.
- HF8 (timeout bridge 300s) est déjà en vol **hors phase** (hotfix direct, enfant p5-hotfix8-exec2). La phase démarre à HF11.

## Tâches sérielles (ordre imposé)

### T1 — HF11 : rename api_key + server.conf (R-23)
- `CITRI_BEARER_TOKEN`→`CITRI_API_KEY` (header Bearer inchangé), `install.conf`→`server.conf` (DEFAULT_CONF, flag --conf, templates, tests, README).
- **Fix bug latent** : `parse_options` stocke `opts['api-key']` (dash) mais `install_cmd` lit `opts['api_key']` → CLI `--api-key` silencieusement ignoré. Normaliser (ou corriger lookup) + test CLI niveau.
- Worktree réutilisable : `.agents/worktrees/wt-p5-hotfix11` (propre, baseline re-confirmée).
- **Migration live obligatoire au déploiement** : `mv install.conf server.conf`, clé renommée (valeur bonsai), restart. Sans ça: crash ou 401.

### T2 — HF12 : header badges parité (R-24)
- Approche déjà validée (abort propre) : `phaseBadge()`/`phaseVariant()` dans derive.js = source unique, header = copie badge carte (`live.busy ? 'warning':'success'` + phaseBadge), CSS `.head > .ui-btn { margin-left: auto }`.
- Gate frontend : `npm ci && npm run build` + `npm test` (vitest) + suite ruby.

### T3 — HF13 : page login SvelteKit (R-25)
- `frontend/src/routes/login/+page.svelte` : form POST `/dashboard/login`, champ password label+required, button submit, dark theme par défaut, layout minimal, accessible.
- Backend : servir la page Svelte si build présent ; POST reste côté backend (pas de breaking change).
- DaisyUI 5 ou Tailwind natif cohérent — arbitrage enfant documenté.
- Cartographie déjà faite : session.rb login_form L126-138, tests router_session L144+.

### T4 — HF14 : settings busy_strict + auto_switch (R-26)
- Section Settings page Controls : 2 toggles.
- Backend : endpoint `/control/settings` GET+PUT, état mutable runtime (changement à chaud) + sauvegarde conf.
- Tests : GET/PUT, persistance conf, runtime applique, frontend toggles.

### T5 — HF15 : controls IP/port/requêtes/uptime (R-27)
- Par backend : IP locale (127.0.0.1), port réservé du child, requêtes totales, uptime.
- Backend : `supervisor.status` a déjà pid/port/state — ajouter uptime (start time) + compteur requêtes par backend. Extension payload `/control/status` backends[].

### T6 — HF16 : refacto dashboard Live (R-28)
- Skills impeccable v4.10.0 + ui-ux-pro-max.
- Cartes multi-valeurs (mean/last/p95) : hiérarchie visuelle claire (valeur principale + secondaire) ou split.
- Ajouter carte RAM dashboard (2e process) à côté RAM engine.
- Livrable : rapport critique + propositions layout/code/screenshots → **validation PO avant implémentation** (gate présentation visuelle).

### T7 — HF18 : WIP panel pieces→tokens + phase color (R-29)
- Rename "pieces"→"tokens" (LiveView L160 suffix).
- phaseColor (thinking→warning, writing→success) réellement appliquée au Citron (juice/peel) — actuellement `--citron-juice: var(--juice)` hardcodé.

### T8 — HF19 : stats abréviations Mio/Kio/Bio/Tio (R-30)
- `fmtCount` existe (M/K) — étendre à Bio/Tio + l'utiliser pour prefilled/cached/decoded (actuellement `fmtInt`).

### T9 — HF17 : queue/pending requests (R-31)
- Investigation : routeur (compter requêtes reçues non commencées) vs issue upstream citri-core (`queue_length`).
- Livrable : proposition → PO arbitre → implémentation si validée.

### T10 — HF21 : cookbook multi-distro + mock engine (R-32)
- Matrice images : ruby:3.3, ruby:3.4 (debian≈ubuntu), fedora (dnf+ruby), alpine (apk, musl — attention extensions natives).
- Mock engine : faux backend OpenAI (rack/script ruby) : /v1/models, /v1/chat/completions, /metrics — valide flux complet sans GPU.
- Adapter scripts selon distro ; systemd = render par grep + serve manuel.
- Validation : run réel de chaque image.

## Gate final PO

1. Validation visuelle light/dark + busy par tâche UI (T2, T3, T4, T5, T6, T7, T8).
2. Déploiement cachyos : migration conf HF11 (mv + rename clé), restart, vérif live.
3. Merge dev→main via PR = PO.

## Ordre imposé et dépendances

T1 avant le déploiement live (migration conf). T6 (refacto) peut précéder T7/T8
si le PO valide la proposition — les polish T7/T8 risquent d'être absorbeb par
le refacto. T9 dépend de l'arbitrage PO (routeur vs upstream). T10 indépendant,
en fin de file.

## Arbitrages PO (2026-12-24, post-reviews 06-BACKLOG-REVIEW + 06-SUPERPOWERS-PONYTAIL-AUDIT)

1. **HF14 auto_switch**: IMPLÉMENTER la logique auto-switch (~20 lignes, squelette
   backend_for/fallback router.rb L159-181) + toggle câblé. Pas de toggle fantôme.
2. **HF15 compteur**: requêtes ROUTÉES vers ce backend (~5 lignes dans `completions` à
   l'entrée, sémantique honnête). Uptime: `started_at` dans supervisor.rb (clock injecté).
   IP/port: affichage frontend pur. Chemin données: enfant arbitre daemon vs direct (documenter).
3. **HF16 RAM**: carte « RAM Dashboard+Router combined » = VmRSS du process serveur
   (router+dashboard hébergés dans un seul process — recorder lit déjà /proc/self).
   La donnée EXISTE; ajouter la carte. Refacto hiérarchie cartes multi-valeurs inchangé.
4. **HF19 périmètre**: abréviations Mio/Kio/Bio/Tio PARTOUT SAUF le contexte
   (totalsView + RequestsView; contextInfo garde chiffres exacts). fmtCount étendu, base 10.
5. **HF17 queue**: compteur routeur (~10 lignes, « acceptées mais pas servies ») +
   issue upstream citri-core pour queue_length réel. Retirer le compteur si upstream livre.

Corrections review à intégrer aux specs:
- HF18: retirer l'affirmation « phaseColor non appliquée » (le jus suit déjà la phase);
  résidu réel = `--citron-peel` + `--citron-juice-dark` hardcodés (Citron.svelte L64-65);
  renommer "pieces" dans decodeInfo texte ET aria (derive.js L61/L64) + LiveView L155.
- HF14: endpoint `/control/settings` à ajouter (router.rb L62 dispatch), `attr_accessor
  :busy_strict`, writer conf ~15 lignes (droits root — prévoir refus propre si non-root).
- Baseline gate: la commande officielle repo (gem install ...) est VERTE 298/1897 —
  NE PAS utiliser bundle install (Gemfile.lock non tracké, échecs artificiels).
