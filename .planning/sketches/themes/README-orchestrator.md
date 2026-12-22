# Free-form theme proposals — combo-orchestrator (2)

Derived from layout **A** (`002-live/index.html`, `003-requests/index.html`, `004-stats/index.html`) with structure, contract honesty, 9-state canned selector, persisted theme + "Juice drops" switches, keyboard tab semantics, reduced-motion handling and verbatim Lemon SVG geometry preserved. No production code touched; no commits.

## Summary table

| Directory / name | Visual direction (structural, not a hue tweak) | Serving URLs (HTTP on `0.0.0.0:8123` over `.planning/sketches`) |
|---|---|---|
| `orch-free-1/` — **Citrus Press** | **Editorial botanical print / ink-on-rag-paper ledger.** Serif masthead & body (`Iowan Old Style`/Georgia), monospaced tracked uppercase micro-labels, 0px square cards with 3px flat ink-offset shadows (`box-shadow: 3px 3px 0 var(--border)`), inverted-ink active tab, dashed specimen frame around the citron, warm sepia rules. Dark = roasted espresso; light = warm rag paper. Flat print registration, no blur, no 3D depth, no phosphor. | `http://100.144.94.151:8123/themes/orch-free-1/index.html` (Live), `…/requests.html`, `…/stats.html` (also `http://127.0.0.1:8123/…` locally) |
| `orch-free-2/` — **Blueprint Signal** | **Cobalt blueprint / instrument panel.** All-monospace telemetry, 24px blueprint grid across the page, 2px chamfered panels with a cyan signal rail on top, framed masthead with 4px left accent bar, signal-lit active tab, horizontal calibration line well behind the citron gauge. Dark = deep cobalt navy with luminous mint/cyan/cadmium; light = ice-blue blueprint paper with navy ink. No translucency, no soft clay, no retro LCD bezel. | `http://100.144.94.151:8123/themes/orch-free-2/index.html` (Live), `…/requests.html`, `…/stats.html` (also `http://127.0.0.1:8123/…` locally) |

## Exact CSS custom-property palettes

### `orch-free-1` — Citrus Press

```css
html[data-theme="dark"] {
  --bg: #17120E; --card: #221A14; --fg: #F4EAD8; --muted: #BDAE98;
  --border: #4A3A2C; --info: #86C7D8; --success: #7CC48A; --danger: #F08A6C;
  --warning: #E8B85A; --juice: #F4C542;
  --badge-success-text: #17120E; --badge-danger-text: #17120E;
  --badge-warning-text: #17120E; --badge-secondary-text: var(--fg);
  --badge-info-text: #17120E;
  color-scheme: dark;
}
html[data-theme="light"] {
  --bg: #F3EBDC; --card: #FBF6EC; --fg: #241A12; --muted: #635340;
  --border: #C9B79B; --info: #1B6173; --success: #2E6B39; --danger: #A8331B;
  --warning: #8A5700; --juice: #E0A800;
  --badge-success-text: #FFF9EE; --badge-danger-text: #FFF9EE;
  --badge-warning-text: #FFF9EE; --badge-secondary-text: var(--fg);
  --badge-info-text: #FFF9EE;
  color-scheme: light;
}
```

### `orch-free-2` — Blueprint Signal

```css
html[data-theme="dark"] {
  --bg: #071426; --card: #0D213D; --fg: #EAF3FF; --muted: #A6BED8;
  --border: #2C4C73; --grid: rgba(98, 200, 255, 0.09);
  --info: #62C8FF; --success: #4CE0B3; --danger: #FF7A9C;
  --warning: #FFC857; --juice: #FFD447;
  --badge-success-text: #04101F; --badge-danger-text: #04101F;
  --badge-warning-text: #04101F; --badge-secondary-text: var(--fg);
  --badge-info-text: #04101F;
  color-scheme: dark;
}
html[data-theme="light"] {
  --bg: #E8F0F8; --card: #F5F9FD; --fg: #0C2340; --muted: #455F7E;
  --border: #A9C2DC; --grid: rgba(11, 95, 165, 0.11);
  --info: #0B5FA5; --success: #0B7556; --danger: #B31F4B;
  --warning: #8A5400; --juice: #C78A00;
  --badge-success-text: #FFFFFF; --badge-danger-text: #FFFFFF;
  --badge-warning-text: #FFFFFF; --badge-secondary-text: var(--fg);
  --badge-info-text: #FFFFFF;
  color-scheme: light;
}
```

## WCAG AA contrast notes (WCAG 2.1 relative luminance, all text pairs ≥ 4.5:1)

| Pair | Citrus Press dark / light | Blueprint dark / light |
|---|---|---|
| `--fg` on `--bg` / `--card` | 15.59 / 14.36 · 14.40 / 15.83 | 16.50 / 14.41 · 13.72 / 14.92 |
| `--muted` on `--bg` / `--card` | 8.56 / 7.89 · 6.24 / 6.86 | 9.65 / 8.43 · 5.72 / 6.22 |
| secondary badge (`--fg` on `--border`) | 9.11 · 8.71 | 7.86 · 8.60 |
| success badge (`--badge-success-text` on `--success`) | 8.96 · 6.11 | 11.48 · 5.69 |
| danger badge | 7.58 · 6.35 | 7.75 · 6.53 |
| warning badge | 10.13 · 5.82 | 12.42 · 6.27 |
| info badge | 9.90 · 6.67 | 10.21 · 6.57 |
| `--info` / `--success` / `--danger` / `--warning` as text on `--card` | min 6.98 · min 5.66 | min 6.54 · min 5.38 |

Additional text surfaces: inverted active tab in Citrus Press uses `--bg` on `--fg` (≥ 14.4:1 both modes); signal-lit active tab in Blueprint uses `--badge-info-text` on `--info` (same AA pair as info badge). `--juice` is used only as SVG liquid/peel graphic fill, never as body text.

## Citron treatment (verbatim geometry, distinct framing)

Both themes keep the exact `viewBox="150 70 380 375"`, `clipPath#citron-clip`, 2.2s/3.4s wave animations, fixed 1.5s drops at 0/0.8/1.6s, `role="progressbar"`, `aria-valuenow` omitted during decode with `aria-valuetext="percentage unavailable"`, and `aria-label` ending in `pieces` for decode.

- **Citrus Press:** screen-printed botanical specimen — pale butter pulp (`#FFF3C9` light / `#3A2D1C` dark), cadmium-gold peel (`--juice`), warm-white shine (`#FFF8E6`), olive leaf, dashed ink-rule specimen box. Phase-driven juice fill maps prefill→gold, thinking→ochre, writing→olive-mint, tool_call→terracotta, idle→muted parchment.
- **Blueprint Signal:** backlit gauge well — pulp matches panel (`--card`), cadmium peel, mint leaf outlined in panel ink, horizontal 10px calibration lines behind the silhouette, full blue-cyan grid behind everything. Same phase-driven juice colors, reading as a luminous level indicator rather than printed ink.

## Contract & accessibility invariants (both themes)

- Same 8 KPI cards, Work in progress + Cumulative tokens pair, 9-state canned selector, footer; decode `tok_s` and decode `%` always `—`, `output_pieces` labeled "pieces", `live.tok_s` null → `—`; no `cache_session`, `cache_cause`, `cache_key`, `conversation_id`, park #N, cold-cache cause, `generated` count, or `requests_rejected`; `—` for every null.
- Pre-paint theme script + persisted `citri-dashboard-theme` and `citri-dashboard.drops.enabled`; WAI-ARIA tablist arrows/Home/End, `:focus-visible` outlines, `@media (prefers-reduced-motion: reduce)` disables waves/drops/transitions.

## Why these two complement the other proposals

- **A** is a neutral dark-slate modern-SaaS dashboard with rounded cards and a blue/amber status set; **glassmorphism** layers translucency/blur, **clay** uses soft inflated 3D warmth, **lcd-retro** uses phosphor monochrome and pixel bezels.
- **Citrus Press** takes the *material* axis nobody else owns: flat editorial print on warm paper/espresso ink, serif typography and ink-stamped register rules — warm without being clay-like or retro-electronic. Its light mode is the warmest, most "printed page" option in the set, and its dark mode is espresso rather than blue/slate/black.
- **Blueprint Signal** takes the *instrument/technical* axis: strict cobalt blueprint grid, all-mono uppercase telemetry, square modules with signal rails and luminous cadmium/mint/cyan signals — technical without being LCD retro, blue-tinted without being glassmorphic, and distinct from A's rounded neutral cards and soft multi-color accents.
- The two are mutually distinct too: serif + warm paper + flat offset print shadows vs monospace + ice-blue grid + cyan-railed instrument panels; opposite typographic systems, opposite warmth, opposite framing grammar.

## Verification performed

- `node --check` on all 12 inline scripts (2 × 6 HTML files): all OK.
- Real-browser render via browse relay at `100.144.94.151:8123` (HTTP 200 on all 6 files): dark `decode · writing` and light `idle` on both themes; toggles persisted across reload; `aria-valuenow` absent and `aria-valuetext="percentage unavailable"` on decode, `aria-valuenow="0"` on idle; `decode-pct="—"`, `kpi-toks="—"`, `decode-tokens="37 pieces / —"`; drops `running`/`visible` during busy decode, `paused`/`hidden` at idle; zero console errors across all pages.
- Inline JPEG captures returned for the 4 required states (each theme: dark decode + light idle).
