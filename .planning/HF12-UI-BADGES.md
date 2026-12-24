# Hotfix 12 — Header badges alignment + phase badge parity

## Demande PO (2026-12-24)

### Problème 1: Badges header non alignés à droite
- Badge "LIVE (SSE)" et badge "IDLE" (ou "PREFILL", "DECODE") ne poussent pas à droite dans le header.
- Cause probable: `.head` est `display: flex` sans `justify-content` et le Theme button n'a pas `margin-left: auto`.
- Attendu: les badges à droite, alignés verticalement.

### Problème 2: Badge header ≠ badge carte (work in progress)
- Le header affiche un badge avec `STATE_VARIANT[live.state]` (idle=success, prefill=warning, decode=warning).
- La carte affiche un badge avec logique distincte: `live.busy ? 'warning' : 'success'` et texte `phaseBadge` (phaseLabel ou state selon busy).
- Résultat: les badges diffèrent alors qu'ils devraient être des copies.
- Attendu: même variante + même texte (copie du badge de la carte, pas de logique séparée).

## Fichiers touchés
- `frontend/src/routes/+page.svelte` (header badges placement)
- `frontend/src/lib/LiveView.svelte` (badge phase logic)
- `frontend/src/lib/derive.js` (STATE_VARIANT ou nouvelle fonction pour badge header)
- `frontend/src/app.css` (CSS header si nécessaire)

## TDD
- Test header: badges poussent à droite (`margin-left: auto` ou `justify-content: flex-end`).
- Test badge: header et carte affichent même variante et même texte.

## Dispatch
Attendre HF10 et HF11 avant dispatch (slot coding occupé).