---
title: "Phase 5 — Routeur unifié : décisions d'architecture"
date: 2026-12-23
context: "Exploration GSD (/gsd-explore) avec le PO — routage multi-backend type llama.cpp router"
---

# Phase 5 — Routeur unifié (type llama.cpp router) : décisions

## Principes tranchés avec le PO (2026-12-23)

1. **Port unique public : 8080.** Tout passe par le routeur : API OpenAI ET dashboard.
   Le moteur n'écoute plus sur un port fixe 8080 ; il écoute sur `127.0.0.1` avec
   **attribution de port aléatoire**.
2. **`/dashboard*` → dashboard.** Tout ce qui est sous cette route est orienté vers le
   dashboard (dashboard.ru / Proxy Phase 2 inchangé, désormais servi derrière le routeur).
   Tout le reste est routé vers le bon moteur.
3. **Contrat OpenAI pour le routage.** Le routeur lit le champ `model` du body JSON des
   requêtes (`/v1/chat/completions`, `/v1/completions`, `/v1/responses`, `/v1/embeddings`,
   `/v1/models`…) — mécanisme standard utilisé par llama-swap et smol-llm-proxy.
   Pas de routage par path.
   - Sources (web, non-vérifiées primaires à confirmer au research) :
     llama-swap <https://github.com/chand1012/llama-swap> ;
     smol-llm-proxy <https://pypi.org/project/smol-llm-proxy/0.4.0/> ;
     llama.cpp router <https://github.com/ServeurpersoCom/llama.cpp/blob/85f418db00cdd9f13a9629c84f13f63fe160bfa7/tools/router/ARCHITECTURE.md>.
4. **Mapping modèle→backend lu dans les `.ru`.** Chaque `.ru` déclare ses modèles ; le
   control daemon / routeur construisent le mapping au démarrage. Le control daemon
   (Phase 2) gère start/stop des unités systemd **et stocke en mémoire le mapping
   modèle→port/backend** — le routeur l'interroge.
5. **Spawn on-demand.** Le routeur démarre un backend quand une requête le demande
   (scan config + spawn auto, comme llama.cpp router : aucun modèle démarré au boot).
6. **Fallback = backend monté.** Modèle inconnu → routé vers le backend actuellement
   monté. **Switch strict** : modèle existant mais non chargé → la requête échoue.
7. **Auto-switch : paramètre, défaut `false`.** Si activé depuis le dashboard : unload du
   moteur actuel + load du moteur demandé quand une requête vise un modèle existant non chargé.
8. **Sécurité : Bearer token partout.** Le Bearer protège l'API et le dashboard
   (route `/dashboard*` inclus), pas seulement le routage.
9. **Lancement des engines : spawn Ruby direct, pas de systemd, pas de sudo**
   (décision PO 2026-12-23, après explore). Le démon/routeur fork les moteurs en
   enfants (`Process.spawn`, ports aléatoires bind `:0`), modèle llama.cpp-router.
   Raisons : minimalisme + portabilité (distributions sans systemd, ex. Alpine) +
   suppression du `sudo -n systemctl` actuel du control daemon (point faible Phase 2).
   Conséquences assumées : pas de redémarrage au boot natif ; si le démon plante
   tout plante (monolithique assumé).
10. **Un seul service monolithique** (contrôleur + routeur + dashboard) sur un
    socket/port unique (8080) — une gem, un processus.
11. **Auto-up configurable** : au lancement du contrôleur, démarrage automatique
    d'un ou plusieurs backends (liste configurable). Couvre le besoin de « boot auto »
    sans dépendance externe.
12. **Boot = option utilisateur** : l'utilisateur peut lancer le contrôleur via
    systemd OU openrc (au choix) pour un démarrage au boot — équivalent à l'auto-up.
    La gem reste autonome, aucune dépendance de supervision imposée.
13. **Helper CLI optionnel** : une commande d'install de service (systemd ou openrc)
    qui génère l'unité/script pour lancer le contrôleur seul au boot. Pas de gestion
    d'unités par engine (contrairement à Phase 2).
14. **Cascade au crash** : si le contrôleur down, il tue ses enfants (moteurs) pour
    éviter les doublons fantômes — kill à l'exit du processus (groupe/enfants).
15. **Routeur intégré à la gem citri-dashboard, pas de repo séparé** (avis PM +
    cohérence R-22) : un seul processus = un seul artefact, conf partagée (Bearer,
    auto-up), une seule CI (Phase 3), frontière naturelle = engines vs infra.
    Module `Citri::Router` dans la gem existante ; extraction future possible et
    cheap si un besoin de réutilisation émerge. **Nom de la gem : `citri-server`**
    (PO validé 2026-12-23) — rename en cours (branche `rename/citri-server`),
    repos Gitea+GitHub à renommer (gate PO, runbook
    `.planning/notes/rename-repos-runbook.md`).
16. **Auto-up au lancement** : le contrôleur démarre un ou plusieurs backends
    configurés au démarrage ; boot = option utilisateur via systemd OU openrc
    (lancer le contrôleur seul) ; helper CLI optionnel d'install de service ;
    cascade kill des enfants si le contrôleur down (pas de doublons fantômes).

## Conséquences sur l'existant

- `Proxy` (dashboard, port 8082 aujourd'hui) devient un composant derrière le routeur ;
  le port 8082 public disparaît (ou reste loopback interne).
- Le control daemon (systemctl + sudoers) est **remplacé** par le gestionnaire
  d'enfants du routeur : mapping modèle→backend→port en mémoire, spawn/kill direct.
- Les unités systemd `citri-qwen4/muse.service` et les templates `citri-control.*`
  + sudoers deviennent obsolètes (supprimés ou archivés).
- Les `.ru` engines gagnent une déclaration de modèle(s).
- L'incident Phase 2 (DASHBOARD_DIR via Environment=) et la Phase 4 (config sans env vars)
  doivent être cohérentes : le mapping et le Bearer token vivent dans la conf d'install
  partagée, pas dans des variables d'environnement.

## Ouverts (à trancher au discuss/plan)

- Format de déclaration des modèles dans les `.ru`.
- Gestion des connections SSE streaming à travers le routeur (timeout, déconnexions).
- Supervision des engines dans le démon (restart on exit) : voulue ou non en v1 ?
  (le cascade kill est tranché ; la relance auto d'un engine crashé reste ouverte)
- Où vivent l'auto-up (liste de backends) et le Bearer token : conf d'install
  partagée (Phase 4) ou conf propre au routeur ?
- Interaction avec la Phase 4 (conf d'install) et la Phase 3 (CI) : ordre d'arrivée.
