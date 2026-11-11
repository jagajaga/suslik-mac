# Suslik for macOS

Native SwiftUI client (macOS 26+) for Suslik, a personal assistant you talk to in chats: it answers, streams its work,
shows cards to approve, and keeps your meetings, notes, people and files searchable. The app talks to a Suslik gateway
(a separate server, not public yet); without one it runs in a self-contained demo mode with an invented cast.

**Status:** work in progress. The app and the gateway change together and without notice; there is no stable API for
other servers yet.

## Build and try it with `--demo`

You need a Mac with macOS 26 and Xcode 26 or newer. No server, account or key is needed for the demo:

```sh
swift test                                   # unit tests
scripts/bundle.sh                            # builds out/Suslik.app (ad-hoc signed)
out/Suslik.app/Contents/MacOS/Suslik --demo  # chats, meetings, people, notes and files from an invented demo backend
```

Everything in demo mode (names, companies, emails, meetings) is made up.

## Point it at your own gateway

The sign-in form asks for the server under **Server**. To have your builds prefill it and check your gateway for
updates, build with `SUSLIK_SERVER=https://your-gateway.example.com scripts/bundle.sh`. The default in
`scripts/defaults.sh` is the author's own deployment; replace it (or set the variable) in a fork. Updates are signed:
a fork also needs its own Sparkle key pair (`SU_PUBLIC_KEY` in `scripts/bundle.sh`); see
[docs/PUBLISHING.md](docs/PUBLISHING.md).

## Licence

GPL. This repository's own code is GPL-2.0-or-later; the app links Telegram's GPL-2.0 UI kit (`Vendor/TelegramUI`), so
the app as built is distributed under GPL-2.0-only. Full text in [LICENSE](LICENSE); vendored components and their
licences (Sparkle: MIT) in [NOTICE](NOTICE).

## Publishing, signing and notarization (the author's setup)

How `main` is published as a Sparkle update, the signing and notarization secrets, and the self-hosted runners are in
[docs/PUBLISHING.md](docs/PUBLISHING.md).

## Scroll benchmark

The chat's message list is TGUIKit's TableView (Telegram for macOS's list, vendored in `Vendor/TelegramUI`). To measure
its scrolling, in a logged-in screen session:

```sh
out/Suslik.app/Contents/MacOS/Suslik --demo --bench-scroll --size 1180x820 --bench-out /tmp/scroll-bench.txt
```

It opens a 500-message demo chat (long text, tables, code, pictures, replies), scrolls it up slowly, down fast and up
as a fling, and writes frame intervals, hitches and per-row main-thread time to the file (default
`~/Library/Logs/Suslik/scroll-bench.txt`), then quits. `SUSLIK_SNAPSHOTS=DIR swift test --filter snapshots` draws the
list offscreen to PNGs (light and dark, two widths) without a screen session.

## Check against a real gateway

`SuslikCheck` needs no SwiftUI, so it builds with the Command Line Tools alone:

```sh
set -a; . ~/.suslik-check.env; set +a   # SUSLIK_SERVER, SUSLIK_USER, SUSLIK_PASSWORD, SUSLIK_TOTP_SECRET
swift run SuslikCheck --send     # sign in, live stream, create a chat, send, streamed reply, catch-up
swift run SuslikCheck --step2    # upload, files filters, download, favourites, forward, chat about these
swift run SuslikCheck --card     # the bot shows a card, the Mac answers it, a second answer is refused
SUSLIK_TOKEN_FILE=~/.suslik-owner-token swift run SuslikCheck --readonly   # owner token: counts only, no content
```

## Same features as the Android app

**A feature lands on both apps, or the registry says why not.** The registry is `features.yml` in the gateway's
repository (jagajaga/suslik-gateway, not public yet; rules: its `docs/FEATURES.md`); this repo keeps a copy
(`features.yml`, `scripts/features.py`) so CI and outside contributors work without it.

- Mark the code that implements a feature with a comment `// feature: <id>` (the id from `features.yml`).
- `scripts/check-features.sh` (CI) fails when a feature that is done/partial here has no marker, a marker names an
  unknown id or one the registry does not list as done/partial here, or a feature is done on one app and `missing`
  on the other without `deferred: <reason>`.
- New or changed feature: update `features.yml` in the gateway first, then `scripts/sync-features.sh` here
  (`SUSLIK_GATEWAY_DIR=<checkout>` to sync from a local branch), add the markers, commit both.
- `scripts/parity-report` prints what each app lacks.

