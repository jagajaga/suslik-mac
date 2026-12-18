#!/usr/bin/env python3
"""What a real desk-core answers the owner's app, recorded for Tests/SuslikKitTests/CirclesRecordedTests.swift: the
server's own code (jagajaga/suslik frontdesk/, run in this process through its tests' kit) sets circles up for an
invented owner, takes an invented ask, signs the card, asks the calendar questions, checks an answer and keeps the
history; each GET's answer is written down as it came. The demo (DemoCircles) is the app's own idea of these bytes, so
a mistake made on both sides passes every test against it; these bytes are the server's.
  python3 scripts/circles_recorded_answers.py SUSLIK_CHECKOUT > Tests/CirclesCoreTests/Vectors/app/recorded.json
Needs the server's Python requirements (cryptography >= 47) and pytest is not used. Every key and name is invented;
the keys are made anew on each run, so the file changes on each run and is committed with the change that needs it.
`words` is cut down to its language: core_words.json has the rest."""
import json
import os
import pathlib
import subprocess
import sys
import tempfile

root = os.path.abspath(sys.argv[1])
for d in ("tests", "frontdesk"):
    sys.path.insert(0, os.path.join(root, d))

import chains as CH  # noqa: E402
import core_sched as SCHED  # noqa: E402
import daysign as DS  # noqa: E402
import desk_digest as DG  # noqa: E402
import draftcheck as DC  # noqa: E402
import frontdesk_core_kit as KIT  # noqa: E402
import proto as P  # noqa: E402
import reader as RD  # noqa: E402

PERSON, FAMILY = "pe_AAAAAAAA", "family@alex-example.test"


def scalar(k):
    return k.private_numbers().private_value.to_bytes(32, "big").hex()


def event(eid, start, end, title, updated="1", cal=KIT.Kit.CAL):
    return {"account": "personal", "calendar_id": cal, "id": eid, "uid": eid, "start": start, "end": end, "all_day": "T" not in start,
            "status": "confirmed", "organizer_self": True, "event_type": "default", "transparency": "opaque", "self_response": "accepted",
            "updated": updated, "assistant": False, "others": 0, "summary": title, "location": "", "time_zone": "UTC"}


def calendar(kit, events):
    d = os.path.join(kit.dir, "calendar")
    RD.write_json(os.path.join(d, "calendars.json"), {
        "calendars": [{"account": "personal", "id": kit.CAL, "name": "Mine", "access_role": "owner"},
                      {"account": "personal", "id": FAMILY, "name": "Family", "access_role": "reader"}],
        "fetched_at": kit.clock(), "until": "2027-02-28"})
    CH.write_atomic(os.path.join(d, "events.jsonl"), "".join(json.dumps(e) + "\n" for e in events).encode())


def ok(answer):
    status, body = answer
    assert status in (200, 202), (status, body)
    return body


def asked(kit, text, start, end):
    kit.parse = {"asks": [{"intent": "availability", "range": {"from": start, "to": end}, "slot": None, "topic": None}], "about": "owner", "lang": "en"}
    ask, status, body = kit.ask(text)
    assert status == 200, body
    kit.desk.process_pending()
    # the day signer answers desk-core's flag request, and desk-core redrafts with it
    kit.flag(PERSON, {"from": start, "to": end})
    SCHED.tick(kit.desk)
    return ask


def record(tmp):
    kit = KIT.Kit(pathlib.Path(tmp))
    kit.setup_person(PERSON, intents={"availability": "segments", "whereabouts": "city"})
    # a second device added, then removed: what follows is sealed to a new audit key, wrapped to the phone that stays
    other = P.pub_of(P.new_key())
    kit.owner.commit("approvers", "approver.add", f"approver:{P.key_id(other)}", {"key": P.key_id(other), "pub": other, "kind": "hardware"})
    kit.owner.commit("approvers", "approver.revoke", f"approver:{P.key_id(other)}", {"key": P.key_id(other)})
    kit.days(PERSON, "2027-01-20", 3)
    # a first ask, answered: his history
    first = asked(kit, "Is Alex free on 20 January?", "2027-01-20", "2027-01-20")
    (status, decided), _ = kit.decide(kit.decision_leaves(first))
    assert status == 200 and decided["results"][0]["state"] == "queued", decided
    # the ask that stays open
    kit.clock.t += 60_000
    ask = asked(kit, "Is Alex free on 21 or 22 January? Thinking of dinner.", "2027-01-21", "2027-01-22")
    # the calendar moves on: one event he saw is gone, one moved, one is new, and a calendar nobody sorted appears
    a = event("ev-a", "2027-01-21T08:00:00Z", "2027-01-21T09:00:00Z", "Invented breakfast")
    b = event("ev-b", "2027-01-25T10:00:00Z", "2027-01-25T11:00:00Z", "Invented review")
    calendar(kit, [a, b])
    kit.release_run()
    kit.owner.commit("changes", "calendar.seen", "seen", {"items": [[e["id"], e["updated"], DS.event_sha(e)] for e in (a, b)]})
    kit.clock.t += 60_000
    calendar(kit, [event("ev-b", "2027-01-26", "2027-01-27", "Invented review\nTue 12 Jan 09:00 · a second line", updated="2"),
                   event("ev-c", "2027-01-28T07:30:00Z", "2027-01-28T08:30:00Z", "Invented dentist")])
    kit.release_run()
    # a quote whose fact changed (desk-export's question)
    DG.lapsed_questions(kit.owner.state(), kit.dir, [{"key": "st_INVENTED", "obj": "quote:st_INVENTED", "contours": ["ct_open"],
                                                      "receivers": {"circles": [kit.circle], "people": []}}],
                        kit.owner.comp_keys["desk-export"], os.path.join(kit.state, "lapsed"), kit.clock())
    day = kit.desk.today(kit.desk.home_tz()).isoformat()
    SCHED.add_summary(kit.desk, day, [{"ask": "ak_AUTO", "person": PERSON, "intent": "availability", "body": "Alex is free on Wed 20 Jan.",
                                       "preview": "Alex is free on Wed 20 Jan."}], [])
    SCHED.add_summary(kit.desk, day, [], [{"ask": "ak_FELL", "person": PERSON, "reason": "unconfirmed"}])
    # his own words, checked by the real draft-check: its key is the enrolled one
    KIT._write_key(kit.dir, "draft-check", kit.owner.comp_keys["draft-check"])
    text = "Dinner sounds good. Boris Petrovich can join us."
    RD.write_json(os.path.join(kit.dir, "registry", "names.json"),
                  {"v": 1, "at": kit.clock(), "owner": ["alex"], "others": ["boris petrovich"], "merged": {}})
    import canonical as CN
    signed = kit.text_signed("draft.check", CN.body_sha256(text))
    posted = ok(kit.call("POST", f"/v1/asks/{ask}/check", {**signed, "text": text, "lang": "en"}))
    vault = os.path.join(tmp, "vault")
    os.makedirs(vault)
    try:
        DC.run(kit.dir, KIT._NoGraph(), vault, kit.clock())
    except RD.NotReady:
        # its first run: the owner's app signs the heads once, after it found its mark missing
        kit.clock.t += 1000
        kit._accept_heads()
        DC.run(kit.dir, KIT._NoGraph(), vault, kit.clock())
    get = lambda path, **q: ok(kit.call("GET", path, query=q))  # noqa: E731
    answers = {f"api{p}": get(p) for p in ("/v1/circles/state", "/v1/logs", "/v1/asks", "/v1/asks/digest", "/v1/trust-circles", "/v1/askers",
                                           "/v1/circles-settings", "/v1/approvers", "/v1/approvers/audit-keys", f"/v1/asks/{ask}/check")}
    # the relay's two entries, each wrapped and read once
    answers[f"api/v1/circles/people/{PERSON}/asks"] = get(f"/v1/circles/people/{PERSON}/asks")
    new = P.pub_of(P.new_key())
    ok(kit.call("POST", "/v1/approvers/pending", {"pub": new, "agree_pub": P.xwing_pub(os.urandom(32)), "mac": "bWFj"}))
    answers["api/v1/approvers/pending"] = get("/v1/approvers/pending")
    ok(kit.call("POST", "/v1/approvers/pending/pins", {"pins": {"fingerprint": kit.owner.state().fingerprint}, "mac": "bWFj"}))
    answers["api/v1/approvers/pending/pins"] = get("/v1/approvers/pending/pins")
    for a in answers.values():
        if isinstance(a.get("words"), dict):
            a["words"] = {"lang": a["words"].get("lang", "en")}
    return {"about": "a real desk-core's answers to the owner's app (scripts/circles_recorded_answers.py); every key and name is invented",
            "server": subprocess.run(["git", "-C", root, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip() or os.environ.get("SUSLIK_COMMIT", "unknown"),
            "now": kit.clock(), "fingerprint": kit.owner.state().fingerprint, "approver_scalar": scalar(kit.owner.phone),
            "audit_seed": kit.owner.audit_seed.hex(), "audit_seeds": [s.hex() for s in kit.owner.audit_seeds],
            "agree_seed": kit.owner.agree_seeds[P.key_id(P.pub_of(kit.owner.phone))].hex(), "removed": P.key_id(other), "person": PERSON, "ask": ask, "checked_text": text, "check_posted": {k: v for k, v in posted.items() if k != "words"},
            "answers": answers}


with tempfile.TemporaryDirectory() as tmp:
    print(json.dumps(record(tmp), indent=1, ensure_ascii=False, sort_keys=True))
