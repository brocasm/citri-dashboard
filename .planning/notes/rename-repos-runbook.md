---
title: "Rename repos citri-dashboard → citri-server — runbook PO"
date: 2026-12-23
context: "Gate PO : rename des repos Gitea + GitHub (action irréversible, PO-only)"
---

# Runbook — rename des repos `citri-dashboard` → `citri-server`

## Gitea (origin — gitea.grevire.dev/Grevire/citri-dashboard)

1. Repo → Settings → General → Basic Settings → Repository Name : `citri-server`.
2. Gitea garde un redirect automatique sur l'ancien URL.
3. Mettre à jour les remote locaux :
   `git remote set-url origin https://gitea.grevire.dev/Grevire/citri-server.git`

## GitHub (mirror — github.com/brocasm/citri-dashboard)

1. Repo → Settings → General → Repository name : `citri-server`.
2. GitHub garde un redirect automatique.
3. Mettre à jour le remote mirror :
   `git remote set-url github https://github.com/brocasm/citri-server.git`

## Après rename (côté repo, pas code)

- La Phase 3 CI (Gitea Actions + GitHub Actions) référence le nom du repo dans
  les workflows — à mettre à jour dans le PLAN Phase 3 au moment de son exécution
  (le rename happen après, ou avant, mais la CI doit utiliser le nouveau nom).
- Le workspace local `/root/workspace/citri-project/citri-dashboard` peut rester
  tel quel (chemin, pas identité) — ou `mv` pour cohérence, optionnel.
- La gem renommée (`citri-server.gemspec`) est dans la branche `rename/citri-server`
  du worktree ; merge sur `dev` après validation PO.
