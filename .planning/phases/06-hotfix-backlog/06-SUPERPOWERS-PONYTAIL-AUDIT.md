---
phase: 06-hotfix-backlog
type: audit
auditor: review-agent (superpowers + ponytail)
date: 2026-12-24
scope: T4–T10 de 06-PLAN.md (audit seule — aucune modification de code)
repo-state: dev @ 7e316c4 (arbre propre, 06-PLAN.md non tracké)
---

# Audit Superpowers + Ponytail — Phase 6, tâches T4–T10

Deux missions : (1) discipline superpowers (RED observable, vérification prouvée
avant complétion, étapes de pipeline manquantes) ; (2) échelle ponytail/YAGNI
(garder / réduire / fusionner / sauter, avec justification par marche).
**Aucune décision d'implémentation n'est prise ici — propositions only.**

---

## 0. Constat bloquant transversal : la baseline Docker est ROUGE

Le plan (06-PLAN.md L14) affiche **« baseline 293 runs/1883 assertions »** comme
base verte. Vérification réelle (gate exécuté deux fois par l'auditeur) :

```
docker run --rm -v "$PWD":/app -w /app ruby:3.3 \
  sh -c "bundle install --quiet && bundle exec rake test"
→ 298 runs, 1875 assertions, 3 failures, 0 errors, 0 skips   (1re exécution)
→ 298 runs, 1878 assertions, 2 failures                      (2e exécution)
```

**C'est faux sur les deux chiffres ET sur la couleur** : 298/1875 (pas 293/1883)
et la suite est rouge, pas verte. TDD RED→GREEN exige une baseline verte connue.

Échec stable (présent aux 2 runs), `test/control_test.rb` :

| Test | Assert | Rendu réel | Cause racine |
|---|---|---|---|
| `test_install_renders_systemd_unit_with_real_paths_gem_home_and_runtime_directory` (L947) | L954 `^ExecStart=\S*ruby \S+/bin/citri-control serve$` | `ExecStart=/usr/local/bin/ruby /bin/citri-control serve` | Le regex `\S+/bin/` exige des caractères avant `/bin` ; dans le conteneur le spec gem n'existe pas, `gem_base` retombe sur une base qui rend `%{bin_path}` = `/bin/citri-control` (control.rb L1050–1052) |
| `test_install_renders_openrc_script_when_service_openrc` (L959) | L966 `^command_args="\S+/bin/citri-control serve"$` | `command_args="/bin/citri-control serve"` | Même classe |

Ce sont des **asserts regex dépendants de l'environnement** (durcissement P5
hotfix 4/6) : ils décrivent le layout prod (gem user-local) et cassent dans le
gate. Ce n'est pas une régression template — c'est un bug du contrat
test/environnement du gate.

**Échec flaky** (1er run seulement) : `SseTest#test_body_exits_on_recorder_close`
— « body did not exit within 1s of close », timing-sensible.

**Fix minimal proposé (pas appliqué — audit)** : aligner les deux regex sur le
contrat réel du template, soit `(\S*/)?bin/citri-control serve` (une ligne
chacune), ou mieux : faire dériver l'attendu par le test des mêmes entrées que
control.rb (`gem_home`/`bin_path`) au lieu d'un regex figé. Chiffres L14 du plan
à corriger en 298/1875 après baseline verte. Le flaky SSE se note (budget 1 s
serré), sans blocage.

**Verdict : à traiter avant T1.** Sans baseline verte, aucun RED des tâches
suivantes n'est interprétable (on ne sait pas si un nouveau test rouge l'est
pour la bonne raison).

---

## Mission 1 — Superpowers, tâche par tâche (T4→T10)

Rappel : la règle TDD RED→GREEN existe globalement (plan L14) mais **aucune
tâche ne nomme son RED** : quel test, quel fichier, quel échec observable. De
même, la vérification avant complétion n'est spécifiée que comme gate final
(L71–72) et pas par tâche. Sont listés ci-dessous les artefacts minimaux qui
rendent chaque tâche conforme — pas plus.

### T4 — HF14 settings busy_strict + auto_switch (R-26)

**RED manquant.** Ancrages vérifiés : `lib/citri/dashboard/config.rb` L27
(`CITRI_API_KEY CITRI_BUSY_STRICT CITRI_AUTO_SWITCH CITRI_PORT` optionnels) ;
`lib/citri/router.rb` L28/L38/L165 câble busy_strict ; `control.rb` L786 lit
seulement `CITRI_BUSY_STRICT` — **auto_switch n'existe nulle part côté
runtime**. C'est le vrai risque de la tâche : « changement à chaud » d'auto_switch
n'a pas de point d'accroche existant.

- RED backend : `test/control_settings_test.rb` (ou section de control_test) —
  GET `/control/settings` → 404 aujourd'hui, assert 200+payload = rouge
  observable ; PUT busy_strict=true → `/control/status` le reflète ; PUT
  persiste dans server.conf.
- RED frontend : vitest sur le store toggle (pattern controls.svelte.js).
- Étape manquante : **discuss/research** sur la sémantique à chaud d'auto_switch
  (appliqué à la prochaine décision de switch ? immédiat ?). Une ligne de
  décision PO suffit, mais elle doit exister avant le code.
- Vérification prouvée : capture navigateur light/dark + toggle busy (gate L16
  s'applique, mais l'exiger comme artefact de la tâche, pas seulement du gate
  final).

### T5 — HF15 controls IP/port/requêtes/uptime (R-27)

**RED manquant + recherche incomplète.** Vérifié :
`lib/citri/router/supervisor.rb` `statuses` (L128–130) expose
`state/attempts/log/pid/port` — pas d'uptime, pas de compteur requêtes, pas
d'IP. Le plan dit « ajouter uptime (start time) + compteur requêtes par
backend » sans dire **où le compteur est incrémenté** (proxy ? recorder ?).
`recorder.rb` est déjà la source de stats : la recherche d'abord = « le recorder
compte-t-il déjà par backend ? » — si oui, la tâche se réduit à exposer.

- RED backend : test payload `/control/status` backends[] contient
  `uptime_s` + `requests` (rouge : champs absents).
- Artefact research : une note 5 lignes pointant l'endroit d'incrémentation.
- Vérification : capture navigateur de la ligne Controls enrichie (light/dark).

### T6 — HF16 refacto dashboard Live (R-28) — **demande PO explicite**

**Pipeline le plus incomplet, alors que c'est la tâche la plus risquée.** Le
plan exige bien le gate PO avant implémentation (L50), mais il manque les
artefacts intermédiaires d'ui-phase :

1. **discuss** : cadrage PO (cartes multi-valeurs : fusion ou split ?).
2. **research** : `impeccable context` + `ui-ux-pro-max` chargés dans la
   session enfant — obligatoire avant toute écriture UI.
3. **sketch/rapport critique** : screenshots avant + propositions layout →
   validation PO (c'est le livrable de la première moitié).
4. **Filet de test avant refacto** : la refacto LiveView sans tests composant
   (vitest sur derive/live) viole RED→GREEN — on refactorise du code non testé.
   Ajouter le filet AVANT de bouger le markup.
5. **verify** : captures light/dark/busy après, diff avant/après joint.

Ne pas supprimer (demande PO). Portée minimale : rapport critique + UNE
proposition de layout + carte RAM. Pas de refonte du design system.

### T7 — HF18 WIP pieces→tokens + phase color (R-29)

Deux petits changements, ancrages vérifiés :
`frontend/src/lib/LiveView.svelte` L155 suffixe « pieces / » (le plan dit L160 —
drift mineur à corriger au passage) ; `Citron.svelte` L27 applique déjà
`--citron-juice: ${phaseColor}` mais **la variante dark est hardcodée**
`--citron-juice-dark: var(--warning)` (L65) — c'est ça le vrai bug de couleur.

- RED : vitest sur le mapping thinking→warning / writing→success (derive), +
  capture navigateur light/dark pour la couleur (le CSS ne se teste pas en
  vitest — la capture EST la vérification).
- Le suffixe « pieces / » a un test existant à adapter (grep vitest).

### T8 — HF19 stats abréviations Mio/Kio/Bio/Tio (R-30)

Presque one-line, confirmé : `derive.js` L92 `fmtCount` fait déjà M/K (base
1000) ; prefilled/cached/decoded utilisent `fmtInt` (~L230–232).

- RED : vitest sur `fmtCount` étendu — **spécifier la base** : Mio/Kio = base
  1024 (binaires), fmtCount actuel est base 1000. Deux fonctions ou une option
  `base` ? Décision une ligne à figer dans le test (c'est LE piège de la tâche :
  M ≠ Mio).
- Diff minimal : étendre fmtCount (+ 3 call-sites swap). Rien d'autre.

### T9 — HF17 queue/pending (R-31)

La tâche est déjà une investigation (plan L60–61 : proposition → PO arbitre →
implémentation si validée). C'est conforme. Manque seulement :

- Artefact de sortie : note de recherche écrite (`.planning/.../research-hf17.md`)
  avec la trace du chemin requête dans le routeur + lien issue upstream — sinon
  l'arbitrage PO se fait sur du verbal.
- **Ponytail (mission 2) : sauter l'implémentation** tant que la validation n'a
  pas eu lieu. YAGNI sur une feature non arbitrée.

### T10 — HF21 cookbook multi-distro + mock engine (R-32)

Greenfield vérifié : **aucun répertoire cookbook n'existe** (docs/ n'a que les
upstream-*.md). Deux sous-livrables de nature différente :

- **Mock engine** (faux backend OpenAI en rack) : c'est un **multiplicateur de
  RED** pour tout le projet (proxy/router testables sans GPU). Le garder et le
  prioriser dans la tâche. RED : test d'intégration ruby qui boot le mock,
  passe une requête /v1/chat/completions à travers le routeur, assert réponse.
- **Matrice distros** : coût élevé (« run réel de chaque image »). Manque la
  recherche : quelles extensions natives dans le Gemfile craignent musl/alpine ?
  Artefact : script `cookbook/test-matrix.sh` (boucle docker) plutôt que 4
  procédures manuelles écrites à la main.
- **Ponytail (mission 2) : réduire la matrice** — debian-family (ruby:3.3 +
  ubuntu ≈ même layout) + fedora + alpine en dernier, ordonné par risque.
  Décider avec le PO si alpine entre dans la phase ou passe en suivi.

---

## Mission 2 — Verdicts ponytail (garder / réduire / fusionner / sauter)

Échelle : (1) besoin réel ? (2) déjà dans le code ? (3) stdlib ? (4) natif ?
(5) dépo déjà installée ? (6) une ligne ? (7) sinon minimum qui marche.
Jamais simplifier : validation aux frontières de confiance, a11y, demandes PO
explicites (HF16 est une demande PO — réduire, pas supprimer).

| Tâche | Verdict | Justification (marche) |
|---|---|---|
| T4 settings | **garder, réduire** | Besoin réel (toggles PO). Marche 2 : réutiliser le writer conf existant (config.rb) et le pattern `controls.svelte.js` — pas de classe SettingsStore, pas d'abstraction. Endpoint GET+PUT inline dans control.rb. |
| T5 IP/port/req/uptime | **garder, réduire** | Marche 2 : uptime = champ `started_at` dans l'entrée supervisor existante ; compteur = réutiliser recorder.rb s'il compte déjà (à vérifier en 10 min avant de coder). Payload = 3 champs, pas de nouveau module. IP locale = constante. |
| T6 refacto Live | **garder (demande PO), réduire la portée** | Ne pas supprimer — demande PO explicite (HF16). Portée minimale : rapport critique + 1 layout + carte RAM. Filet de tests avant refacto (non négociable). Pas de refonte design system, pas de nouvelle lib de composants. |
| T7 pieces→tokens | **garder** | ~2 diffs minuscules (suffixe + une var CSS dark). Fusion dans T6 seulement si le PO valide l'ordre (plan L77–79 le prévoit déjà). |
| T8 abréviations | **garder** | Le plus proche de one-line : étendre fmtCount + 3 call-sites. Seule vraie décision : base 1000 vs 1024, à figer dans le test RED. |
| T9 queue | **sauter l'impl, garder l'investigation** | Feature non arbitrée = YAGNI. Investigation (note écrite + trace routeur) seule jusqu'à validation PO. |
| T10 cookbook | **garder, réduire + réordonner** | Mock engine = haut levier (débloque des RED sans GPU) → en premier. Matrice distros : debian-family d'abord, alpine (musl, risque extensions natives) soumis au PO. Script de matrice plutôt que 4 procédures manuelles. |

Net ponytail : aucun ajout d'abstraction requis sur T4–T10 ; les risques sont
tous du côté « où s'accroche-t-on » (auto_switch runtime, compteur requêtes,
base Mio) et se règlent par une ligne de décision dans le RED, pas par du code
en plus.

---

## Synthèse classée (bloquant → nit)

1. **BLOQUANT** — Baseline gate ROUGE : 298 runs/1875 assertions/2 échecs
   stables (installer systemd + openrc, regex vs `%{bin_path}` sans préfixe
   dans le gate) + plan L14 affiche des chiffres faux (293/1883) et une
   baseline « verte ». Fix : 2 regex une-ligne (ou attendu dérivé), puis
   re-gate, puis corriger L14. Avant T1.
2. **BLOQUANT pour T4** — auto_switch n'a aucun point d'accroche runtime
   vérifié (control.rb L786 ne lit que CITRI_BUSY_STRICT) ; la décision de
   sémantique à chaud (discuss/research) doit précéder le code.
3. **MAJEUR** — Aucune tâche ne nomme son RED (fichier/test/échec observable).
   Ajouter la ligne RED par tâche dans 06-PLAN.md (T5 : payload test ; T7 :
   vitest mapping + capture couleur ; T8 : vitest fmtCount base figée ; T10 :
   intégration mock engine).
4. **MAJEUR (T6)** — Pipeline ui-phase incomplet : `impeccable context` +
   sketch/captures avant/après + **filet de tests avant refacto** absents du
   plan ; sans filet, le refacto viole la doctrine TDD du plan lui-même.
5. **MINEUR** — T9 : exiger la note de recherche écrite comme livrable.
6. **MINEUR** — T5 : 10 min de recherche recorder.rb avant de coder (peut
   réduire la tâche de moitié).
7. **NIT** — LiveView suffixe « pieces / » est à L155, plan dit L160 ; typo
   « absorbeb » plan L78.

---

## Limites de l'audit

- Gate Docker exécuté par l'auditeur (sorties réelles citées ci-dessus) ;
  re-exécution obligatoire par l'exécutant après tout fix.
- Pas de toolchain ruby locale (ruby/bundle absents) : tout passage par
  docker ruby:3.3 — conforme au gate du plan.
- Vitest non exécuté ici (audit seule) ; les RED frontend proposés sont à
  confirmer par l'exécutant dans le worktree de la tâche.
- Skills impeccable/ui-ux-pro-max : chargés pour l'évaluation des critères
  T3/T6 (contraste 4.5:1, a11y, feedback) — ils informent la portée T6 mais ne
  sont pas exécutables par l'auditeur (aucune écriture de code autorisée).
