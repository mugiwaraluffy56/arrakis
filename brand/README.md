# Arrakis brand

The mark is a friendly ghost drawn on a 42×40 unit grid. Its geometry matches `ArrakisMark` in `apps/iPad/Arrakis/Theme.swift`; change both together.

## Files

| File | Use |
|------|-----|
| `mark-ink.svg` | Mark for light backgrounds: ink body, paper face |
| `mark-paper.svg` | Mark for dark backgrounds: light ink body, dark paper face |
| `AppIcon.icon` | App icon for both apps (Icon Composer document, Liquid Glass). Two layers on a 1024 canvas: `body.svg` (glass) and `face.svg`, paper background; dark appearance swaps to a light body with a dark face. The system derives clear and tinted looks. Edit in Xcode's Icon Composer or by hand (`icon.json`) |
| `menubar.svg` | Menu bar template glyph (21×17 pt), face and eyes knocked out |
| `menubar-idle.svg` | Same glyph at 45% opacity, shown while no iPad is connected |

Run `scripts/make-icons.sh` (needs `rsvg-convert`, `brew install librsvg`) to regenerate the menu bar and mark PDFs in `apps/iPad/Arrakis/Assets.xcassets` and `apps/macOS/Arrakis/Assets.xcassets`, and preview PNGs of `AppIcon.icon` (every appearance, rendered by Apple's `ictool`) in `brand/preview/` (git-ignored). Both targets compile `AppIcon.icon` directly (`project.yml`).

## Colors

| Token | Light | Dark |
|-------|-------|------|
| Ink | `#22221f` | `#ecece7` |
| Paper | `#fbfbf9` | `#161615` |

The brand is monochrome. Type is DM Sans (`apps/iPad/Arrakis/Fonts`).
