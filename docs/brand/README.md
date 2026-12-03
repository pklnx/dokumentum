# Brand

The Dokumentum symbol is two sheets of paper with text lines and a coloured bookmark at the top: a front sheet, a back
sheet turned a little behind it, a folded corner, three long lines and a short one. It is indigo, one hue like the
rest of the app (pklnx/dokumentum-legacy#427; it replaced the owl of pklnx/dokumentum-legacy#232).

| File | Use |
|---|---|
| [`dokumentum-mark-light.svg`](dokumentum-mark-light.svg) | The mark alone on light backgrounds. |
| [`dokumentum-mark-dark.svg`](dokumentum-mark-dark.svg) | The mark alone on dark backgrounds. |
| [`dokumentum-mark-black.svg`](dokumentum-mark-black.svg), [`dokumentum-mark-white.svg`](dokumentum-mark-white.svg) | The mark in one colour, where the medium allows no more (stamp, engraving, fax). |
| [`dokumentum-mark-small-light.svg`](dokumentum-mark-small-light.svg), [`dokumentum-mark-small-dark.svg`](dokumentum-mark-small-dark.svg) | The mark redrawn for small sizes: below 48 px and down to 16 px. |
| [`dokumentum-lockup-light.svg`](dokumentum-lockup-light.svg), [`dokumentum-lockup-dark.svg`](dokumentum-lockup-dark.svg) | The mark with "dokumentum" to its right, for headers, on light and on dark backgrounds. |
| [`dokumentum-lockup-black.svg`](dokumentum-lockup-black.svg), [`dokumentum-lockup-white.svg`](dokumentum-lockup-white.svg) | The lockup in one colour. |

The app icon, `Dokumentum/AppIcon.icon`, is the design system's five flat layers (back sheet, front sheet, fold, lines,
bookmark) on an indigo ground; Icon Composer renders glass and light and the dark and tinted variants.
[development/look.md, "Look"](../development/look.md#look) says how, and `scripts/check-project.py` checks it.

## Colours

| Colour | Where |
|---|---|
| `#484AAA` | indigo: the mark on light backgrounds, the icon's tile bottom and the glyph accents (bookmark, fold, lines); the app's tint in light mode (`AccentColor`), the fill (`AccentFill`) and the share extension's accent |
| `#7D80DC` | the icon's tile top; the mark on dark backgrounds |
| `#9791F1` | periwinkle: the app's tint in dark mode (`AccentColor`) |
| `#FFFFFF` | the sheets |
| `#2A2A2E` to `#0F0F11` | the icon's ground in its dark variant |
| `#3A3A3E` to `#1A1A1C` | the icon's ground in its tinted variant |

## Rules

- Use the files as they are. Do not stretch, rotate, outline or add a shadow to the mark; do not recolour it except to
  one colour (the black and white files).
- Scale it only uniformly. Below 48 px use the small variant, never below 16 px; the lockup is never smaller than 24 px
  high.
- Never use an app icon as a logo.
- Keep clear space around the mark of at least a quarter of its painted width.
- On light backgrounds use the light files, on dark ones the dark files.
- The word is always lowercase: "dokumentum". The app's display name stays "Dokumentum".
- The lockups' name is converted to paths (IBM Plex Mono SemiBold), so the files need no font.

## Source and rights

The files here and the layers in `Dokumentum/AppIcon.icon/Assets/` are unmodified copies from the repository
`pklnx/design-system`, release `v0.4.0` (commit `e5978b5d7738ea1680495e4995d765af9e219673`), folder
`project/assets/Logos/products/`. They are brand assets of pklnx, all rights reserved: they are listed in
[BRAND-ASSETS.md](../../BRAND-ASSETS.md) and stand outside the licence in `LICENSE`, and they are never redrawn or
recoloured.

A changed mark is a maintainer decision. It comes from the design system first; then these files, the icon's layers and
the pins in `scripts/check-project.py` (`ICON_SOURCE`, `ICON_LAYERS`, `BRAND_FILES`) are replaced together.
