# Publishing (the author's setup)

This is how the author's builds are made and shipped. None of it is needed to build the app or run it with `--demo`
(see the README). A fork replaces the server, the signing keys and the runners with its own.

## Defaults and where they come from

| What | Where | Default |
| --- | --- | --- |
| Gateway the app signs in to | the sign-in form | none: a fresh install asks |
| Sparkle feed | `<server signed in to>/app/mac/appcast.xml` (`FeedSource`, `Sources/Suslik/Updates.swift`) | none until signed in |
| Where releases are published | this repository's GitHub releases (`scripts/publish.sh`, `scripts/github-release.sh`) | the only place |
| Sparkle public key | `SU_PUBLIC_KEY`, else the one in `scripts/bundle.sh` | the author's key |
| Sparkle private key | `SPARKLE_KEY_FILE`, else `~/.suslik-signing/sparkle-ed25519.key` on the publishing Mac | never in the repo |

No server is in the repo or the app, and CI uploads to none. The sign-in form asks for one (prefilled, after signing
out, with the last one), and Sparkle starts once there is a session: it checks the appcast of that session's server (the
last one, after signing out). An install from before this had `SUFeedURL` in its Info.plist; its saved session
(`suslik.session.meta` in the app's defaults, the token in the Keychain) is on the same server, so after updating it
checks the same feed.

`scripts/check_hosts.py` (CI: `ci.yml`, job "guards") fails if a URL in `Sources/`, `Resources/`, `scripts/` or
`.github/` names a host that is not on its list (the services the app talks to, Apple, GitHub, Sparkle and the reserved
example names), so no one's own server can come back into the repo; `scripts/test_check_hosts.py` proves it fails on an
unknown one.

## Updates

Sparkle 2 (Suslik ▸ Check for Updates…, Settings ▸ General ▸ Updates). Every push to `main` is published by
`.github/workflows/ci.yml` on the self-hosted runners on the Mac builder, once its tests pass, to this repository's GitHub
releases and nowhere else: `scripts/publish.sh` zips the bundle, signs the zip with the EdDSA key (its public half is
`SUPublicEDKey` in `scripts/bundle.sh`) and uploads that very zip to the release `v<version>`, with a `sparkle.json`
that describes it. The build number (`CFBundleVersion`, what Sparkle compares) is the commit's UTC time,
`YYYYMMDDhhmmss`; the version shown is one patch above the latest GitHub release (`scripts/next-version.sh mac`, which
reads it with the job's `GITHUB_TOKEN`; a local run without one shows `VERSION`).

Every Suslik server (the owner's like anyone's) reads these releases and serves its own apps' appcast from them at
`/app/mac/appcast.xml`, the feed the app already checks; nothing in this repository knows which servers do. A release's
`sparkle.json` is all a server needs for its appcast item:

```json
{"version":"1.2.3","build":20261204101500,"asset":"Suslik-1.2.3.zip","length":12345678,"edSignature":"<base64>","minimumSystemVersion":"26.0","sha256":"<hex>","notes":["…"]}
```

`asset` is the release's zip of that name (also uploaded as `Suslik.zip`), `length` and `sha256` its size and hash,
`edSignature` the `sign_update` signature of exactly those bytes, `build` the `CFBundleVersion` and `minimumSystemVersion`
the app's `LSMinimumSystemVersion`. `sparkle.json` is uploaded last and taken down first on a re-run, so a release never
shows one that describes other bytes; a release without it (before this, or a publish cut short) is not one to serve.

Before uploading, `publish.sh` checks the signature against the app's own `SUPublicEDKey`, and `scripts/update_path.py`
checks the build against the releases people have installed, one per channel: the newest earlier GitHub release with a
`sparkle.json`, prerelease or not (upstream), and the newest such full release (stable); else, before there was one, the
latest release's `Suslik.zip`. Each is read from its zip's `Info.plist`. The build number must compare
higher as Sparkle compares it, the zip's signature must verify with that release's `SUPublicEDKey` and the minimum
macOS must not be raised. A build that fails any of them would be published and reach no one, so `publish.sh` stops
instead. Which feed an installed app reads is not checked: each reads the appcast of the server it signed in to.

`sparkle.json` carries the build's notes (`notes`, a JSON array): `scripts/changelog_notes.py` reads the `Changelog:`
paragraphs (a paragraph ends at a blank line; `Changelog: none` is left out) of the commits since the previous release
tag, or of the last 14 days without one. A server lists them per build in `GET /api/v1/updates`, and Settings ▸
Updates shows them as "In This Version" and "What's New in …".

Updates install themselves: `SUAutomaticallyUpdate` is on in `Info.plist` (Settings ▸ General can turn it off), and a
downloaded update installs and relaunches the app once the Mac has had no input for ten minutes and no live session is
running (`UpdateInstallTime`, `Updates.installWhenIdle`), or on Quit if that comes first. Sparkle's defaults left a
found update waiting for the app to come to the front and for "Install Update" to be clicked, or for a Quit, which an
app open for days never got, so an install could stay on an old build while later ones were published. A downloaded
update also installs when the screen locks or sleeps (a laptop whose display sleeps before ten idle minutes never got
there otherwise).

When an install still stays behind, it is said, not left silent (`Updates`, `UpdateHealth`, `UpdateWatch`):

- Sparkle shows no one a background check or install that fails. The app keeps what the last check said
  (`updater(_:didFinishUpdateCycleFor:error:)`: a failed download, validation or install, a newest build that needs a
  newer macOS) and reports it with its version in the `updates` section of its diagnostics.
- A copy that cannot replace itself (run from the disk image, translocated by macOS, a folder that needs an
  administrator's password) says why; Sparkle only says so on a check by hand.
- The server judges every signed-in app against the published releases (`devices` of `GET /api/v1/updates`); when this
  Mac is far behind, or knows it cannot install what is out, a banner above the chat list and on Settings ▸ Updates says
  so, with Install the Update and Download (`releases/latest/download/Suslik.dmg`).
- Not a cause: a Developer ID team change between builds. With a valid EdDSA signature under the unchanged key, Sparkle
  accepts a new code signing identity.

On a Mac that stayed behind, Sparkle's own log says what happened:
`log show --last 7d --predicate 'subsystem == "org.sparkle-project.Sparkle"'`; its settings are in
`defaults read me.jagajaga.suslik.mac` (`SUEnableAutomaticChecks`, `SUAutomaticallyUpdate`, `SULastCheckTime`,
`SUSkippedVersion`), which override `Info.plist`.

## Runners

Mac work runs only on the self-hosted runners on the Mac builder (one Mac, several runners, all launchd
daemons of one account, set up by `scripts/runner/setup.sh`):

| Label | Runners | What runs there |
| --- | --- | --- |
| `suslik-light` | two | `ci.yml`'s plan, guards, publishing and verdict: nothing that compiles, so they never wait behind a build |
| `suslik-heavy` | three (`suslik-pr-1`, `-2`, `suslik-main-1`) | pull requests' builds and tests: `swift test`, the release build when the Mac app changed (signed and notarized), the iPhone app |
| `suslik-pr` (and `suslik-mac`) | two | the nightly iPhone run and the manual workflows; at nice 10 |
| `suslik-main` | two | main's release build (when no pull request built its tree's) and main's tests; `suslik-main-2` runs nothing else |

The heavy jobs share the Mac through slots (`scripts/runner/slot.py`), held only while a step compiles or uses a
simulator: at most two compiles at once (`SUSLIK_HEAVY_SLOTS`, each told to use cores / slots compiler processes, so load
stays at the core count) and one booted iPhone simulator (`SUSLIK_SIM_SLOTS`; `suslik-ci-sim-N`, kept booted between
jobs, reset after each, shut down after 30 minutes unused). Waiters queue by priority: main's runs, then pull
requests' tests, then their release builds, then builds by hand. A build by hand on the Mac builder waits for a slot
with `python3 /opt/suslik-runners/hooks/slot.py run cpu -- <command>` (`slot.py status` shows who holds and waits),
and an iPhone simulator of its own boots inside the simulator slot with `slot.py run sim --device <its name> --
<command>` (the slot's own simulator is left alone; the named one is shut down when the command ends). A compiler or a
simulator booted by hand outside a slot is lowered to nice 15 by the watchdog, and, with `stray-background` in the
runners' folder set to `on`, moved to the background band (efficiency cores, throttled disk; `dry-run` only logs it).
Only the runners' own account's processes are touched, never root's or those of an account listed in
`stray-never-users` there (without that list nothing is moved); `slot.py nice-strays --list` shows, per account, how
many of its processes it would touch. Jobs of other workflows (and of an older `ci.yml`) hold a
compile slot for their whole run, from the job hook.

The simulator slot's simulator is reset after each job while the slot is still held, so the next job gets it clean
and booted. After a job that passed (`slot.py give sim --outcome ${{ job.status }}`) the reset is light and takes
seconds: the apps a job installed are removed; privacy grants, keychain, pasteboard and status bar are reset;
appearance, text size and contrast go back to those of the golden simulator; then its photos, contacts, locale and
languages are checked against the golden's. A full reset replaces the simulator with a clone of the golden simulator
(`suslik-ci-golden`, a simulator past its first boot) and boots it, holding a compile slot until it settles, so a
boot never runs beside two builds. It runs after a job that failed, was cancelled or ended without saying, every
20 jobs (`SUSLIK_SIM_FULL_EVERY`), nightly between 02:00 and 05:00 (the watchdog, when the slot is free), when the
light reset finds something it cannot put back, and after every job if `sim-reset` in the runners' folder says
`full`. The golden simulator is made again, before any clone, whenever Xcode or the iOS runtime differs from the
one it was made with (`heavy-sim/golden.json`). Each reset adds a line to `heavy-sim/sim.N.resets`: light or full and
why, how long, the simulator's CPU-seconds until it settled, how long it waited for a compile slot. Measured on the
Mac builder: an erase and boot costs about 940 CPU-seconds over 7 minutes, a clone of the golden about 540 over
2 minutes, a light reset about 20 over 20 seconds.

Before and after every job, `scripts/runner/job-hook.sh` kills what an earlier job on that runner left running (a
cancelled `swift test`'s helper, an xcodebuild) and shuts down its simulators; every minute `scripts/runner/watchdog.sh`
kills a job whose worker stalled while starting, a job past every time limit (so a hung, force-cancelled job no longer keeps its runner busy), build and test
processes no job owns after 40 minutes, and simulators of runners with no job. With `leftovers` in the runners' folder
set to `on` (and a `stray-never-users` list), it also stops what an ended or cancelled job left running under its
runner's `_work` or `cache/<runner>` (a compiler, a test helper), 2 minutes after that job when no job runs on that
runner, only the runners' account's processes; `dry-run` only logs it. Once an hour it deletes what grows with every
job and nothing else removes (`slot.py tidy`): each runner's `_diag` logs older than 7 days, and the build directories
in `cache/` of a runner that no longer exists, once unused for 14 days; and it logs a `WARNING` when the disk has
under 20 GB free (`SUSLIK_DISK_WARN_GB`). Its log is `watchdog.log` in the runners'
folder.

The workflows there: `ci.yml` (tests, bundle, publish), `ios-nightly.yml` (the iPhone app on the simulator) and `build.yml`, `looks.yml`, `crash-hunt.yml` (screenshots and stress
runs, on demand). The runner is a launchd daemon, outside any screen session, so the app's capture and stress runs go
to that Mac's logged-in screen session (`scripts/screen-session.sh`), as the runner's user; there the app puts its
window on a Retina display of its own (`--capture-display`) and takes pictures of its own windows, which needs no
screen-recording permission. Nothing on that screen waits for a click.

`local-setup.yml` (Actions > Local setup; on demand only: no push, pull request or schedule trigger) runs "Run Suslik
on This Mac" end to end on the Mac builder: `swift run SuslikCheck --local-setup` installs the runtime and a Colima VM (profile `suslik-e2e`, under
`$RUNNER_TEMP`), sets Suslik up through the app's own `LocalSetup`, pairs as the Mac, waits for a streamed chat reply,
checks Tailscale's TLS key for the public name is inside the VM, and removes everything (also on a cancelled run; a last
step deletes a leftover profile). The run's input `ai_provider` (job env `E2E_AI_PROVIDER`) picks the chat provider:
`openai` (the default) sets up `AI_PROVIDER=openai-key` with `SUSLIK_E2E_OPENAI_KEY` as `OPENAI_API_KEY`; `anthropic` sets
up `anthropic-key` with `SUSLIK_E2E_ANTHROPIC_KEY`. OpenAI is only the chat provider: the knowledge graph keeps the
server's own local embedder. It needs `SUSLIK_E2E_TS_AUTHKEY` (an ephemeral, pre-approved auth key tagged
`tag:suslik-e2e` of a dedicated test tailnet whose policy allows Funnel for that tag), `SUSLIK_FETCH_TOKEN` (a token that
can read the server's pre-release) and the chosen provider's key (a test key with a small spending limit), and exits at
once, naming the missing ones, without them; any other `E2E_AI_PROVIDER` value fails the same way. Both AI keys reach
the step as environment only, never as arguments, and both are masked in its log whichever is used. It sets up the server release pinned in
`LocalSetup.releaseTag` (`SUSLIK_FETCH_TAG` overrides it), which contains `setup_boot.py` (`SUSLIK_TLS=external`). Locally, `swift run SuslikCheck --local-setup` does the same with the variables in the
environment.

The e2e machine joins the tailnet as `suslik-e2e-<GITHUB_RUN_ID>` (a short random id outside CI; always matching
`^[a-z0-9-]{1,63}$`) and never as `suslik`, the name the real app uses, so it cannot collide with a real node. It signs out
(`tailscale logout`) before its VM is deleted on every way out (success, failure, cancel, the 80-minute deadline; a failed
logout is logged, the delete still runs), and the workflow's last step logs out again if the VM is still running. Nothing
there targets another node or calls the Tailscale admin API. `SUSLIK_E2E_TS_AUTHKEY` is a Tailscale auth key for the e2e
job's tailnet; the key is ephemeral, so the node is removed when it goes offline.

`ci.yml` runs for every pull request and push to main, and its job **CI verdict** is the one check a merge waits for.
A pull request runs on the Mac only what it touches (`scripts/ci-changes.py`): the tests for code, the bundle for
what the app is made of, the iPhone app's simulator build for it and the shared code (its simulator tests only when
`iOS/` changed), nothing for docs. They run side by side, each in a build directory its runner keeps
(`scripts/ci-scratch.sh`), so a push compiles only what changed. A tree whose tests already passed (the same commit tree
and compiler, in any run) is not tested again, nor is a commit that changes nothing the tests read on top of a tree
that passed. Every merge to main is published, so every pull request also builds, signs and notarizes the release of
its merge result (the next version, the run's time as the build number) beside its tests, and keeps it by tree on the
Mac. A branch must be up to date with main to merge (branch protection: strict status checks), so the squashed tree is
the one the pull request tested: main then reuses both its tests and its release, and the publish job (on a light
runner) only checks and uploads it. A main run whose tree no pull request built (main moved, a clean run) builds and
notarizes its own while its tests run. Main does not build the
iPhone app (its pull request did; `ios-nightly.yml` builds and tests main's every night). Every self-hosted job carries
`if: github.repository_owner == 'jagajaga' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository)`:
a pull request from a branch of this repo runs on the Mac, one from a fork never does.
`scripts/check_workflows.py` (CI: `ci.yml`, job "guards") fails if that ever changes.
The same job runs `scripts/docs_check.py`: the generated tables in the documents (this file's workflows, the README's
features) must match the code, and their links and repository paths must resolve.

## What "Run Suslik on This Mac" pins

The app's setup of a server on the user's Mac (the README's [Run Suslik on This Mac](../README.md#run-suslik-on-this-mac))
downloads nothing unpinned. Colima, Lima, the Docker CLI and Tailscale for the VM are pinned by version and SHA-256 in
`RuntimeManifest` (`Sources/SuslikKit/Setup/Runtime.swift`): a new version needs its new hashes there, from the
project's own checksum file where it publishes one. The server is the release named by `LocalSetup.releaseTag`
(`Sources/SuslikKit/Setup/LocalSetup.swift`), fetched inside the VM and checked against the release's `SHA256SUMS`;
`SUSLIK_FETCH_TAG` overrides it and `SUSLIK_FETCH_TOKEN` reads a release that is not public (both from the environment,
for checks only). Moving to a new server release is a change of that tag, run through the e2e below before it merges.

## Workflows

Every workflow, generated from its header comment and triggers by `scripts/docs_check.py --write`:

<!-- generated:workflows -->
| Workflow | Triggers | What |
|---|---|---|
| `build.yml` | workflow_dispatch | Tests, the app bundle (Developer ID signed, notarized and stapled from the Mac builder's signing keychain, scripts/notarize.sh), screenshots and the stress run, on the Mac builder. |
| `cancel-closed.yml` | pull_request | A pull request that is merged or closed stops its CI at once. |
| `ci.yml` | push, pull_request, workflow_dispatch | Every pull request and push to main: one run, one verdict (the job "CI verdict", the only check a merge needs to wait for). |
| `crash-hunt.yml` | workflow_dispatch | Runs the demo flow (the screenshot run: chats, a streamed reply, cards, Files, Favourites, the forward sheet, the person and meeting panels, quick ask, the menu bar window) many times and keeps every … |
| `experimental-sync.yml` | schedule, push, workflow_dispatch | Keeps the `experimental` branch (Suslik Exp's, docs/EXPERIMENTAL.md) up to date with main: twice a day, or on demand (Actions > Experimental sync), main is merged into it when it merges cleanly, … |
| `experimental.yml` | push, workflow_dispatch | Suslik Exp, the experimental channel's app (docs/EXPERIMENTAL.md). |
| `ios-nightly.yml` | schedule, workflow_dispatch | Every night on main, and on demand on any branch: the iPhone app's unit tests on a simulator and its pictures on the iPhone SE and the iPhone 18 Pro Max, light and dark, on the demo backend … |
| `ios-testflight.yml` | workflow_dispatch | On demand: archives the iPhone app (iOS/) on the Mac builder, signs it for the App Store and uploads it to TestFlight (scripts/ios-testflight.sh). |
| `local-setup.yml` | workflow_dispatch | "Run Suslik on this Mac" end to end on the Mac builder: the app's own LocalSetup installs the runtime and a Colima VM (profile suslik-e2e) under $RUNNER_TEMP, sets Suslik up with a tagged ephemeral … |
| `looks.yml` | workflow_dispatch | Screenshots and the stress run on the Mac builder (tests: ci.yml): the app is bundled once, then one job per look, window size and language captures its own set (scripts/looks.sh: red unless every … |
| `promote.yml` | workflow_dispatch | Makes a published build the stable release (scripts/promote.sh): the prerelease v&lt;version> that main published (the upstream channel, scripts/github-release.sh) becomes a full release and the latest, … |
<!-- /generated:workflows -->

## Signing and notarization

`build.yml` signs every build with Developer ID, notarizes it with Apple and staples the ticket
(`scripts/notarize.sh`, using `scripts/sign-lib.sh`). Nothing secret is in GitHub: the certificate, the notary
credentials and their keychain live on the Mac that runs the jobs.

| Name | Where | What |
| --- | --- | --- |
| `APPLE_TEAM_ID` | repository variable | Team ID; picks the `Developer ID Application: … (TEAM)` identity |
| `~/.suslik-signing/signing.env` | on the runner Mac, mode 600, never in the repo | `SIGNING_KEYCHAIN` (the keychain holding the identity and its intermediate), `SIGNING_KEYCHAIN_PASSWORD_FILE` (a file with its password), `NOTARY_PROFILE` (a `notarytool store-credentials` profile in that keychain) |

The notary profile can hold either an App Store Connect API key or an Apple ID with an app-specific password;
`notarytool store-credentials` accepts both and the script only names the profile.

A runner on that Mac is a launchd daemon, outside the user's login session, where codesign finds no valid identity:
the script re-runs itself inside the session with `sudo -n launchctl asuser`, so the runner user needs passwordless
`sudo` (as `scripts/screen-session.sh` does for the screenshots).

The script unlocks the keychain, adds it to the user search list, signs inside out (Sparkle's helpers, the framework, the
app with `Resources/Suslik.entitlements`) with the hardened runtime and a secure timestamp, submits to the notary service
and waits, staples, and requires `spctl` to answer `source=Notarized Developer ID`. On any exit it restores the search
list exactly and locks the keychain. The runners on one Mac share a user and a search list, so the script takes an
exclusive lock on `~/.suslik-signing/lock`. Known limitation: other projects' build scripts on the same Mac
do not take that lock, so avoid running them at the same moment.

## What a push to main publishes

The bundle job signs and notarizes the app (`scripts/notarize.sh`); the publish job then runs `scripts/publish.sh
out/Suslik.dmg` with the job's `GITHUB_TOKEN` (the only job with `permissions: contents: write`). With
`SUSLIK_REQUIRE_NOTARIZED=1`, which the job sets, `publish.sh` refuses an app without a `Developer ID Application`
authority or a valid stapled ticket ("not notarized: refusing to publish") before it uploads anything. It signs the zip
for Sparkle, runs the checks above, writes `out/sparkle.json` and has `scripts/github-release.sh` create the release
`v<version>` and attach the signed zip as `Suslik-<version>.zip` and `Suslik.zip`, the image as `Suslik-<version>.dmg`
and `Suslik.dmg`, and `sparkle.json` (a re-run replaces them). Nothing goes anywhere else. The stable download links are
`https://github.com/jagajaga/suslik-mac/releases/latest/download/Suslik.zip` and `…/Suslik.dmg`; the website links the
disk image.

### Release channels

Versions stay plain (`v2.1.N`, one patch above the highest release or tag, stable or not: `scripts/next-version.sh`);
GitHub's prerelease flag is the channel. Every main build is published as a **prerelease** that is not the latest: the
upstream channel. A server on the upstream channel builds its apps' appcast from every release, prereleases included;
one on the stable channel from full releases only. The apps follow their server: Settings ▸ Updates shows
the server's channel and lets the owner change it (`channel` of `GET /api/v1/updates`, `PUT /api/v1/updates/channel`).

The experimental channel is another app, Suslik Exp, built from the `experimental` branch and published as the
prereleases `exp-<version>` with `sparkle-exp.json` instead of `sparkle.json`, which no stable or upstream server reads
and promote never takes: [EXPERIMENTAL.md](EXPERIMENTAL.md).

**Promote to stable** (Actions > Promote to stable, `.github/workflows/promote.yml`, `scripts/promote.sh`) makes a
published prerelease a full release and the latest, with no rebuild: the tag given, or the newest prerelease. A missing
tag or a draft is refused. From then on stable servers serve it and the `releases/latest/download/…` links point at it.

The disk image (`scripts/make-dmg.sh`, built by the bundle job right after the app is notarized) is what people install
from: it opens to the app, an arrow and an Applications shortcut over a light background (`scripts/dmg-background.swift`,
1x and 2x, dithered), with the Finder layout written by `scripts/dmg_layout.py` (no dmgbuild). `scripts/notarize.sh
out/Suslik.dmg` signs, notarizes and staples the image itself, so Gatekeeper opens it with no warning; the publish job
refuses to publish (`github-release.sh --check-dmg`) an image without a Developer ID signature, a stapled ticket and
Gatekeeper's "Notarized Developer ID". Opened from anywhere but Applications, the app offers once to move itself there
(`Sources/Suslik/MoveToApplications.swift`).

Note for the owner: the first Developer ID update changes the app's code requirement, so macOS asks once again for the
Keychain item (choose Always Allow) and for the microphone. Sparkle accepts the change because the EdDSA key stays the
same (Sparkle allows changing the Apple certificate or the EdDSA key, not both at once).
