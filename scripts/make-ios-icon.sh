#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Makes iOS/App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png from the official Суслик picture
# (Resources/suslik-avatar.jpg), cropped to the face exactly as the Mac icon (scripts/make-icon.swift) and the Android
# launcher crop it: x 23%, y 5.3% from the top, 58% wide. Full bleed and opaque: iOS draws its own rounded mask, so
# no plate, shadow or sheen (a gradient there would band). Run on a Mac (sips).
set -euo pipefail
cd "$(dirname "$0")/.."
src=Resources/suslik-avatar.jpg
out=iOS/App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
w=$(sips -g pixelWidth "$src" | awk '/pixelWidth/{print $2}')
side=$(python3 -c "print(round($w*0.58))"); x=$(python3 -c "print(round($w*0.23))"); y=$(python3 -c "print(round($w*0.053))")
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sips -s format png "$src" --out "$tmp/full.png" >/dev/null
sips -c "$side" "$side" --cropOffset "$y" "$x" "$tmp/full.png" --out "$tmp/face.png" >/dev/null
sips -z 1024 1024 "$tmp/face.png" --out "$out" >/dev/null
sips -g pixelWidth -g pixelHeight -g hasAlpha "$out"
