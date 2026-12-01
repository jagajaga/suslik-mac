#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Makes the disk image people download: Suslik.app beside an Applications shortcut, over a light background with an
# arrow and one line of instructions (scripts/dmg-background.swift), in a window sized to it, no toolbar or sidebar
# (scripts/dmg_layout.py writes the Finder layout). hdiutil only, no dmgbuild or create-dmg.
#
#   scripts/make-dmg.sh out/Suslik.app out/Suslik.dmg
#
# Not signed here: scripts/notarize.sh out/Suslik.dmg signs, notarizes and staples the image (after the app inside
# was notarized and stapled the same way, so it opens offline too).
set -euo pipefail
APP="${1:?usage: make-dmg.sh path/to/Suslik.app out.dmg}" OUT="${2:?usage: make-dmg.sh path/to/Suslik.app out.dmg}"
[ -d "$APP" ] || { echo "make-dmg: $APP is not an app bundle" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
VOL=Suslik
# The window's content in points, and the icon centres in it (the background is drawn to match).
W=660 H=380 ICON=128 APP_X=170 APPS_X=490 ICON_Y=165

work="$(mktemp -d -t suslik-dmg)"
mnt="$work/mnt"
detach() { [ -d "$mnt" ] && hdiutil detach "$mnt" -quiet -force 2>/dev/null || true; rm -rf "$work"; }
trap detach EXIT

swift "$HERE/dmg-background.swift" "$work" "$W" "$H" "$APP_X" "$APPS_X" "$ICON_Y"
# One TIFF with both sizes: Finder picks the 2x one on a Retina screen.
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/background.tiff" >/dev/null

mb=$(( $(du -sm "$APP" | cut -f1) + 32 ))
hdiutil create -quiet -size "${mb}m" -fs HFS+ -volname "$VOL" -type UDIF "$work/rw.dmg"
mkdir "$mnt"
hdiutil attach -quiet -nobrowse -noverify -noautoopen -mountpoint "$mnt" "$work/rw.dmg"
ditto "$APP" "$mnt/Suslik.app"
ln -s /Applications "$mnt/Applications"
mkdir "$mnt/.background"
cp "$work/background.tiff" "$mnt/.background/background.tiff"
# The volume's own icon (on the desktop and in the sidebar while it is mounted): the app's, with the custom-icon flag.
if [ -f "$APP/Contents/Resources/AppIcon.icns" ]; then
  cp "$APP/Contents/Resources/AppIcon.icns" "$mnt/.VolumeIcon.icns"
  xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$mnt" || true
fi
python3 "$HERE/dmg_layout.py" "$mnt" --volume-name "$VOL" --background .background/background.tiff \
  --window "${W}x${H}" --icon-size "$ICON" --item "Suslik.app=$APP_X,$ICON_Y" --item "Applications=$APPS_X,$ICON_Y"
rm -rf "$mnt/.fseventsd" "$mnt/.Trashes"
hdiutil detach -quiet "$mnt"
rmdir "$mnt"

mkdir -p "$(dirname "$OUT")"; rm -f "$OUT"
hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$OUT"
hdiutil verify -quiet "$OUT"
echo "made $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
