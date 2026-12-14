#!/usr/bin/env python3
"""Writes Sources/Suslik/Resources/Localizable.xcstrings: every user-visible string, in English (the key).

The keys are what the compiler extracts (`swift build -Xswiftc -emit-localized-strings ...`). Plurals: the English
singular of a %lld key in EN_ONE; a string with more than one argument varies through SUBS. A count followed by a word
("3 meetings") always varies by plural: PluralGuardTests fails otherwise.
"""
import json, os, sys

# English singulars for the plural keys ("1 message", not "1 messages").
EN_ONE = {
 "Kept on this Mac. It goes straight to the %lld Susliks this Mac knows. They close every connection with yours, and you pair again from a new Suslik.": "Kept on this Mac. It goes straight to the %lld Suslik this Mac knows. It closes every connection with yours, and you pair again from a new Suslik.",
 "Kept on this iPhone. It goes straight to the %lld Susliks this iPhone knows. They close every connection with yours, and you pair again from a new Suslik.": "Kept on this iPhone. It goes straight to the %lld Suslik this iPhone knows. It closes every connection with yours, and you pair again from a new Suslik.",
 "%lld days in memory": "%lld day in memory",
 "%lld Memory changes weren't sent.": "%lld Memory change wasn't sent.",
 "%lld days imported": "%lld day imported", "%lld days ready": "%lld day ready",
 "%lld days are fetched and ready. Importing them uses your import cap; nothing is spent until you import.": "%lld day is fetched and ready. Importing it uses your import cap; nothing is spent until you import.",
 "Off: %lld entries are fetched and ready to import. Nothing is imported, or spent, until you turn it on.": "Off: %lld entry is fetched and ready to import. Nothing is imported, or spent, until you turn it on.",
 "Includes a script of %lld lines, run only in the sandbox.": "Includes a script of %lld line, run only in the sandbox.",
 "%lld calendars": "%lld calendar", "%lld contacts": "%lld contact", "%lld mails": "%lld mail",
 "Offline · updated %lld days ago": "Offline · updated %lld day ago",
 "%lld days behind": "%lld day behind",
 "%lld versions behind": "%lld version behind", "%lld hours": "%lld hour",
 "%lld days ago": "%lld day ago",
 "Every %lld minutes": "Every %lld minute", "Every %lld hours": "Every %lld hour", "Every %lld days": "Every %lld day",
 "Every %lld seconds": "Every %lld second", "%lld times a day": "%lld time a day",
 "%lld of 64 characters.": "%lld of 64 characters.", "That is %lld characters; the key is 64. Copy all of it and paste again.": "That is %lld character; the key is 64. Copy all of it and paste again.",
 "%lld chats left out, and why": "%lld chat left out, and why", "%lld ties here": "%lld tie here",
 "%lld days with messages": "%lld day with messages", "in %lld circles": "in %lld circle",
 "%lld people named in the same meetings or facts, not contacts": "%lld person named in the same meetings or facts, not a contact",
 "Meetings of the Last %lld Days": "Meetings of the Last %lld Day", "Last %lld days": "Last %lld day", "%lld days": "%lld day", "%lld local changes": "%lld local change",
 "%lld circles": "%lld circle", "%lld people": "%lld person", "%lld ties": "%lld tie", "%lld topics": "%lld topic", "%lld facts": "%lld fact",
 "%lld conversations": "%lld conversation", "%lld threads": "%lld thread", "%lld items": "%lld item", "%lld issues": "%lld issue", "%lld mutual contacts": "%lld mutual contact",
 "%lld new this week": "%lld new this week", "%lld active days in the last two weeks": "%lld active day in the last two weeks",
 "in %lld meetings": "in %lld meeting", "named together in %lld meetings": "named together in %lld meeting",
 "Links %lld circles": "Links %lld circle", "No meetings in the last %lld days": "No meetings in the last %lld day",
 "%lld Telegram chats": "%lld Telegram chat", "%lld chats": "%lld chat", "%lld comments": "%lld comment", "%lld emails": "%lld email",
 "%lld meetings": "%lld meeting", "%lld memories": "%lld memory", "%lld messages": "%lld message", "%lld notes": "%lld note",
 "Save %lld Files as Zip…": "Save %lld File as Zip…", "Used %lld times": "Used %lld time",
 "%lld files": "%lld file", "%lld messages selected": "%lld message selected", "%lld new": "%lld new", "%lld photos": "%lld photo",
 "Delete %lld messages?": "Delete %lld message?",
 "%lld Meetings Selected": "%lld Meeting Selected", "%lld sources": "%lld source", "Ask Суслик About %lld Meetings": "Ask Суслик About %lld Meeting",
 "Copy %lld Rows": "Copy %lld Row", "Heard in %lld meetings.": "Heard in %lld meeting.",
 "%lld Chats Selected": "%lld Chat Selected", "%lld Notifications Selected": "%lld Notification Selected",
 "Delete %lld Chats": "Delete %lld Chat", "Archive %lld Chats": "Archive %lld Chat", "Archived %lld chats": "Archived %lld chat", "Archive %lld chats?": "Archive %lld chat?", "Delete %lld Chats…": "Delete %lld Chat…", "Delete %lld chats?": "Delete %lld chat?",
 "Dismiss %lld Notifications": "Dismiss %lld Notification",
 "%lld Suggestions Selected": "%lld Suggestion Selected", "Dismiss %lld suggestions?": "Dismiss %lld suggestion?",
 "%lld new folder suggestions": "%lld new folder suggestion",
 "From %lld chats": "From %lld chat", "%lld entries": "%lld entry",
 "Heard in %lld meetings": "Heard in %lld meeting",
 "Too many tries. Wait %lld minutes and try again.": "Too many tries. Wait %lld minute and try again.",
 "Compared with %lld other voices": "Compared with %lld other voice",
 "Updated in %lld meetings": "Updated in %lld meeting", "Also recognised %lld voices that were the same person": "Also recognised %lld voice that was the same person",
 "%lld similar voices": "%lld similar voice", "Naming %lld voices": "Naming %lld voice",
 "Learned the voice from %lld samples": "Learned the voice from %lld sample", "Learning the voice from %lld samples": "Learning the voice from %lld sample",
 "Found %lld matches": "Found %lld match", "%lld voices compared": "%lld voice compared", "Updated %lld transcripts": "Updated %lld transcript",
 "Relabelled %lld recordings": "Relabelled %lld recording", "Learned from %lld samples": "Learned from %lld sample",
 "%lld scopes": "%lld scope",
 "%lld tools": "%lld tool", "%lld more on your Mac": "%lld more on your Mac", "Running · %lld tools": "Running · %lld tool", "Tools (%lld)": "Tools (%lld)",
 "Choose where to save %lld files": "Choose where to save %lld file", "Choose where to save %lld meeting summaries": "Choose where to save %lld meeting summary",
 "Save %lld Files…": "Save %lld File…", "Save %lld Meetings": "Save %lld Meeting", "Save %lld Meetings…": "Save %lld Meeting…",
 "Save %lld Summaries…": "Save %lld Summary…", "Share %lld Meetings": "Share %lld Meeting", "Share %lld Meetings…": "Share %lld Meeting…",
 "Through %lld people": "Through %lld person",
 "A circle's name is at most %lld characters.": "A circle's name is at most %lld character.", "At most %lld characters.": "At most %lld character.",
 "%lld steps": "%lld step", "%lld conversations": "%lld conversation", "%lld trips": "%lld trip", "%lld sources behind": "%lld source behind", "Paused · %lld sources behind": "Paused · %lld source behind", "Stalled · %lld sources behind": "Stalled · %lld source behind", "%lld threads": "%lld thread", "Every %lld minutes": "Every %lld minute", "Every %lld hours": "Every %lld hour", "Every %lld days": "Every %lld day", "It did not answer again within %lld seconds.": "It did not answer again within %lld second.", "Still queued after %lld minutes: your server has not started it. Try again later.": "Still queued after %lld minute: your server has not started it. Try again later.", "%lld versions": "%lld version", "%lld rows": "%lld row", "%lld lines": "%lld line", "%lld lines added": "%lld line added",
 "%lld conversation-days imported": "%lld conversation-day imported", "%lld conversation-days in this round": "%lld conversation-day in this round", "about %lld hours left": "about %lld hour left",
 "about %lld days left": "about %lld day left", "about %lld weeks left": "about %lld week left",
 "about %lld months left": "about %lld month left", "about %lld years left": "about %lld year left",
 "Tidy up · %lld groups of similar chats": "Tidy up · %lld group of similar chats", "%lld groups": "%lld group",
}

# Strings with more than one argument whose count is followed by a word: the format, the counted parts as %#@name@, and
# for each name (argument number, CLDR forms with %arg for the number).
def en(one, other): return {"one": one, "other": other}
SUBS = {
 "Sent to %lld of %lld Susliks.": {
   "en": ("Sent to %1$lld of %#@susliks@.", {"susliks": (2, en("%arg Suslik", "%arg Susliks"))})},
 "The first %lld of %lld rows. Open in… shows them all.": {
   "en": ("The first %1$lld of %#@rows@. Open in… shows them all.", {"rows": (2, en("%arg row", "%arg rows"))})},
 "Remove %lld memories of %@?": {
   "en": ("Remove %#@memories@ of %2$@?", {"memories": (1, en("%arg memory", "%arg memories"))})},
 "%@ backup is %lld days behind": {
   "en": ("%1$@ backup is %#@days@", {"days": (2, en("%arg day behind", "%arg days behind"))})},
 "%@ memory is %lld days behind": {
   "en": ("%1$@ memory is %#@days@", {"days": (2, en("%arg day behind", "%arg days behind"))})},
 "%@ (%lld chats) goes into %@ (%lld chats). Its chats stay in their other folders.": {
   "en": ("%1$@ (%#@from@) goes into %3$@ (%#@into@). Its chats stay in their other folders.",
          {"from": (2, en("%arg chat", "%arg chats")), "into": (4, en("%arg chat", "%arg chats"))})},
 "%@ · %lld days ago": {"en": ("%1$@ · %#@days@", {"days": (2, en("%arg day ago", "%arg days ago"))})},
 "%lld of %lld people": {
   "en": ("%1$lld of %#@people@", {"people": (2, en("%arg person", "%arg people"))})},
 "A message holds up to %lld files: the other %lld wait under it, to send with Resend": {
   "en": ("A message holds up to %#@files@: the other %2$lld wait under it, to send with Resend", {"files": (1, en("%arg file", "%arg files"))})},
 "Both in group «%@» (%lld members)": {"en": ("Both in group «%1$@» (%#@members@)", {"members": (2, en("%arg member", "%arg members"))})},
 "Could not change %lld of %lld suggestions: %@": {"en": ("Could not change %1$lld of %#@all@: %3$@", {"all": (2, en("%arg suggestion", "%arg suggestions"))})},
 "Could not rename %lld of %lld chats": {"en": ("Could not rename %1$lld of %#@all@", {"all": (2, en("%arg chat", "%arg chats"))})},
 "Could not mark %lld of %lld chats as read": {"en": ("Could not mark %1$lld of %#@all@ as read", {"all": (2, en("%arg chat", "%arg chats"))})},
 "Could not change %lld of %lld chats: %@": {"en": ("Could not change %1$lld of %#@all@: %3$@", {"all": (2, en("%arg chat", "%arg chats"))})},
 "New folder %@ %@ (%lld chats)": {"en": ("New folder %1$@ %2$@ (%#@chats@)", {"chats": (3, en("%arg chat", "%arg chats"))})},
 "%lld files didn't fit: a message holds up to %lld. Resend to send them as the next one": {
   "en": ("%#@files@: a message holds up to %2$lld. Resend to send them as the next one",
          {"files": (1, en("%arg file didn't fit", "%arg files didn't fit"))})},
 "%lld of %lld conversation-days": {
   "en": ("%1$lld of %#@all@", {"all": (2, en("%arg conversation-day", "%arg conversation-days"))})},
 "%lld of %lld days imported": {
   "en": ("%1$lld of %#@all@", {"all": (2, en("%arg day imported", "%arg days imported"))})},
 "%lld meetings in %lld places": {
   "en": ("%#@meetings@ in %#@places@", {"meetings": (1, en("%arg meeting", "%arg meetings")), "places": (2, en("%arg place", "%arg places"))})},
}

def unit(v): return {"stringUnit": {"state": "translated", "value": v}}

def main(keys_path, out_path):
    keys = [k for k in json.load(open(keys_path, encoding="utf-8")) if k]  # a list, or a dict keyed by string
    if len(keys) < 50: sys.exit(f"only {len(keys)} strings found: the extraction failed")
    strings = {}
    for k in sorted(set(keys) | set(EN_ONE) | set(SUBS)):
        loc = {}
        if k in EN_ONE:
            loc["en"] = {"variations": {"plural": {"one": unit(EN_ONE[k]), "other": unit(k)}}}
        for lang, (fmt, subs) in SUBS.get(k, {}).items():
            loc[lang] = {**unit(fmt), "substitutions": {
                name: {"argNum": n, "formatSpecifier": "lld", "variations": {"plural": {f: unit(v) for f, v in forms.items()}}}
                for name, (n, forms) in subs.items()}}
        strings[k] = {"localizations": loc} if loc else {}
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump({"sourceLanguage": "en", "strings": strings, "version": "1.0"}, f, ensure_ascii=False, indent=2, sort_keys=True)
        f.write("\n")
    print(f"{out_path}: {len(strings)} strings")

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "/tmp/keys.json", sys.argv[2] if len(sys.argv) > 2 else "Sources/Suslik/Resources/Localizable.xcstrings")
