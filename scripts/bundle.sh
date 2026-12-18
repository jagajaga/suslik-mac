#!/usr/bin/env bash
# Wraps the release build into Suslik.app (unsigned unless SIGN_IDENTITY is set).
# SUSLIK_EXP=1: the same build as Suslik Exp, the experimental channel's app (docs/EXPERIMENTAL.md), "out/Suslik Exp.app":
# its own bundle id (Suslik's plus .exp), name, icon (Resources/AppIconExp.icns, the EXP band), link scheme
# (suslik-exp) and Services port, so it runs beside Suslik and keeps nothing where Suslik does (SuslikKit
# AppIdentity); the same Sparkle key and Developer ID. Its release number is the experimental channel's
# (scripts/next-version.sh exp).
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${SUSLIK_EXP:-}" = 1 ]; then
  APP_NAME="Suslik Exp" BUNDLE_ID=me.jagajaga.suslik.mac.exp ICON=Resources/AppIconExp.icns
  LINK_NAME=me.jagajaga.suslik.exp.link LINK_SCHEME=suslik-exp SERVICE_PORT=SuslikExp CHANNEL=exp
else
  APP_NAME=Suslik BUNDLE_ID=me.jagajaga.suslik.mac ICON=Resources/AppIcon.icns
  LINK_NAME=me.jagajaga.suslik.link LINK_SCHEME=suslik SERVICE_PORT=Suslik CHANNEL=mac
fi
# BUILD (CFBundleVersion, what Sparkle compares) is the commit's UTC time, YYYYMMDDhhmmss: it grows with every merge to
# main (squashed, so main's commit count stays far below a branch's), and a branch build installed by hand is older than
# the next release, so Sparkle still offers it. VERSION is the name people see ("2.1.4"): a release gets its number from
# CI (scripts/next-version.sh mac: one above the published release); any other build shows the VERSION file.
BUILD="${BUILD:-$(TZ=UTC git log -1 --format=%cd --date=format-local:%Y%m%d%H%M%S 2>/dev/null || TZ=UTC date +%Y%m%d%H%M%S)}"
VERSION="${VERSION:-$(tr -d ' \n' < VERSION)}"
# Sparkle (Sources/Suslik/Updates.swift): the public half of the EdDSA key whose private half
# (~/.suslik-signing/sparkle-ed25519.key on the owner's Mac) signs every published zip. No feed and no server: the app
# checks the appcast of the server the user signed in to, and a fresh install asks for that server.
SU_PUBLIC_KEY="${SU_PUBLIC_KEY:-5yTufoyBX2WrT7MyktBhaCcNllGtlIGfEHhwHkOs8+0=}"
# SUSLIK_SCRATCH: the build directory (default .build; CI keeps one per runner, scripts/ci-scratch.sh).
SCRATCH="${SUSLIK_SCRATCH:-.build}"
# No builder's paths in the app (on CI the checkout and the build directory are in the runner account's home):
# - the compilers rename both in what they write: source paths in the debug info, #file/#filePath (the vendored
#   Swift 5 packages' #file is the full path), C/Objective-C __FILE__. Only this release build: the tests
#   (swift build --build-tests) find their fixtures by #filePath and are built without it;
# - the debug map (the binary's stabs: every object file and module the linker read, by absolute path) is stripped
#   from the app's copy below (ld -oso_prefix reached only some of the object files).
# CI checks the result (.github/workflows/ci.yml, "Bundle": no /Users/ path in the binary).
ROOT="$(pwd -P)"
case "$SCRATCH" in /*) SCRATCH_ABS="$SCRATCH" ;; *) SCRATCH_ABS="$ROOT/$SCRATCH" ;; esac
REMAP=(-Xswiftc -file-prefix-map -Xswiftc "$ROOT=/suslik" -Xcc "-ffile-prefix-map=$ROOT=/suslik")
case "$SCRATCH_ABS/" in
  "$ROOT"/*) ;;   # inside the checkout (.build): the checkout's map covers it
  *) REMAP+=(-Xswiftc -file-prefix-map -Xswiftc "$SCRATCH_ABS=/suslik-build" -Xcc "-ffile-prefix-map=$SCRATCH_ABS=/suslik-build") ;;
esac
swift build -c release --scratch-path "$SCRATCH" --product Suslik "${REMAP[@]}" ${SWIFT_BUILD_FLAGS:-}
BIN="$(swift build -c release --scratch-path "$SCRATCH" "${REMAP[@]}" ${SWIFT_BUILD_FLAGS:-} --show-bin-path)/Suslik"
APP="out/$APP_NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Suslik"
# The debug map is of no use off the build machine; strip -S removes only it (the symbol table stays, so crash reports
# still name functions). SUSLIK_DSYM=1 (crash-hunt.yml) first keeps the debug info as out/Suslik.dSYM.
if [ "${SUSLIK_DSYM:-}" = 1 ]; then rm -rf out/Suslik.dSYM; dsymutil "$APP/Contents/MacOS/Suslik" -o out/Suslik.dSYM; fi
strip -S "$APP/Contents/MacOS/Suslik"
# Sparkle.framework (with Autoupdate, Updater.app and its XPC services), symlinks kept; the binary finds it via the rpath.
FW="$(dirname "$BIN")/Sparkle.framework"
[ -d "$FW" ] || FW="$(find "$SCRATCH/artifacts" -maxdepth 6 -path '*macos*/Sparkle.framework' | head -1)"
[ -d "$FW" ] || { echo "no Sparkle.framework (swift package resolve?)" >&2; exit 1; }
ditto "$FW" "$APP/Contents/Frameworks/Sparkle.framework"
otool -l "$APP/Contents/MacOS/Suslik" | grep -q '@executable_path/../Frameworks' \
  || install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Suslik"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"   # made by scripts/make-icon.swift
cp Resources/suslik-avatar.jpg "$APP/Contents/Resources/suslik-avatar.jpg"   # the brand mark (SuslikUI BrandMark)
# The UI strings: the compiled String Catalog, where Bundle.main looks for them.
RES="$(dirname "$BIN")/Suslik_Suslik.bundle"
[ -d "$RES/Contents/Resources" ] && RES="$RES/Contents/Resources"
# Only the languages the catalog lists go into the app: the build directory may be kept (SUSLIK_SCRATCH). Language
# folder names only, not what is in them (scripts/app_languages.py). SUSLIK_NEXT_VERSION=1 (CI) needs the commit's
# catalog; a local build may use an edited one.
CATALOG=Sources/Suslik/Resources/Localizable.xcstrings
if [ "${SUSLIK_NEXT_VERSION:-}" = 1 ]; then
  git diff --quiet HEAD -- "$CATALOG" 2>/dev/null \
    || { echo "the string catalog differs from the commit, or could not be compared with it" >&2; exit 1; }
fi
APP_LANGUAGES="$(python3 scripts/app_languages.py list "$CATALOG")"
# shellcheck disable=SC2086
python3 scripts/app_languages.py copy "$RES" "$APP/Contents/Resources" $APP_LANGUAGES
# The owner's Mac's SwiftPM (Swift 6.4) compiles the catalog into the bundle; Xcode 26's (the hosted runners) leaves
# no .lproj there, so the catalog is compiled here, by Xcode's own tool.
[ -d "$APP/Contents/Resources/en.lproj" ] \
  || xcrun xcstringstool compile Sources/Suslik/Resources/Localizable.xcstrings --output-directory "$APP/Contents/Resources"
ls -d "$APP/Contents/Resources/en.lproj" >/dev/null || { echo "no compiled strings in the build's Suslik_Suslik.bundle" >&2; exit 1; }
# SUSLIK_NEXT_VERSION=1 (CI): the release number is read now, after the build, not before it: a release published
# meanwhile (another merge) takes the number it would have had, and a pull request's release must be the next one to
# be published later (.github/workflows/ci.yml). The build number then is this moment too, unless BUILD is given.
if [ "${SUSLIK_NEXT_VERSION:-}" = 1 ]; then
  VERSION="$(scripts/next-version.sh "$CHANNEL")"
  [ -n "${SUSLIK_BUILD_NOW:-}" ] && BUILD="$(TZ=UTC date +%Y%m%d%H%M%S)"
fi
# The extension catalogue and its kinds (Sources/SuslikKit/Resources/connect, scripts/sync-catalog.sh), where SuslikKit's
# ConnectResources reads them in the app.
cp -R Sources/SuslikKit/Resources/connect "$APP/Contents/Resources/connect"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>Suslik</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string></array>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <!-- Updates (Sparkle 2): checked daily from the start, so no "check automatically?" question on the second launch,
       and downloaded and installed by themselves (Sources/Suslik/Updates.swift: when the Mac is idle, or on Quit);
       Settings > General switches either off. -->
  <key>SUPublicEDKey</key><string>${SU_PUBLIC_KEY}</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Suslik</string>
  <!-- Voice messages: the composer's microphone button. -->
  <key>NSMicrophoneUsageDescription</key><string>Suslik records voice messages for the bot when you hold or click the microphone button, and transcribes your side of a call while the live assistant listens. Sound is never saved.</string>
  <!-- The live assistant (Live/LiveAudio.swift): the call app's sound through a Core Audio process tap. -->
  <key>NSAudioCaptureUsageDescription</key><string>The live assistant transcribes the call app's sound on this Mac while you ask it to listen. Only the transcript is kept, never the sound.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>The live assistant turns the call's speech into text on this Mac.</string>
  <!-- Asks' "Add to calendar" (SuslikKit CalendarAdd): an accepted meeting slot, written only. -->
  <key>NSCalendarsWriteOnlyAccessUsageDescription</key><string>Suslik adds a meeting you accepted in Asks to your calendar when you choose Add to calendar. It never reads your calendar here.</string>
  <!-- suslik:// links (chats, meetings, people, notes, settings…) open in the app (SuslikKit DeepLink); Suslik Exp's are
       suslik-exp:// (SuslikKit AppIdentity). -->
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>${LINK_NAME}</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>CFBundleURLSchemes</key><array><string>${LINK_SCHEME}</string></array>
  </dict></array>
  <!-- Any file can be opened with Suslik (Finder > Open With, dropped on the Dock icon): a new chat with it attached. -->
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Any file</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.item</string></array>
  </dict></array>
  <!-- Services > New Suslik Chat: files from Finder or selected text from any app. -->
  <key>NSServices</key><array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>New ${APP_NAME} Chat</string></dict>
    <key>NSMessage</key><string>newChatWithSelection</string>
    <key>NSPortName</key><string>${SERVICE_PORT}</string>
    <key>NSSendTypes</key><array><string>public.file-url</string><string>public.utf8-plain-text</string></array>
    <key>NSRequiredContext</key><dict/>
  </dict></array>
</dict></plist>
PLIST
# The app's language folders have exactly the catalog's names, checked before any signing.
# shellcheck disable=SC2086
python3 scripts/app_languages.py check "$APP/Contents/Resources" $APP_LANGUAGES
. scripts/sign-lib.sh
if [ -n "${SIGN_IDENTITY:-}" ]; then
  sign_all --options runtime --timestamp --sign "$SIGN_IDENTITY"
  sign_app "$APP" --options runtime --timestamp --sign "$SIGN_IDENTITY"
elif [ -f "$HOME/.suslik-signing/pass" ] && [ -f "$HOME/Library/Keychains/suslik-signing.keychain-db" ]; then
  # The owner's Mac: one fixed local certificate ("Suslik Local Signing"), so every build is the same app to macOS and
  # "Always Allow" on the keychain question sticks (an ad-hoc signature is a new app each build: the question came back).
  KC="$HOME/Library/Keychains/suslik-signing.keychain-db"
  security unlock-keychain -p "$(cat "$HOME/.suslik-signing/pass")" "$KC"
  ID=$(security find-identity "$KC" | awk '/Suslik Local Signing/ { print $2; exit }')
  sign_all --keychain "$KC" --sign "$ID"
  codesign --force --keychain "$KC" --sign "$ID" "$APP"
else
  sign_all --sign -
  codesign --force --sign - "$APP"   # ad-hoc, so macOS runs it after "Open"
fi
codesign --verify --deep --strict "$APP"   # not --verbose=2: it lists every nested part by absolute path
echo "$APP ($VERSION, build $BUILD)"
