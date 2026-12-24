---
phase: 05-routeur-unifie
task: W4-T1
status: deployed-validated
date: 2026-12-24
author: PM (no cluster access)
executor: PO
---

# Runbook déploiement Phase 5 — cachyos-ia

Prérequis : gem `citri-server` buildé depuis `dev` @ `9fd1f9f` ou plus récent (hotfixes 1-7).
Commandes vérifiées en Docker PUIS exécutées pour de vrai sur cachyos-ia le 2026-12-24
(validation complète : chat réel Qwen4 via citri, login/cookie, /monitor, SSE, union
models, stop→0 orphelin, gguf manquant→failed). Voir « Corrections du déploiement réel » en bas.

## 0. Build + install du gem

```bash
# Sur cachyos-ia, dans le checkout live
cd /home/kirosbr/citri-server-live
git pull origin dev            # ou checkout du tag
# Build frontend (R-6 : node requis)
cd frontend && npm ci && npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
cp -R build/. ../lib/citri/dashboard/build/
cd ..
gem build citri-server.gemspec
gem install --local citri-server-*.gem --no-document
```

## 1. Install (remplace les unités engine + sudoers)

```bash
# L'installeur écrit la conf (11 clés), génère CITRI_BEARER_TOKEN si absent,
# render uniquement le unit du contrôleur (systemd ou openrc).
# Unit rendu (post hotfix 4/6) : RuntimeDirectory=citri-control, Environment=GEM_HOME
# (PAS de GEM_PATH — le défaut rubygems inclut les gems système),
# ExecStart = ruby réel + binstub réel + serve.
sudo GEM_HOME=$HOME/.local/share/gem/ruby/3.4.0 \
     GEM_PATH=$HOME/.local/share/gem/ruby/3.4.0 \
     /usr/bin/ruby $HOME/.local/share/gem/ruby/3.4.0/bin/citri-control install \
     --user kirosbr \
     --allowed-host 100.144.33.185,cachyos-ia.netbird.grevire \
     --dir /home/kirosbr/citri-server-live \
     --conf $HOME/.config/citri-control/install.conf \
     --service systemd \
     --autoup qwen4
```

> Note : `--autoup qwen4` démarre le moteur Qwen4 au lancement du contrôleur.
> `--service openrc` si pas de systemd. Le unit `citri-server.service` remplace
> `citri-control.service` + `citri-qwen4.service` + `citri-muse.service` + sudoers.

## 2. Démarrer le monolithe

```bash
sudo systemctl daemon-reload
sudo systemctl restart citri-server
# Vérifie : un seul process, port 8080
systemctl is-active citri-server
ss -tlnp | grep 8080
```

## 3. Smoke assertions (11 tests — copier-coller)

Remplace `HOST` par `127.0.0.1` (loopback) ou `100.144.33.185` (NetBird).

```bash
T=$(grep -oP "(?<=CITRI_BEARER_TOKEN=')[^']*" ~/.config/citri-control/install.conf)

# 1. /control/status sans auth → 401
curl -s -o /dev/null -w '%{http_code}\n' http://HOST:8080/control/status

# 2. Login → 302 + cookie
curl -s -c /tmp/jar -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $T" \
  -d "token=$T" http://HOST:8080/dashboard/login

# 3. /monitor avec cookie → 200
curl -s -b /tmp/jar -o /dev/null -w '%{http_code}\n' http://HOST:8080/monitor

# 4. SSE /metrics/stream avec cookie → frames
curl -sN -b /tmp/jar --max-time 5 http://HOST:8080/metrics/stream | head -2

# 5. /v1/models → union des MODELS (sans engine chargé)
curl -s -H "Authorization: Bearer $T" http://HOST:8080/v1/models

# 6. Bearer invalide → 401
curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer nope" \
  http://HOST:8080/v1/models

# 7. Chat completion réel (engine auto-upStarted)
#    NOTE : Qwen4 est un modèle « penseur » — un max_tokens trop court part en
#    reasoning_content sans content visible. ≥128 tokens (reasoning_effort:low aide).
curl -s -X POST http://HOST:8080/v1/chat/completions \
  -H "Content-Type: application/json" -H "Authorization: Bearer $T" \
  -d '{"model":"Qwen4 35B A3B GSQ-RCO","messages":[{"role":"user","content":"Dis OK"}],"max_tokens":128,"reasoning_effort":"low"}'

# 8. stream:true byte-comparé contre appel engine direct (après engine up)
#    (voir §4)

# 9. TERM au contrôleur → aucun enfant engine
#    (voir §5)

# 10. .gguf manquant → failed (pas de restart)
#     (test manuel : rename le .gguf, relance, vérifie l'ÉTAT)
#     Le code engine_exited est masqué par le défaut HF8 (timeout bridge 30 s) :
#     la réponse du start peut dire unknown_error alors que l'état converge bien
#     vers failed. Vérifier /control/status, pas la réponse du start.

# 11. Phase-4 conf (sans les 4 clés optional) boot toujours
#     (test : retire les clés optional, relance, vérifie)
```

## 4. Stream byte-comparison ( assertion 8 )

```bash
# Appel via le routeur (8080)
curl -sN -X POST http://HOST:8080/v1/chat/completions \
  -H "Content-Type: application/json" -H "Authorization: Bearer $T" \
  -d '{"model":"Qwen4 35B A3B GSQ-RCO","messages":[{"role":"user","content":"Dis OK"}],"stream":true,"max_tokens":64}' \
  > /tmp/relay.sse
# Appel direct à l'engine (port aléatoire — voir ss -tlnp | grep ruby)
ENGINE_PORT=$(ss -tlnp | grep -oP '127\.0\.0\.1:\K[0-9]+' | grep -v 8080 | head -1)
curl -sN -X POST http://127.0.0.1:$ENGINE_PORT/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"Qwen4 35B A3B GSQ-RCO","messages":[{"role":"user","content":"Dis OK"}],"stream":true,"max_tokens":64}' \
  > /tmp/direct.sse
# Comparer (les frames SSE doivent être identiques ; les ids diffèrent)
diff <(grep -v '"id"' /tmp/relay.sse) <(grep -v '"id"' /tmp/direct.sse) && echo "SSE IDENTICAL"
```

## 5. Cascade kill (assertion 9)

```bash
# TERM au contrôleur, vérifie qu'aucun enfant engine ne survit
sudo systemctl stop citri-server
sleep 2
pgrep -f config_ && echo "ORPHAN CHILDREN — FAIL" || echo "NO ORPHANS — PASS"
```

## 6. Rollback

```bash
# Réinstaller la gem précédente + vider l'autoup
gem install citri-server-<previous-version>.gem --no-document
# Éditer install.conf : CITRI_AUTOUP_BACKENDS=''
sudo systemctl restart citri-server
# Les unités engine systemd (citri-qwen4/muse) sont supprimées par l'install Phase 5 ;
# pour rollback complet, les recréer manuellement ou git checkout la version précédente.
```

## 7. Contrat /control/action (validé en prod)

```bash
# Toute action mutante : POST /control/action, Content-Type: application/json
# (règle CSRF P5-D7 — sinon 415), Bearer + body JSON {"action","backend"}.
# stop exige "confirm": true (garde irreversible) — sinon invalid_request.
curl -s -X POST -H "Authorization: Bearer $T" -H "Content-Type: application/json" \
  http://127.0.0.1:8080/control/action \
  -d '{"action":"stop","backend":"qwen4","confirm":true}'
# start après stop : le boot engine prend 40-60 s. Le bridge HTTP rend
# unknown_error à 30 s alors que le daemon continue et réussit (défaut HF8,
# fix pending) — poller /control/status au lieu de faire confiance à la réponse.
```

## 8. Corrections du déploiement réel (2026-12-24, hotfixes 1-8)

Bugs découverts uniquement en prod, tous corrigés TDD sauf le 8 (décision PO :
citri reste live, fix à la prochaine fenêtre). Suite de référence : 272 runs /
1780 assertions / 0 failures (Docker ruby:3.3).

| # | Commit fix | Symptôme prod | Cause racine |
|---|-----------|---------------|--------------|
| HF1 | `fa764db` (merge `c9ff665`) | spawn_failed, log engine vide | `Gem.bin_path('rack','rackup')` lève (rackup appartient au gem rackup) → fallback bare `rackup` absent du PATH systemd ; aussi kill ESRCH, log_io |
| HF2 | `ad83547` (merge `1a55d14`) | NameError à l'autoup | serve passait un SupervisorRunner là où l'autoup attend le supervisor brut |
| HF3 | `81c95b8` (merge `9f33faf`) | Encoding::CompatibilityError US-ASCII au boot (conf avec em-dash, systemd sans LANG) | 3 lectures de fichiers sans encodage explicite → `mode: 'r:UTF-8'` |
| HF4 | `e53c507` (merge `f7efb44`) | ENOENT bind /run/citri-control/control.sock | le template systemd ne rendait pas RuntimeDirectory, ni GEM_HOME, ni ExecStart avec les vrais chemins ruby/binstub |
| HF5 | `bbd6528` (merge `fc131d0`) | spawn_failed exit 1, log engine vide | `Gem.bin_path('rack','rackup')` → fallback bare `rackup` → ENOENT sous systemd ; résolu par `Control.resolve_rackup` (gem `rackup` d'abord) |
| HF6 | `c20eee1` (merge `a4991b2`) | Gem::MissingSpecError rake + LoadError citri/engine/qwen4 | le gem engine (repo tiers) déclare rake en dépendance runtime ; l'unit exportait GEM_PATH=user-seul → aveugle aux gems système. Fix : ne plus rendre GEM_PATH (défaut = GEM_HOME + système) |
| HF7 | `ae1f043` (merge `9fd1f9f`) | 500 sur /v1/chat/completions : NoMethodError 'mounted' | serve passait le SupervisorRunner à build_router ; le routeur appelle `supervisor.mounted` → dépacke avant l'appel |
| HF8 | pending | start-after-stop répond unknown_error à 30 s (le daemon continue et réussit) ; code engine_exited masqué | DaemonBridge `action_timeout: 30` < durée réelle du start (boot engine 40-60 s + backoffs retry). Fix prévu : timeout 30→300 s |

Leçons opérationnelles :

- **Journal systemd illisible pour les stack traces Ruby** : reproduire avec
  `env -i PATH=/usr/bin:/bin HOME=... GEM_HOME=... /usr/bin/ruby <binstub> serve`
  et rediriger vers /tmp. Le `Environment=` de l'unit fait foi.
- **pgrep self-match** : toujours le pattern bracket (`pgrep -f "[c]itri"`,
  `pkill -f "[s]trata"`) — un pgrep sans bracket a tué des shells SSH.
- **Conflit 8080 Strata/citri** : les deux veulent 8080. EADDRINUSE au bind
  est le symptôme attendu si l'autre tourne ; couper l'un avant de lancer
  l'autre. Strata se lance : `nohup ~/.local/bin/strata serve --config
  ~/.local/state/strata/launch/balanced-256k-2.json` (~2-4 min de chargement).
- **SSH fish→bash** : `ssh host 'bash -s' <<'EOF' ... EOF` (stdin heredoc) —
  les quotes imbriquées cassent tout le reste.

## Critère de fin

Toutes les assertions passent → `05-VERIFICATION.md` rempli avec les outputs réels.
Tout rouge → nouvelle tâche en Wave 5, pas de « known issue ».
Merge/release : décision PO (PM ne merge jamais).