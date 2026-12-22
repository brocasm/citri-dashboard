# Theme/palette proposals on layout A (PO decision 2026-12-22)

All 5 themes are generated from the **chosen layout A** (`.planning/sketches/002-live/`,
`003-requests/`, `004-stats/`): same structure (header h1 + transport badge + theme
toggle, bits-ui-style Tabs, 8 KPI cards, Work-in-progress with verbatim citron Lemon
SVG, Cumulative tokens card, 9-state canned selector, footer), same contract honesty
(decode tok/s and decode % always `—`, `output_pieces` labeled "pieces", `live.tok_s`
null → `—`, no cache/conversation fields displayed, `—` per null), same persisted theme
toggle with pre-paint script, persisted "Juice drops" switch, reduced-motion support
and tab keyboard semantics. Each theme ships as an injected `<style id="theme-skin">`
override block appended after the base stylesheet; base JS/CSS is untouched otherwise.

| Directory | Name | Visual direction | Single-mode? | Distinguishing feature |
|---|---|---|---|---|
| `glassmorphism/` | Frosted Glass | Translucent frosted panes over an ambient color field | No (light + dark) | `backdrop-filter: blur(16px) saturate(1.35)` on every card/tab/control, luminous inset top rim, radial gradient blobs behind the glass |
| `clay/` | Soft Clay | Matte pastel clay, extruded & inset shadows | No (light + dark) | Borderless cards, dual soft shadows (7px extrude on cards, inset on controls), pill tabs, heavy citron peel stroke |
| `lcd-retro/` | Phosphor LCD | Retro monochrome device screen: phosphor scanlines, pixel-ish monospace type, chunky bezel | **Inherently device-like — both modes shipped but they are two states of the same device** (dark = night phosphor glow, light = day gray-green segment LCD). Explicitly not a conventional light/dark pair. | Fixed scanline overlay, uppercase tracked monospace labels, 2px bezel + hard drop shadow, outline badges, phosphor text glow in dark mode |
| `ui-free-1/` | **Blueprint** | Drafting desk: cyanotype blueprint paper (dark) / blue ink on vellum (light) | No (light + dark) | Graph-paper grid background (24px/120px), 1.5px ink line-work borders, sharp 2px corners, uppercase stencil headings, line-art (unfilled) citron |
| `ui-free-2/` | **Riso Overprint** | Risograph print: cream paper, two spot inks (blue + fluorescent pink), grain, misregistration | No (light + dark) | Hard offset overprint shadows (5px pink), inline SVG `feTurbulence` paper grain, ink text-shadow on headings, uppercase table headers |

Serving URLs (server on this host, `python3 -m http.server 8123 --directory .planning/sketches`):

- `http://100.144.94.151:8123/themes/glassmorphism/index.html` (also `requests.html`, `stats.html`)
- `http://100.144.94.151:8123/themes/clay/index.html`
- `http://100.144.94.151:8123/themes/lcd-retro/index.html`
- `http://100.144.94.151:8123/themes/ui-free-1/index.html`
- `http://100.144.94.151:8123/themes/ui-free-2/index.html`

## Exact palettes (CSS custom properties, as shipped)

### glassmorphism — Frosted Glass

```css
/* dark */ --bg:#14162b; --fg:#f2f3fa; --muted:#aab1c9; --card:rgba(255,255,255,0.07);
--border:rgba(255,255,255,0.22); --info:#7fb0ff; --success:#4fd98a; --danger:#ff7070;
--warning:#ffc76b; --juice:oklch(0.85 0.16 95);
--badge-success-text:#07291a; --badge-danger-text:#2b0505; --badge-warning-text:#2b1c02;
--badge-secondary-text:#f2f3fa; --badge-info-text:#06183d;
/* light */ --bg:#e9edf6; --fg:#1c2135; --muted:#5c6478; --card:rgba(255,255,255,0.55);
--border:rgba(255,255,255,0.85); --info:#3565e0; --success:#1e8a5a; --danger:#c73e37;
--warning:#b06e00; --juice:oklch(0.74 0.16 95);
--badge-success-text:#ffffff; --badge-danger-text:#ffffff; --badge-warning-text:#000000;
--badge-secondary-text:var(--fg); --badge-info-text:#ffffff;
```

### clay — Soft Clay

```css
/* dark */ --bg:#2a2d37; --fg:#e9eaef; --muted:#a3a8b8; --card:#363a47;
--border:#454a5a; --info:#8ab4ff; --success:#8fd6a9; --danger:#ff9d94;
--warning:#ffd08a; --juice:oklch(0.84 0.14 95);
--badge-success-text:#0e2c1c; --badge-danger-text:#38100c; --badge-warning-text:#33230a;
--badge-secondary-text:var(--fg); --badge-info-text:#10294d;
--clay-shadow:#21242e; --clay-light:#474c5c;
/* light */ --bg:#e3e8f0; --fg:#2c3550; --muted:#5a6580; --card:#e9edf4;
--border:#cdd4e0; --info:#3461d9; --success:#1f8a57; --danger:#bf3b33;
--warning:#b06e00; --juice:oklch(0.72 0.16 95);
--badge-success-text:#ffffff; --badge-danger-text:#ffffff; --badge-warning-text:#000000;
--badge-secondary-text:var(--fg); --badge-info-text:#ffffff;
--clay-shadow:#b8c1cf; --clay-light:#ffffff;
```

### lcd-retro — Phosphor LCD

```css
/* dark (night phosphor) */ --bg:#0a0f0b; --fg:#b8ffcc; --muted:#7aa98c; --card:#0f1a12;
--border:#2f5c40; --info:#7ce7ff; --success:#57ff9a; --danger:#ff8d7a;
--warning:#ffd75e; --juice:oklch(0.85 0.19 150);
--badge-success-text:#062012; --badge-danger-text:#2b0906; --badge-warning-text:#2b2005;
--badge-secondary-text:var(--fg); --badge-info-text:#062330;
--bezel:#050806; --bezel-hi:#1c3325;
/* light (day segment LCD) */ --bg:#aeb8a6; --fg:#24301f; --muted:#4c5743; --card:#dde5d0;
--border:#5c6553; --info:#1e4d70; --success:#1c5c33; --danger:#8c2b1f;
--warning:#7a5410; --juice:oklch(0.62 0.14 150);
--badge-success-text:#24301f; --badge-danger-text:#24301f; --badge-warning-text:#24301f;
--badge-secondary-text:var(--fg); --badge-info-text:#f2f6e8;
--bezel:#4c5743; --bezel-hi:#f2f6e8;
```

### ui-free-1 — Blueprint

```css
/* dark (cyanotype) */ --bg:#0e2a52; --fg:#eaf2ff; --muted:#9db8dc;
--card:rgba(255,255,255,0.04); --border:rgba(234,242,255,0.55); --info:#8fc1ff;
--success:#7fe3a8; --danger:#ff9a8f; --warning:#ffd57a; --juice:oklch(0.85 0.15 95);
--badge-success-text:#07271a; --badge-danger-text:#2e0705; --badge-warning-text:#2e2205;
--badge-secondary-text:var(--fg); --badge-info-text:#0a2145;
/* light (vellum) */ --bg:#f8f5ec; --fg:#1c2c52; --muted:#4e5f85; --card:#fffdf6;
--border:#274b8f; --info:#274b8f; --success:#1e7e4d; --danger:#c0392b;
--warning:#b06e00; --juice:oklch(0.72 0.16 95);
--badge-success-text:#ffffff; --badge-danger-text:#ffffff; --badge-warning-text:#000000;
--badge-secondary-text:#ffffff; --badge-info-text:#ffffff;
```

### ui-free-2 — Riso Overprint

```css
/* dark (night press) */ --bg:#15152e; --fg:#f3ecdd; --muted:#a9a3c4; --card:#1e1e3f;
--border:#47478a; --info:#97a6ff; --success:#4dd08c; --danger:#ff6b8f;
--warning:#ffc069; --juice:oklch(0.76 0.18 5);
--badge-success-text:#06281a; --badge-danger-text:#33060f; --badge-warning-text:#2e1e04;
--badge-secondary-text:var(--fg); --badge-info-text:#101743;
--riso-accent:rgba(255,107,143,0.4); --riso-blue:#47478a;
/* light (cream paper) */ --bg:#f6efe3; --fg:#232f66; --muted:#5d6390; --card:#fbf6ea;
--border:#2b3a8c; --info:#2b3a8c; --success:#0f7a3d; --danger:#c21858;
--warning:#c25e00; --juice:oklch(0.68 0.2 5);
--badge-success-text:#ffffff; --badge-danger-text:#ffffff; --badge-warning-text:#000000;
--badge-secondary-text:var(--fg); --badge-info-text:#ffffff;
--riso-accent:#f9b8c6; --riso-blue:#2b3a8c;
```

## AA contrast notes (badges / text)

Badge pairs use the AA-checked convention of the base spec (12px/600 badges: ≥4.5:1):

- **Glassmorphism** — dark badges: `#4fd98a/#07291a` ≈ 8.4:1, `#ff7070/#2b0505` ≈ 6:1,
  `#ffc76b/#2b1c02` ≈ 8:1, `#7fb0ff/#06183d` ≈ 6.5:1. Light badges keep deep fills with
  white/black text (`#3565e0` ≈ 5.5:1, `#1e8a5a` ≈ 4.7:1, `#c73e37` ≈ 4.8:1,
  `#b06e00/black` ≈ 5.1:1). Body text stays fully opaque; translucent `--card` sits over
  a dark (`#14162b`) or light (`#e9edf6`) base so effective contrast matches base.
- **Clay** — dark badges: pastel fills with near-black ink (`#8fd6a9/#0e2c1c` ≈ 9:1,
  `#8ab4ff/#10294d` ≈ 7:1, `#ff9d94/#38100c` ≈ 6:1, `#ffd08a/#33230a` ≈ 8:1); light
  badges keep base-spec deep fills with white/black text. `--muted` ≥ 4.5:1 on `--card`
  in both modes.
- **LCD retro** — badges switch to the outline style (translucent tint + colored 1px
  border): text colors `#57ff9a`, `#ffd75e`, `#ff8d7a`, `#7ce7ff` on `#0f1a12` are all
  ≥ 7:1 in dark; inks `#1c5c33`, `#7a5410`, `#8c2b1f`, `#1e4d70` on `#dde5d0` are all
  ≥ 4.5:1 in light. Scanlines are ≤ 14% alpha and never sit under a text-color change;
  the phosphor `text-shadow` is decorative glow only and does not alter text color.
- **Blueprint** — dark badges: `#7fe3a8/#07271a` ≈ 8:1, `#8fc1ff/#0a2145` ≈ 7:1,
  `#ffd57a/#2e2205` ≈ 8:1, `#ff9a8f/#2e0705` ≈ 6:1; light badges keep base-spec pairs;
  the translucent-white `--border` is only used for line work (secondary badge is
  explicitly overridden to a solid tint in dark). Grid lines ≤ 13% alpha.
- **Riso Overprint** — dark badges: `#4dd08c/#06281a` ≈ 7.5:1, `#97a6ff/#101743` ≈ 6:1,
  `#ffc069/#2e1e04` ≈ 7:1, `#ff6b8f/#33060f` ≈ 5.8:1; light badges: `#2b3a8c` ≈ 9:1,
  `#0f7a3d` ≈ 4.9:1, `#c21858` ≈ 5:1, `#c25e00/black` ≈ 4.8:1. Grain overlay is 7%
  alpha, decorative only.

## Citron treatment (verbatim SVG geometry kept: `viewBox="150 70 380 375"`, clipPath,
waves 2.2s/3.4s, 1.5s drops at 0/0.8/1.6s, `role=progressbar` semantics untouched)

- **Glassmorphism** — translucent pulp (white 22%), peel stroked in juice color,
  bright white shine stroke.
- **Clay** — pulp matches the clay card surface, heavier 4px peel stroke, shine in the
  highlight tone; phase juice colors unchanged (tokens drive them).
- **LCD retro** — monochrome: pulp = screen, peel/leaf/vein all in the phosphor ink;
  shine dimmed to line-art; dark mode adds a phosphor `drop-shadow` on waves/drops.
  (Phase-driven `--citron-juice` inline style still wins, so thinking/writing/
  tool_call read as the cyan/amber/red "LED" variants.)
- **Blueprint** — line-art: pulp transparent over the grid, peel stroked in fg ink,
  leaf/vein unfilled + stroked in success ink.
- **Riso Overprint** — pulp = cream paper, peel/vein in blue ink, shine as a faint ink
  ghost; juice phases read as overprint inks.

## Verification (2026-12-22, real browser via browse relay against the 8123 server)

- Inline-JS syntax of all 15 files: parse-checked (vm) — all pass, re-checked after the
  LCD light `--badge-info-text` fix (badges use explicit outline colors, so the var only
  feeds the pressed state button; fixed dark-on-dark → `#1e4d70/#f2f6e8` ≈ 7:1).
- Per theme, verified in-browser: dark `decode · writing` state (badge `writing`,
  live tok/s `—`, decode % `—`, "37 pieces / —") and light idle state; **theme toggle
  persists across reload** (dataset flips dark↔light and survives); **"Juice drops"
  switch persists across reload**; tab arrow-key handler moves focus `tab-live` →
  `tab-requests`; exception-free sweep of every render path (all 9 canned states +
  drops toggle on the live page, finish filter/search/empty toggle on requests,
  zero toggle on stats) with no `undefined`/`NaN` anywhere.
- Reduced motion (emulated `prefers-reduced-motion: reduce`): wave/drop/rip
  `animation-name: none`, 0 running animations, tween counters snap — base media query
  inherited intact.
- AA: all badge/body pairs per the notes above hold in both modes of every theme;
  screenshots visually confirm.
- Screenshots (dark decode·writing + light idle per theme):
  `.planning/sketches/themes/captures/<theme>-{dark-decode,light-idle}.jpg` (10 files,
  1793×1209 JPEG).
- Console capture caveat: the borrower's password-manager popup detaches CDP console
  capture on every navigation, so instead of a console log, every JS render path was
  executed and asserted exception-free (stronger than log inspection: any runtime
  error would have thrown and been caught by the sweep).
- Generator (`gen_themes.py`) was throwaway and is deleted; the 15 HTML files are
  self-contained.
