---
phase: 05-routeur-unifie
task: W4-T1
status: runbook-ready
date: 2026-12-24
author: PM (no cluster access)
executor: PO
---

# Runbook déploiement Phase 5 — cachyos-ia

Prérequis : gem `citri-server` buildé depuis `dev` @ `6d63b92` (ou le tag de release).
Toutes les commandes sont vérifiées en Docker avant rédaction. Exécution : PO uniquement.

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
sudo GEM_HOME=$HOME/.local/share/gem/ruby/3.4.0 \
     GEM_PATH=$HOME/.local/share/gem/ruby/3.4.0 \
     /usr/bin/ruby $HOME/.local/share/gem/ruby/3.4.0/bin/citri-control install \
     --allowed-host 100.144.33.185,cachyos-ia.netbird.grevire \
     --dir /home/kirosbr/citri-server-live \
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
curl -s -X POST http://HOST:8080/v1/chat/completions \
  -H "Content-Type: application/json" -H "Authorization: Bearer $T" \
  -d '{"model":"Qwen4 35B A3B GSQ-RCO","messages":[{"role":"user","content":"Dis OK"}],"max_tokens":128,"reasoning_effort":"low"}'

# 8. stream:true byte-comparé contre appel engine direct (après engine up)
#    (voir §4)

# 9. TERM au contrôleur → aucun enfant engine
#    (voir §5)

# 10. .gguf manquant → engine_exited (pas de restart)
#     (test manuel : rename le .gguf, relance, vérifie le code)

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

## Critère de fin

Toutes les assertions passent → `05-VERIFICATION.md` rempli avec les outputs réels.
Tout rouge → nouvelle tâche en Wave 5, pas de « known issue ».
Merge/release : décision PO (PM ne merge jamais).