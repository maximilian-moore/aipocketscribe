"""Upgrade test: an existing single-user install must survive the multi-user change.

Run: python test_upgrade.py

Builds a database in the *old* schema — no user_id anywhere, a global
UNIQUE(uid) on recording, audio sitting directly in data/audio/ — then boots
the current code against it with the old DASHBOARD_PASSWORD and
DEVICE_PAIRING_TOKEN in the environment. Nothing may be lost: not the notes,
not the audio, not the device pairing, not the ability to log in.
"""
import os
import shutil
import sqlite3
import sys
import tempfile
import wave

DATA = tempfile.mkdtemp(prefix="ps-upgrade-")
os.makedirs(f"{DATA}/audio", exist_ok=True)

# --- build the OLD schema exactly as the single-user build left it -----------
db = sqlite3.connect(f"{DATA}/pocketscribe.db")
db.executescript("""
CREATE TABLE recording (
  id INTEGER PRIMARY KEY, uid VARCHAR NOT NULL, device_id VARCHAR, mode VARCHAR,
  started_at DATETIME, duration_s INTEGER, audio_path VARCHAR, language VARCHAR,
  status VARCHAR, error VARCHAR, checksum VARCHAR, created_at DATETIME, processed_at DATETIME);
CREATE UNIQUE INDEX ix_recording_uid ON recording (uid);
CREATE TABLE note (
  id INTEGER PRIMARY KEY, recording_id INTEGER, uid VARCHAR, title VARCHAR,
  category VARCHAR, cleaned_text VARCHAR, raw_transcript VARCHAR, summary VARCHAR,
  tags VARCHAR, created_at DATETIME, updated_at DATETIME);
CREATE INDEX ix_note_uid ON note (uid);
CREATE TABLE todo (
  id INTEGER PRIMARY KEY, note_id INTEGER NOT NULL, text VARCHAR, owner VARCHAR, due VARCHAR,
  status VARCHAR, created_at DATETIME, updated_at DATETIME);
INSERT INTO recording VALUES
 (1,'old-rec-1','dev1','quicknote','2026-01-01 10:00:00',12,
  '""" + DATA + """/audio/old-rec-1.wav',NULL,'done',NULL,NULL,
  '2026-01-01 10:00:00','2026-01-01 10:01:00');
INSERT INTO note VALUES
 (1,1,'old-rec-1','My old note','General','cleaned old text','raw old text','','work',
  '2026-01-01 10:01:00','2026-01-01 10:01:00');
INSERT INTO todo VALUES (1,1,'pay the old invoice',NULL,NULL,'open',
  '2026-01-01 10:01:00','2026-01-01 10:01:00');
""")
db.commit()
db.close()

# a legacy audio file: directly in data/audio/, with no per-user directory
with wave.open(f"{DATA}/audio/old-rec-1.wav", "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(16000)
    w.writeframes(b"\x00\x00" * 16000)

# --- boot the NEW code with the old single-user env vars ---------------------
os.environ["DATA_DIR"] = DATA
# Deliberately SHORTER than today's 10-character minimum. It is the password
# the owner has been using for months; silently swapping it for a random one
# during an upgrade would lock them out of their own notes.
os.environ["DASHBOARD_PASSWORD"] = "hunter22"
os.environ["DEVICE_PAIRING_TOKEN"] = "my-old-device-token"
os.environ["TRANSCRIBE_ENGINE"] = "mock"
os.environ["LLM_ENGINE"] = "mock"
os.environ.pop("ADMIN_EMAIL", None)
os.environ.pop("ADMIN_PASSWORD", None)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402
from app import users  # noqa: E402

c = TestClient(app)


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def main():
    # The old DASHBOARD_PASSWORD becomes the admin login, so the owner is not
    # locked out of their own server by an upgrade.
    r = c.post("/api/login", json={"email": "admin@localhost",
                                   "password": "hunter22"})
    check(r.status_code == 200,
          "a SHORT legacy DASHBOARD_PASSWORD still signs you in as admin@localhost")
    check(r.json()["user"]["is_admin"], "that account is an admin")

    notes = c.get("/api/notes").json()
    check(len(notes) == 1 and notes[0]["title"] == "My old note", "the pre-existing note was adopted")
    detail = c.get(f"/api/notes/{notes[0]['id']}").json()
    check(detail["raw_transcript"] == "raw old text", "its transcript is intact")
    check(detail["has_audio"], "its audio file is still linked")
    check(c.get("/api/audio/old-rec-1").status_code == 200, "legacy audio paths still stream")

    todos = c.get("/api/todos").json()
    check(len(todos) == 1 and todos[0]["text"] == "pay the old invoice",
          "the pre-existing to-do was adopted")
    check(todos[0]["note_id"] == 1, "and it kept its note")

    # Pre-1a0ae93 databases stored todo.note_id as NOT NULL. A standalone
    # to-do is the proof the rebuild actually dropped that constraint.
    created = c.post("/api/todos", json={"text": "buy milk"})
    check(created.status_code == 200 and created.json()["note_id"] is None,
          "a standalone to-do can be created once note_id is nullable")
    texts = {t["text"]: t["note_id"] for t in c.get("/api/todos").json()}
    check(texts.get("pay the old invoice") == 1 and texts.get("buy milk") is None,
          "the pre-existing to-do survived beside the new standalone one")

    # Re-running init_db()/_migrate() is a no-op and all todo indexes exist.
    from app.db import init_db  # noqa: E402
    init_db()
    conn = sqlite3.connect(f"{DATA}/pocketscribe.db")
    todo_idx = {row[1] for row in conn.execute("PRAGMA index_list(todo)")}
    note_col = [row for row in conn.execute("PRAGMA table_info(todo)") if row[1] == "note_id"][0]
    conn.close()
    check(note_col[3] == 0, "todo.note_id is nullable after migration")
    check({"ix_todo_user_id", "ix_todo_note_id", "ix_todo_user_due"} <= todo_idx,
          "rebuilt todo table keeps all expected indexes")

    recs = c.get("/api/recordings").json()
    check(len(recs) == 1 and recs[0]["status"] == "done", "the recording kept its status")

    # The already-paired device keeps working — no re-provisioning trip.
    dev = {"x-device-token": "my-old-device-token"}
    check(c.get("/device/state", headers=dev).status_code == 200, "the old pairing token still works")
    check(c.get("/device/state", headers=dev).json()["counts"]["notes"] == 1,
          "the device still sees the note")
    check(c.get("/device/notes/old-rec-1", headers=dev).json()["title"] == "My old note",
          "the device can still read the note")

    # Restarting must be a no-op, not a second bootstrap.
    users.bootstrap()
    check(len(c.get("/api/admin/users").json()) == 1, "re-running bootstrap adds no second admin")
    check(len(c.get("/api/devices").json()) == 1, "re-running bootstrap does not duplicate the device")

    # The global uniqueness rule was replaced by the per-account one.
    conn = sqlite3.connect(f"{DATA}/pocketscribe.db")
    idx = {row[1]: row[2] for row in conn.execute("PRAGMA index_list(recording)")}
    conn.close()
    check(idx.get("uq_recording_user_uid") == 1, "recording now has UNIQUE (user_id, uid)")
    check(idx.get("ix_recording_uid") == 0, "the old global UNIQUE(uid) index is gone")

    # Columns added after the first release land on the old tables too.
    conn = sqlite3.connect(f"{DATA}/pocketscribe.db")
    cols = {t: {row[1] for row in conn.execute(f"PRAGMA table_info({t})")}
            for t in ("recording", "note")}
    conn.close()
    check("deleted_at" in cols["recording"], "recording gained deleted_at")
    check("note_rev" in cols["recording"], "recording gained note_rev")
    check("edited_at" in cols["note"], "note gained edited_at")
    # The adopted row predates note_rev, so it must read as 0 rather than NULL —
    # a NULL would serialize as null and the device would never match it.
    check(c.get("/device/uids", headers=dev).json()["uids"][0]["rev"] == 0,
          "a pre-existing recording reports rev 0, not null")

    # ...and the note that database came with can be edited and deleted like
    # any other, legacy audio path and all.
    note_id = notes[0]["id"]
    check(c.patch(f"/api/notes/{note_id}",
                  json={"title": "My corrected note"}).status_code == 200,
          "an adopted legacy note can be edited")
    check(c.get(f"/api/notes/{note_id}").json()["edited"] is True,
          "and is marked as hand-edited")

    legacy_audio = f"{DATA}/audio/old-rec-1.wav"
    check(os.path.exists(legacy_audio), "the legacy audio file is still there")
    check(c.delete(f"/api/notes/{note_id}").status_code == 200,
          "an adopted legacy note can be deleted")
    check(not os.path.exists(legacy_audio),
          "its audio went too, even from the pre-multi-user location")
    check(c.get("/api/notes").json() == [], "the note is gone")
    check("old-rec-1" in {u["uid"] for u in
                          c.get("/device/uids", headers=dev).json()["uids"]},
          "but the device is still told the server has that uid")

    print("\nALL UPGRADE CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    finally:
        shutil.rmtree(DATA, ignore_errors=True)
