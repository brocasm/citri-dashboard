---
phase: 05-routeur-unifie
task: W4
status: validated
date: 2026-12-24
author: PM
executor: PO / CI
---

# Cookbook e2e container — citri-server avant cachyos

But : valider l'installation + le smoke complet dans un container jetable,
sans toucher au serveur. Séquence prouvée le 2026-12-24 (run complet vert).

## Choix de l'image

| Image | Verdict |
|---|---|
| `ruby:3.4` | **Recommandée.** Tout marche, gems s'installent proprement. |
| `archlinux:base` | Plus proche de CachyOS MAIS ruby y est strippé : `gem install erb` échoue (extension native, pas de gcc) → il faut `base-devel` d'abord. Utiliser seulement pour les tests d'image système. |

Pièges `ruby:3.4` (tous corrigés dans le script ci-dessous) :
- L'image exporte `GEM_HOME=/usr/local/bundle` en dur → les gems atterrissent
  au mauvais endroit pour un test user-local. **`unset GEM_HOME GEM_PATH` en tête.**
- Le `/tmp` de certains outils d'agent n'est pas le `/tmp` du shell — écrire
  les scripts dans un chemin du workspace, pas dans /tmp.

## Séquence prouvée (à copier)

```bash
docker run --rm -i ruby:3.4 bash <<'SCRIPT'
set -e
unset GEM_HOME GEM_PATH          # sinon gems -> /usr/local/bundle (piège ruby:3.4)
useradd -m tester
su tester -s /bin/bash <<'EOS'
set -e
cd /tmp && git clone -q -b dev <repo> citri && cd citri
# build frontend si besoin, sinon copier lib/citri/dashboard/build/ depuis le checkout
gem install minitest:5.25.5 rake rack rackup webrick --no-document
gem build citri-server.gemspec
gem install --local citri-server-0.1.0.gem --no-document   # user-local (~/.local/share/gem)
# 1. Render de l'unit : RuntimeDirectory + GEM_HOME (PAS GEM_PATH) + ExecStart réels
GEMDIR=$(ruby -e 'print Gem.dir')
ruby $GEMDIR/bin/citri-control install --user tester --dir /tmp/citri \
  --service systemd --root /tmp/jail
grep -E "RuntimeDirectory|GEM_HOME|GEM_PATH|ExecStart" /tmp/jail/etc/systemd/system/citri-server.service
# 2. Port occupé -> EADDRINUSE attendu (le bind doit échouer proprement)
ruby $GEMDIR/bin/citri-control serve --conf /tmp/jail/root/.config/citri-control/install.conf & sleep 2
# 3. Smoke : 401 sans auth, login 302+cookie, /monitor 200, /v1/models union,
#    Bearer chat, stop confirm
EOS
SCRIPT
```

## Ce que le container ne couvre PAS

- Le vrai moteur Qwen4 (pas de GPU) — l'engine démarre mais ne charge pas de
  modèle ; le chat réel ne se valide que sur cachyos.
- Les chemins réels (unit rendue vers un jail `--root`), le démarrage systemd
  (pas de systemd dans ruby:3.4) — d'où le test render par grep.
