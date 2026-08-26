"""The note revision the device syncs against. Run: python test_note_rev.py

The recorder caches finished notes on its card so they can be read with the
radio off. That cache used to be keyed on the file merely existing, which made
it write-once: a note re-run, corrected in the dashboard, or deleted never
reached a device that had already synced it.

`recording.note_rev` is the fix. It changes whenever a recording's note content
changes, and the device compares the value it stored against the one in
/device/uids. These checks pin down the half of that contract the backend owns:
that the rev moves for every kind of change and stays put otherwise, and that
both device endpoints report the same number.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-note-rev-"))
os.environ.setdefault("ADMIN_EMAIL", "owner@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "owner-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

OWNER = {"email": "owner@example.com", "password": "owner-pass-1234"}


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


def main():
    owner = TestClient(app)
    check(owner.post("/api/login", json=OWNER).status_code == 200, "owner signs in")
    token = owner.post("/api/devices", json={"name": "recorder"}).json()["token"]
    dev = {"x-device-token": token}

    def uid_entry(uid):
        return {u["uid"]: u for u in
                TestClient(app).get("/device/uids", headers=dev).json()["uids"]}[uid]

    def device_note(uid):
        return TestClient(app).get(f"/device/notes/{uid}", headers=dev).json()

    uid = "rec-rev"
    r = TestClient(app).post(
        "/ingest", headers=dev,
        data={"device_id": "d", "recording_uid": uid, "mode": "quicknote", "seq": 0,
              "final": "true", "audio_ext": "wav", "duration_s": 1,
              "mock_transcript": "I should call the plumber about the leak."},
        files={"chunk": ("c0.wav", make_wav(), "audio/wav")},
    )
    check(r.status_code == 200, "a recording is uploaded and transcribed")

    # --- a transcribed note has a rev, and both endpoints agree ---------------
    first = uid_entry(uid)["rev"]
    check(isinstance(first, int) and first >= 1,
          f"a transcribed recording carries a rev ({first})")
    check(device_note(uid)["rev"] == first,
          "/device/notes reports the same rev as /device/uids")

    # --- reading it again does not move the rev ------------------------------
    # This is what stops the device re-downloading every note on every sync.
    check(uid_entry(uid)["rev"] == first, "re-reading the list does not bump it")
    check(device_note(uid)["rev"] == first, "nor does re-reading the note")

    note_id = owner.get("/api/notes").json()[0]["id"]
    check(owner.get(f"/api/notes/{note_id}").status_code == 200, "the dashboard can read it")
    check(uid_entry(uid)["rev"] == first, "nor does opening it in the dashboard")

    # --- editing bumps it ----------------------------------------------------
    check(owner.patch(f"/api/notes/{note_id}",
                      json={"title": "Call the plumber"}).status_code == 200,
          "the note is edited")
    after_edit = uid_entry(uid)["rev"]
    check(after_edit > first, f"an edit bumps the rev ({first} -> {after_edit})")
    check(device_note(uid)["rev"] == after_edit and
          device_note(uid)["title"] == "Call the plumber",
          "and the device is offered the edited text under the new rev")

    # --- saving without changing anything does NOT bump it -------------------
    # The drawer PATCHes all six fields whenever Save is pressed. If presence
    # counted as a change, re-opening a note and pressing Save would re-mark it
    # hand-edited and make every paired device re-download a byte-identical
    # note — and, via the pre-sleep hook, stay awake an extra idle period.
    same = owner.get(f"/api/notes/{note_id}").json()
    r = owner.patch(f"/api/notes/{note_id}", json={
        "title": same["title"], "category": same["category"],
        "tags": same["tags"], "cleaned_text": same["cleaned_text"],
        "raw_transcript": same["raw_transcript"], "summary": same["summary"],
    })
    check(r.status_code == 200, "saving an unmodified form still succeeds")
    check(uid_entry(uid)["rev"] == after_edit, "and does not bump the rev")

    # An empty body is still a bad request, not a silent no-op.
    check(owner.patch(f"/api/notes/{note_id}", json={}).status_code == 400,
          "an empty edit is still rejected")

    # A real change to ONE field still bumps it.
    check(owner.patch(f"/api/notes/{note_id}",
                      json={"category": "Home"}).status_code == 200,
          "one field is genuinely changed")
    after_one = uid_entry(uid)["rev"]
    check(after_one > after_edit, f"a real change bumps it ({after_edit} -> {after_one})")
    after_edit = after_one

    # --- re-running the AI bumps it ------------------------------------------
    check(owner.post(f"/api/notes/{note_id}/reprocess").status_code == 200,
          "the AI is re-run")
    after_rerun = uid_entry(uid)["rev"]
    check(after_rerun > after_edit,
          f"re-running bumps the rev ({after_edit} -> {after_rerun})")

    # --- deleting bumps it, so a cached copy is not trusted forever ----------
    new_id = owner.get("/api/notes").json()[0]["id"]
    check(owner.delete(f"/api/notes/{new_id}").status_code == 200, "the note is deleted")
    after_delete = uid_entry(uid)["rev"]
    check(after_delete > after_rerun,
          f"deleting bumps the rev ({after_rerun} -> {after_delete})")
    gone = device_note(uid)
    check(gone["deleted"] is True and gone["rev"] == after_delete,
          "the tombstone carries the new rev, so a device replaces its cached copy")

    # --- re-uploading the same uid bumps it again ----------------------------
    # Without this a device that cached the "Deleted" tombstone would show it
    # forever, even once real audio had been uploaded under that uid again.
    TestClient(app).post(
        "/ingest", headers=dev,
        data={"device_id": "d", "recording_uid": uid, "mode": "quicknote", "seq": 0,
              "final": "true", "audio_ext": "wav", "duration_s": 1,
              "mock_transcript": "I should book the dentist."},
        files={"chunk": ("c0.wav", make_wav(), "audio/wav")},
    )
    revived = uid_entry(uid)
    check(revived["rev"] > after_delete,
          f"re-uploading bumps it again ({after_delete} -> {revived['rev']})")
    check("deleted" not in revived, "and the tombstone is gone")
    check("dentist" in device_note(uid)["cleaned_text"],
          "the device is offered the new note, not the cached tombstone")

    # --- a recording with no note yet still reports a rev --------------------
    # The device reads `rev` off every entry; a missing key would read as -1 on
    # the firmware side and cause an endless re-fetch of something unfinished.
    from app.db import session_scope  # noqa: E402
    from app.models import Recording, SyncStatus  # noqa: E402
    from sqlmodel import select  # noqa: E402
    with session_scope() as s:
        row = s.exec(select(Recording).where(Recording.uid == uid)).first()
        row.status = SyncStatus.processing
        s.add(row)
    check("rev" in uid_entry(uid), "an unfinished recording still carries a rev")

    print("\nALL NOTE REV CHECKS PASSED")


if __name__ == "__main__":
    main()
