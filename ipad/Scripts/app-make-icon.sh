#!/bin/bash
# Makes the iPad's app icon from OrcaSlicer's own (resources/images/OrcaSlicer.svg), as in the Mac app's Icon.icns: the
# same orca at the same size on the same light grey gradient, but edge to edge without rounded corners, a shadow or
# transparency, because iPadOS cuts the corners itself. One 1024 px picture; Xcode makes the sizes. The same picture is
# given for the dark Home Screen, so iPadOS doesn't darken it behind the black orca.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Vendor/OrcaSlicer/resources/images/OrcaSlicer.svg"
DST="$ROOT/App/OrcaSlicerPad/Assets.xcassets/AppIcon.appiconset"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
mkdir -p "$DST"
sed -e 's#<rect width="64" height="64" rx="14" style="fill:\#e9e9e9"/>#<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="\#d9d9d9"/><stop offset="1" stop-color="\#f9f9f9"/></linearGradient></defs><rect width="64" height="64" fill="url(\#g)"/>#' "$SRC" > "$TMP/icon.svg"
grep -q 'url(#g)' "$TMP/icon.svg" || { echo "OrcaSlicer.svg changed: no background rectangle found"; exit 1; }
cat > "$TMP/draw.swift" <<'SWIFT'
import AppKit
let a = CommandLine.arguments, side = 1024
guard let img = NSImage(contentsOfFile: a[1]),
      let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("cannot read the icon") }
NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
img.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
SWIFT
swift "$TMP/draw.swift" "$TMP/icon.svg" "$DST/AppIcon.png"
cat > "$DST/Contents.json" <<'JSON'
{
  "images" : [
    { "filename" : "AppIcon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "filename" : "AppIcon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
echo "wrote $DST/AppIcon.png"
