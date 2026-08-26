"""A meeting with no engine still stores its transcript, with a status
saying why. Model columns and their defaults for the v5 meeting shape."""
import os
import sys
from pathlib import Path

TMP = Path(__file__).parent / ".tmp_meeting_persist"
os.environ["DATA_DIR"] = str(TMP)
sys.path.insert(0, str(Path(__file__).parent))

import json as _json
import shutil

shutil.rmtree(TMP, ignore_errors=True)

from app.db import init_db, session_scope
from app.models import Note
from app.engines import enrich
from app import main as api


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def test_note_columns_exist_and_default():
    init_db()
    with session_scope() as s:
        n = Note(user_id=1, recording_id=1, uid="u1", title="t")
        s.add(n)
        s.flush()
        check(n.enrich_status == enrich.ENRICH_OK, "enrich_status defaults to ok")
        check(n.topics_json == "", "topics_json defaults to empty")
        check(n.open_json == "", "open_json defaults to empty")


def test_topics_round_trip():
    init_db()
    topics = [{"headline": "Peak", "discussion": "d", "decisions": ["Approve"]}]
    with session_scope() as s:
        n = Note(user_id=1, recording_id=2, uid="u2", title="t",
                 topics_json=_json.dumps(topics), open_json=_json.dumps(["Shuttle parked"]),
                 enrich_status=enrich.ENRICH_NO_ENGINE)
        s.add(n)
        s.flush()
        nid = n.id
    with session_scope() as s:
        got = s.get(Note, nid)
        check(_json.loads(got.topics_json) == topics, "topics_json round-trips")
        check(_json.loads(got.open_json) == ["Shuttle parked"], "open_json round-trips")
        check(got.enrich_status == enrich.ENRICH_NO_ENGINE, "enrich_status round-trips")


def test_meeting_body_renders_topics_for_a_one_string_caller():
    """The device screen and the library card take a single body string, and a
    meeting stores none — its content lives in topics/open. Without a fallback
    both render an empty meeting."""
    n = Note(user_id=1, recording_id=3, uid="u3", title="t", cleaned_text="",
             topics_json=_json.dumps([
                 {"headline": "Peak season", "discussion": "Seven percent under.",
                  "decisions": ["Hold the shuttle"]}]),
             open_json=_json.dumps(["Shuttle idea parked"]),
             enrich_status=enrich.ENRICH_OK)
    body = api._display_body(n)
    check("Peak season" in body, "the headline reaches a one-string caller")
    check("Seven percent under." in body, "the discussion reaches it too")
    check("- Hold the shuttle" in body, "decisions are listed")
    check("- Shuttle idea parked" in body, "open items are listed")
    check(body[:180].strip() != "", "the library snippet is not blank")


def test_meeting_body_explains_an_empty_meeting():
    for status, marker in (
        (enrich.ENRICH_NO_ENGINE, "no ai model is configured"),
        (enrich.ENRICH_FAILED, "failed"),
        (enrich.ENRICH_TOO_LONG, "too long"),
    ):
        n = Note(user_id=1, recording_id=4, uid="u4", title="t", cleaned_text="",
                 enrich_status=status)
        body = api._display_body(n)
        check(marker in body.lower(), f"{status} explains itself instead of rendering blank")


def test_a_note_with_cleaned_text_is_untouched():
    n = Note(user_id=1, recording_id=5, uid="u5", title="t",
             cleaned_text="We ship Friday.", enrich_status=enrich.ENRICH_OK)
    check(api._display_body(n) == "We ship Friday.",
          "a normal note's body is passed through unchanged")


if __name__ == "__main__":
    test_note_columns_exist_and_default()
    test_topics_round_trip()
    test_meeting_body_renders_topics_for_a_one_string_caller()
    test_meeting_body_explains_an_empty_meeting()
    test_a_note_with_cleaned_text_is_untouched()
    print("ok test_meeting_persistence")
