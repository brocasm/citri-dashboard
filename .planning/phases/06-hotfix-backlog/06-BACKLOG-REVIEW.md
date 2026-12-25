# 06-BACKLOG-REVIEW — revue T4–T10 (HF14/15/16/18/19/17/21) vs code

- Date : 2026-12-24 · Auteur : agent de revue (lecture seule, aucun code modifié)
- Base : `dev @ 7e316c4` (merge HF12) · baseline gate Docker ruby:3.3 : 293 runs / 1883 assertions
- Champ : T4–T10 du `06-PLAN.md`. Vérification : fichiers/lines cités lus intégralement ;
  commandes de vérification exécutées, sorties réelles rapportées.
- Conventions : `L<n>` = ligne dans le fichier cité. **BLOCK** = corriger la spec avant
  dispatch (l'enfant coderait contre une hypothèse fausse). NIT = à ajuster sans re-planifier.

---

## T4 — HF14 : settings busy_strict + auto_switch (R-26)

**Verdict : À CORRIGER** (la spec est réaliste, mais 2 hypothèses bloquantes à arbitrer avant dispatch)

Vérifié dans le code :

- `lib/citri/router.rb` L62 : le dispatch ne connaît que `/control/status` et `/control/action`.
  **Il n'existe aucun endpoint `/control/settings`** (grep `control/settings` sur lib/ + test/ +
  frontend/src : 0 résultat). Il faut l'ajouter dans `Server#call` (router.rb L62) — un `path ==
  '/control/settings'` de plus, GET → lire l'état, PUT → modifier.
- `lib/citri/router.rb` L38 : `@busy_strict` est écrit une seule fois dans `initialize`.
  Changement à chaud = `attr_accessor :busy_strict` (ou `attr_writer`) + `/control/settings`
  dans le même fichier. Trois lignes, pas de refonte.
- `CITRI_AUTO_SWITCH` : accepté par `Config` (config.rb L27 OPTIONAL) et écrit vide par
  l'installer (control.rb L1107), mais **consommé nulle part dans lib/** (grep AUTO_SWITCH :
  2 occurrences, toutes déclaratives). Un toggle auto_switch aujourd'hui ne changerait
  **rien au comportement** : le toggle frontend serait un mensonge visuel.
- Persistance conf : `Config.load` (config.rb) lit strictement, **aucun writer n'existe**.
  Il faut un mini-writer (~15 lignes : lire le fichier, remplacer/insérer la ligne
  `KEY='true'`, réécrire atomiquement) + garder la forme quote simple reconnue par le parser.
  Attention : le conf est root-écrit (P5-D7/R-21) et contient `CITRI_API_KEY` — ne pas
  réordonner ni citer différemment les autres lignes.
- Câblage runtime : `build_router` (control.rb L773) crée le `Server` ; `serve` garde le
  scope → passer le `Server` (ou un petit Settings object) au handler `/control/settings`
  du côté DaemonBridge est direct.

Arbitrages PO demandés avant dispatch :

1. **auto_switch** : (a) implémenter aussi la logique de switch automatique dans
   `completions` (router.rb L159-181, le squelette `backend_for`/fallback existe déjà, ça
   reste ~20 lignes) ; ou (b) livrer le toggle désactivé avec tooltip "non implémenté" ;
   ou (c) sortir auto_switch de HF14 et en faire une issue à part. Recommandation : (c) ou
   (a) — (b) laisse un toggle fantôme.
2. **Écriture conf depuis le daemon** : le fichier conf appartient à root ; écrire à chaud
   depuis le serveur suppose que le process a le droit. Si le serveur tourne non-root,
   la persistance échouera en prod → prévoir la réponse (droits, ou persist différé par
   l'installer, ou refusal propre avec code erreur).
3. `busy_strict` étant déjà câblé via conf (`control.rb` `build_router`, fetch
   `CITRI_BUSY_STRICT` == 'true'), la spec GET/PUT est correcte ; ajouter un test "PUT
   puis GET renvoie la nouvelle valeur, GET sans token → 401, PUT sans content-type JSON
   → 415" sur le modèle de `/control/action` (router.rb L92-118).

Ponytail minimal : endpoint `/control/settings` dans router.rb (route + 10 lignes),
`attr_accessor :busy_strict`, writer conf ~15 lignes dans config.rb, 2 toggles dans
ControlsView.svelte (le composant Switch bits-ui existe déjà, LiveView L114-120 en a un).
Pas de couche Settings abstraite.

---

## T5 — HF15 : controls IP/port/requêtes/uptime (R-27)

**Verdict : À CORRIGER** (2 hypothèses fausses dans la spec ; le reste est OK)

Vérifié dans le code :

- La spec dit « `supervisor.status` expose déjà pid/port/state ». Vrai : `Router::Supervisor`
  (supervisor.rb L65 : `entry = {ru:, models:, pid:, port:, state:, attempts:, log:}` ;
  L120 `def status(backend)` → dup sous mutex ; L128 `def statuses`). OK.
- La spec dit « extension du payload `/control/status` backends[] » — **mais le payload
  `/control/status` n'est pas construit par le supervisor**. Chaîne réelle :
  router.rb L102 `@control.call('status', nil, nil)` → DaemonBridge (control.rb L857,
  exchange L884) → daemon `status_reply` (control.rb L228-237) qui construit
  `backends` via `BACKENDS.map` + `runner_state(unit)` (L239) = `@runner.is_active(unit)`
  → **une string 'active'/'inactive'/'unknown' uniquement**. `pid/port/uptime` ne
  transitent nulle part aujourd'hui : `SupervisorRunner` (control.rb L794-843) n'expose
  que `is_active`/`apply`/`reset_failed`, et `is_active` n'appelle pas `supervisor.status`.
  **Il faut un chemin de données nouveau** : soit (a) `SupervisorRunner` gagne une méthode
  `detail(unit)` qui appelle `@supervisor.status(backend_of(unit))` et le daemon enrichit
  `status_reply`, soit (b) `/control/status` (route HTTP) est enrichi directement côté
  Router::Server qui tient `@supervisor` (router.rb L32). Option (b) = moins de couches
  (le frontend appelle `/control/status` via le core controls.js) ; mais l'audit et le
  pattern busy/confirm passent par le daemon… les deux valables, PO/enfant arbitre —
  documenter le choix dans le plan.
- **Uptime** : n'existe pas. `spawn_with_retry` (supervisor.rb L180-200) pose
  `entry[:pid]`, `entry[:port]`, `entry[:state]` sous mutex mais **pas de `started_at`**.
  Fix : `entry[:started_at] = @clock.call` quand `entry[:state] = 'ready'` (L19) ;
  `status`/`statuses` dup la table → uptime dérivé côté consommateur. Trivial grâce au
  `clock` injectable (déjà présent, défaut `-> { Time.now.to_i }`).
- **Compteur de requêtes par backend** : n'existe pas non plus. Le `Recorder`
  (dashboard/recorder.rb) tient un `@totals` global (L67, L285 `@totals[:requests] += 1`)
  — **pas par backend** (grep `backend` dans recorder.rb : 0 hit). Deux options :
  (a) compteur dans le supervisor (incrément dans `completions` quand `backend_for(model)`
  a routé vers ce backend — mais alors les requêtes servies par fallback ne comptent pour
  aucun backend nommé : définir la sémantique) ; (b) côté Recorder si le snapshot connaît
  le backend (il ne le connaît pas aujourd'hui). **C'est le point le moins défini de la
  spec** : PO doit arbitrer « requêtes traitées » = (i) toutes les requêtes qui sont
  passées par ce backend via routing explicite, ou (ii) part de requêtes servies pendant
  que ce backend était mounted. (i) est honnête et ~5 lignes dans `completions`.
- IP locale 127.0.0.1 : constant, dérivé de `spawn_child` (supervisor.rb L247 :
  `['rackup', '-s', 'webrick', '-o', '127.0.0.1', ...]`) — rien à instrumenter, affichage
  frontend pur.

Ponytail minimal : `started_at` dans supervisor.rb (1 ligne), compteur par backend (2-3
lignes dans `completions` + entry), enrichissement du payload status via l'option (b)
(une méthode `detail(unit)` + 10 lignes dans `status_reply`), tableau frontend dans
ControlsView.svelte (le composant table existe déjà, L269-286). Le « 2e process » n'est
PAS requis ici — ne pas confondre avec HF16.

---

## T6 — HF16 : refacto dashboard Live (R-28)

**Verdict : VALIDE** (la demande est cohérente avec le code ; livrable = rapport +
propositions, pas de commit — conforme à la gate PO « validation visuelle avant implémentation »)

Vérifié dans le code :

- Cartes multi-valeurs : LiveView.svelte L70-107 (9 cartes). Plusieurs cartes font déjà
  « mean · p95 » / « mean · last » (L85 Wall time, L89 Decode tok/s, L93 Prompt tok/s) en
  une seule ligne `wrap num`. Le besoin PO « hiérarchie visuelle claire (valeur principale
  + secondaire) » est donc un restylage CSS/typographie, pas un ajout de données.
  `StatsView.svelte` a déjà la table mean/median/p95/min/max/n comme pattern de référence.
- « RAM dashboard (2e process) » : **point de données inexistant aujourd'hui**.
  `read_system_memory` (recorder.rb) lit `/proc/self/status` VmRSS du process qui héberge
  le Recorder = le serveur router/dashboard (un seul process : `serve` construit router +
  server dans le même processus, control.rb L542+ ; la page dashboard est du SvelteKit
  statique servi par ce même process). Il n'y a **pas de 2e process mesurable côté
  serveur**. L'enfant ne peut pas inventer cette donnée : PO doit arbitrer (a) supprimer
  cette ligne de la demande, (b) mesurer un process bien identifié (lequel ?), ou (c)
  mesurer le RSS côté navigateur (impossible proprement). Recommandation : (a) — la
  carte « Engine process RAM » existe déjà (LiveView L103-106) et couvre l'info utile.
- Livrable conforme : rapport critique + propositions + screenshots, validation PO
  avant implémentation (06-PLAN L32). Bien.

Ponytail : le rapport peut se limiter à (1) proposition de hiérarchie carte
(valeur principale grande, secondaires en `side-line` — pattern existant dans le code),
(2) décision RAM 2e process, (3) screenshots light/dark + busy. Pas besoin d'un
framework de design tokens neuf ; le design system Blueprint Signal est déjà en place.

---

## T7 — HF18 : WIP panel pieces→tokens + phase color (R-29)

**Verdict : VALIDE, avec une correction de cause** (le point 1 est exact ; le point 2
est incomplet — voir ci-dessous — mais la spec prévoit déjà « juice/peel », donc le fix
demandé couvre le vrai problème)

Vérifié dans le code :

1. **"pieces" → "tokens"** : exact. 3 endroits, pas 1 :
   - `LiveView.svelte` L155 : `suffix={` pieces / ${EM_DASH}`}` (le backlog dit L160 —
     L155 dans la version actuelle ; l'enfant doit greper, pas se fier au numéro).
   - `derive.js` `decodeInfo` L61 : `text: "… pieces / …"` et L64 : `aria: "… pieces,
     percentage unavailable"`. **L'aria-texte doit être changé aussi** (accessibilité),
     sinon le texte visible et l'annoncé divergent.
   - `progressbarAttrs` (derive.js L317+) copie `dec.aria` pour decode — automatiquement
     corrigé par (2) mais à vérifier en test.
2. **Couleur de phase** : la cause citée est partiellement fausse. Citron.svelte **reçoit
   bien** `phaseColor` et pose `style={`--citron-juice: ${phaseColor}`}` sur le root svg
   (L27). La couleur du jus **suit déjà** thinking→warning / writing→success.
   Le vrai résidu :
   - `.lemon` L64 : `--citron-peel: var(--juice)` hardcodé (la peel ne suit pas la phase).
   - `.lemon` L65 : `--citron-juice-dark: var(--warning)` hardcodé (la vague sombre
     `juice-dark`, L70, reste jaune-warning quel que soit la phase ; sur un fond
     thinking=warning les deux vagues se confondent → c'est ça qui tue probablement le
     contraste que le PO voit sur son screenshot).
   - Fix minimal : dériver `--citron-peel` et `--citron-juice-dark` de `phaseColor` aussi
     (variante sombre = une couleur calculée ou deux props supplémentaires).
   **Action PO/enfant : reproduire d'abord visuellement** (screenshot busy thinking vs
   writing, light et dark) pour confirmer que le résidu peel/juice-dark suffit — le
   backlog prévoit déjà « ou ajouter des couleurs distinctes par phase », la spec reste
   applicable. L'assertion « la phaseColor n'est pas appliquée visuellement » du backlog
   doit être retirée (elle est fausse pour le jus).

Ponytail : 2 fichiers (LiveView.svelte, Citron.svelte) + derive.js pour l'aria. Pas de
refonte de Citron ; garder la géométrie SVG intouchée (verbatim de référence).

---

## T8 — HF19 : stats abréviations Mio/Kio/Bio/Tio (R-30)

**Verdict : VALIDE** (le diagnostic de la spec est exact ; un choix de design à arbitrer)

Vérifié dans le code :

- `fmtCount` (derive.js L92-100 — grep L46-51 dans la copie) fait déjà `M/K`
  (`(n/1e6).toFixed(1)+'M'`, `(n/1e3).toFixed(1)+'K'`).
- `totalsView` (derive.js L223-233) : `total: fmtCount(total)` ; `prefilled`, `cached`,
  `decoded` → **`fmtInt`** (pleins chiffres, `toLocaleString('en-US')`, L87-91 copie).
  Diagnostic de la spec exact.
- Fix minimal : renommer les suffixes de `fmtCount` en Mio/Kio + ajouter Bio/Tio
  (1e9/1e12), puis remplacer `fmtInt` par `fmtCount` dans `totalsView` (3 lignes). C'est
  tout. **Question d'arbitrage PO** : `fmtInt` sert aussi `RequestsView` (L293-295 dans
  la copie : prompt/cached/output par requête) et `contextInfo` (L213) — la demande PO
  dit « stats », pas « détails par requête ». Limiter le changement à `totalsView` (et le
  total du cum-grid change de forme : passer de `1 234 567` à `1.2M` ≠ `"1.2Mio"`… le
  PO veut probablement `Mio` partout — le confirmer avec le screenshot).
- Attention : `Mio/Kio` sont des unités *binaires* (Mi = 2^20) ; les tokens sont comptés
  en base 10. Utiliser Mio pour 1e6 est techniquement faux mais conforme à l'usage
  français courant ; le PO a le droit de préférer `Mo`… mais sa demande dit
  explicitement Mio/Kio/Bio/Tio → suivre la demande, noter la nuance une fois.
- Commit atomique attendu `fix(ui): stats abbreviations Mio/Kio/Bio/Tio` : OK, c'est un
  diff de 1 fonction + 1 appel.

Ponytail : ne pas créer un `fmtBytes`/`fmtTokenCount` séparé — étendre `fmtCount`, un
seul formateur.

---

## T9 — HF17 : queue/pending requests (R-31)

**Verdict : VALIDE** (la spec liste les 2 options correctement ; c'est une investigation,
PO arbitre — conforme)

Vérifié dans le code :

- Le Recorder ne suit qu'**une requête active** : `@active` (recorder.rb L69, posé L193/
  L195, remis nil L294). Aucune notion de file/pending (grep `pending|queue` : rien).
  Exact.
- Côté routeur : `completions` (router.rb L159-181) est **synchronous forward** — le
  forward est bloquant dans le thread Rack. Un « pending » côté routeur signifierait
  compter les requêtes reçues dont le forward n'a pas commencé… mais comme il n'y a pas
  de queue applicative, la seule file réelle est celle du webrick/rack + de l'engine
  en amont. **Le point le plus honnête de la spec est donc l'option 2 (issue upstream
  citri-core pour `queue_length`)** : le nombre qui intéresse le PO (requests waiting in
  engine queue) n'est observable qu'à l'endroit où la queue existe réellement.
  L'option 1 (compter côté routeur) mesure « requêtes acceptées mais pas encore servies »
  — mesurable (~10 lignes : counter incrémenté à l'entrée de `completions`, décrémenté
  quand le forward est parti, exposé via `/metrics` ou un mini-endpoint), mais c'est une
  approximation de la file, pas la file.
- Livrable = investigation + proposition, implémentation seulement si PO valide : OK.

Ponytail : recommandation d'investigation — option 1 d'abord (5 lignes, mesure locale
utile immédiatement), issue upstream en parallèle ; si l'upstream livre `queue_length`,
l'option 1 peut être retirée. Ne pas construire d'abstraction « QueueMetrics ».

---

## T10 — HF21 : cookbook multi-distro + mock engine (R-32)

**Verdict : VALIDE** (spécification raisonnable ; 2 précautions à noter dans le plan)

Vérifié dans le code / le cookbook :

- Base prouvée : `05-CONTAINER-COOKBOOK.md` (ruby:3.4 + archlinux:base, séquence avec
  render grep + serve manuel + smoke 401/login//monitor//v1/models/Bearer chat) — la
  spec « systemd = render par grep + serve manuel » est exactement ce que le cookbook
  fait déjà (pas de systemd en container). Cohérent.
- Le code est compatible avec la contrainte musl/glibc : le serveur est rack/webrick pur
  Ruby (aucune extension native requise par `citri-server.gemspec` — vérifier que
  nokogiri etc. ne sont pas tirés transitivement par le Gemfile ; si oui, Alpine sera le
  point dur réel). **Action : l'enfant doit vérifier le gemspec/Gemfile avant d'écrire la
  matrice Alpine** (si zéro C-ext, Alpine devient l'image la plus facile).
- `ruby:3.3` vs `ruby:3.4` : la baseline gate actuelle est ruby:3.3 Docker — inclure les
  deux est pertinent ; fedora (dnf) et ubuntu (apt) ne sont que des variantes
  d'installation (apt/dnf + build-essential/gcc make pour les c-ext éventuelles).
- Mock engine : la spec liste les 3 routes utiles (/v1/models, /v1/chat/completions,
  /metrics) — c'est exactement ce que le routeur relaie (router.rb L59-61).
  Un script rack/sinatra d'une trentaine de lignes suffit ; PAS de dépendance neue.

Précautions à noter dans le plan :
1. Alpine : si des c-ext s'avèrent nécessaires, ne pas « hacker » le cookbook — noter
   l'image comme « partiellement supportée » avec les paquets `apk` exacts et le résultat
   réel du run (le PO demande la validation par run réel : un échec documenté est un
   livrable valide).
2. fedora/ubuntu : le port de `spawn_child` (supervisor.rb L247 `rackup -s webrick`)
   suppose que `rackup` est dans le PATH — la différence entre distros est la
   configuration GEM_HOME/GEM_PATH (le cookbook le fait déjà pour archlinux, à adapter
   par distro).

Ponytail : un seul script de mock engine, un seul cookbook, la matrice = sections
markdown par image avec les 2-3 lignes qui changent (paquets + GEM_HOME) ; ne pas
générer 5 Dockerfiles.

---

## Résumé

| Tâche | Verdict | Bloquant avant dispatch |
|---|---|---|
| T4 HF14 | À CORRIGER | auto_switch n'est pas implémenté côté lib/ (toggle fantôme) ; writer conf (root) + chemin runtime `/control/settings` à préciser |
| T5 HF15 | À CORRIGER | pid/port n'arrivent pas dans `/control/status` aujourd'hui (chaîne daemon à ouvrir) ; uptime + compteur par backend à définir (sémantique du compteur) |
| T6 HF16 | VALIDE | « RAM 2e process » n'a pas de source de données — arbitrage PO (recommandation : supprimer) |
| T7 HF18 | VALIDE | retirer l'affirmation fausse « phaseColor non appliquée » ; le résidu réel = peel + juice-dark hardcodés ; changer "pieces" aussi dans decodeInfo (aria) |
| T8 HF19 | VALIDE | confirmer si `fmtInt` → `fmtCount` aussi pour RequestsView/contextInfo, ou seulement totalsView |
| T9 HF17 | VALIDE | investigation, PO arbitre (recommandation : option routeur ~10 lignes + issue upstream) |
| T10 HF21 | VALIDE | vérifier c-ext du Gemfile avant la matrice Alpine ; documenter les échecs de run comme livrables |

**Nettoyage de spec minimal avant dispatch :**

1. HF14 : arbitrer auto_switch (implémenter / toggle désactivé / issue séparée) + définir
   qui écrit le conf et avec quels droits.
2. HF15 : arbitrer la sémantique du compteur de requêtes et le chemin de données
   (supervisor → daemon → payload, ou enrichissement direct côté Router::Server).
3. HF16 : arbitrer « RAM 2e process » (recommandation : retirer de la demande).
4. HF18 : corriger la cause dans le backlog (peel/juice-dark, pas « juice hardcodé ») et
   ajouter decodeInfo/aria au champ du rename.
5. HF19 : confirmer le périmètre (totalsView seul, ou aussi les vues par requête).

Aucune des tâches ne nécessite de nouvelle dépendance ni de refonte architecturale :
les corrections restent dans les fichiers existants (router.rb, control.rb, config.rb,
supervisor.rb, recorder.rb, derive.js, LiveView.svelte, Citron.svelte, ControlsView.svelte,
05-CONTAINER-COOKBOOK.md).

---

## Vérifications exécutées (extraits réels)

- `git log --oneline -3` → `7e316c4 merge: hotfix 12 — header badges…` (base confirmée).
- `grep -rn "control/settings" lib/ test/ frontend/src` → **0 résultat** (endpoint absent).
- `grep -rn "AUTO_SWITCH" lib/` → 2 hits déclaratifs seulement (config.rb L27,
  control.rb L1107) : aucun consommateur.
- `grep -n "started_at" lib/citri/router/supervisor.rb` → 0 hit (uptime absent).
- `grep -n "backend" lib/citri/dashboard/recorder.rb` → 0 hit (compteur par backend absent).
- `grep -n "@active" lib/citri/dashboard/recorder.rb` → L69/193/195/294 (une requête
  active, pas de file).
- Router dispatch (router.rb L62) : `return control_route(env, path) if path ==
  '/control/status' || path == '/control/action'` — `/control/settings` absent.
- `status_reply` (control.rb L228-237) : backends = `{backend, unit, state, active}`
  via `runner_state` (string) — pid/port/uptime/compteur absents du payload daemon.
- Citron.svelte L27 : `style={`--citron-juice: ${phaseColor}`}` (le jus suit déjà la
  phase) ; L64-65 : `--citron-peel: var(--juice)` et `--citron-juice-dark: var(--warning)`
  hardcodés.
- derive.js : `fmtCount` M/K (L46-51 copie) ; `totalsView` L87-91 : prefilled/cached/
  decoded via `fmtInt` ; `decodeInfo` L61/L64 : "pieces" dans text et aria.
