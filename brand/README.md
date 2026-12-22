# Arrakis brand

The mark is a friendly ghost drawn on a 42×40 unit grid. Its geometry matches `ArrakisMark` in `apps/iPad/Arrakis/Theme.swift`; change both together.

## Files

| File | Use |
|------|-----|
| `mark-ink.svg` | Mark for light backgrounds: ink body, paper face |
| `mark-paper.svg` | Mark for dark backgrounds: light ink body, dark paper face |
| `app-icon.svg` | iPad app icon, full-bleed 1024 square on paper |
| `app-icon-dark.svg` | iPad app icon, dark appearance |
| `app-icon-tinted.svg` | iPad app icon, tinted appearance (grayscale on black) |
| `app-icon-macos.svg` | Mac app icon, 824 rounded rect on the 1024 macOS grid with drop shadow |
| `menubar.svg` | Menu bar template glyph (21×17 pt), face and eyes knocked out |
| `menubar-idle.svg` | Same glyph at 45% opacity, shown while no iPad is connected |

Run `scripts/make-icons.sh` (needs `rsvg-convert`, `brew install librsvg`) to regenerate every PNG and PDF in `apps/iPad/Arrakis/Assets.xcassets` and `apps/macOS/Arrakis/Assets.xcassets` from these masters.

## Colors

| Token | Light | Dark |
|-------|-------|------|
| Ink | `#22221f` | `#ecece7` |
| Paper | `#fbfbf9` | `#161615` |

The brand is monochrome. Type is DM Sans (`apps/iPad/Arrakis/Fonts`).
