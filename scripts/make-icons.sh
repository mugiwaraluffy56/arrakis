#!/usr/bin/env bash
# Regenerates the vector images in the asset catalogs from brand/ and renders previews of brand/AppIcon.icon.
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

mkdir -p "$pad/ArrakisMark.imageset" "$mac/MenuBarIcon.imageset" "$mac/MenuBarIconIdle.imageset" "$mac/ArrakisMark.imageset"

# App icon: AppIcon.icon is compiled by Xcode for both targets; render previews of every appearance to check it.
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
[ -x "$ictool" ] || { echo "make-icons: ictool not found at $ictool (needs Xcode 26 or later)" >&2; exit 1; }
mkdir -p "$brand/preview"
for r in Default Dark ClearLight ClearDark TintedLight TintedDark; do
  for platform in iOS macOS; do
    "$ictool" "$brand/AppIcon.icon" --export-image --output-file "$brand/preview/$platform-$r.png" --platform "$platform" \
      --rendition "$r" --width 1024 --height 1024 --scale 1 >/dev/null \
      || { echo "make-icons: ictool failed rendering $platform $r" >&2; exit 1; }
  done
done

# Vector images: menu bar template glyph and the mark with a dark-appearance variant.
pdf "$brand/menubar.svg"      "$mac/MenuBarIcon.imageset/MenuBarIcon.pdf"
pdf "$brand/menubar-idle.svg" "$mac/MenuBarIconIdle.imageset/MenuBarIconIdle.pdf"
for catalog in "$pad" "$mac"; do
  pdf "$brand/mark-ink.svg"   "$catalog/ArrakisMark.imageset/ArrakisMark.pdf"
  pdf "$brand/mark-paper.svg" "$catalog/ArrakisMark.imageset/ArrakisMark-Dark.pdf"
done

echo "make-icons: done"
