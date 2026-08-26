"""The dashboard must be able to tell "no engine" from "failed", and must
be able to tell a meeting is off entirely vs. a note engine being remote-only."""
import os
import sys
from pathlib import Path

TMP = Path(__file__).parent / ".tmp_api_status"
os.environ["DATA_DIR"] = str(TMP)
sys.path.insert(0, str(Path(__file__).parent))

import json as _json
import shutil

shutil.rmtree(TMP, ignore_errors=True)

from app import main
from app.db import init_db, session_scope
from app.engines import enrich, llm
from app.models import Note


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


_ORIG_AVAILABLE = llm.available
_ORIG_LOCAL = llm.local_available


def _restore():
    llm.available = _ORIG_AVAILABLE
    llm.local_available = _ORIG_LOCAL


def test_health_reports_availability():
    llm.available = lambda: False
    llm.local_available = lambda: False
    try:
        h = main.health()
        check(h["meeting_enrichment_available"] is False, "no engine -> meetings unavailable")
        check(h["local_model_available"] is False, "no engine -> no local model")

        llm.available = lambda: True
        llm.local_available = lambda: False
        h = main.health()
        check(h["meeting_enrichment_available"] is True, "an API key enables meetings")
        check(h["local_model_available"] is False, "but is not a local model")
    finally:
        _restore()


def test_note_detail_exposes_topics_and_status():
    init_db()
    topics = [{"headline": "Peak", "discussion": "d", "decisions": ["Approve"]}]
    with session_scope() as s:
        n = Note(user_id=1, recording_id=1, uid="u1", title="Ops",
                 topics_json=_json.dumps(topics),
                 open_json=_json.dumps(["Shuttle parked"]),
                 enrich_status=enrich.ENRICH_NO_ENGINE)
        s.add(n)
        s.flush()
        d = main._note_detail(s, 1, n)
    check(d["topics"] == topics, "note detail exposes topics")
    check(d["open"] == ["Shuttle parked"], "note detail exposes open items")
    check(d["enrich_status"] == enrich.ENRICH_NO_ENGINE, "note detail exposes enrich_status")


def test_note_detail_tolerates_blank_json():
    init_db()
    with session_scope() as s:
        n = Note(user_id=1, recording_id=2, uid="u2", title="Quick")
        s.add(n)
        s.flush()
        d = main._note_detail(s, 1, n)
    check(d["topics"] == [] and d["open"] == [], "blank JSON columns read as empty lists")
    check(d["enrich_status"] == "ok", "default enrich_status is ok")


def test_note_detail_tolerates_corrupt_json():
    init_db()
    with session_scope() as s:
        n = Note(user_id=1, recording_id=3, uid="u3", title="Corrupt",
                 topics_json="{not valid json")
        s.add(n)
        s.flush()
        d = main._note_detail(s, 1, n)
    check(d["topics"] == [], "unreadable JSON is treated as empty, not a 500")


if __name__ == "__main__":
    test_health_reports_availability()
    test_note_detail_exposes_topics_and_status()
    test_note_detail_tolerates_blank_json()
    test_note_detail_tolerates_corrupt_json()
    print("ok test_api_enrich_status")
