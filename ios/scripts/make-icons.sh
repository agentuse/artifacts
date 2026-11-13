#!/bin/sh
# Renders the app icons from design/icons/*.svg into the asset catalog with
# Quick Look (WebKit). icon-c (the card) is the primary AppIcon; a and b are alternates
# the user can pick in Settings. Run from ios/: sh scripts/make-icons.sh
set -e
tmp=$(mktemp -d)
for pair in c:AppIcon a:AppIcon-Green b:AppIcon-Black; do
  src=${pair%%:*}; set=${pair#*:}
  dir="App/Resources/Assets.xcassets/$set.appiconset"
  mkdir -p "$dir"
  qlmanage -t -s 1024 -o "$tmp" "design/icons/icon-$src.svg" > /dev/null 2>&1
  # App icons must have no alpha channel: a round trip through JPEG drops it.
  sips -s format jpeg -s formatOptions 100 "$tmp/icon-$src.svg.png" --out "$tmp/icon-$src.jpg" > /dev/null
  sips -s format png "$tmp/icon-$src.jpg" --out "$dir/icon-1024.png" > /dev/null
  cat > "$dir/Contents.json" <<JSON
{ "images" : [ { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" } ],
  "info" : { "author" : "xcode", "version" : 1 } }
JSON
  # A small copy for the Settings picker: an app icon set can't be loaded as an image.
  preview="App/Resources/Assets.xcassets/IconPreview-$src.imageset"
  mkdir -p "$preview"
  sips -Z 180 "$dir/icon-1024.png" --out "$preview/preview.png" > /dev/null
  cat > "$preview/Contents.json" <<JSON
{ "images" : [ { "filename" : "preview.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 } }
JSON
  echo "wrote $dir and its preview"
done
rm "$tmp"/*
rmdir "$tmp"
