---
phase: 06-hotfix-backlog
task: T10 / HF21
status: validated
date: 2026-12-25
author: q-hf21-exec
executor: PO / CI
---

# Cookbook multi-distro + mock engine (HF21)

Extension du cookbook Phase 5 (`05-CONTAINER-COOKBOOK.md`, base prouvée
ruby:3.4 + archlinux:base) : matrice d'images, mock engine OpenAI, adaptation
par distro, validation par run réel. Chaque ligne de cette matrice est un run
réel (container jetable), pas de la théorie — les échecs rencontrés sont
documentés comme livrables (précédent T10).

## 0. Vérification c-ext (précédent review T10 — fait AVANT la matrice Alpine)

`citri-server.gemspec` ne déclare que `rack`, `rackup`, `webrick` (dev:
minitest, rake). **Zéro extension native** : rack/rackup/webrick sont du Ruby
pur. Conséquence : Alpine (musl, sans gcc/make) est l'image la PLUS facile,
pas le point dur. Vérifié par run réel ci-dessous (alpine:3.20, `ruby -v`
= 3.3.10 musl, aucun gcc/make installé, tout passe).

## 1. Matrice d'images (runs réels 2026-12-25)

| Image | Ruby | Gem layout user-local | Pièges rencontrés | Verdict |
|---|---|---|---|---|
| `ruby:3.3` (gate) | 3.3.x debian | `~/.local/share/gem/ruby/3.3.0`, binstubs `$GEMDIR/bin` | `GEM_HOME=/usr/local/bundle` exporté en dur → `unset GEM_HOME GEM_PATH` en tête | ✅ 9/9 PASS |
| `ruby:3.4` | 3.4.13 debian | idem 3.4.0 | idem ruby:3.3 | ✅ 9/9 PASS |
| `fedora:40` | 3.3.8 dnf | `~/.local/share/gem/ruby` (pas de version), binstubs `~/bin` | (a) `su` absent de l'image de base → `dnf install util-linux-user` ; (b) `Encoding.default_external = US-ASCII` (pas de LANG) → fichier .ru en UTF-8 casse le child rackup (`invalid byte sequence in US-ASCII`) ; (c) webrick n'est pas dans le ruby dnf → `gem install webrick` | ✅ 9/9 PASS |
| `ubuntu:24.04` | 3.2.3 apt | `~/.local/share/gem/ruby/3.2.0` avec `--user-install` | GEM_HOME par défaut = `/var/lib/gems/3.2.0` (system, root-owned) → `Gem::FilePermissionError` ; fix: `gem install --user-install` (le flag, pas unset GEM_HOME) | ✅ 9/9 PASS |
| `alpine:3.20` | 3.3.10 musl | `~/.local/share/gem/ruby/3.3.0` | (a) pas de bash → `apk add bash` + shell `sh` pour le runner ; (b) `useradd` absent → `adduser -D` ; (c) aucun gcc/make — sans importance (zéro c-ext, §0) | ✅ 9/9 PASS |

**Conclusion matrice** : zéro c-ext partout → la seule vraie variante par
distro est la configuration des gems user-local (layout + flag) et le
ENCODING (fedora US-ASCII). L'adaptation par distro tient en 3 lignes
(package manager + GEM layout + encoding), pas en 5 Dockerfiles.

## 2. Mock engine (écrit EN PREMIER — RED d'abord, TDD)

`examples/config_mock.ru` : faux backend OpenAI, rack pur + stdlib (aucune
dépendance nouvelle). Répond les 3 routes que le routeur relaie
(`router.rb` L77-79) :

- `GET /v1/models` → `{object: "list", data: [...]}` (MODELS du fichier)
- `POST /v1/chat/completions` → shape OpenAI `chat.completion` (message
  "hello", usage minimal) ; body non-JSON → 400
- `GET /metrics` → `{engine: {...}, live: {state: "idle"}, requests: 1}`
- tout le reste → 404

Test : `test/mock_engine_test.rb` (5 tests, 13 assertions — RED écrit avant
l'implémentation, GREEN ensuite). Le fichier est **ASCII-only volontairement**
(piège fedora US-ASCII, §1) et son assignment `MODELS = ['...']` une ligne
entre guillemets est scanné en lecture seule par `Citri::Router::Catalog`
(no eval) — le fichier double donc de `config_*.ru` du backend `mock`.

### Comment le mock entre dans le flux

`citri-control install --autoup mock` seed `examples/config_mock.ru` dans le
config dir (copie `config_*.ru`, jamais d'écrasement) et le supervisor spawn
`rackup -s webrick -o 127.0.0.1 -p <port> <config_mock.ru>` au boot.

**Piège découvert (réel)** : le démon refuse les backends hors allowlist
`BACKENDS = {qwen4, muse}` (`control.rb` L26, `invalid_backend`) — le mock
ne peut PAS être started via `/control/action`. Il passe par `CITRI_AUTOUP_BACKENDS`,
qui va directement au supervisor (catalog). C'est le chemin documenté ici.

**Bug réel trouvé par le mock (fix inclus, racine)** : `serve` passait
`$stderr` (un IO) comme `logger:` à `sup.autoup!` ; `autoup!` appelle
`logger.warn` — un IO n'a pas de `warn` public → `NoMethodError`, le thread
d'autostart mourrait en prod (le mock l'a exposé dès le premier run). Fix
`control.rb` : adaptateur `warn`/`puts` → `stderr.puts` (le stderr injecté
des tests, StringIO, reçoit le message aussi). Test de régression existant
(`test_serve_autoup_unknown_backend_warns_and_skips`) garde la route.

## 3. Adaptation scripts par distro

Deux scripts auto-contenus (un seul runner générique + un seul smoke ruby
stdlib — pas de curl, absent de fedora/ubuntu/alpine de base ; pas 5
Dockerfiles, arbitrage Ponytail T10).

### 3.1 Runner générique (exécuté dans chaque container)

```bash
#!/usr/bin/env bash
# run_image.sh — validation d'une image. Env: IMAGE, DISTRO_PKGS, USER_INSTALL, SHELL.
set -e
unset GEM_HOME GEM_PATH              # piège ruby:3.x (GEM_HOME=/usr/local/bundle)
DISTRO_PKGS="${DISTRO_PKGS:-}"
SHELL="${SHELL:-/bin/bash}"
[ -n "$DISTRO_PKGS" ] && sh -c "$DISTRO_PKGS"
useradd -m tester 2>/dev/null || adduser -D -h /home/tester tester   # alpine: adduser
cp -r /w /home/tester/citri && chown -R tester:tester /home/tester/citri
chmod a+r /w/smoke.rb
su tester -s "$SHELL" <<'EOS'
set -e
cd /home/tester/citri
ruby -v && gem -v
# ubuntu apt ruby: GEM_HOME défaut = /var/lib/gems (system, root-owned) ->
# le flag --user-install est requis (pas unset GEM_HOME, qui ne suffit pas).
USER_INSTALL="${USER_INSTALL:-}"
gem install $USER_INSTALL minitest:5.25.5 rake rack rackup webrick --no-document -q
gem build citri-server.gemspec -q
gem install $USER_INSTALL --local citri-server-*.gem --no-document -q
GEMDIR=$(ruby -e 'print Gem.user_dir')
# ruby images: binstubs $GEMDIR/bin ; fedora/ubuntu distro ruby: binstubs ~/bin.
export PATH="$GEMDIR/bin:$HOME/bin:$PATH"
mkdir -p /home/tester/citri/state/run
citri-control install --user tester --dir /home/tester/citri --allowed-host 127.0.0.1 \
  --service systemd --root /home/tester/jail --port 18080 --api-key testkey123 --autoup mock
CONF=/home/tester/.config/citri-server/server.conf
# jail de test: le socket/audit par défaut (/run, /var/lib) n'existent pas ici.
sed -i "s|^CITRI_CONTROL_SOCKET=.*|CITRI_CONTROL_SOCKET='/home/tester/citri/state/run/control.sock'|" "$CONF"
sed -i "s|^CITRI_CONTROL_AUDIT_LOG=.*|CITRI_CONTROL_AUDIT_LOG='/home/tester/citri/state/run/audit.jsonl'|" "$CONF"
echo "--- unit grep (systemd render):"
grep -E "RuntimeDirectory|GEM_HOME|GEM_PATH|ExecStart" /home/tester/jail/etc/systemd/system/citri-server.service
echo "--- catalog seeded:"
ls /home/tester/.config/citri-server/
echo "--- serve (autoup mock):"
citri-control serve --conf "$CONF" > /home/tester/serve.log 2>&1 &
sleep 4
cat /home/tester/serve.log
cat /home/tester/citri/logs/engine-mock.log 2>/dev/null || echo "(no engine log)"
ruby /w/smoke.rb 18080 testkey123
EOS
echo "run done"
```

Appels par image (docker run, workspace monté sur /w) :

```bash
# ruby:3.3 (gate) — rien à installer
docker run --rm -v "$PWD":/w -w /w ruby:3.3 bash -c 'bash /w/run_image.sh'
# ruby:3.4 — idem
docker run --rm -v "$PWD":/w -w /w ruby:3.4 bash -c 'bash /w/run_image.sh'
# fedora:40 — su absent de l'image de base (util-linux-user)
docker run --rm -e DISTRO_PKGS="dnf install -y -q ruby util-linux-user bash" \
  -v "$PWD":/w -w /w fedora:40 bash -c 'bash /w/run_image.sh'
# ubuntu:24.04 — GEM_HOME system -> --user-install requis
docker run --rm -e USER_INSTALL=--user-install \
  -e DISTRO_PKGS="apt-get update -qq && apt-get install -y -qq ruby bash >/dev/null" \
  -v "$PWD":/w -w /w ubuntu:24.04 bash -c 'bash /w/run_image.sh'
# alpine:3.20 — musl, pas de bash de base, adduser au lieu de useradd
docker run --rm -e DISTRO_PKGS="apk add --no-cache ruby" -e SHELL=/bin/sh \
  -v "$PWD":/w -w /w alpine:3.20 sh -c 'apk add --no-cache bash >/dev/null 2>&1; bash /w/run_image.sh'
```

### 3.2 Smoke stdlib (pur ruby, aucune dépendance)

```ruby
#!/usr/bin/env ruby
# smoke.rb — checks HTTP contre le serve local. Usage: ruby smoke.rb <port> <api_key>
require 'net/http'
require 'json'

port = ARGV[0].to_i
key = ARGV[1].to_s
$failures = 0

def req(port, method, path, headers = {}, body = nil)
  uri = URI("http://127.0.0.1:#{port}#{path}")
  klass = { 'GET' => Net::HTTP::Get, 'POST' => Net::HTTP::Post }[method]
  r = klass.new(uri)
  headers.each { |k, v| r[k] = v }
  r.body = body if body
  Net::HTTP.start(uri.host, uri.port) { |http| http.request(r) }
end

def check(port, method, path, expected, headers = {}, body = nil)
  res = req(port, method, path, headers, body)
  ok = res.code == expected
  $failures += 1 unless ok
  puts "#{ok ? 'PASS' : 'FAIL'} #{method} #{path} -> #{res.code} (expect #{expected})"
  res
end

bearer = { 'Authorization' => "Bearer #{key}" }
check(port, 'GET', '/monitor', '401')                       # dashboard: cookie ou Bearer
check(port, 'GET', '/monitor', '200', bearer)
check(port, 'GET', '/metrics', '401')                       # dashboard: idem
check(port, 'GET', '/v1/models', '200')                     # API: peer loopback exempt
check(port, 'GET', '/v1/models', '200', bearer)
res = check(port, 'POST', '/v1/chat/completions', '200',
            bearer.merge('Content-Type' => 'application/json'),
            JSON.generate(model: 'Qwen4/RX7900XTX', messages: [{ role: 'user', content: 'hi' }]))
puts "     chat body: #{res.body[0, 90]}"
res = check(port, 'GET', '/metrics', '200', bearer)         # relayé au mock engine
puts "     metrics body: #{res.body[0, 90]}"
res = check(port, 'GET', '/control/status', '200', bearer)
puts "     status body: #{res.body[0, 240]}"
check(port, 'GET', '/nope', '401')

exit($failures.zero? ? 0 : 1)
```

Par distro, ce qui change :
- **paquets** : `apk add ruby bash` (alpine) / `dnf install ruby util-linux-user bash` (fedora) / `apt-get install ruby bash` (ubuntu) / rien (ruby:3.x).
- **gems user-local** : layout `$GEMDIR/bin` (ruby images) vs `~/bin` (fedora/ubuntu distro ruby) — le PATH ajoute les deux.
- **encoding** : fedora US-ASCII → mock ASCII-only (fait) ; les autres sont UTF-8.
- **gcc/make** : jamais requis (zéro c-ext, §0). Fedora/ubuntu les ont par défaut via build-essential ; alpine n'en a pas et n'en a pas besoin.
- **chemin ruby** : `RbConfig.ruby` est résolu par l'installer (`ruby_bin` du template) — aucune adaptation manuelle.

## 4. Résultats réels des runs (2026-12-25, container jetable)

Chaque image a passé la séquence complète : install gem → render units (grep)
→ serve avec mock engine (autoup) → smoke. Smoke = 9 checks :

| Check | Attendu | Observé (5 images) |
|---|---|---|
| `GET /monitor` sans auth | 401 | 401 ✅ (dashboard surface: cookie ou Bearer) |
| `GET /monitor` Bearer | 200 | 200 ✅ |
| `GET /metrics` sans auth | 401 | 401 ✅ |
| `GET /v1/models` sans auth | 200 | 200 ✅ (API surface: peer loopback exempt) |
| `GET /v1/models` Bearer | 200 | 200 ✅ |
| `POST /v1/chat/completions` Bearer | 200 | 200 ✅ body mock `chat.completion` |
| `GET /metrics` Bearer | 200 | 200 ✅ relayé au mock engine |
| `GET /control/status` Bearer | 200 | 200 ✅ (backends qwen4/muse inactive — mock pas dans l'allowlist démon, §2) |
| `GET /nope` sans auth | 401 | 401 ✅ |

Preuves par image (logs bruts des runs, résumés) :
- `ruby:3.3` : 9/9 PASS, `citri-control installed`, unit grep OK, mock child
  `Rackup::Handler::WEBrick::Server#start: pid=... port=43xxx`.
- `ruby:3.4` : 9/9 PASS, idem.
- `fedora:40` : 9/9 PASS après fix encoding (mock ASCII) + util-linux-user.
- `ubuntu:24.04` : 9/9 PASS après `--user-install`.
- `alpine:3.20` : 9/9 PASS, musl, sans gcc/make.

Échecs documentés (livrables, précédent T10) :
1. ubuntu : `Gem::FilePermissionError` (GEM_HOME system) → fix `--user-install`.
2. fedora : `invalid byte sequence in US-ASCII` au spawn du mock → fix mock ASCII-only.
3. fedora : `su: command not found` → `util-linux-user`.
4. alpine : `bash: not found` / `useradd` absent → `apk add bash` + `adduser -D`.
5. **Bug prod réel** : autoup thread mort (`private method 'warn' called for IO`) → fix control.rb (adaptateur stderr).

## 5. Ce que le container ne couvre PAS (inchangé vs Phase 5)

- Le vrai moteur Qwen4 (pas de GPU) — le mock valide le FLUX, pas le modèle.
- Le démarrage systemd réel (pas de systemd en container) — render par grep.
- Les chemins réels de prod (jail `--root`, conf root-owned) — le run utilise
  un jail de test.

## 6. Gate Ruby (rejoué après les changements)

```bash
docker run --rm -v "$PWD":/w -w /w ruby:3.3 bash -lc \
  "gem install minitest:5.25.5 rake rack rackup webrick --no-document -q && rake test"
```

Résultat réel : **334 runs, 2023 assertions, 0 failures, 0 errors, 0 skips**
(baseline 329/2008 + 5 tests mock engine + assertions du fix autoup).
Frontend inchangé (aucune surface frontend touchée ; le build committed est
copié du checkout principal pour les tests, non committé — gitignored).