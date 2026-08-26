"""Editing and deleting notes from the dashboard. Run: python test_notes_edit.py

Two things are being pinned down here.

Editing is the easy half: a note is a person's own text and they must be able
to fix what the AI got wrong, without the edit leaking into another account.

Deleting is the half with a trap in it. The recorder decides what to upload by
asking which uids the server already knows (GET /device/uids); if a delete
removed the Recording row outright, the next sync would upload the audio again
and the deleted note would come back a few minutes later. So the row survives
as a tombstone, invisible everywhere else, and these checks are what keep it
that way.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-notes-edit-"))
os.environ.setdefault("ADMIN_EMAIL", "owner@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "owner-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

OWNER = {"email": "owner@example.com", "password": "owner-pass-1234"}
STRANGER = {"email": "stranger@example.com", "password": "stranger-pass-1234"}


def make_wav(seconds=1, rate=16000):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x00\x00" * rate * seconds)
    return buf.getvalue()


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def upload(token, uid, text, mode="quicknote"):
    return TestClient(app).post(
        "/ingest", headers={"x-device-token": token},
        data={"device_id": "d", "recording_uid": uid, "mode": mode, "seq": 0,
              "final": "true", "audio_ext": "wav", "duration_s": 1,
              "mock_transcript": text},
        files={"chunk": ("c0.wav", make_wav(), "audio/wav")},
    )


def note_by_uid(client, uid):
    return [n for n in client.get("/api/notes").json() if n["uid"] == uid][0]


def main():
    owner = TestClient(app)
    check(owner.post("/api/login", json=OWNER).status_code == 200, "owner signs in")
    owner.post("/api/admin/users", json={**STRANGER, "is_admin": False})
    stranger = TestClient(app)
    check(stranger.post("/api/login", json=STRANGER).status_code == 200, "stranger signs in")

    token = owner.post("/api/devices", json={"name": "recorder"}).json()["token"]
    dev = {"x-device-token": token}
    check(upload(token, "rec-edit", "We agreed to ship on Friday. "
                                    "I need to send the report to Sarah.",
                 mode="meeting").status_code == 200, "a meeting is uploaded")
    check(upload(token, "rec-keep", "I should buy more paint for the shed.").status_code == 200,
          "a second recording is uploaded")

    nid = note_by_uid(owner, "rec-edit")["id"]
    before = owner.get(f"/api/notes/{nid}").json()
    check(before["edited"] is False, "a freshly transcribed note is not marked edited")

    # --- editing --------------------------------------------------------------
    r = owner.patch(f"/api/notes/{nid}", json={
        "title": "  Friday ship decision  ",
        "category": "Work",
        "tags": ["release", " shipping ", ""],
        "cleaned_text": "We agreed to ship on Friday.",
        "raw_transcript": "We agreed to ship on Friday, said Sarah.",
        "summary": "Ship Friday.",
    })
    check(r.status_code == 200, "the note is edited")
    edited = r.json()
    check(edited["title"] == "Friday ship decision", "the title is saved, trimmed")
    check(edited["category"] == "Work", "the category is saved")
    check(edited["tags"] == ["release", "shipping"], "tags are trimmed and empties dropped")
    check(edited["raw_transcript"].endswith("said Sarah."), "the transcript is correctable")
    check(edited["summary"] == "Ship Friday.", "the summary is saved")
    check(edited["edited"] is True, "the note is now marked as hand-edited")

    check(owner.get(f"/api/notes/{nid}").json()["title"] == "Friday ship decision",
          "the edit survives a re-read")
    check(note_by_uid(owner, "rec-edit")["title"] == "Friday ship decision",
          "the list shows the edited title")
    check(len(owner.get("/api/notes", params={"q": "Friday ship"}).json()) == 1,
          "search finds the edited text")

    # A partial edit leaves everything else alone.
    check(owner.patch(f"/api/notes/{nid}", json={"title": "Ship Friday"}).status_code == 200,
          "one field can be edited on its own")
    check(owner.get(f"/api/notes/{nid}").json()["summary"] == "Ship Friday.",
          "the fields not sent are untouched")

    # A comma-separated string is accepted, because that is what a text input gives.
    check(owner.patch(f"/api/notes/{nid}", json={"tags": "a, b"}).json()["tags"] == ["a", "b"],
          "tags may be sent as one comma-separated string")

    # Bad input is refused rather than coerced.
    check(owner.patch(f"/api/notes/{nid}", json={"title": 42}).status_code == 400,
          "a non-text title is rejected")
    check(owner.patch(f"/api/notes/{nid}", json={"tags": 7}).status_code == 400,
          "non-list tags are rejected")
    check(owner.patch(f"/api/notes/{nid}", json={}).status_code == 400,
          "an empty edit is rejected")
    check(owner.patch(f"/api/notes/{nid}", json={"user_id": 999}).status_code == 400,
          "a field that is not editable changes nothing")
    check(owner.patch(f"/api/notes/{nid}", json={"title": "x" * 500}).json()["title"]
          == "x" * 200, "an over-long title is capped, not refused")
    owner.patch(f"/api/notes/{nid}", json={"title": "Ship Friday"})

    # --- editing across the tenancy boundary ----------------------------------
    check(stranger.patch(f"/api/notes/{nid}", json={"title": "mine now"}).status_code == 404,
          "a stranger cannot edit someone else's note")
    check(stranger.delete(f"/api/notes/{nid}").status_code == 404,
          "a stranger cannot delete someone else's note")
    check(owner.get(f"/api/notes/{nid}").json()["title"] == "Ship Friday",
          "the note is untouched by both attempts")

    # --- deleting -------------------------------------------------------------
    doomed = note_by_uid(owner, "rec-keep")
    doomed_id, doomed_uid = doomed["id"], doomed["uid"]
    from app import storage  # noqa: E402
    user_id = owner.get("/api/session").json()["user"]["id"]
    audio = storage.audio_path(user_id, doomed_uid)
    check(audio.exists(), "the audio file is on disk before the delete")
    todos_before = [t for t in owner.get("/api/todos?status=open").json()
                    if t["note_id"] == doomed_id]
    check(todos_before, "the doomed note has at least one to-do")

    check(owner.delete(f"/api/notes/{doomed_id}").status_code == 200, "the note is deleted")
    check(owner.get(f"/api/notes/{doomed_id}").status_code == 404, "it is gone by id")
    check(all(n["uid"] != doomed_uid for n in owner.get("/api/notes").json()),
          "it is gone from the list")
    check(all(t["note_id"] != doomed_id for t in owner.get("/api/todos?status=open").json()),
          "its to-dos went with it")
    check(all(r["uid"] != doomed_uid for r in owner.get("/api/recordings").json()),
          "its recording is gone from the recordings view")
    check(not audio.exists(), "its audio file was removed from disk")
    check(owner.get(f"/api/audio/{doomed_uid}").status_code == 404, "its audio no longer streams")
    check(owner.delete(f"/api/notes/{doomed_id}").status_code == 404,
          "deleting it twice is a 404, not a crash")

    # The other note is untouched.
    check(owner.get(f"/api/notes/{nid}").status_code == 200, "the other note survived")

    # --- and the device is not told to upload it all over again ---------------
    uids = {u["uid"]: u for u in TestClient(app).get("/device/uids", headers=dev).json()["uids"]}
    check(doomed_uid in uids, "the deleted uid is STILL in /device/uids")
    check(uids[doomed_uid].get("deleted") is True, "and is flagged as deleted")
    check("deleted" not in uids["rec-edit"], "a live recording carries no deleted flag")

    state = TestClient(app).get("/device/state", headers=dev).json()
    check(all(n["uid"] != doomed_uid for n in state["notes"]),
          "the device's note list drops it")
    check(state["counts"]["notes"] == 0 and state["counts"]["meetings"] == 1,
          "the device's counts drop it")
    check(state["counts"]["open_todos"] == len(owner.get("/api/todos?status=open").json()),
          "so do the device's to-do counts")

    gone = TestClient(app).get(f"/device/notes/{doomed_uid}", headers=dev).json()
    check(gone["deleted"] is True and gone["ready"] is True,
          "the device gets a readable tombstone, so it stops asking")
    check(gone["title"] == "Deleted" and not gone["has_audio"], "the tombstone says so")
    check(TestClient(app).get(f"/device/recordings/{doomed_uid}/audio",
                              headers=dev).status_code == 404,
          "the device cannot stream the deleted audio either")

    # Nothing re-creates the note behind the user's back.
    check(TestClient(app).post("/api/reprocess-pending",
                               cookies=owner.cookies).json()["queued"] == 0,
          "the pending sweep does not pick up a deleted recording")
    check(all(n["uid"] != doomed_uid for n in owner.get("/api/notes").json()),
          "and the note stays deleted")

    # --- deleting one that was mid-processing still settles it ----------------
    # Press "Re-run AI", then delete before the pipeline finishes. The row is
    # left sitting in `processing` — nothing will ever move it on, because the
    # pending sweep skips deleted recordings. If the device were told that, it
    # would never ask for the text (it only fetches finished recordings), never
    # cache the tombstone, and go on counting this one as awaiting a transcript
    # — which is what decides whether to turn the radio on for an idle sync.
    from app.db import session_scope  # noqa: E402
    from app.models import Recording, SyncStatus  # noqa: E402
    from sqlmodel import select  # noqa: E402

    stuck_uid = "rec-stuck"
    check(upload(token, stuck_uid, "I should water the plants.").status_code == 200,
          "a third recording is uploaded")
    stuck = note_by_uid(owner, stuck_uid)
    with session_scope() as s:
        row = s.exec(select(Recording).where(Recording.uid == stuck_uid)).first()
        row.status = SyncStatus.processing      # as process_recording leaves it
        s.add(row)
    check(owner.delete(f"/api/notes/{stuck['id']}").status_code == 200,
          "a note can be deleted while its recording is still processing")

    entry = {u["uid"]: u for u in
             TestClient(app).get("/device/uids", headers=dev).json()["uids"]}[stuck_uid]
    check(entry["status"] == "done",
          "the device is told a deleted recording is finished, not stuck processing")
    check(entry["deleted"] is True, "and that it was deleted")
    stuck_note = TestClient(app).get(f"/device/notes/{stuck_uid}", headers=dev).json()
    check(stuck_note["ready"] is True and stuck_note["status"] == "done",
          "so the device can fetch and cache its tombstone")

    # --- a deliberate re-upload of that uid does come back --------------------
    # The tombstone only exists to stop the *automatic* re-upload. Sending the
    # audio again by hand is a positive act and must work, or the uid would be
    # permanently unusable by that device.
    check(upload(token, doomed_uid, "I should buy more paint for the shed.").status_code == 200,
          "the same uid can be uploaded again on purpose")
    revived = [n for n in owner.get("/api/notes").json() if n["uid"] == doomed_uid]
    check(len(revived) == 1, "re-uploading it makes exactly one new note")
    check(TestClient(app).get("/device/state", headers=dev).json()["counts"]["notes"] == 1,
          "and the device sees it again")

    print("\nALL NOTE EDIT/DELETE CHECKS PASSED")


if __name__ == "__main__":
    main()
