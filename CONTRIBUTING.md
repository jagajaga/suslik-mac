# Contributing

The build, the demo and the checks are in the [README](README.md). This page is the rules the screens keep.

## Every app has every feature

A new user-facing feature lands on all three apps (Android, Mac, iPhone) in the same set of pull requests. When one
app can't have it yet, `suslik/features.yml` in jagajaga/suslik says so for that app, in one of two ways:
`platform_specific`, with the reason it belongs to the other apps only (a Mac menu bar item, an Android tile); or
`missing`/`partial`, with `<app>_deferred:` naming an open issue in the app's repository. The README lists every gap
by id with its issue, so the count goes down only by landing them. `scripts/check-features.sh` (CI) holds this:

- the vendored registry (`features.yml`, `scripts/features.py`) is jagajaga/suslik's `main`
  (`scripts/sync-features.sh` refreshes it; on `experimental`, its pull requests, jagajaga/suslik's `experimental`:
  `scripts/features_ref.py` picks the branch named like the pull request's base or the pushed branch when it is a
  channel, `main` otherwise, and CI fails when that branch cannot be read), except this app's own rows: the pull request that lands a feature flips
  its row here (to `done`, dropping the `_deferred`), and a small jagajaga/suslik pull request copies the flip to
  `main` right after the merge. Never mark this app done in jagajaga/suslik before its code is merged. A row `main`
  has done that this branch lacks is pending: a warning on a pull request, an error on this repository's main branch;
- a `// feature: <id>` marker on the screen that shows each feature the app has, in screen code only (the Mac's `Sources/Suslik` and `Sources/SuslikUI`, the iPhone's `iOS/App` and the SuslikUI views it opens; not `SuslikKit`);
- the gateway routes the app calls, listed in `gateway-calls-mac.txt` and `gateway-calls-ios.txt`, agree with the registry: no route of a feature the app
  lacks, and at least one route of each feature it has;
- a test tagged `// feature: <id>` for each feature done here (a warning for now, listing the untested ones);
- every issue a gap here names is open.

Rules: `suslik/docs/FEATURES.md` in jagajaga/suslik.

## UI truth

The person using Suslik judges it by what the screen says. Two screens that disagree, an action that says "done"
before it has done anything, a sentence broken in the middle and a word only the server knows all read as "it is
broken", even when it is not. These rules keep the screens truthful; each has a check that fails when it is broken.

**One source of truth.** Each fact is read from one field of one answer and shown the same everywhere: whether a
source is on, how much of it is in memory, whether it is current, when it runs next. A screen never works a fact out
again from other fields or keeps its own rule for it (such as "behind after three days"). When the server sends a
newer field, read that; an older server's fields are turned into it in one fallback function, and nowhere else.

**The status lifecycle.** Anything he starts (Feed Now, Back Up Now, Run Now, Restart, Send) goes through the same
steps, said the same way: queued, then running since a local time, then done with its result ("12 new days",
"nothing new") or failed with a plain reason. Never "done" before the result is known, never "started" as a result,
and never a state word the app does not know shown as it came. A button that cannot be pressed says why.

**Plain words.** Say what it means to him, not what the server calls it: memories, not episodes; "memories outside
any chat", not a namespace; "Backed up", not "Imported", for a backup. No status codes, error domains, program,
container or file names, commit hashes or ids on screen. Every error reaches the screen through `PlainReason`
(`Sources/SuslikKit/PlainWords.swift`); text the server wrote goes through `PlainText.flow`, which keeps paragraphs
but joins a line broken inside a sentence. An empty state says why it is empty (off, waiting for its first run, not
counted yet), never a bare 0 or "—".

**Local time.** Every time and date on screen is in his time zone and his 12/24-hour setting, through the time
helpers. The server sends times as timestamps, never as clock text in its own zone; a day the server writes as
"2026-11-06" stays that calendar day.

**The checks.**

- `scripts/check_plain_words.py` (CI, with its tests in `scripts/test_check_plain_words.py`) scans the strings
  catalog and the apps' UI literals for banned words, for a line break inside a sentence and for an error shown
  with `localizedDescription`. A word that is right in one place goes in `scripts/plain-words-allow.txt` as
  `term | file | why`; keep that list short.
- `Tests/SuslikKitTests/PlainWordsTests.swift` pins the plain reasons and the joining of broken lines.
- `Tests/SuslikTests/ActionStatusGuardTests.swift` runs every state and message an action can have through
  `ActionStatus` (SuslikUI/ActionStatus.swift): never done without a result, never a state word as it came, and no
  screen saying "started." or "Restarted" before it knows.
- `Tests/SuslikTests/OneSourceGuardTests.swift` fails when a screen reads a source's old fields (`status`,
  `episodes`, `memory.on`, a connector's memory copy, the catalog's status) instead of `SourceState`
  (`Sources/SuslikKit/SourceState.swift`); only the named fallback branches may.
- The time check fails on a date or time formatted outside the time helpers.

Run the check before you push: `python3 scripts/check_plain_words.py`.
