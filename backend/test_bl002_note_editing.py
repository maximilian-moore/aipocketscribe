"""BL-002: edit transcript and summary, restore originals, conflict check.

Run: python test_bl002_note_editing.py

Covers BL-002-T01 through T08 and the dashboard contract BL-002-T13.
"""
import io
import os
import sqlite3
import tempfile
import time
import wave
from pathlib import Path

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-bl002-"))
os.environ.setdefault("ADMIN_EMAIL", "owner@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "owner-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from sqlmodel import select  # noqa: E402

from app.main import app  # noqa: E402
from app.config import settings  # noqa: E402
from app.db import init_db, session_scope  # noqa: E402
from app.models import Recording  # noqa: E402
import app.pipeline as pipeline  # noqa: E402

OWNER = {"email": "owner@example.com", "password": "owner-pass-1234"}
BOB = {"email": "bob@example.com", "password": "bob-pass-1234"}
ORIGINAL_COLUMNS = (
    "original_raw_transcript",
    "original_summary_saved",
    "original_summary",
    "original_cleaned_text",
    "original_topics_json",
    "original_open_json",
    "original_enrich_status",
)


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def make_wav(seconds=1, rate=16000):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x00\x00" * rate * seconds)
    return buf.getvalue()


def upload(token, uid, text, mode="quicknote"):
    return TestClient(app).post(
        "/ingest",
        headers={"x-device-token": token},
        data={
            "device_id": "d", "recording_uid": uid, "mode": mode, "seq": 0,
            "final": "true", "audio_ext": "wav", "duration_s": 1,
            "mock_transcript": text,
        },
        files={"chunk": ("c0.wav", make_wav(), "audio/wav")},
    )


def note_by_uid(client, uid):
    return [n for n in client.get("/api/notes").json() if n["uid"] == uid][0]


def originals(note_id):
    conn = sqlite3.connect(f"{settings.data_dir}/pocketscribe.db")
    try:
        row = conn.execute(
            "SELECT original_raw_transcript, original_summary_saved, original_summary, "
            "original_cleaned_text, edited_at FROM note WHERE id = ?",
            (note_id,),
        ).fetchone()
    finally:
        conn.close()
    return row


def main():
    owner = TestClient(app)
    check(owner.post("/api/login", json=OWNER).status_code == 200, "owner signs in")
    owner.post("/api/admin/users", json={**BOB, "is_admin": False})
    bob = TestClient(app)
    check(bob.post("/api/login", json=BOB).status_code == 200, "bob signs in")
    token = owner.post("/api/devices", json={"name": "recorder"}).json()["token"]

    spoken = "I need to send the report to Sarah about the launch."
    check(upload(token, "rec-bl002", spoken).status_code == 200, "a note is uploaded")
    nid = note_by_uid(owner, "rec-bl002")["id"]
    before = owner.get(f"/api/notes/{nid}").json()
    check(isinstance(before["note_rev"], int), "BL-002-T01 detail includes note_rev")
    check(before["can_restore_original_transcript"] is False,
          "BL-002-T01 a fresh note cannot restore the transcript")
    check(before["can_restore_original_summary"] is False,
          "BL-002-T01 a fresh note cannot restore the summary")
    check(originals(nid)[0] is None and not originals(nid)[1],
          "BL-002-T01 originals are empty before the first edit")

    edited_summary = "Qubit launch plan for the board"
    edited_transcript = "I need to send the report to Qubit about the launch."
    saved = owner.patch(f"/api/notes/{nid}", json={
        "raw_transcript": edited_transcript,
        "summary": edited_summary,
    })
    check(saved.status_code == 200, "BL-002-T01 the transcript and summary save")
    body = saved.json()
    check(body["raw_transcript"] == edited_transcript, "BL-002-T01 transcript is stored")
    check(body["summary"] == edited_summary, "BL-002-T01 summary is stored")
    check(body["note_rev"] == before["note_rev"] + 1, "BL-002-T01 note_rev bumps once")
    check(body["edited"] is True and body["edited_at"], "BL-002-T01 edited_at is stamped")
    check(body["can_restore_original_transcript"] is True,
          "BL-002-T01 the transcript can be restored")
    check(body["can_restore_original_summary"] is True,
          "BL-002-T01 the summary can be restored")
    stored = originals(nid)
    check(stored[0] == before["raw_transcript"],
          "BL-002-T01 the original transcript is the pre-edit text")
    check(stored[1] and stored[2] == before["summary"],
          "BL-002-T01 the original summary is the pre-edit text")
    check(len(owner.get("/api/notes", params={"q": "Qubit launch plan"}).json()) == 1,
          "BL-002-T01 the edited summary is searchable")

    # --- T02 no-op, then a second edit must not overwrite the originals ------
    rev = body["note_rev"]
    edited_at = body["edited_at"]
    noop = owner.patch(f"/api/notes/{nid}", json={
        "title": body["title"],
        "category": body["category"],
        "tags": body["tags"],
        "cleaned_text": body["cleaned_text"],
        "raw_transcript": body["raw_transcript"],
        "summary": body["summary"],
    })
    check(noop.status_code == 200, "BL-002-T02 a no-op patch succeeds")
    check(noop.json()["note_rev"] == rev, "BL-002-T02 a no-op does not bump note_rev")
    check(noop.json()["edited_at"] == edited_at, "BL-002-T02 a no-op does not stamp edited_at")
    check(originals(nid)[0] == before["raw_transcript"],
          "BL-002-T02 a no-op does not capture originals again")

    second = "I need to send the report to Qubit robotics about the launch."
    again = owner.patch(f"/api/notes/{nid}", json={"raw_transcript": second})
    check(again.status_code == 200, "BL-002-T02 a second edit saves")
    check(originals(nid)[0] == before["raw_transcript"],
          "BL-002-T02 a second edit does not overwrite the original transcript")
    check(again.json()["note_rev"] == rev + 1, "BL-002-T02 the second edit bumps note_rev")

    # --- T03 restore one side, leave the other and the to-dos ----------------
    fresh = upload(token, "rec-norestore", "I need to buy paint.")
    check(fresh.status_code == 200, "a note with nothing to restore is uploaded")
    empty_id = note_by_uid(owner, "rec-norestore")["id"]
    check(owner.post(f"/api/notes/{empty_id}/restore-original",
                     json={"target": "transcript"}).status_code == 400,
          "BL-002-T03 restoring a transcript that was never saved is 400")
    check(owner.post(f"/api/notes/{empty_id}/restore-original",
                     json={"target": "summary"}).status_code == 400,
          "BL-002-T03 restoring a summary that was never saved is 400")
    check(owner.post(f"/api/notes/{nid}/restore-original",
                     json={"target": "neither"}).status_code == 400,
          "BL-002-T03 a bad target is 400")

    todo = owner.post("/api/todos", json={
        "text": "Keep this to-do", "note_id": nid, "category_ids": [],
    }).json()
    restored_t = owner.post(f"/api/notes/{nid}/restore-original", json={
        "target": "transcript", "expected_rev": again.json()["note_rev"],
    })
    check(restored_t.status_code == 200, "BL-002-T03 the transcript restores")
    rt = restored_t.json()
    check(rt["raw_transcript"] == before["raw_transcript"],
          "BL-002-T03 the original transcript is back")
    check(rt["summary"] == edited_summary,
          "BL-002-T03 restoring the transcript leaves the summary")
    check(any(t["id"] == todo["id"] for t in rt["todos"]),
          "BL-002-T03 restoring the transcript leaves to-dos")

    restored_s = owner.post(f"/api/notes/{nid}/restore-original", json={
        "target": "summary", "expected_rev": rt["note_rev"],
    })
    check(restored_s.status_code == 200, "BL-002-T03 the summary restores")
    rs = restored_s.json()
    check(rs["summary"] == before["summary"], "BL-002-T03 the original summary is back")
    check(rs["raw_transcript"] == before["raw_transcript"],
          "BL-002-T03 restoring the summary leaves the transcript")
    check(any(t["id"] == todo["id"] for t in rs["todos"]),
          "BL-002-T03 restoring the summary leaves to-dos")

    # --- T04 expected_rev ----------------------------------------------------
    current = rs["note_rev"]
    stale = owner.patch(f"/api/notes/{nid}", json={
        "title": "Should not stick", "expected_rev": 0,
    })
    check(stale.status_code == 409, "BL-002-T04 a stale expected_rev is 409")
    check(stale.json()["detail"] == "This note was updated on another device.",
          "BL-002-T04 the conflict says another device updated the note")
    check(stale.json()["current"]["note_rev"] == current,
          "BL-002-T04 the conflict carries the current note")
    check(stale.json()["current"]["title"] != "Should not stick",
          "BL-002-T04 a conflict does not write")
    check(owner.get(f"/api/notes/{nid}").json()["title"] == rs["title"],
          "BL-002-T04 the stored title is unchanged")

    stale_restore = owner.post(f"/api/notes/{nid}/restore-original", json={
        "target": "transcript", "expected_rev": 0,
    })
    check(stale_restore.status_code == 409,
          "BL-002-T04 a stale restore is 409")
    check("current" in stale_restore.json(), "BL-002-T04 the restore conflict includes current")

    check(owner.patch(f"/api/notes/{nid}", json={
        "title": rs["title"], "expected_rev": None,
    }).status_code == 200, "BL-002-T04 null expected_rev is last-write-wins")
    for bad in (True, -1, "1"):
        check(owner.patch(f"/api/notes/{nid}", json={
            "title": rs["title"], "expected_rev": bad,
        }).status_code == 400, f"BL-002-T04 expected_rev {bad!r} is 400")
    renamed = owner.patch(f"/api/notes/{nid}", json={
        "title": "Board note", "expected_rev": current,
    })
    check(renamed.status_code == 200 and renamed.json()["title"] == "Board note",
          "BL-002-T04 retrying with current.note_rev succeeds")

    # --- T05 reprocess from the edited transcript, not from Whisper ----------
    check(upload(token, "rec-rerun", "I need to email Ada about the draft.").status_code == 200,
          "a note to re-run is uploaded")
    rerun_id = note_by_uid(owner, "rec-rerun")["id"]
    rerun_before = owner.get(f"/api/notes/{rerun_id}").json()
    fixed = "I need to email Qubit about the draft."
    patched = owner.patch(f"/api/notes/{rerun_id}", json={
        "raw_transcript": fixed, "title": "Keep this title",
    }).json()
    standalone = owner.post("/api/todos", json={
        "text": "Standalone stays", "category_ids": [],
    }).json()
    real_transcribe = pipeline.stt.transcribe
    real_classify = pipeline._classify_created
    seen = {}

    def boom(*_a, **_k):
        raise AssertionError("whisper ran")

    def spy(user_id, created, note_context):
        seen["called"] = True
        seen["ids"] = [todo_id for todo_id, _text in created]
        return real_classify(user_id, created, note_context)

    pipeline.stt.transcribe = boom
    pipeline._classify_created = spy
    try:
        check(owner.post(f"/api/notes/{rerun_id}/reprocess").status_code == 200,
              "BL-002-T05 reprocess is accepted")
    finally:
        pipeline.stt.transcribe = real_transcribe
        pipeline._classify_created = real_classify
    after = owner.get(f"/api/notes/{rerun_id}").json()
    check(after["id"] == rerun_id, "BL-002-T05 the note id is unchanged")
    check(after["raw_transcript"] == fixed, "BL-002-T05 the edited transcript is kept")
    check(after["title"] == "Keep this title", "BL-002-T05 a non-empty title is kept")
    check("Qubit" in after["cleaned_text"],
          "BL-002-T05 enrichment ran on the edited transcript")
    check(after["note_rev"] == patched["note_rev"] + 1, "BL-002-T05 note_rev bumps")
    check(originals(rerun_id)[1], "BL-002-T05 the original summary is captured once")
    check(seen.get("called") is True, "BL-002-T05 classification runs after the new to-dos commit")
    new_ids = {t["id"] for t in after["todos"]}
    check(new_ids and new_ids.isdisjoint({t["id"] for t in rerun_before["todos"]}),
          "BL-002-T05 note-linked to-dos are replaced")
    check(all(todo_id in new_ids for todo_id in seen["ids"]),
          "BL-002-T05 classification was given the new to-dos")
    still = [t for t in owner.get("/api/todos?status=all").json() if t["id"] == standalone["id"]]
    check(len(still) == 1 and still[0]["note_id"] is None,
          "BL-002-T05 a standalone to-do is untouched")

    # --- T06 timeout, non-ok enrichment, stale rev ---------------------------
    slow_id = note_by_uid(owner, "rec-norestore")["id"]
    slow_before = owner.get(f"/api/notes/{slow_id}").json()

    def slow(*_a, **_k):
        time.sleep(5)
        return {"enrich_status": "ok", "summary": "late", "cleaned_text": "late",
                "topics": [], "open": [], "todos": [], "title": "Late"}

    started = time.monotonic()
    pipeline.reprocess_note_from_transcript(
        owner.get("/api/session").json()["user"]["id"], slow_id,
        timeout_s=0.2, enrich_fn=slow,
    )
    elapsed = time.monotonic() - started
    check(elapsed < 1.0, f"BL-002-T06 a hung enrich aborts quickly ({elapsed:.2f}s)")
    check(owner.get(f"/api/notes/{slow_id}").json()["summary"] == slow_before["summary"],
          "BL-002-T06 a timeout leaves the summary")

    def bad(status):
        def _fn(*_a, **_k):
            return {"enrich_status": status, "summary": "wiped", "cleaned_text": "wiped",
                    "topics": [{"headline": "gone"}], "open": ["gone"],
                    "todos": [{"text": "should not appear"}], "title": "Wiped"}
        return _fn

    for status in ("failed", "no_engine"):
        pipeline.reprocess_note_from_transcript(
            owner.get("/api/session").json()["user"]["id"], slow_id, enrich_fn=bad(status),
        )
        left = owner.get(f"/api/notes/{slow_id}").json()
        check(left["summary"] == slow_before["summary"]
              and [t["id"] for t in left["todos"]] == [t["id"] for t in slow_before["todos"]],
              f"BL-002-T06 enrich_status {status} leaves summary and to-dos")

    def stale_ok(*_a, **_k):
        with session_scope() as s:
            rec = s.exec(select(Recording).where(Recording.uid == "rec-norestore")).first()
            rec.note_rev += 1
        return {"enrich_status": "ok", "summary": "STALE SHOULD NOT LAND",
                "cleaned_text": "stale", "topics": [], "open": [], "todos": [],
                "title": "Stale"}

    pipeline.reprocess_note_from_transcript(
        owner.get("/api/session").json()["user"]["id"], slow_id, enrich_fn=stale_ok,
    )
    check(owner.get(f"/api/notes/{slow_id}").json()["summary"] != "STALE SHOULD NOT LAND",
          "BL-002-T06 a result from a moved note_rev is dropped")

    # --- T07 tenancy ---------------------------------------------------------
    check(bob.patch(f"/api/notes/{nid}", json={"title": "mine"}).status_code == 404,
          "BL-002-T07 bob cannot patch alice's note")
    check(bob.post(f"/api/notes/{nid}/restore-original",
                   json={"target": "transcript"}).status_code == 404,
          "BL-002-T07 bob cannot restore alice's note")
    check(bob.post(f"/api/notes/{nid}/reprocess").status_code == 404,
          "BL-002-T07 bob cannot reprocess alice's note")
    alice_id = owner.get("/api/session").json()["user"]["id"]
    bob_id = bob.get("/api/session").json()["user"]["id"]
    with session_scope() as s:
        rec = s.exec(select(Recording).where(
            Recording.uid == "rec-bl002", Recording.user_id == alice_id,
        )).first()
        rec.user_id = bob_id
        rec.mode = "meeting"
        rec.language = "de"
        rec.note_rev = 99
    hidden = owner.get(f"/api/notes/{nid}").json()
    check(hidden["mode"] == "quicknote" and hidden["note_rev"] == 0 and hidden["language"] is None,
          "BL-002-T07 note detail does not read another account's recording")
    with session_scope() as s:
        rec = s.exec(select(Recording).where(Recording.uid == "rec-bl002")).first()
        rec.user_id = alice_id

    # --- T13 dashboard contract (no new dependencies) ------------------------
    html = (Path(__file__).resolve().parents[1] / "dashboard" / "index.html").read_text()
    check("${esc(n.summary)}</div>`:''}${topicsHtml(n)}" in html,
          "BL-002-T13 meeting summary is rendered above topics")
    check("eSummary" in html and "eTranscript" in html and "eCleaned" in html,
          "BL-002-T13 Summary, Transcript and Cleaned text editors are always available")
    check("expected_rev" in html, "BL-002-T13 edits send expected_rev")
    check("Discard unsaved changes?" in html, "BL-002-T13 dirty close asks first")
    check(html.count("Restore original") >= 2 and "can_restore_original_summary" in html
          and "can_restore_original_transcript" in html and "restore-original" in html,
          "BL-002-T13 transcript and summary can each be restored")
    check("Re-running the AI uses your current transcript to rebuild the summary, topics, and note to-dos. Your transcript edits are kept, but any edited summary and note to-dos will be replaced." in html,
          "BL-002-T13 Re-run AI warns that the transcript is kept")
    check("Updated on another device" in html and "Keep mine (overwrite)" in html
          and "Load latest" in html and "Copy my text" in html and "conflictModal" in html,
          "BL-002-T13 a 409 offers Keep mine, Load latest and Copy my text")

    # --- T08 migration adds the seven columns without dropping data ---------
    db_path = f"{settings.data_dir}/pocketscribe.db"
    conn = sqlite3.connect(db_path)
    kept_title = conn.execute("SELECT title FROM note WHERE id = ?", (nid,)).fetchone()[0]
    kept_categories = conn.execute(
        "SELECT name FROM todocategory ORDER BY name"
    ).fetchall()
    for column in ORIGINAL_COLUMNS:
        conn.execute(f"ALTER TABLE note DROP COLUMN {column}")
    conn.commit()
    conn.close()
    init_db()
    conn = sqlite3.connect(db_path)
    present = {row[1] for row in conn.execute("PRAGMA table_info(note)")}
    check(set(ORIGINAL_COLUMNS) <= present,
          "BL-002-T08 migration adds the seven original columns")
    check(conn.execute("SELECT title FROM note WHERE id = ?", (nid,)).fetchone()[0] == kept_title,
          "BL-002-T08 the existing note survives")
    after_categories = conn.execute(
        "SELECT name FROM todocategory ORDER BY name"
    ).fetchall()
    check(all(row in after_categories for row in kept_categories),
          "BL-002-T08 existing categories survive the migrate")
    conn.close()
    init_db()
    conn = sqlite3.connect(db_path)
    check(conn.execute("SELECT name FROM todocategory ORDER BY name").fetchall() == after_categories,
          "BL-002-T08 a second migrate does not insert categories")
    flag = conn.execute(
        "SELECT original_summary_saved FROM note WHERE id = ?", (nid,)
    ).fetchone()[0]
    check(flag in (0, False), "BL-002-T08 existing rows start with originals unsaved")
    conn.close()
    check(owner.get(f"/api/notes/{nid}").json()["title"] == kept_title,
          "BL-002-T08 the migrated note is still readable")

    print("ALL PASS")


if __name__ == "__main__":
    main()
