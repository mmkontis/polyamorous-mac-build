#!/bin/bash
# Makes CoworkerCode.icns from the brand's icon, each size from its own drawing (docs/brand/kit): the large one scaled down turns to mud.
set -euo pipefail
cd "$(dirname "$0")"
K=../docs/brand/kit; T=$(mktemp -d); S="$T/CoworkerCode.iconset"; mkdir "$S"
for s in 16 32 128 256 512; do cp "$K/icon-$s.png" "$S/icon_${s}x${s}.png"; cp "$K/icon-$((s*2)).png" "$S/icon_${s}x${s}@2x.png"; done
# A small list on a Retina screen: 32 pixels at the size of 16, so the single black head, as in the 16.
cp "$K/icon-16@2x.png" "$S/icon_16x16@2x.png"
iconutil -c icns "$S" -o "${1:-CoworkerCode.icns}"
rm -rf "${T:?}"
