# Suslik Exp: the experimental channel

Suslik has three release channels: **stable** (a release promoted by hand, `promote.yml`), **upstream** (every merge to
`main`, `ci.yml`) and **experimental**: the `experimental` branch, which is `main` plus the experimental features,
merged up from `main` regularly. The experimental channel's builds are a separate app, **Suslik Exp**, installed next to
Suslik, so trying an experimental feature can never break the Suslik used every day. Suslik Exp signs in to its own
server (one on the experimental channel); Suslik keeps signing in to its own.

## What makes it another app

One code base; `scripts/bundle.sh` with `SUSLIK_EXP=1` wraps the same build as `out/Suslik Exp.app`:

| | Suslik | Suslik Exp |
| --- | --- | --- |
| Bundle id (Mac) | `me.jagajaga.suslik.mac` | `me.jagajaga.suslik.mac.exp` |
| Bundle id (iPhone) | `me.jagajaga.suslik.ios` | `me.jagajaga.suslik.ios.exp` |
| Name | Suslik | Suslik Exp |
| Icon | `Resources/AppIcon.icns` | `Resources/AppIconExp.icns`, the orange EXP badge |
| Links from other apps | `suslik://` | `suslik-exp://` |
| Services menu, port | New Suslik Chat, `Suslik` | New Suslik Exp Chat, `SuslikExp` |
| Keychain items (Mac) | `me.jagajaga.suslik.mac`, `….mac.setup` | the same plus `.exp` |
| Application Support, Caches (Mac) | `Suslik/` | `Suslik Exp/` |
| The local server's VM (Mac) | `~/.suslik` | `~/.suslik-exp` |
| Fixed temporary folders (Mac) | `Suslik-voice`, `suslik-notify`, … | the same plus `-exp` |
| Update key (Sparkle EdDSA), Developer ID | one | the same |

The bundle id is what the app reads (`Sources/SuslikKit/AppIdentity.swift`: a bundle id ending in `.exp` is Suslik
Exp), and every name the app keeps something under comes from there. Everything keyed by the bundle id is apart by
itself: the defaults (the signed-in server, the update feed, Sparkle's own state), notifications, the login item, the
iPhone's container and keychain. `AppIdentityTests` fails when code names a folder in Application Support or Caches, an
app Keychain service or a fixed temporary folder of its own; `scripts/exp_app.py` (run for every pull request that
builds the Mac app, on the same build) fails when the two apps' Info.plists share a bundle id, name, link scheme,
Services port or icon, or do not share the update key.

Two things are the Mac's, not an app's, and stay shared: the global shortcuts (Ask and the live assistant default to the
same keys in both apps; the app started first gets them, so give Suslik Exp others in its Settings), and the one-time
local port a backup sign-in catches its answer on (only while that sign-in runs).

Inside either app the server's links are `suslik://…`; Suslik Exp also opens `suslik-exp://…` from other apps (a
browser, the pairing page) and reads it as the same link. A server on the experimental channel should hand out
`suslik-exp://` links for pairing, or the link opens Suslik; pasting the link into Suslik Exp's sign-in works either
way.

## How it is published

`.github/workflows/experimental.yml`, on every push to `experimental`, on the Mac builder's self-hosted runners only:

1. the tests (`swift test`, skipped when this very tree passed them already);
2. `scripts/bundle.sh` with `SUSLIK_EXP=1`: the version is `scripts/next-version.sh exp` (one above the last `exp-`
   release, never below Suslik's next), the build number is the moment of the build (`YYYYMMDDhhmmss`, UTC), so each
   exp build is newer than the one before;
3. Developer ID signing, notarization and stapling (`scripts/notarize.sh`), as for Suslik;
4. `scripts/publish.sh` with `SUSLIK_EXP=1`: signs the zip with the same Sparkle key, checks that the last exp release
   can update to it (`scripts/update_path.py --channel exp`: a higher build, the same key, the same minimum macOS) and
   publishes the GitHub release:
   - tag `exp-<version>` (for example `exp-2.1.195`), titled "Suslik Exp <version>", a **prerelease**, never the
     latest;
   - assets: `SuslikExp-<version>_<build>.zip` (the Sparkle-signed zip), `SHA256SUMS` and `sparkle-exp.json`
     (`{version, build, asset, length, edSignature, minimumSystemVersion, sha256, notes}`, the same fields as
     `sparkle.json`), uploaded last. No disk image: Suslik Exp is installed from the zip.

An `exp-` release never has an asset named `sparkle.json` (nor `Suslik.zip` or `Suslik.dmg`): stable and upstream
servers build Suslik's appcast from the releases that have a `sparkle.json`, and must never offer Suslik Exp to
Suslik's users. A server on the experimental channel reads only the releases tagged `exp-…`, and only their
`sparkle-exp.json`. `scripts/github-release.sh` refuses those names on an exp release, `promote.sh` never takes an
`exp-` tag (it promotes `v<major>.<minor>.<patch>` only), `next-version.sh mac` and `update_path.py` never count one for
Suslik; `scripts/test_release_channel.py` and `scripts/test_update_path.py` fail if any of that changes.

## Keeping experimental up to date with main

`.github/workflows/experimental-sync.yml` runs `scripts/experimental-sync.sh` twice a day (03:17 and 15:17 UTC), on
every push to `main` and on demand (Actions > Experimental sync), on a light runner. A push merges only once the oldest
commit of `main` that `experimental` lacks is 12 hours old, so a day of pushes makes an Exp build twice a day at most,
not one per push. The pushes are what keep it going: GitHub fires this repository's schedules hours late, or skips
them (on 14 Dec 2026 none fired at all).

- `experimental` has every commit of `main` already: nothing happens;
- `main` merges cleanly: the merge is pushed to `experimental` (never forced) and `experimental.yml` builds and
  publishes it;
- it does not: nothing is pushed and an issue titled "experimental: main does not merge cleanly" lists the conflicting
  files. Merge by hand:

  ```
  git fetch origin
  git switch -c merge-main origin/experimental
  git merge origin/main
  # resolve the conflicts, then commit
  git push origin merge-main
  ```

  and merge a pull request from `merge-main` into `experimental` with a merge commit (not squashed, so experimental
  keeps main's commits). The next sync finds experimental has main and closes the issue.

An experimental feature lands on `experimental` through a pull request into it (CI runs as for any pull request). Once
it is ready for everyone, it goes to `main` through a pull request of its own; the next sync brings main back.

## The iPhone app

`iOS/Exp.xcconfig` gives the iPhone app Suslik Exp's identity (bundle id `me.jagajaga.suslik.ios.exp`, name, the
`AppIconExp` icon, the `suslik-exp` scheme) without another target:

```
xcodebuild -project iOS/Suslik.xcodeproj -scheme Suslik -xcconfig iOS/Exp.xcconfig ...
```

Its distribution is not set up yet. For TestFlight it needs, from the owner: an App ID `me.jagajaga.suslik.ios.exp`
with Push Notifications, an App Store Connect app record for it, and a provisioning profile; then
`scripts/ios-testflight.sh` (which signs `me.jagajaga.suslik.ios` today) can take the Exp bundle id. Push
notifications to it come from the experimental server, with the Exp bundle id as the APNs topic.

## Icons

`swift scripts/make-icon.swift --exp` (on a Mac) draws `Resources/AppIconExp.icns` and the iPhone's
`iOS/App/Assets.xcassets/AppIconExp.appiconset/AppIcon-1024.png` from the same picture as Suslik's, with an orange EXP
badge low on the face (the Android Exp icon's). The badge is larger at 16 and 32 pixels, where it is mostly an orange
band: the two apps are told apart by colour at the smallest sizes and by the word from 64 pixels up.
