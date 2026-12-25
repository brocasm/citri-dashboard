# Research questions — citri-dashboard

## Phase 5 — Routeur unifié (2026-12-23, explore)

- Q1: Comment le routeur/démon expose-t-il le mapping modèle→backend→port ? Le
  control daemon systemctl+sudoers est remplacé par le gestionnaire d'enfants du
  routeur (décision PO 2026-12-23) : que reste-t-il du daemon Phase 2 (audit log,
  token) et comment le routeur le réimplémenta-t-il en pur Ruby ?
- Q2: Quel format de déclaration des modèles dans les `.ru` engines (clé `model` ?
  liste `models` ?), et comment le parse-t-il sans charger l'engine (le routeur doit
  lire la config sans démarrer le moteur) ?
- Q3: Attribution de port aléatoire : qui l'attribue (control daemon au start ? le
  moteur lui-même bind :0 et publie son port ?) et comment le mapping est-il tenu à jour
  après un restart/switch ?
- Q4: Streaming SSE à travers le routeur : timeouts Net::HTTP, déconnexions client,
  propagation des chunks — le Proxy Phase 2 a déjà ce patron (`stream`), réutilisable ?
- Q5: Interaction avec Phase 4 (conf d'install partagée) : où vivent le Bearer token,
  l'auto-up et le mapping, et l'ordre d'arrivée des phases (3 CI → 4 config → 5 routeur ?).
  Note 2026-12-23: Phase 4 déjà exécutée (mergée sur dev, gate PO redeploy restant) ;
  sa conf d'install est la base que la Phase 5 réutilisera.
