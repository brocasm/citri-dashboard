---
phase: 05-routeur-unifie
status: researched
date: 2026-12-24
questions: [R-1, R-2, R-3, R-4, R-5, R-6]
requirements: [R-17, R-18, R-19, R-20, R-21, R-22]
repo: /root/workspace/citri-project/citri-dashboard
branch: dev
scope: "research only — no code modified, no commits"
---

# 05-RESEARCH.md — Phase 5 : Routeur unifié

Répond aux six questions ouvertes de `05-CONTEXT.md:55-62`. Les questions sont
notées **R-1..R-6** ici (comme dans le brief) ; ne pas les confondre avec les
exigences **R-17..R-22** du `ROADMAP.md:62-88`.

**Méthode / limites.** Lecture statique du dépôt (`lib/`, `examples/`, `test/`,
`exe/`), du moteur (`/root/workspace/citri-project/citri-core/lib/citri/`) et
sources primaires web. **Aucun shell, aucun Ruby n'a été exécuté dans cette
session** : tout ce qui est dynamique (port éphémère, timeouts) est marqué
`[ASSUMED]` et doit être smoke-testé en Docker `ruby:3.3` à la première tâche du
plan. Chaque affirmation factuelle porte `[VERIFIED: chemin:lignes]`,
`[CITED: url]` ou `[ASSUMED]`.

Fait majeur vérifié en amont : **le moteur émet déjà du SSE OpenAI conforme**,
donc le routeur relaie des octets, il ne fabrique rien (`citri-core`).

---

## R-1 — Extraire `MODELS` d'un `.ru` sans l'exécuter

**Recommandation : scan texte strict par regex sur la ligne d'assignation
(`MODELS = [ ... ]`), sans `eval`, sans `Ripper`.** 6 lignes de stdlib.

```ruby
# lib/citri/router/catalog.rb
def self.models_in(path)
  src = File.read(path)
  m = src.match(/^[ \t]*MODELS[ \t]*=[ \t]*\[(.*?)\]/m) or return nil
  body = m[1]
  raise "MODELS must not contain # or nested ] in #{path}" if body.include?('#')
  names = body.scan(/'([^']+)'|"([^"]+)"/).map { |a, b| a || b }
  names.empty? ? nil : names.uniq
end
```

Justification :

- **Le format est le nôtre** (D-1 verrouille `MODELS = [...]` dans le `.ru`,
  `05-CONTEXT.md:23-27`) : on n'a pas besoin d'un parseur Ruby général, seulement
  d'un lecteur de la forme qu'on impose. Le regex ancré `^[ \t]*MODELS` ne peut
  pas matcher un commentaire `# MODELS = ...` (le `#` casse l'ancre).
- **Coût.** 1 `File.read`, 1 regex, 1 `scan`, 1 `uniq`.
- **`eval` est exclu** : `05-CONTEXT.md:26` dit « parse en lecture seule » ; et
  charger un `.ru` exécuterait `abort "model not found"` / de vrais chargements
  de poids `[VERIFIED: examples/config_qwen4.ru:18-24]`.
- **Ripper rejeté.** `Ripper.sexp` ne s'exécute pas (donc sûr en principe), mais
  il faut parcourir l'AST à la main, gérer `tstring_content` + déséchappement, et
  l'AST d'un `config.ru` réel contient `method_add_arg`, `const_path_ref`, appels
  en `do`-block… ~20-25 lignes fragiles pour un gain nul sur un format qu'on
  écrit nous-mêmes. Ponytail : rung 6 (une regex) plutôt que rung « parseur ».
- **Fichier séparé rejeté** (`config_qwen4.models`) : contredit D-1
  (`05-CONTEXT.md:26`), et éclate la déclaration d'un backend sur deux fichiers
  qui doivent rester synchronisés.
- **Comparaison amont (llama.cpp router).** L'amont ne parse aucun code : il lit
  un fichier INI déclaratif `--models-preset PATH` = « path to INI file
  containing model presets for the router server (default: disabled) »
  `[CITED: https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md]`.
  Notre `.ru`-avec-liste-littérale est l'équivalent minimal de ce principe
  (déclaratif, jamais exécuté) sans ajouter un second fichier de conf.

Pièges :

1. `\].*?` non-greedy s'arrête au **premier** `]`. Donc `]` et `#` sont interdits
   dans la liste → validation explicite (le `raise` du snippet) plutôt qu'un
   mapping silencieusement faux.
2. `.ru` sans `MODELS` (`examples/config.ru`, `examples/config_dashboard.ru`) →
   backend simplement **non routable**, avec un `warn` au démarrage ; ce ne doit
   pas être une erreur fatale `[VERIFIED: examples/config_dashboard.ru:1-19]`.
3. Extraction faite au démarrage **et** à chaque (re)scan, pas au boot du moteur :
   aucun état à réconcilier avec un fichier modifié à chaud (`@catalog` dans un
   `Mutex`).

**Confiance : HIGH** sur la mécanique ; MEDIUM que le format reste sur une seule
ligne d'assignation (si un `.ru` multi-lignes avec commentaires devient
nécessaire : passer au parseur ligne-à-ligne sur 8 lignes, toujours sans AST).

---

## R-2 — Format exact de `MODELS` et alias

**Recommandation :** un tableau littéral de chaînes, une ligne, adjacent à
l'appel `Citri::Launcher.load_engine` existant ; **un `.ru` = une configuration
moteur** ; les alias du même modèle = plusieurs chaînes dans le même tableau ;
deux configurations différentes du **même `.gguf`** = **deux `.ru`**.

```ruby
# examples/config_qwen4.ru (à côté de Launcher.load_engine, après la const MODEL)
MODELS = ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b']      # 2 alias → même .gguf
```

```ruby
# examples/config_qwen4_lowctx.ru — même MODEL, ctx plus petit, autre alias
MODELS = ['qwen4-35b-fast']
```

Justification :

- Le routeur **n'a besoin que de `modèle → .ru`**. Il spawn le `.ru`, et le `.ru`
  garde tous les paramètres moteur (`model:`, `context_size:`, `draft:`,
  `cache_size:`) `[VERIFIED: examples/config_qwen4.ru:20-23]`. Aucun paramètre
  moteur ne doit donc migrer dans `MODELS` — sinon le routeur devrait re-rendre
  une conf, ce que D-1 exclut.
- « Plusieurs alias → même `.gguf` avec configs différentes »
  (`05-CONTEXT.md:25`) est satisfait par la composition : alias dans un tableau,
  configs dans des fichiers distincts. C'est aussi ce que fait l'amont : `-a,
  --alias STRING` = « set model name aliases, comma-separated (to be used by
  API) », plusieurs noms pour une instance
  `[CITED: https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md]`.
- Nom de backend = nom de fichier : `examples/config_qwen4.ru` → `qwen4`.
  Ce nom est déjà la clé de `Control::BACKENDS` (`control.rb:22`) et ce que le
  dashboard envoie dans `backend` `[VERIFIED: frontend/src/lib/controls.js:74-85]`
  → **aucun changement de contrat frontend**.
- Découverte : `Dir.glob(File.join(conf['CITRI_DIR'], 'examples', 'config_*.ru'))`.
  `CITRI_DIR` est déjà dans la conf d'install et déjà vérifié en égalité stricte
  par les lanceurs `[VERIFIED: lib/citri/dashboard/config.rb:13-14 ;
  examples/run_citri.sh:33-42]` → **pas de nouvelle clé de conf**.
- Le `model` annoncé par le moteur (`/v1/models`, `model_id`) vient du preset de
  l'engine, pas de `MODELS` `[VERIFIED: citri-core/lib/citri/open_ai.rb:154,160 ;
  examples/config_qwen4.ru:24]`. Donc `/v1/models` côté routeur = **union des
  `MODELS` découverts**, sans introspection des enfants (les enfants peuvent être
  éteints).

Pièges : matching `model` = **égalité exacte, sensible à la casse** (pas de glob,
pas de normalisation — ajout plus tard si besoin réel) ; dupliquer un alias dans
deux `.ru` = conflit, à détecter au scan et à refuser au démarrage (sinon routage
non déterministe selon l'ordre de `Dir.glob`, qui n'est pas garanti).

**Confiance : HIGH.**

---

## R-3 — Attribution de port et garde anti-race

**Recommandation : (a) réserver par `bind(:0)`, lire le port, fermer, spawner
l'enfant avec `-p <port>`, puis attendre la readiness par probe TCP, avec
**retry complet (nouveau port) si l'enfant meurt avant d'être prêt**.

```ruby
def self.reserve_port
  s = TCPServer.new('127.0.0.1', 0)   # 0 = port éphémère attribué par le noyau
  port = s.addr[1]
  s.close
  port
end
# [ASSUMED] port 0 => éphémère, lu via BasicSocket#addr[1] ; à smoke-tester.

3.times do
  port = reserve_port
  pid = Process.spawn('rackup', '-s', 'webrick', '-o', '127.0.0.1', '-p', port.to_s, ru,
                      out: '/dev/null', err: log_io, pgroup: true)
  break if wait_ready(pid, port, deadline: 600)   # poll TCP toutes les 0.5 s
  Process.kill('TERM', -pid) rescue nil ; Process.wait(pid) rescue nil
end
```

Pourquoi **pas (b) FD passé à l'enfant** : Ruby sait le faire (`Process.spawn`
accepte une clé fd entière et une valeur `n` = « Redirects to fd n in the parent
process ») `[CITED: https://docs.ruby-lang.org/en/3.3/Process.html#method-c-spawn]`,
mais l'enfant est `rackup` + un handler Rack, **qui crée lui-même son socket
d'écoute** ; consommer un socket d'écoute hérité exige un handler custom (boucle
`accept` maison) → des dizaines de lignes pour supprimer une fenêtre de quelques
millisecondes. Rejeté (ponytail).

Pourquoi **pas (c) l'enfant publie son port** : contredit D-5 (« le routeur
attribue le port », `05-CONTEXT.md:43-46`), exige un changement de code moteur +
un contrat de marqueur sur stdout/stderr, et `rackup -p 0` n'est pas un contrat
qu'on maîtrise.

**La race est réelle et connue** : bind → close → bind enfant est exactement
`common_http_get_free_port()` de llama.cpp, TOCTOU documentée et toujours ouverte
en amont, `[CITED: https://github.com/ggml-org/llama.cpp/issues/29815]` ; l'amont
l'assume (fenêtre faible, « un retry suffit »)
`[CITED: https://pinghaoyang.com.cn/articles/insights/posts/llama-cpp-router-model-lifecycle/]`.
Notre mitigation = le retry ci-dessus (~6 lignes), pas un mécanisme plus lourd.

Readiness — point important pour les gros modèles : les `config_*.ru`
**construisent l'engine (chargement des poids) avant que Rack ne bind**
`[VERIFIED: examples/config_qwen4.ru:20-27]`, donc le premier `accept` réussi peut
arriver **minutes** après le spawn (35B, 262k ctx). D'où : deadline généreuse
(600 s), poll 0.5 s, et **détection de mort précoce** via
`Process.waitpid(pid, Process::WNOHANG)` — l'engine fait `abort` si un `.gguf`
manque `[VERIFIED: examples/config_qwen4.ru:18-19]`, ce qui doit produire un
`engine_exited` clair, pas un timeout de 600 s.

Réconciliation du mapping après crash/relance : **une seule source de vérité**,
`@engines[backend] = {ru:, models:, pid:, port:, state:}` sous `@mutex` (le mutex
des actions de mutation, `control.rb:240-248`) ; `status` renvoie une copie ; le
port est **réattribué à chaque (re)start**, jamais mis en cache entre deux vies
du processus. Relance auto (D-3) : thread superviseur qui `Process.wait2` puis
respawn avec un backoff (ex. 2 s, 5 s, 10 s, max 3 essais) pour éviter une boucle
de respawn sur un `.gguf` manquant.

Pièges : épingler le handler (`-s webrick`) — `rackup` sans `-s` choisit le
premier handler disponible (puma/falcon/webrick), donc le comportement SSE et la
readiness varieraient d'une machine à l'autre ; le lanceur dashboard le fait déjà
`[VERIFIED: examples/run_dashboard.sh:29]`, les `run_citri.sh` non
`[VERIFIED: examples/run_citri.sh:70]`. Le port doit être passé **en argument**
(`-p`), pas en ENV (incident
Phase 2/4 : « pas de variable d'environnement », `05-CONTEXT.md:30-32`) ;
`Process.spawn` ferme par défaut les fd non redirigés (`close_others: true`),
donc pas d'héritage accidentel du socket public `[ASSUMED]` ; `Errno::EADDRINUSE`
est l'erreur à catcher côté enfant, et un enfant qui meurt avec ce code doit être
retenté, pas rapporté comme `failed`.

**Confiance : HIGH** sur le mécanisme ; **MEDIUM** sur les valeurs numériques
(deadline readiness, backoff) → à calibrer sur `cachyos-ia` au verify.

---

## R-4 — Forwarding du streaming OpenAI (SSE)

**Recommandation : relais octet-pour-octet du patron `Proxy#stream`, avec deux
chemins distincts — bufferisé pour `stream:false`, streaming pour `stream:true`.**

Ce que le moteur émet **exactement** (source primaire `citri-core`) :

| Élément | Trace |
| --- | --- |
| Réponse : `200`, `content-type: text/event-stream`, `cache-control: no-cache`, **pas** de `content-length` | `[VERIFIED: citri-core/lib/citri/open_ai.rb:341]` |
| Première frame : `data: {...choices:[{delta:{role:"assistant"},index:0,finish_reason:null}]}\n\n` | `[VERIFIED: open_ai.rb:313 + 306-311]` |
| Frames de token : `data: {...,"choices":[{"delta":{"content":"…"}}]}\n\n` | `[VERIFIED: open_ai.rb:306-311, 322]` |
| Keepalive : `: keepalive\n\n` toutes les **1 s** (`KEEPALIVE_SECONDS = 1`) | `[VERIFIED: open_ai.rb:24, 303]` |
| Frame finale : `finish_reason` puis `data: [DONE]\n\n` | `[VERIFIED: open_ai.rb:331-333]` |
| `stream_options.include_usage` → frame `choices:[]` + `usage` avant `[DONE]` | `[VERIFIED: open_ai.rb:332]` |
| Erreur en cours de stream : `data: {"error":{...}}` puis `[DONE]` (pas de code HTTP d'erreur) | `[VERIFIED: open_ai.rb:325-329]` |
| Aucun `event:` nommé, aucun id → **pas de parsing SSE nécessaire** au routeur | `[VERIFIED: open_ai.rb:291-341]` |

Conséquences pour le routeur :

- **Aucune transformation.** Le routeur écrit les chunks tels quels ; il ne
  concatène pas, ne parse pas, ne re-frame pas.
- **Headers de réponse** : copier en stripant les hop-by-hop, exactement la liste
  existante `STRIP_RESPONSE_HEADERS` (dont `content-length` et
  `transfer-encoding`) `[VERIFIED: lib/citri/dashboard/proxy.rb:36-39]` ; laisser
  le serveur Rack choisir le chunked encoding. Reprendre
  `x-accel-buffering: no` (utile seulement derrière nginx, inoffensif)
  `[VERIFIED: proxy.rb:360-363]`.
- **`read_timeout`** : 60 s suffit pour un stream (keepalive à 1 s ⇒ jamais
  silencieux plus d'une seconde) ; `open_timeout` 5 s. Pour `stream:false`, il
  faut l'inverse : un `read_timeout` long (≥ 600 s ou 0) car une complétion
  non-streamée sur 262k ctx dure minutes ; le patron actuel (`read_timeout: 30`)
  ne convient qu'aux métriques `[VERIFIED: proxy.rb:41-44, 79-85]`.
- **Statut d'erreur** : impossible de relayer un code HTTP d'erreur amont une fois
  le corps commencé — c'est déjà la décision du Proxy (« 200 + SSE headers
  immediately; the upstream connection is opened inside the body »)
  `[VERIFIED: proxy.rb:355-366]`. Le moteur n'émet de toute façon des erreurs
  qu'en frames `data:` pour un stream. Pour `stream:false`, relayer le statut amont
  et remplacer tout `>= 500` par la forme unique `{"error":"engine unavailable"}`
  `[VERIFIED: proxy.rb:330-348]`.
- **Déconnexion client = annulation gratuite** : le moteur lève `Cancelled` sur
  `Errno::EPIPE`/`ECONNRESET`/`IOError` en écriture et arrête la génération
  `[VERIFIED: citri-core/lib/citri/open_ai.rb:294-298, 334-339]`. Donc côté
  routeur : sur écriture cassée vers le client, `http.finish` sur la connexion
  amont — et le GPU s'arrête tout seul. Pas de `Cancelled` à propager.
- **Suivi des connexions amont** : réutiliser le tableau `@upstreams` + mutex et
  `shutdown_resource!` pour fermer proprement à l'arrêt
  `[VERIFIED: proxy.rb:86-90, 288-297 ; lib/citri/dashboard/shutdown.rb:33-46]`.

Squelette (à adapter dans le routeur, pas à copier tel quel) :

```ruby
http = @http_factory.call('127.0.0.1', port)      # open 5 / read 60
body = Kernel.proc do |sink|                       # Kernel.proc : self non lié
  begin
    @upstreams_mutex.synchronize { @upstreams << http }
    req = Net::HTTP::Post.new(path); req['content-type'] = 'application/json'
    req.body = payload
    http.request(req) do |res|
      res.read_body { |chunk| sink.write(chunk); sink.flush if sink.respond_to?(:flush) }
    end
  rescue Errno::EPIPE, Errno::ECONNRESET, IOError
    nil                                            # client parti : on coupe l'amont
  ensure
    @upstreams_mutex.synchronize { @upstreams.delete(http) }
    http.finish if http.started?
    sink.close rescue nil
  end
end
```

**Confiance : HIGH** (émetteur et relais tous deux vérifiés en source).

---

## R-5 — Migration de `install.conf`

État vérifié : le lecteur est un allowlist strict de **7 clés** qui **rejette une
clé inconnue** (`config.rb:41-43`) et **exige les 7** (`config.rb:50-53`)
`[VERIFIED: config.rb:13-14, 41-53]` ; l'installeur écrit exactement ces 7 clés,
en `0644` `[VERIFIED: control.rb:749-768]` ; deux tests épinglent le contrat
(`assert_equal SEVEN, values.keys`) **et** l'invariant « la conf ne contient
jamais la valeur du token, seulement son chemin »
`[VERIFIED: test/config_test.rb:11-12, 47, 163-170]` ; les consommateurs bash
`source` le fichier `[VERIFIED: examples/run_citri.sh:38-42 ;
examples/run_dashboard.sh:20-27]`.

**Recommandation : clés optionnelles avec défauts sûrs ; jamais requises.**

1. `CITRI_AUTOUP_BACKENDS` — ajouté à `KEYS` (donc *connu*), **facultatif** :
   absent ⇒ `''` ⇒ aucun backend auto-démarré. `citri-control install` le
   réécrit (`CITRI_AUTOUP_BACKENDS='qwen4,muse'`) ; l'installeur refuse déjà
   guillemets et retours ligne dans les valeurs
   `[VERIFIED: control.rb:755-759]`, donc la parité `source` bash ↔ parse Ruby
   tient.
2. **Bearer token : ne pas ajouter `CITRI_BEARER_TOKEN` en valeur dans la conf.**
   La conf est en `0644` et son invariant — testé — est « aucun secret ici »
   (`control.rb:763`, `config_test.rb:163-170`). Réutiliser
   `CITRI_CONTROL_TOKEN_FILE` (fichier `0600`, lu **par requête**, comparaison à
   temps constant `[VERIFIED: control.rb:266-282 ; proxy.rb:212-216]`) comme
   **unique secret** pour l'API, `/dashboard*` et le socket unix. Si le PO tient à
   un secret distinct pour l'API : ajouter `CITRI_BEARER_TOKEN_FILE` (**un
   chemin**), pas la valeur — même motif, invariant préservé.
3. Le lecteur renvoie donc le hash 7 clés + `CITRI_AUTOUP_BACKENDS` (défaut `''`),
   et `Config.load` doit continuer à accepter une conf Phase 4 **sans** la
   nouvelle clé. Impact test : `assert_equal SEVEN, values.keys`
   (`config_test.rb:47, 73`) devient « les 7 + la clé optionnelle ».

Pourquoi optionnel et pas requis-avec-migration : l'ordre d'upgrade réel est
`gem install` (nouveau lecteur) **puis** `citri-control install` (nouvelle conf).
Entre les deux, une machine déjà installée doit continuer à démarrer ; rendre la
clé obligatoire casserait le dashboard et le routeur immédiatement après le
`gem install`, sans remède automatique. Ponytail : absent = désactivé, et
l'installeur idempotent ajoute la ligne à la réinstallation.

Piège de comportement à trancher (voir « Ce que planner doit trancher ») :
`CITRI_AUTOUP_BACKENDS` nomme des **backends**, pas des `.ru` — la résolution
passe par le catalogue R-2 ; un nom inconnu doit être un `warn` + skip (pas un
refus de démarrer, sinon un `.ru` renommé rend le routeur inbootstrapable).

**Confiance : HIGH** sur la mécanique et la compat Phase 4 ; **MEDIUM** sur la
forme du bearer (D-2 dit `CITRI_BEARER_TOKEN` inline, l'invariant 0644 dit
« chemin ») → décision PO/planner explicite requise.

---

## R-6 — Ce qui reste du control daemon Phase 2

### À reprendre tel quel (le contrat CLI ↔ démon ne bouge pas)

| Élément | Source | Pourquoi |
| --- | --- | --- |
| Serveur socket unix, `chmod 0600`, boucle `accept` non bloquante, thread par connexion | `control.rb:133-175` | rien à changer, testé (`test/control_test.rb`) |
| Une ligne JSON par requête, cap `MAX_LINE = 4096`, lecture bornée 2 s | `control.rb:28, 179-199, 253-263` | protocole existant |
| Token lu par requête + `OpenSSL.fixed_length_secure_compare` | `control.rb:266-282` | devient aussi le bearer HTTP (R-5) |
| Audit JSONL + anneau des 10 derniers + troncature 500 | `control.rb:454-514` | la traçabilité Phase 2 est conservée |
| Mutex `try_lock` → `code: "busy"` | `control.rb:240-248` | une action à la fois |
| Vocabulaire de codes d'erreur | `control.rb:29-31` | à étendre : `engine_exited`, `model_not_loaded`, `port_exhausted` |
| `Citri::Dashboard::Config` (7+1 clés) | `config.rb:24-56` | inchangé |
| Garde de temps (`ActionGuard`) | `control.rb:423-452` | voir ci-dessous, simplifiée |

### Ce qui disparaît

- `SystemctlRunner`, `SYSTEMCTL`, `SUDO`, `resolve_binaries!`, `reset_failed`
  `[VERIFIED: control.rb:22-114]` — plus de systemctl, plus de sudo.
- `lib/citri/dashboard/templates/citri-control.sudoers`, les unités
  `citri-qwen4/muse.service`, et la validation `visudo`
  `[VERIFIED: control.rb:673-845]` — archivés/supprimés (décision déjà actée,
  `05-CONTEXT.md:50-52`).
- `switch` par arrêt de toutes les autres unités actives
  `[VERIFIED: control.rb:352-366]` → devient `stop(<backend actif>)` +
  `start(<cible>)` sur les enfants.

### Ce qui reste, simplifié

`ActionGuard` n'a plus à tuer un `sudo` : l'opération bornée devient
« spawn + attente de readiness ». Garder la deadline (thread + `join(0.05)`), les
codes d'audit (`timeout`, `spawn_failed`) `[VERIFIED: control.rb:321-350]`, mais
remplacer le `kill_child` par un arrêt propre de l'engine (`TERM` au groupe,
cf. ci-dessous).

### Contrat minimal routeur ↔ `citri-control`

Même transport, même ligne JSON, mêmes règles de confirmation —

```
→ {"action":"status","token":"…"}
← {"ok":true,"busy":false,
   "backends":[{"backend":"qwen4","ru":"…/config_qwen4.ru",
                "models":["Qwen4 35B A3B GSQ-RCO","qwen4-35b"],
                "pid":4242,"port":41773,"state":"ready","active":true}],
   "recent":[ …10 dernières entrées d'audit… ]}

→ {"action":"start|stop|restart|switch","backend":"qwen4","confirm":true,"token":"…"}
← {"ok":true,"action":"start","backend":"qwen4","pid":4242,"port":41773,"duration_ms":8210}
← {"ok":false,"action":"start","backend":"qwen4","code":"engine_exited","error":"model not found: …"}
```

- `confirm: true` obligatoire pour `stop`/`restart`/`switch`, exactement comme
  aujourd'hui `[VERIFIED: control.rb:25, 235-238]` ; le frontend envoie déjà
  `{action, backend, confirm:true}` `[VERIFIED: frontend/src/lib/controls.js:74-85]`.
- `state` ∈ `stopped|starting|ready|failed|restarting` (remplace la chaîne
  systemd `active/failed`).
- **Le Proxy n'a rien à changer** : `/control/status` et `/control/action`
  restent tels quels `[VERIFIED: proxy.rb:107-108, 130-177]`.
- `exe/citri-control` reste un `require` + `Control.cli(ARGV)`
  `[VERIFIED: exe/citri-control:1-6]` ; `serve` devient le routeur monolithique
  (D-5/R-22), `install`/`remove` se réduisent à conf + token + unité optionnelle
  du **contrôleur seul**.

**Confiance : HIGH.**

---

## Patterns à réutiliser

| Pattern | Où | Usage Phase 5 |
| --- | --- | --- |
| `RackSupport::HostGuard` (`init_allowed_hosts` / `local_authority?`) | `proxy.rb:19, 45, 96-105` | le port 8080 reste public : garder la garde Host sur **toutes** les routes (API incluse), c'est la seule défense d'origine |
| Probe TCP court avec mémo | `proxy.rb:52-60, 272-286` | readiness des enfants + `publisher_reachable` |
| Relais bufferisé + strip hop-by-hop + forme d'erreur unique | `proxy.rb:315-348, 36-39` | `stream:false` (et `/v1/models` sans doute) |
| Relais streaming `res.read_body { write; flush }` + corps `Kernel.proc` | `proxy.rb:350-390` | `stream:true` (R-4) |
| Suivi/fermeture des connexions amont à l'arrêt | `proxy.rb:86-90, 288-297 ; shutdown.rb:14-46` | cascade propre |
| Transports `/control/*` (une requête → une ligne, mapping codes → HTTP, `bad_token` jamais renvoyé) | `proxy.rb:130-269` | inchangé |
| Parseur de conf sans eval, erreurs avec n° de ligne | `config.rb:24-56` | base du lecteur `MODELS` (même philosophie, R-1) |
| Audit JSONL + token constant-time + `busy` | `control.rb:240-282, 454-514` | R-6 |
| `Citri::Dashboard::Config.load` | `config.rb:24` | source unique des chemins + nouveaux réglages |

---

## Pièges communs

1. **Race de port (TOCTOU)** — bind(:0) → close → bind enfant. Réelle, connue
   (`llama.cpp#29815`), non éliminable sans FD passing ou handler custom :
   acceptée, couverte par un **retry** (R-3). Ne pas cacher l'échec derrière un
   timeout de 600 s : détecter la mort de l'enfant.
2. **Readiness lente mais légitime** — l'engine charge les poids **avant** de
   binder `[VERIFIED: examples/config_qwen4.ru:20-27]` : ne pas confondre
   « lent » et « mort » ; 600 s + `WNOHANG`.
3. **Buffering SSE** — ne jamais accumuler pour calculer un `content-length`, ne
   pas relayer `transfer-encoding` ni `content-length` amont, `flush` après chaque
   chunk, `x-accel-buffering: no` si un proxy tiers s'ajoute.
4. **`read_timeout` unique pour les deux modes** — 30 s (valeur Proxy actuelle)
   casse une complétion non-streamée ; 0 ou 600 s la casse en cas de moteur pendu ;
   il faut **deux** réglages (R-4).
5. **Engine qui abort au boot** (`.gguf` absent) —
   `[VERIFIED: examples/config_qwen4.ru:18-19]` : l'erreur doit remonter en
   `engine_exited` avec la queue du log, pas en timeout ni en `spawn_failed`
   générique. Et **pas de boucle de relance** sur cette cause (backoff + plafond).
6. **Cascade kill** — `Process.spawn(..., pgroup: true)` fait de l'enfant un leader
   de groupe (`[CITED: https://docs.ruby-lang.org/en/3.3/Process.html#method-c-spawn]`,
   options `:pgroup` / `:new_pgroup`), puis `Process.kill('TERM', -pid)` tue
   l'arbre ; trap `INT`/`TERM` + `at_exit` (patron `shutdown.rb:28-46`, mais **sans
   mutex dans le trap** : `ThreadError`). **Limite assumée** : un `SIGKILL` du
   routeur laisse des orphelins (aucun `PR_SET_PDEATHSIG` sans Fiddle) ; remède
   opérationnel : `status` liste les `pid`, et le supervisor peut refuser de
   démarrer si un processus `config_*.ru` orphelin (parent 1) est détecté.
7. **Zombies** — sans `Process.wait2`, chaque enfant mort reste zombie. Le thread
   superviseur doit **être** le seul `wait` (D-3) ; ne pas appeler `wait` dans les
   actions HTTP, sous peine de voler le statut du superviseur.
8. **Duplicata d'alias** entre deux `.ru` — routage non déterministe (ordre de
   `Dir.glob`) : refuser au démarrage.
9. **Le `.ru` n'est pas la conf du routeur** — ne jamais exécuter un `.ru` pour
   découvrir ses modèles (R-1) ; `abort` et chargements de poids s'exécuteraient.
10. **Ports aléatoires + `publisher_url` figée** — `CITRI_PUBLISHER_URL` pointe
    aujourd'hui `http://127.0.0.1:8080` `[VERIFIED: control.rb:751]` ; derrière le
    routeur, le Proxy doit viser le port **de l'engine actif**, donc cette valeur
    ne peut plus être statique → voir décisions ouvertes.

---

## Ce que planner doit trancher

1. **Bearer : chemin ou valeur ?** D-2 (`05-CONTEXT.md:32`) dit
   `CITRI_BEARER_TOKEN` ; l'invariant 0644 + le test `config_test.rb:163-170`
   disent « jamais de secret dans la conf ». Recommandation research : réutiliser
   `CITRI_CONTROL_TOKEN_FILE` (un seul secret), sinon `CITRI_BEARER_TOKEN_FILE`.
   **Décision PO.**
2. **Comportement sans token** au démarrage du routeur : refuser de démarrer
   (fail-closed) ou servir seulement en loopback sans auth ? Recommandation :
   fail-closed (le token existe déjà depuis Phase 2).
3. **`publisher_url` dynamique** : le Proxy doit viser le port de l'engine actif.
   Deux options minimales — (i) le routeur reconstruit le Proxy avec
   `publisher_url: "http://127.0.0.1:#{port}"` à chaque changement d'engine ;
   (ii) `Proxy.new(publisher_url: -> { … })` (lambda). (i) est la plus petite
   (une référence remplacée sous mutex), (ii) la plus propre. À trancher.
4. **Emplacement du code** : `lib/citri/router.rb` + `lib/citri/router/{catalog,
   supervisor,forwarder}.rb` (3-4 fichiers) vs un bloc dans `dashboard/proxy.rb`.
   Recommandation : fichier séparé, mais **pas** de nouvelle hiérarchie au-delà de
   `Citri::Router`.
5. **Sémantique `switch` vs `start`** : `switch` = stop de l'engine actif puis
   start de la cible (comportement Phase 2 conservé) ; `start` sur un autre
   backend alors qu'un engine tourne → 409 `busy` ou stop implicite ?
   Recommandation : `409` (explicite, le frontend a déjà les deux boutons).
6. **Fallback / auto-switch (R-20)** : la research ne les couvre pas (hors
   R-1..R-6) — le plan doit dire où vit le flag (`CITRI_AUTO_SWITCH` optionnel
   dans la conf ? default false) et qui décide : seul le dashboard peut
   l'activer (D-2 dit « si activé depuis le dashboard »).
7. **Check exécutable minimal** (règle ponytail) : deux tests, pas plus —
   (a) `models_in` sur une fixture `.ru` (1 ligne, 2 alias, 1 commentaire
   `# MODELS = …` juste au-dessus, et un `.ru` sans `MODELS` → `nil`) ;
   (b) en Docker `ruby:3.3` : `reserve_port` retourne un port dans
   `32768..60999` **et** `TCPServer.new('127.0.0.1', port)` réussit après la
   fermeture — c'est le seul point `[ASSUMED]` de ce document.
