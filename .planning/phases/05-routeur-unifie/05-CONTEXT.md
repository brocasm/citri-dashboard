---
phase: 05-routeur-unifie
status: discussed
discussed: 2026-12-24
source: explore 2026-12-23 + discuss 2026-12-24 (PO)
---

# Phase 5 — Routeur unifié : CONTEXT (décisions verrouillées)

## Architecture cible (déjà actée en explore — voir `.planning/notes/router-phase5-architecture.md`)

- **Un seul service monolithique** : contrôleur + routeur + dashboard sur un socket/port unique 8080.
- Moteurs sur `127.0.0.1` port aléatoire ; spawn enfants Ruby directs (`Process.spawn`), **pas de systemd, pas de sudo**.
- `/dashboard*` → dashboard (Proxy Phase 2 inchangé, derrière le routeur) ; tout le reste → routé vers le bon moteur.
- Routage OpenAI par champ `model` du body JSON (`/v1/chat/completions`, `/v1/completions`, `/v1/responses`, `/v1/embeddings`, `/v1/models`).
- Fallback = backend actuellement monté (modèle inconnu) ; switch strict par défaut ; auto-switch configurable (défaut false) = unload/load.
- Bearer token partout (API + `/dashboard*`), dans la conf d'install partagée (Phase 4).
- Cascade kill des enfants si le routeur down (pas de doublons fantômes).
- Gem renommée `citri-server` (fait).

## Décisions du discuss (2026-12-24)

### D-1 — Mapping modèle dans `.ru`
Chaque `.ru` déclare une liste `MODELS` (constante ou variable) des modèles qu'il sert.
- **Plusieurs alias possibles** pointant vers le même `.gguf` → configs différentes pour un même fichier.
- Le routeur **parse le `.ru` en lecture seule** (regex/AST léger) pour construire le mapping modèle→backend→`.ru` **sans charger le moteur**.
- Format retenu : `MODELS = ['Qwen4 35B A3B GSQ-RCO', ...]` dans chaque `.ru` (à côté des `Citri::Launcher.load_engine` existants). Le routeur extrait cette liste.

### D-2 — Auto-up & conf
- Auto-up (liste de backends à démarrer au lancement) + Bearer token vivent dans la **conf d'install partagée Phase 4** (`~/.config/citri-control/install.conf`, lisible bash + Ruby via `Citri::Dashboard::Config`).
- Pas de nouvelle conf fichier : une seule conf, cohérent avec R-21.
- Clés à ajouter à l'install conf : `CITRI_AUTOUP_BACKENDS` (liste), `CITRI_BEARER_TOKEN`.

### D-3 — Supervision
- **Relance automatique d'un engine crashé en v1** : le routeur surveille l'exit d'un enfant et le relance (~10 lignes, stdlib).
- Cascade kill à l'exit du routeur (groupe/enfants) — déjà acté.

### D-4 — SSE & streaming
- **Réutiliser le patron du Proxy Phase 2** (stream SSE, timeouts Net::HTTP, chunks propagés, EventSource retry) adapté au contrat OpenAI.
- Forward des réponses streaming OpenAI (`stream: true`) avec le même patron de chunks/timeouts.
- Logique ponytail : adapter le patron existant plutôt que réécrire. Respecter le contrat OpenAI API.

### D-5 — Port & cycle de vie moteur
- **Le routeur attribue le port** : bind `:0` pour réserver un port libre, le passe au moteur enfant via argument/ENV. Le routeur connaît le port et met le mapping modèle→port à jour.
- Référence llama.cpp router : `common_http_get_free_port()` (bind :0) — mais issue [#29815](https://github.com/ggml-org/llama.cpp/issues/29815) signale une race TOCTOU ; on garde une garde anti-race (réserver le port avant le spawn, gérer le cas où le port est repris).
- Best practice + ponytail : déterminisme côté routeur > publication côté moteur.

## Conséquences sur l'existant

- `control.rb` (systemctl + sudoers + unix socket) est **remplacé** par le gestionnaire d'enfants du routeur. Le routeur réimplémente en pur Ruby : audit log, token, mapping, spawn/kill.
- Unités systemd `citri-qwen4/muse.service` + templates `citri-control.*` + sudoers → obsolètes (supprimés/archivés). Le helper CLI optionnel (systemd/openrc) ne gère que le **contrôleur** (service unique), pas les engines.
- Les `.ru` engines gagnent une liste `MODELS`.
- La conf d'install Phase 4 gagne `CITRI_AUTOUP_BACKENDS` + `CITRI_BEARER_TOKEN`.

## Décisions post-research (PO, 2026-12-24)

- **Bearer** : nouvelle clé inline `CITRI_BEARER_TOKEN` dans install.conf (valeur en clair, choix PO assumé).
- **Sans token** : loopback sans auth (127.0.0.1 autorisé sans token, le reste refusé) — pratique en dev local.
- **Backend occupé** : opt-in **global au serveur**. Par défaut (opt-in OFF) : un nouveau modèle demandé pendant qu'un moteur tourne → **redirect auto vers le modèle chargé** (pas de 409). Opt-in ON : comportement strict (409 busy). Le flag auto-switch (défaut false, acté en explore) pilote ce comportement global.

## Décisions post-plan (PO, 2026-12-24)

- **R-21 maintenue : Bearer partout, PAS de déviation loopback-dashboard.** Le planner proposait de garder le dashboard par adresse de pair (EventSource sans en-tête). PO refuse : **cookie de session** pour le dashboard (y compris SSE). Mécanisme minimal (ponytail) : route de login posant un cookie HttpOnly (valeur dérivée du bearer ou session opaque), middleware dashboard vérifiant cookie sur `/dashboard*` et `/monitor*` ; Bearer inline inchangé sur `/v1/*` avec exemption loopback. À intégrer au PLAN W2 par le planner.

## Ouverts pour research/plan

- R-1 : comment le routeur parse le `.ru` sans charger (regex vs eval contrôlé vs AST) — trancher au plan.
- R-2 : format exact de `MODELS` dans `.ru` + gestion des alias (même gguf, configs différentes).
- R-3 : garde anti-race port (bind :0 → spawn) et réconciliation du mapping après crash/relance.
- R-4 : forwarding streaming OpenAI à travers le routeur (timeouts, déconnexions client) — adapter le patron Proxy.
- R-5 : migration install.conf (ajouter les clés auto-up/bearer sans casser l'install existant).
- R-6 : que reste-t-il du control daemon Phase 2 (audit log JSONL, token) à réimplémenter dans le routeur.

## Pipeline

discuss ✅ → research (optionnel, R-1..R-6) → plan → execute (vagues) → verify → review.
UI-phase/sketch : la Phase 5 a une surface frontend (Controls tab existe déjà) — à évaluer au plan (le routeur ajoute-t-il une UI ? auto-switch toggle ?).