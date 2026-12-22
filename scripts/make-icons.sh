#!/usr/bin/env bash
# Regenerates every app icon PNG/PDF in the asset catalogs from the SVG masters in brand/.
# Requires rsvg-convert (brew install librsvg).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
brand="$root/brand"
pad="$root/apps/iPad/Arrakis/Assets.xcassets"
mac="$root/apps/macOS/Arrakis/Assets.xcassets"

command -v rsvg-convert >/dev/null || { echo "make-icons: rsvg-convert not found (brew install librsvg)" >&2; exit 1; }

png() { # svg, size, out
  rsvg-convert -w "$2" -h "$2" -o "$3" "$1" || { echo "make-icons: failed rendering $1 at $2px" >&2; exit 1; }
}
pdf() { # svg, out
  rsvg-convert -f pdf -o "$2" "$1" || { echo "make-icons: failed rendering $1 to PDF" >&2; exit 1; }
}

mkdir -p "$pad/AppIcon.appiconset" "$pad/ArrakisMark.imageset" \
         "$mac/AppIcon.appiconset" "$mac/MenuBarIcon.imageset" "$mac/MenuBarIconIdle.imageset" "$mac/ArrakisMark.imageset"

# iPad: single 1024 universal icon with light, dark and tinted appearances.
png "$brand/app-icon.svg"        1024 "$pad/AppIcon.appiconset/AppIcon.png"
png "$brand/app-icon-dark.svg"   1024 "$pad/AppIcon.appiconset/AppIcon-Dark.png"
png "$brand/app-icon-tinted.svg" 1024 "$pad/AppIcon.appiconset/AppIcon-Tinted.png"

# macOS: 16-512 at @1x and @2x from the rounded-rect master.
for size in 16 32 128 256 512; do
  png "$brand/app-icon-macos.svg" "$size"         "$mac/AppIcon.appiconset/AppIcon-${size}.png"
  png "$brand/app-icon-macos.svg" "$((size * 2))" "$mac/AppIcon.appiconset/AppIcon-${size}@2x.png"
done

# Vector images: menu bar template glyph and the mark with a dark-appearance variant.
pdf "$brand/menubar.svg"      "$mac/MenuBarIcon.imageset/MenuBarIcon.pdf"
pdf "$brand/menubar-idle.svg" "$mac/MenuBarIconIdle.imageset/MenuBarIconIdle.pdf"
for catalog in "$pad" "$mac"; do
  pdf "$brand/mark-ink.svg"   "$catalog/ArrakisMark.imageset/ArrakisMark.pdf"
  pdf "$brand/mark-paper.svg" "$catalog/ArrakisMark.imageset/ArrakisMark-Dark.pdf"
done

echo "make-icons: done"
