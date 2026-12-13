# Suslik for macOS

Native SwiftUI client (macOS 26+) for Suslik, a personal assistant you talk to in chats: it answers, streams its work,
shows cards to approve, and keeps your meetings, notes, people and files searchable. The app talks to a Suslik server:
the gateway in `suslik/` of [jagajaga/suslik](https://github.com/jagajaga/suslik), the monorepo that also holds the
assistant stack and the setup page. Without a server it runs in a self-contained demo mode with an invented cast.

Suslik is three repositories: `jagajaga/suslik` (the server and everything it runs), `jagajaga/suslik-android` (the
Android app) and this one (the Mac app). How the pieces fit together: [the system architecture](https://github.com/jagajaga/suslik/blob/main/docs/ARCHITECTURE.md).

**Status:** work in progress. The app and the gateway change together and without notice; there is no stable API for
other servers yet.

## The iPhone app

The iPhone app is in `iOS/` and shares the Mac app's code: its logic (`Sources/SuslikKit`) and its screens
(`Sources/SuslikUI`, SwiftUI for both). How it is built, shared, tested on the Mac builder's simulators and what it still lacks
next to the Android app: [iOS/README.md](iOS/README.md).

## Build and try it with `--demo`

You need a Mac with macOS 26 and Xcode 26 or newer. No server, account or key is needed for the demo:

```sh
swift test                                   # unit tests
scripts/bundle.sh                            # builds out/Suslik.app (ad-hoc signed)
out/Suslik.app/Contents/MacOS/Suslik --demo  # chats, meetings, people, notes and files from an invented demo backend
```

Everything in demo mode (names, companies, emails, meetings) is made up.

## Point it at your own gateway

The app has no default server: the sign-in form asks for it (**Server**, e.g. `https://your-gateway.example.com`),
and the app checks that server for updates once signed in. CI publishes builds only to this repository's GitHub
releases; each server reads them and serves its apps' appcast (`/app/mac/appcast.xml`). Updates are signed: a fork
also needs its own Sparkle key pair (`SU_PUBLIC_KEY` for `scripts/bundle.sh`); see [docs/PUBLISHING.md](docs/PUBLISHING.md).

## Download

Every push to `main` that passes CI is signed with Developer ID, notarized by Apple and attached to a GitHub release
of this repository as `Suslik.zip` (also `Suslik-<version>.zip`); the newest is always at
`https://github.com/jagajaga/suslik-mac/releases/latest/download/Suslik.zip`. Unzip it and move `Suslik.app` to
Applications. Once signed in, the app updates itself (Sparkle). How the builds are made:
[docs/PUBLISHING.md](docs/PUBLISHING.md).

## Run Suslik on This Mac

No server yet? **Run Suslik on This Mac…** (on the sign-in screen and in the app menu) sets one up on this Mac and
signs in to it. It asks for the AI provider and its key or subscription, a few answers about you, and consent to what
it downloads, then shows each step until the server answers.

- **What runs where.** The server runs in a small Linux VM: a Colima profile named `suslik` (Lima, `vz`, 2 CPUs,
  4 GB of memory, a disk that grows up to 60 GB) with Docker inside. Setup gives the VM a 2 GB swap file when it prepares it
  (`/suslik.swap`, kept in its `/etc/fstab`) so a memory peak of the stack slows it down instead of killing a
  service. Nothing is installed system-wide and no administrator password is needed.
- **What is downloaded, and where.** Colima, Lima and the Docker CLI, each pinned by version and SHA-256
  (`RuntimeManifest`, `Sources/SuslikKit/Setup/Runtime.swift`), go to `~/Library/Application Support/Suslik/runtime`.
  The VM's own state (Colima's and Lima's homes) is in a hidden `~/.suslik`: Lima's control socket must fit in
  macOS's 104-byte limit, which the Application Support path does not. Colima downloads its Linux image (about
  300 MB) into `~/Library/Caches/colima`. Tailscale (pinned the same way) and the Suslik server release (checked
  against the release's `SHA256SUMS`) are downloaded inside the VM. The setup's non-secret progress is
  `~/Library/Application Support/Suslik/local-setup.json`; the setup code and the result (owner password,
  authenticator secret, pairing code) are only in the Keychain.
- **Disk.** Setup refuses to start with less than 6 GB free and notes when less than 15 GB is free, as the data grows.
  The Mac needs at least 8 GB of memory.
- **The public address.** Tailscale in the VM joins your tailnet as `suslik` (you sign in to Tailscale, or approve
  Funnel, in the browser when it asks) and Tailscale Funnel publishes the server at `https://suslik.<tailnet>.ts.net`
  with a certificate from Tailscale. Your phone reaches it from anywhere, without opening a port.
- **The AI model.** The server, not the app, picks the model: it asks the provider which models the key can use and
  tries each candidate in its order of preference with a one-token request, then sets the first usable one as the
  assistant's model, the next usable ones as fallbacks and a small one for titles. A key that can use none of them
  fails the assistant step, and setup asks for a key again.
- **Afterwards.** The done screen shows the owner password and authenticator code once (save them) and a QR code for
  the phone. Settings ▸ This Mac starts and stops the server and can open Suslik at login and keep the Mac awake
  while it runs; **Remove Suslik from This Mac…** signs the VM out of Tailscale and deletes the VM, the runtime,
  `~/.suslik`, the image cache and the saved setup.

## Pairing links

A device signs in to a server with an 8-symbol pairing code instead of the password and authenticator code. A code
is valid for 15 minutes and up to 5 devices; a signed-in Mac shows a new one in Settings ▸ Devices ▸ Connect a Device.

- `suslik://pair?server=<https URL, percent-encoded>&code=<code>` is the app link: opening it (from another app, or
  pasted into the sign-in form) asks before it signs in and names the server.
- `https://<server>/pair?code=<code>` is the landing link the QR codes encode. A phone's camera opens it in the
  browser; the server's small static page offers **Open in Suslik** (Android and Mac), the app downloads and the code
  as text. The app accepts this link too: the server is its origin.

## Connections

Settings ▸ Connections (the owner's, on a server with the connector: `GET /api/v1/connect`, the "Connections"
section of the server's API document in jagajaga/suslik) connects what a server set up from the setup page still needs, without a terminal:

- **Gmail and Calendar**: a nickname, then Google's consent page in the system browser. The app listens on
  `http://127.0.0.1:<random port>/` for Google's redirect, answers it with a "You can go back to Suslik" page, checks
  that its `state` is this sign-in's and sends the code to the server, which keeps the token.
- **WhatsApp**: the backup's 64-character key (Paste; set through the signed Secrets change), the backup's Google account
  (filled in from a linked one) and the WhatsApp number, then Google's Android sign-in (EmbeddedSetup) in a web view with
  a cookie store in memory only; Google's `oauth_token` cookie goes to the server and the store is wiped.
- **Telegram account**: the QR code (Telegram ▸ Settings ▸ Devices ▸ Link Desktop Device), or its login link opened in
  Telegram on this Mac, and the cloud password when the account has one. Never a phone number or a login code.
- **Telegram bot**: the token from @BotFather, then one message to the bot.
- **Meeting notes** and **Tailscale**: switches (Tailscale's sign-in opens in the browser).

Telegram's and WhatsApp's sign-ins are their history imports: **Import My History** (the first row of Connections, the
first run's last screen, and the Memory page's sources, where a source still off offers Import…) is one choice of the two;
signing in is the opt-in, and the server starts the first import at once. Each source shows its import's state (off,
signing in, importing, imported, stopped). The clicks and screens from Import My History to "importing" are pinned by
HistoryImportTests (Telegram 3 clicks, 3 screens; WhatsApp 5 clicks, 5 screens). `--demo --captures import` takes its
pictures.

**Memory** is its own place in the sidebar's Suslik section, after Graphs (`suslik://memory`): one page with the memory
import's progress, backlog, cap and pauses, each source (Telegram, WhatsApp, Gmail, meetings) with its state and its
opt-in, data health per source (moved here from Graphs; `graphs:health` links land here), and a link to Settings ▸
Connections, where the sign-ins stay. Its badge counts what needs a look: a paused import, a missing key for a source
that is on, the backup of a source turned on that is behind ("Telegram backup is 8 days behind"; a source turned off is
"off", never behind) (MemoryOverview, MemoryOverviewTests). `--demo --captures memory` takes its
pictures, the words measured against what is behind them.

**Your Cap…** on the import's card changes the cap from the app (GET/PUT `/api/v1/memory-import/cap`; read-only where
the server answers 501): a subscription's share of the week (10, 20, 35, 50% or a whole percent of his own), an API
key's whole dollars a day or a month, with the time left at the new cap as he picks it; Save applies it at once.
Memory, Your Cap…, a choice, Save: four clicks (MemoryCapTests).

A click on a Data health card opens that source's setup (GET/PUT `/api/v1/memory/sources`, the "Memory sources" section
of the server's API document; read-only where the server answers 501): why it is behind and the one fix, feeding it into
memory or pausing it, from what day, its priority, Feed Now; its backup or sync and Back Up Now, WhatsApp's phones,
Gmail's accounts; what it includes (view only, Gmail's mail filter as a part of its own); its sign-in in Settings ▸
Connections; a Timeline export to send; and, apart at the bottom, Remove from Memory… behind a confirmation that names
the episodes. The last answer is kept on this Mac (`memory-sources.json` in Application Support), so the sheet opens at
once and offline, saying when it is from; a change, Feed Now or Back Up Now made offline is marked "Not sent yet" and sent
when the server answers again; removing needs the server there and then (MemorySourcesTests, MemorySourceLooksTests).

A key a connection needs opens in Settings ▸ Secrets ▸ API Keys. On such a server Secrets shows API keys only (the
overview's `only: ["keys"]`). `--demo --captures connections` takes the pictures (scripts/looks.sh).

## Licence

GPL. This repository's own code is GPL-2.0-or-later; the app links Telegram's GPL-2.0 UI kit (`Vendor/TelegramUI`), so
the app as built is distributed under GPL-2.0-only. Full text in [LICENSE](LICENSE); vendored components and their
licences (Sparkle: MIT) in [NOTICE](NOTICE). Suslik's picture (`Resources/suslik-avatar.jpg` and the app icons made
from it) is not GPL: the owner's photograph of himself, all rights reserved, used with permission (NOTICE).

## CI, publishing, signing and notarization (the author's setup)

CI runs only on self-hosted runners on the project's Mac builder (labels `suslik-light`, `suslik-pr`, `suslik-main`),
never on GitHub-hosted ones, and never for a fork's pull request; `ci.yml`'s job **CI verdict** is the one check a merge waits for. How `main` is
published as a Sparkle update, the signing and notarization secrets, and the runners are in
[docs/PUBLISHING.md](docs/PUBLISHING.md). `local-setup.yml` runs [Run Suslik on This Mac](#run-suslik-on-this-mac)
end to end, on demand only; its secrets, `E2E_AI_PROVIDER` and its Tailscale naming are in the same document.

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

**Every app (Android, Mac, iPhone) has every feature.** Only two things may differ: a feature that belongs to some
apps on purpose (`platform_specific` in the registry, with the reason; listed below the gaps), and a gap that is being
worked on, with its open issue. The registry is `suslik/features.yml` in jagajaga/suslik, next to the server (rules:
its `suslik/docs/FEATURES.md`); this repo keeps a copy (`features.yml`, `scripts/features.py`) that CI holds to
jagajaga/suslik's `main`. The rules for a change are in [CONTRIBUTING.md](CONTRIBUTING.md#every-app-has-every-feature);
`scripts/check-features.sh` is the check and `scripts/parity-report` prints the gaps.

Where the Mac and iPhone apps stands (generated from `features.yml` by `scripts/docs_check.py --write`):

<!-- generated:features -->
| App | done | partial | missing | not here on purpose |
|---|---|---|---|---|
| Mac | 161 | 3 | 17 | 2 |
| iPhone | 64 | 24 | 81 | 14 |

**Mac: 20 gaps**, each with its issue:

- `auth.passkey_sign_in` missing (jagajaga/suslik-mac#40)
- `auth.passkeys.add` missing (jagajaga/suslik-mac#40)
- `chats.folders.rebuild` missing (jagajaga/suslik-mac#38)
- `chats.pins.reorder` missing (jagajaga/suslik-mac#38)
- `live.companion` missing (jagajaga/suslik-mac#39)
- `live.room` missing (jagajaga/suslik-mac#39)
- `meetings.share_summary` missing (jagajaga/suslik-mac#38)
- `meetings.speedtest` missing (jagajaga/suslik-mac#38)
- `people.voices.match_speakers` missing (jagajaga/suslik-mac#37)
- `people.voices.merge` missing (jagajaga/suslik-mac#37)
- `people.voices.not_same` missing (jagajaga/suslik-mac#37)
- `people.voices.person_name` missing (jagajaga/suslik-mac#37)
- `people.voices.sample_move` missing (jagajaga/suslik-mac#37)
- `people.voices.sample_not` missing (jagajaga/suslik-mac#37)
- `people.voices.sample_split` missing (jagajaga/suslik-mac#37)
- `people.voices.samples` missing (jagajaga/suslik-mac#37)
- `people.voices.tap_speaker` missing (jagajaga/suslik-mac#37)
- `chat.export` partial (jagajaga/suslik-mac#38)
- `connect.extensions` partial (jagajaga/suslik-mac#40)
- `people.voices.hear` partial (jagajaga/suslik-mac#37)

**iPhone: 105 gaps**, each with its issue:

- `app.badge` missing (jagajaga/suslik-mac#36)
- `auth.pair.show_code` missing (jagajaga/suslik-mac#34)
- `auth.passkey_sign_in` missing (jagajaga/suslik-mac#34)
- `auth.passkeys` missing (jagajaga/suslik-mac#34)
- `auth.passkeys.add` missing (jagajaga/suslik-mac#34)
- `cache.offline` missing (jagajaga/suslik-mac#36)
- `chat.answer_row` missing (jagajaga/suslik-mac#29)
- `chat.comments.selection` missing (jagajaga/suslik-mac#28)
- `chat.delete` missing (jagajaga/suslik-mac#29)
- `chat.edit_last` missing (jagajaga/suslik-mac#28)
- `chat.export` missing (jagajaga/suslik-mac#29)
- `chat.find` missing (jagajaga/suslik-mac#29)
- `chat.forward` missing (jagajaga/suslik-mac#29)
- `chat.inspector` missing (jagajaga/suslik-mac#29)
- `chat.meeting_context` missing (jagajaga/suslik-mac#29)
- `chat.mentions` missing (jagajaga/suslik-mac#28)
- `chat.outbox.delete_failed` missing (jagajaga/suslik-mac#29)
- `chat.read_aloud` missing (jagajaga/suslik-mac#29)
- `chat.reply` missing (jagajaga/suslik-mac#28)
- `chat.selection.document` missing (jagajaga/suslik-mac#29)
- `chat.skill_notices` missing (jagajaga/suslik-mac#29)
- `chat.sources` missing (jagajaga/suslik-mac#29)
- `chat.text_size` missing (jagajaga/suslik-mac#28)
- `chat.voice` missing (jagajaga/suslik-mac#28)
- `chat.widgets` missing (jagajaga/suslik-mac#29)
- `chats.folders.manage` missing (jagajaga/suslik-mac#27)
- `chats.folders.rebuild` missing (jagajaga/suslik-mac#27)
- `chats.folders.similar` missing (jagajaga/suslik-mac#27)
- `chats.folders.suggestions` missing (jagajaga/suslik-mac#27)
- `chats.folders.suggestions.multiselect` missing (jagajaga/suslik-mac#27)
- `chats.folders.suggestions.review` missing (jagajaga/suslik-mac#27)
- `chats.merge` missing (jagajaga/suslik-mac#27)
- `chats.multiselect` missing (jagajaga/suslik-mac#27)
- `chats.pins.reorder` missing (jagajaga/suslik-mac#27)
- `connect.setup` missing (jagajaga/suslik-mac#34)
- `graphs.circles.lines` missing (jagajaga/suslik-mac#33)
- `graphs.circles.names` missing (jagajaga/suslik-mac#33)
- `graphs.circles.zoom` missing (jagajaga/suslik-mac#33)
- `inbox.multiselect` missing (jagajaga/suslik-mac#30)
- `inbox.open` missing (jagajaga/suslik-mac#30)
- `inbox.reply` missing (jagajaga/suslik-mac#30)
- `live.companion` missing (jagajaga/suslik-mac#35)
- `live.control` missing (jagajaga/suslik-mac#35)
- `meetings.discuss` missing (jagajaga/suslik-mac#31)
- `meetings.export` missing (jagajaga/suslik-mac#31)
- `meetings.map` missing (jagajaga/suslik-mac#31)
- `meetings.notes` missing (jagajaga/suslik-mac#31)
- `meetings.people` missing (jagajaga/suslik-mac#31)
- `meetings.share_summary` missing (jagajaga/suslik-mac#31)
- `meetings.speaker_change` missing (jagajaga/suslik-mac#32)
- `meetings.speedtest` missing (jagajaga/suslik-mac#31)
- `meetings.transcript` missing (jagajaga/suslik-mac#31)
- `meetings.voice_naming_progress` missing (jagajaga/suslik-mac#32)
- `memory.sources.settings` missing (jagajaga/suslik-mac#33)
- `offline.cache` missing (jagajaga/suslik-mac#36)
- `people.rename` missing (jagajaga/suslik-mac#33)
- `people.voices.hear` missing (jagajaga/suslik-mac#32)
- `people.voices.match_speakers` missing (jagajaga/suslik-mac#32)
- `people.voices.merge` missing (jagajaga/suslik-mac#32)
- `people.voices.name_speaker` missing (jagajaga/suslik-mac#32)
- `people.voices.not_same` missing (jagajaga/suslik-mac#32)
- `people.voices.not_speaker` missing (jagajaga/suslik-mac#32)
- `people.voices.person_name` missing (jagajaga/suslik-mac#32)
- `people.voices.sample_move` missing (jagajaga/suslik-mac#32)
- `people.voices.sample_not` missing (jagajaga/suslik-mac#32)
- `people.voices.sample_split` missing (jagajaga/suslik-mac#32)
- `people.voices.samples` missing (jagajaga/suslik-mac#32)
- `people.voices.similar` missing (jagajaga/suslik-mac#32)
- `people.voices.skip` missing (jagajaga/suslik-mac#32)
- `people.voices.tap_speaker` missing (jagajaga/suslik-mac#32)
- `people.voices.to_name` missing (jagajaga/suslik-mac#32)
- `people.voices.undo` missing (jagajaga/suslik-mac#32)
- `search.universal` missing (jagajaga/suslik-mac#27)
- `settings.appearance` missing (jagajaga/suslik-mac#34)
- `settings.diagnostics` missing (jagajaga/suslik-mac#34)
- `settings.notifications` missing (jagajaga/suslik-mac#34)
- `settings.read_aloud` missing (jagajaga/suslik-mac#34)
- `settings.storage` missing (jagajaga/suslik-mac#34)
- `settings.telegram_mirror` missing (jagajaga/suslik-mac#34)
- `share_in` missing (jagajaga/suslik-mac#36)
- `skills` missing (jagajaga/suslik-mac#33)
- `chat.background_work` partial (jagajaga/suslik-mac#29)
- `chat.code` partial (jagajaga/suslik-mac#29)
- `chat.drafts` partial (jagajaga/suslik-mac#28)
- `chat.favourites` partial (jagajaga/suslik-mac#29)
- `chat.files` partial (jagajaga/suslik-mac#29)
- `chat.images` partial (jagajaga/suslik-mac#29)
- `chat.message_actions` partial (jagajaga/suslik-mac#29)
- `chat.paste` partial (jagajaga/suslik-mac#28)
- `chat.selection.text` partial (jagajaga/suslik-mac#29)
- `chat.tables` partial (jagajaga/suslik-mac#29)
- `chat.thinking` partial (jagajaga/suslik-mac#29)
- `chats.auto_rename` partial (jagajaga/suslik-mac#27)
- `chats.folders.shortcuts` partial (jagajaga/suslik-mac#27)
- `chats.picture` partial (jagajaga/suslik-mac#27)
- `chats.search` partial (jagajaga/suslik-mac#27)
- `chats.sync.drafts` partial (jagajaga/suslik-mac#28)
- `connect.extensions` partial (jagajaga/suslik-mac#34)
- `connect.google` partial (jagajaga/suslik-mac#34)
- `deeplinks` partial (jagajaga/suslik-mac#36)
- `files` partial (jagajaga/suslik-mac#36)
- `files.sort_search` partial (jagajaga/suslik-mac#36)
- `graphs` partial (jagajaga/suslik-mac#33)
- `graphs.debug` partial (jagajaga/suslik-mac#33)
- `settings` partial (jagajaga/suslik-mac#34)

App-specific on purpose (not gaps):

- `chat.newline_key` (not on Android or iPhone): A hardware keyboard's Shift-Return; a phone's on-screen Enter already makes a new line
- `meetings.upload.settings` (not on Mac or iPhone): Android's own recorder app writes to a folder the app watches; the Mac and the iPhone upload a picked file
- `updates.self` (not on iPhone): The App Store and TestFlight update the iPhone app
- `quick_ask` (not on Android or iPhone): A global keyboard shortcut and a floating panel over every app are a desktop thing
- `menu_bar` (not on Android or iPhone): The menu bar exists only on the Mac
- `keyboard_shortcuts` (not on Android or iPhone): The Mac is used with a keyboard; the phones are touch first
- `live.call_audio` (not on Android or iPhone): Android and iOS give no app another app's call sound; phones follow a Mac's call (live.companion) or listen to the room (live.room)
- `live.panel` (not on Android or iPhone): A floating window over every app is a desktop thing; the phones show the live screen and live.control
- `live.control` (not on Mac): The Mac starts and stops it from its menu bar (menu_bar, live.panel)
- `live.diagnostics` (not on Android or iPhone): It reports the Mac's capture of a call's sound (live.call_audio), which the phones don't do
- `local_mcp.host` (not on Android or iPhone): Local MCP servers and the browser they drive run on a desktop computer
- `local_mcp.firefox` (not on Android or iPhone): Local MCP servers and the browser they drive run on a desktop computer
- `local_mcp.relay` (not on Android or iPhone): Local MCP servers and the browser they drive run on a desktop computer
- `local_mcp.activity` (not on Android or iPhone): Local MCP servers and the browser they drive run on a desktop computer
- `setup.local_mac` (not on Android or iPhone): The Suslik server runs on a computer, not a phone
<!-- /generated:features -->

## Docs follow the code

`scripts/docs_check.py` fails when a generated table in the docs differs from the code, a relative link or `#anchor`
does not resolve, or a repository path named in backticks does not exist; `python3 scripts/docs_check.py --write`
regenerates the tables, and `python3 scripts/test_docs_check.py` is its self-test. Both run in CI (`ci.yml`, job
"guards"), so **CI verdict** fails on a document that has drifted.


## UI truth

What the screens say follows the rules in [CONTRIBUTING.md](CONTRIBUTING.md#ui-truth): one source of truth for each
fact, the same lifecycle for every action, plain words and local time, each with its check.
