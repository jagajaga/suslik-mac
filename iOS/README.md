# Suslik for iPhone

The iPhone app lives in this repository next to the Mac app and shares its code with it: the owner's rule is that one
kind of thing is one component, written once, and that a new screen or a fix lands on both Apple apps at the same
time. Status: a first vertical slice (sign-in and pairing, chats, Memory, Settings ▸ Connections), working against a
real Suslik server and the in-process demo.

## How the code is shared

| Layer | Where | Platforms | What is in it |
|---|---|---|---|
| Logic | `Sources/SuslikKit` | macOS, iOS | gateway client, models, `Store` (chats, messages, live stream, outbox, drafts), pairing, connections, memory import, graphs, Markdown, the demo backend |
| Screens | `Sources/SuslikUI` | macOS, iOS | SwiftUI shared by both apps: sign-in and the pairing question, Settings ▸ Connections with its sheets, the memory import's status and cap, Memory's sources and data health cards, the chat row, cards, avatars, badges, sheets |
| Adapters | `Sources/SuslikUI/Platform.swift` | macOS, iOS | the only place a shared screen meets AppKit or UIKit: opening links, the pasteboard, images, colours for light and dark, checkboxes (a round check mark on iPhone), sheets (a navigation bar on iPhone), keyboards |
| Mac shell | `Sources/Suslik` | macOS | windows, menus, the menu bar, Sparkle updates, local tools, the TGUIKit chat list and conversation |
| iPhone shell | `iOS/App` | iOS | the tab bar, navigation stacks, the conversation in SwiftUI, the session lifecycle (`PhoneModel`) |

Why a package in this repository rather than a separate one: the Mac app already had SuslikKit as its own target, so
sharing meant teaching it iOS (a few `#if os(macOS)` around processes and Carbon) and moving the platform-neutral
SwiftUI into a second target, `SuslikUI`, with file moves that open branches rebase across. A repository of its own
would have made every cross-app change two pull requests and the Mac's CI fetch a private dependency. The Mac app
builds and ships from `main` exactly as before (`ci.yml`'s test, bundle and publish jobs do not depend on anything
iOS).

Guards:
- `scripts/check_shared_ui.py` (guards job): a shared screen may not use AppKit or UIKit outside `Platform.swift` or
  an `#if os(...)` block; a view type may not be defined twice across the Mac app, SuslikUI and the iPhone app (also
  as `PhoneX`, `XMac`, …); every view the iPhone app keeps for itself says why on a `// iOS only:` line.
- The Mac app's component guard tests (one card view, one badge, one sheet…) read `Sources/SuslikUI` too.

What is still per platform, and why: the conversation and the chat list (the Mac's are TGUIKit's AppKit table, with
its own selection and row layouts; the iPhone's are SwiftUI over the same `Store`, `Timeline` and `Markdown`), the
top level (sidebar and windows vs. tab bar), and the session model's platform duties (windows, updater, local tools
on the Mac). Next to move: `DataHealthSection`, `MemoryPage` and the rest of the Memory page once the Memory branches
in flight have landed, then Inbox, People and Meetings.

## Navigation

The bottom row is Chats · Files · Meetings. Every other place Android's side menu lists (Memory, Inbox, Favourites,
People, Graphs, Notes, Settings) is in the menu that Суслик's picture opens, at the top left of every tab: one tap
from anywhere, a sheet with the account at its top, as Android's menu has it. People opens a person's page (summary,
meetings, chats and notes about them; `suslik://person/<id>` opens it too); Graphs shows the circles on the Mac's
own canvas (SuslikUI's `GraphCanvas`: pinch, pan, tap, long-press) and Pulse; naming voices is still on the Mac and Android.
The brand is Суслик's own picture (`BrandMark`, from
`Resources/suslik-avatar.jpg`, the Android launcher's and the Mac icon's source) on the sign-in, the menu and Settings,
on both Apple apps; `scripts/check_shared_ui.py` fails when an emoji stands in for it.

## Offline first

The cache layer is SuslikKit's, shared with the Mac app, and the iPhone app takes it as the Mac does: its gateway keeps
each answer in the account's folder (`ResponseCache`, `PhoneModel.gateway`), the Store keeps the chats, folders,
favourites and recent messages there (`useKept`) and the changes made offline (`ActionQueue`), and Chats, a chat, Files,
Inbox, Memory, People and Meetings draw what is kept first, with SuslikUI's one `FreshnessIndicator`. Unsent messages
wait in the outbox and go out when the server answers, idempotent per `clientId`. The account's folder goes at sign-out.

Time to first content (the chat list's rows, from the process's start), measured by `scripts/ios-shots.sh` on the Mac builder's
simulators with the demo backend and a Debug build, with the steps on the way: about 3 s on the Mac builder (its load average
was in the hundreds while simulators booted), of which about 2.6 s pass before the app's own code runs (the Debug build's
launch in the simulator) and 0.4–0.7 s from the app's start to the rows (session and store 3 ms, first frame about
100 ms, the demo's chat list about 400 ms later). Earlier runs on a quieter Mac: 1.1–1.3 s in all. CI prints each run's
numbers and steps in its summary.

## Build, test, pictures

On a Mac with Xcode 27 and the iOS simulator runtime (`xcodebuild -downloadPlatform iOS`):

```sh
open iOS/Suslik.xcodeproj                 # or:
scripts/ios-test.sh                       # unit tests on a simulator of its own (kept, shut down after)
scripts/ios-shots.sh /tmp/ios-shots       # demo pictures: iPhone SE and iPhone 18 Pro Max, light and dark
```

Launch options: `-demo` (the in-process demo backend), `-screen login|chats|chat|memory|settings|connections`,
`-appearance light|dark`. The app opens `suslik://pair?...` links and `https://<server>/pair?code=...` landing links
(the pairing question asks first). The icon is made from the official picture by `scripts/make-ios-icon.sh`.

CI (`ci.yml`, job "iPhone app (Mac)"): builds the app and its tests for the simulator on the self-hosted Mac
runners whenever a change touches `iOS/` or the shared code (`scripts/ci-changes.py` decides), and runs its unit tests
on a simulator when `iOS/` itself changed. It never gates the Mac app's publishing, and main does not build it again.
Every night (`ios-nightly.yml`, or on demand from Actions) the unit tests run on a simulator and the
pictures are taken: the run's `ios-shots-…` artifact.

## Distribution

The iPhone app is in TestFlight (App Store Connect app "Suslik Assistant", `me.jagajaga.suslik.ios`, team P7VZX463FJ),
by invite until it has a public link. Upload a build with "iPhone TestFlight" in Actions (`.github/workflows/ios-testflight.yml`,
on demand, on the Mac builder): `scripts/ios-testflight.sh` archives, signs and uploads it. The build number is the commit's time.

Signing is manual, Apple Distribution from the start, and the upload only uses what is already set up:
`scripts/ios-signing.py` checks, read only (GET requests to the App Store Connect API, nothing written), that the app
id is registered, that exactly one Apple Distribution certificate is a valid identity in the signing
keychain with 30 days or more left, and that the App Store profile "Suslik iPhone App Store" is active, holds that
certificate, has 30 days or more left and is installed in Xcode's profile folder exactly as App Store Connect has it.
The current build omits Apple push. It uses the live connection while open and skips the notification prompt and
token registration. To restore push, restore both the APNs entitlement and the remote notification background mode.
The signing check then also requires Push Notifications on the app ID and production push in the profile.
When a check fails the run stops before building, with one plain line (`ios-signing: <what>: <why>; nothing was
changed`) and exit 3; it never creates, deletes or installs a certificate or profile. So the archive never asks for a
Development profile (an iPhone one needs a registered device), and Xcode never writes a certificate into a keychain
itself (it cannot from a runner). The script runs in the user's session and unlocks the signing keychain as
`scripts/notarize.sh` does.

What it needs, on the Mac builder only (mode 600; nothing secret in GitHub):

- `~/.suslik-signing/asc.env`: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` (the `.p8` beside it) and `APPLE_TEAM_ID`
  for an App Store Connect API key (Users and Access ▸ Integrations ▸ Team Keys) that may read certificates and profiles.
  To select a replacement profile, set `ASC_IOS_PROFILE_NAME` here to its exact name. The same checks apply and a
  missing replacement stops the upload. Leave it unset to use "Suslik iPhone App Store".
- `~/.suslik-signing/signing.env`: the signing keychain and its password file (as for the Mac app).
- The app record in App Store Connect (the API cannot create apps).

Set up by hand, and again before the certificate or profile has under 30 days left (the margin is an early warning:
a TestFlight build does not expire with them): one Apple Distribution certificate with its key in the signing
keychain (remove any other usable one), and the App Store profile for that certificate, downloaded into
`~/Library/Developer/Xcode/UserData/Provisioning Profiles/<uuid>.mobileprovision` (a different copy in
`~/Library/MobileDevice/Provisioning Profiles` also stops the upload). Only runs from `main` carry this check: a
branch made earlier carries the old script, which made and deleted certificates and profiles.

The app answers the export compliance question in its Info.plist (`ITSAppUsesNonExemptEncryption` NO): it uses HTTPS
through the system, signatures and hashes only, all exempt.

## Parity with the Android app

The feature registry (`features.yml`) has the iPhone's own column, `ios:`, checked by `scripts/check-features.sh`
(`features.py check --platform ios`); `scripts/parity-report ios` lists what the iPhone lacks and why. The list
below is the earlier hand-made view: ✅ done on iPhone, ◐ partly, ☐ not yet.

**Account and chats**
- ✅ `auth.sign_in` sign in (server, user, password, code); demo · ✅ pairing links (`suslik://pair`, landing link) with the question first
- ✅ `chats.list` list, previews, times, unread dots, badge on the tab · ✅ the bottom row Chats · Files · Meetings, the menu for the rest · ✅ `chats.new` · ✅ `chats.telegram` marked, writable
- ✅ `chats.search` (titles and last messages, then the server's message search; a hit opens the chat at the message) · ✅ `chats.actions` touch and hold: pin, read/unread, mute, rename (empty: Suslik names it), archive, delete; swipes for the usual ones · ✅ `chats.archive` with the archived list · ✅ `chats.picture` (the chat's picture opens New Picture and Use Emoji Only)
- ☐ `search.universal` · ☐ `chats.merge` · ☐ `chats.folders` and its suggestions, review, similar, multiselect · ☐ `chats.multiselect`

**In a chat**
- ✅ `chat.stream` live replies, catch-up, recheck · ✅ `chat.outbox` sending / failed / Resend, offline · ✅ `chat.markdown` · ✅ `chat.cards` (the shared CardView) · ✅ `chat.long_messages` · ✅ `connection.status`
- ◐ `chat.thinking` (live steps; not the finished runs) · ◐ `chat.code` (wrapped, no viewer) · ◐ `chat.tables` (no viewer) · ◐ `chat.images` (whole; not full size) · ◐ `chat.files` (rows; no open or share) · ◐ `chat.drafts` (text) · ◐ `chat.selection.text` (system selection) · ◐ `chat.message_actions` (copy, read aloud, favourites, continue in a new chat, delete a failed message)
- ✅ `chat.reading_position` opens at the first unread under "New Messages"
- ✅ `chat.attach` photos (several at once) and files from the + menu, removable before sending, uploaded through the outbox
- ☐ ☐ `chat.background_work` cards · ☐ `chat.paste` · ☐ `chat.voice` · ✅ `chat.read_aloud` (a reply's button and menu, gateway TTS or the iPhone's voice) · ☐ `chat.sources` · ☐ `chat.answer_row` · ☐ `chat.widgets` · ☐ `chat.reply` · ☐ `chat.mentions` · ☐ `chat.comments.selection` · ☐ `chat.selection.document` · ☐ `chat.find` · ☐ `chat.forward` · ✅ `chat.favourites` (star from the message menu; the list opens the chat at the message) · ✅ `chats.sync.pins_favourites` (pins, stars and the Favourites list follow the other devices) · ☐ `chats.sync.drafts` · ◐ `chat.export` (the whole chat as Markdown through the share sheet) · ☐ `chat.text_size` · ☐ `chat.skill_notices` · ☐ `chat.meeting_context` · ☐ `chat.edit_last` · ☐ `chat.inspector`

**Memory, data, sections**
- ✅ `memory.page` import progress, backlog, cap (Your Cap), pauses, sources with Import…, from the server's precomputed status · ✅ `offline.cache`, `cache.offline` (the shared cache; see Offline first)
- ✅ `memory.cards` what Suslik knows: the subjects, a subject's cards and a card with its messages (the Mac's views, shared)
- ✅ `graphs.debug` (each source's freshness and counts, warnings, and the review of the data's problems with their fixes: the Mac's, shared)
- ✅ `files` and `files.sort_search` (every file by date, search with the files' text, the kind filter, the Mac's Sort menu, Quick Look; touch and hold to share or show in chat; Select to share several or save them as one zip) · ◐ `meetings` and `meetings.recording` (the shared MeetingRow, search, a meeting's summary, key points, decisions, action items, the shared transcript (tap a line to play from it) and player (speed, skip), people with samples, the meeting's notes, Discuss in a Chat, and sharing it as Markdown; no naming yet) · ✅ `inbox` (list, unread, swipe to read or dismiss, search) · ✅ `inbox.open`, `inbox.reply` (the shared item page: Open, the bot's buttons, Reply; an add-on's Review and Approve opens its approval sheet) · ✅ `inbox.multiselect` (Edit: read or dismiss several, Mark All as Read)
- ◐ `graphs`: ✅ the circles on the Mac's own canvas (shared GraphCanvas: pinch, pan, tap a person to open them, tap a circle or a line, long-press for actions, rename) and Pulse; ☐ Person, How You Know, Meetings · ☐ meetings' export, map, upload, voice naming · ☐ `people`, person page, voices · ☐ `notes` · ✅ `skills` a skill's page from its link or a search result (the Mac's SkillView, shared)

**Settings**
- ✅ `connect.list` Settings ▸ Connections (shared with the Mac) · ✅ `connect.setup` the first run's Connect Your Sources after a sign-in or pairing, once per server (the Mac's sheet) · ✅ `settings.devices` list, sign a device out, and Connect a Device (a code and its QR, `auth.pair`) · ◐ `auth.passkeys` list and remove (adding one is Android's)
- ✅ `connect.google`: Google's page opens in a sign-in window over the app (ASWebAuthenticationSession), so the app stays in front and its listener on 127.0.0.1 hears Google's answer; the window closes once it came
- ◐ `connect.whatsapp`, `connect.telegram`, `connect.bot`, `connect.modules`: the Mac's sheets, shared; not yet tried on a phone against the server
- ✅ `settings` (one list: account, server, Chats, Notifications, Appearance, Read Aloud, Connections, Secrets, Backups, Devices, Passkeys, Storage, Diagnostics, Updates, version, sign out) · ✅ `settings.read_aloud` (the Mac's page, shared: ElevenLabs voices to hear, or the iPhone's own voice)
- ✅ `settings.notifications` (allowed, the server's push, the system's settings) · ✅ `settings.appearance` (light, dark, automatic) · ✅ `settings.storage` (cache, Clear Cache) · ✅ `settings.diagnostics` (sent by itself, Send Now) · ✅ `settings.telegram_mirror` (Settings ▸ Chats): the Mac's pages, shared in SuslikUI's SettingsSections · ☐ `settings.secrets` and `secrets.*` (the shared device key, `MacKey`, works on iPhone; the pages are not moved yet)

**System**
- ✅ `look.glass` (iOS 26's own Liquid Glass bars and tab bar)
- ◐ `deeplinks` (every place the iPhone has: chats, files, meetings and a meeting, people and a person, notes, the inbox and an item, memory, skills, settings pages, pairing; not the map)
- ☐ `notify.push` and `notify.actions` (needs APNs on the gateway: a push route and the team's key) · ✅ `app.badge` (the unread chats, once notifications are allowed) · ◐ `share_in` (files: Open in / Copy to Suslik make a new chat with them in its composer; text alone needs a share extension) · ☐ `updates` (TestFlight does it)
- ☐ Live assistant: `live.session`, `live.ask`, `live.quick`, `live.panel` (on iPhone: a Live Activity and the Dynamic Island instead of a floating panel), `live.meeting`, `live.room` (the phone on the table), `live.companion`
