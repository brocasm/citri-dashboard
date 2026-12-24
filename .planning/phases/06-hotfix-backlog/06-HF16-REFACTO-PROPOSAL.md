# HF16 — Refacto dashboard Live : proposition (PAS d'implémentation)

**Date**: 2026-12-24 · **Tâche**: GSD T6 Phase 6 — HF16 (R-28) · **Branche**: `feat/q-hf16` @ `86ddebd`
**Livrable**: rapport + propositions. **Aucun code frontend modifié.** Gate PO avant implémentation.
**Skills**: impeccable v4.10.0 (context chargé une fois) + ui-ux-pro-max (chargés).

---

## 1. Critique de l'état actuel (screenshots réels ci-dessous)

Captures obtenues via le **vrai harness visuel** (`test/support/visual_harness.rb`, Docker
ruby:3.3, état `writing`/busy, thème dark + light) — pas de mock HTML.

### Constats (hiérarchie, densité, typographie, couleurs)

1. **Pas de hiérarchie dans les cartes multi-valeurs.** Wall time, Decode tok/s, Prompt tok/s
   ([LiveView.svelte](../../frontend/src/lib/LiveView.svelte) L85/89/93) affichent
   `mean X · last/p95 Y` en une seule ligne 15px : la valeur *principale* (mean) et la
   *secondaire* (last/p95) ont le **même poids visuel**. L'œil ne sait pas quelle valeur
   lire en premier. C'est LE besoin PO n°1.
2. **La carte « Engine process RAM » est mal étiquetée (découverte capture).** Elle affiche
   `ram.process` = `snapshot.system.process_rss_kb` = `self_process_rss_kb` =
   **`/proc/self/status` VmRSS du process serveur** (router + dashboard + recorder, un seul
   process — [recorder.rb](../../lib/citri/dashboard/recorder.rb) L399-408, L40 `rss_kb: -> { self_process_rss_kb }`).
   Le capture harness le prouve : « Engine process RAM = 29 MiB » = le process Ruby du harness.
   **Il n'existe aucune mesure du process engine** (l'enfant engine est un process séparé
   spawné par le supervisor — [supervisor.rb](../../lib/citri/router/supervisor.rb) L199-204 —
   mais son RSS n'est jamais lu). La carte actuelle montre donc **déjà** la donnée
   « serveur » que le PO demande, sous un label trompeur.
3. **Densité**: 9 cartes `minmax(150px, 1fr)` → 7 par rangée à 1280px, 2 orphelines sur la
   2e rangée. Les cartes multi-valeurs débordent en 2-3 lignes (`wrap`) → hauteurs
   inégales, grille irrégulière.
4. **Typographie**: tout est 15px/600 (`.card .value`, app.css L87). Le `tok/s (live)` et le
   `cum-total` (22px/700) sont les seuls éléments mis en avant — cohérent avec le fait que
   tok/s live est LA métrique busy, mais les cartes stats restent plates.
5. **Couleurs**: palette Blueprint Signal correcte (cobalt, dark par défaut). Pas de
   problème de contraste constaté (labels `--muted` 10px uppercase lisibles dans les 2 thèmes).
   Aucune couleur ne hiérarchise les valeurs secondaires — tout est `--fg`.

### Verdict critique

Le design system est sain (tokens, badges, rails). Le problème est **structurel, pas
esthétique** : absence de hiérarchie valeur principale/secondaire + un label de carte
trompeur. Refonte complète non nécessaire (Ponytail respecté).

---

## 2. Propositions

### P1 — Hiérarchie cartes multi-valeurs (valeur principale grande + side-line)

Pattern déjà présent dans le code : `.cum-total` (22px/700) + `.side-line` (11px muted,
app.css L206/211) et la table StatsView comme référence de distribution. Proposition :

- nouvelle classe `.value.main` : **20px / 700** (entre `.value` 15px et `.cum-total` 22px),
  avec `<small>` 11px muted pour l'unité/qualificateur ;
- valeur secondaire en `.side-line` (11px `--muted`) sous la principale ;
- les cartes mono-valeur (Model, tok/s live, Drafts) gardent `.value` 15px — seule la
  hiérarchie des cartes *multi-valeurs* change.

Cartes concernées : **Wall time** (mean principal, last secondaire), **Decode tok/s**
(mean principal, p95 secondaire), **Prompt tok/s** (mean principal, last secondaire),
**RAM available** (available principal, % + total en side-line), **Requests kept**
(kept principal, total secondaire).

### P2 — Carte RAM : arbitrage PO tranché par la découverte (§1.2)

Le PO demande « carte RAM Dashboard+Router combined (VmRSS process serveur) ». **Cette
donnée existe déjà et est déjà affichée** — c'est la carte « Engine process RAM » actuelle,
mal étiquetée. Proposition retenue (conforme à l'arbitrage PO du 2026-12-24 et à la
recommandation T6) :

- **Renommer** la carte existante : `Engine process RAM` → **`Server RAM (dashboard+router)`**
  (ou `Router+Dashboard RAM`). Side-line : `VmRSS · même process`. **Zéro changement backend.**
- **Option B (hors périmètre, à noter pour le PO si la vraie RAM engine est voulue)** :
  le supervisor connaît le `pid` de l'enfant engine (supervisor.rb L199-204) ; mesurer
  `/proc/<pid>/status` VmRSS du child = ~10 lignes backend (recorder + snapshot) + carte.
  **Non proposé dans ce périmètre** (limites HF16 : hiérarchie + carte RAM + screenshots).

### P3 — Layout/grouping

- Grille conservée (`auto-fit minmax(150px,1fr)`) : avec les side-lines, les cartes
  multi-valeurs deviennent plus hautes mais plus courtes en largeur (plus de `wrap`) →
  rangées plus régulières. Pas de regroupement en sections : 10 cartes restent une grille
  plate, conforme au mode Operate (scanabilité).
- Ordre proposé inchangé ; la carte Server RAM placée **à côté** de l'ancienne carte
  (demande PO « ajouter carte à côté de Engine process RAM ») — en pratique elle REMPLACE
  celle-ci (P2), donc position identique, dernier rang.

---

## 3. Code proposé (Svelte/Tailwind) — PROPOSITION, non appliqué

### 3a. `app.css` — ajout (dans `@layer components`, après `.card .value`)

```css
  /* HF16: hiérarchie cartes multi-valeurs — valeur principale + side-line. */
  .card .value.main { font-size: 20px; font-weight: 700; line-height: 1.2; margin-top: 2px; }
  .card .value.main small { font-size: 11px; font-weight: 400; color: var(--muted); }
```

(`.side-line` existe déjà : app.css L211 — réutilisée telle quelle, aucun nouveau token.)

### 3b. `LiveView.svelte` — cartes refactorées (remplace L79-106)

```svelte
  <div class="card">
    <div class="label">Requests kept</div>
    <div class="value main num">{fmtInt(snapshot ? snapshot.requests_kept : null)} <small>/ {fmtInt(totals ? totals.requests : null)} kept</small></div>
  </div>
  <div class="card">
    <div class="label">Wall time</div>
    <div class="value main num">{agg(stats?.wall_s, 'mean', 2)} s <small>mean</small></div>
    <p class="side-line num">last {newest ? fmt(newest.duration_s, 2) : EM_DASH} s</p>
  </div>
  <div class="card">
    <div class="label">Decode tok/s</div>
    <div class="value main num">{agg(stats?.decode_tok_s, 'mean', 1)} <small>mean</small></div>
    <p class="side-line num">p95 {agg(stats?.decode_tok_s, 'p95', 1)} tok/s</p>
  </div>
  <div class="card">
    <div class="label">Prompt tok/s</div>
    <div class="value main num">{agg(stats?.prompt_tok_s, 'mean', 1)} <small>mean</small></div>
    <p class="side-line num">last {newest ? fmt(newest.prefill_tok_s, 1) : EM_DASH}</p>
  </div>
  <div class="card">
    <div class="label">Drafts (acc/offered)</div>
    <div class="value wrap num">{draftsView(totals)}</div>
  </div>
  <div class="card">
    <div class="label">RAM available</div>
    <div class="value main num">{ram.available} <small>{ram.percent}</small></div>
    <p class="side-line num">of {ram.total} total</p>
  </div>
  <div class="card">
    <div class="label">Server RAM (dashboard+router)</div>
    <div class="value main num">{ram.process} <small>VmRSS</small></div>
    <p class="side-line">router + dashboard, même process</p>
  </div>
```

Notes d'implémentation (si validé PO) :
- `ram.total` existe déjà dans `ramInfo` (derive.js L276) — pas de changement derive.js.
- Le libellé `Engine process RAM` disparaît ; aucune donnée backend ne change
  (`system.process_rss_kb` reste la source, c'est déjà le process serveur).
- `Model` et `tok/s (live)` inchangés (mono-valeur).
- Accessibilité : pas de changement (mêmes `label`/`value`, pas de couleur porteuse de sens).

---

## 4. Screenshots

### 4a. Captures RÉELLES du dashboard (harness visuel, état busy « writing », dark + light)

![Real dashboard dark busy](./real-dark-busy.png)
![Real dashboard light busy](./real-light-busy.png)

Preuves issues de ces captures :
- « Engine process RAM = 29 MiB » = process Ruby du harness (process serveur) → confirme §1.2.
- `system.process_rss_kb: 28276` kB ≈ 27.6 MiB dans `/metrics` → même valeur, source confirmée.
- Les 2 thèmes rendus correctement (dark par défaut, light via prefs).

### 4b. Preview avant/après (harness statique : vrai `app.css` compilé Tailwind v4 + markup réel des cartes)

![Preview avant/après dark](./dark-full.png)
![Preview avant/après light](./light-full.png)
![Preview après — cartes](./dark-after-cards.png)
![Preview busy state](./dark-busy-cards.png)

Méthode : `frontend/src/app.css` compilé avec Tailwind v4 oxide (build scratch, aucun fichier
source modifié), markup des cartes copié de LiveView.svelte, chromium headless local
(`/root/.cache/ms-playwright`). Les captures « réelles » (4a) utilisent le vrai build Svelte
servi par le harness — la 4b ne montre que la proposition de restylage.

---

## 5. Périmètre respecté (Ponytail)

- **Fait** : critique, hiérarchie cartes (P1), carte RAM (P2 rename, donnée existante),
  screenshots réels + preview, code proposé.
- **Sauté** : option RAM engine enfant (P2 option B, ~10 lignes backend) — à proposer au PO
  seulement si la vraie RAM engine est demandée ; regroupement en sections ; nouveau
  framework de design tokens (Blueprint Signal existant conservé).
- **Aucun code frontend modifié** dans le worktree (vérifié `git status` : que `.agents/`
  non suivi + build copié ignoré par gitignore).

## 6. Recommandation

Valider P1 + P2 (rename) → implémentation ~25 lignes (CSS + LiveView), tests existants
couvrent le rendu (pas de nouvelle logique). P2 option B : question ouverte au PO.