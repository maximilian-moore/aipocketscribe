"""Dashboard v2 checks: unread state, editable tags, due dates (PRD-dashboard-v2.md).

Run: python test_library_v2.py
"""
import io
import os
import tempfile
import wave
from datetime import date, timedelta

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-libv2-"))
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


def upload(client, token, uid, text, mode="quicknote", started_at=None):
    data = {"device_id": "d", "recording_uid": uid, "mode": mode, "seq": 0,
            "final": "true", "audio_ext": "wav", "duration_s": 1,
            "mock_transcript": text}
    if started_at:
        data["started_at"] = started_at
    return client.post("/ingest", headers={"x-device-token": token}, data=data,
                        files={"chunk": ("c0.wav", make_wav(), "audio/wav")})


def note_by_uid(client, uid):
    return [n for n in client.get("/api/notes").json() if n["uid"] == uid][0]


def main():
    owner = TestClient(app)
    check(owner.post("/api/login", json=OWNER).status_code == 200, "owner signs in")
    token = owner.post("/api/devices", json={"name": "recorder"}).json()["token"]

    # --- unread lifecycle ------------------------------------------------------
    # Recorded on a known Wednesday, so "by Friday" is unambiguous and the mock
    # heuristic's weekday resolution is exercised against the recording's own
    # timestamp rather than "now".
    recorded_at = "2026-03-04T09:00:00"  # a Wednesday
    check(upload(owner, token, "rec-unread",
                 "I need to send the quarterly report to Sarah by Friday. "
                 "I should also follow up with the design team about the new logo.",
                 started_at=recorded_at).status_code == 200,
          "a note is uploaded")
    n = note_by_uid(owner, "rec-unread")
    check(n["unread"] is True, "a freshly synced note is unread")
    detail = owner.get(f"/api/notes/{n['id']}").json()
    check(detail["unread"] is True, "...and its detail agrees")

    check(owner.post(f"/api/notes/{n['id']}/read").status_code == 200, "opening it marks it read")
    check(note_by_uid(owner, "rec-unread")["unread"] is False, "the dot clears in the list")
    check(owner.get(f"/api/notes/{n['id']}").json()["unread"] is False,
          "and clears on a fresh read (survives a 'reload')")
    check(owner.post(f"/api/notes/{n['id']}/read").status_code == 200,
          "marking an already-read note read again is a no-op, not an error")

    check(owner.post(f"/api/notes/{n['id']}/reprocess").status_code == 200, "re-run AI")
    reread = note_by_uid(owner, "rec-unread")
    check(reread["unread"] is False, "re-running the AI does NOT bring the dot back")
    n_id = reread["id"]

    check(upload(owner, token, "rec-unread-2", "Buy milk.").status_code == 200,
          "a second note is uploaded")
    check(note_by_uid(owner, "rec-unread-2")["unread"] is True, "it starts unread too")
    r = owner.post("/api/notes/read-all")
    check(r.status_code == 200 and r.json()["count"] == 1, "mark-all-read reports the count affected")
    check(all(not x["unread"] for x in owner.get("/api/notes").json()), "every dot is cleared")
    check(owner.post("/api/notes/read-all").json()["count"] == 0,
          "a second mark-all-read has nothing left to do")

    # --- tags --------------------------------------------------------------
    r = owner.patch(f"/api/notes/{n_id}", json={"tags": ["#Work", " work ", "WORK", "  a b  "]})
    check(r.status_code == 200, "tags are accepted")
    check(r.json()["tags"] == ["work", "a-b"],
          "#Work / ' work ' / WORK collapse to one 'work'; inner whitespace becomes '-'")

    thirteen = [f"t{i}" for i in range(13)]
    r = owner.patch(f"/api/notes/{n_id}", json={"tags": thirteen})
    check(r.status_code == 422, "a 13th tag is refused")
    check(owner.get(f"/api/notes/{n_id}").json()["tags"] == ["work", "a-b"],
          "...and the rejected write did not partially apply")

    twelve = [f"t{i}" for i in range(12)]
    check(owner.patch(f"/api/notes/{n_id}", json={"tags": twelve}).status_code == 200,
          "exactly 12 tags is fine")

    tags = {t["tag"]: t["count"] for t in owner.get("/api/tags").json()}
    check(tags.get("t0") == 1, "GET /api/tags reflects the current tags")

    # --- due dates -----------------------------------------------------------
    todos = owner.get("/api/todos").json()
    by_text = {t["text"]: t for t in todos if t["note_id"] == n_id}
    dated = [t for t in by_text.values() if "report" in t["text"] or "sarah" in t["text"].lower()]
    undated = [t for t in by_text.values() if "logo" in t["text"].lower() or "follow up" in t["text"].lower()]
    check(len(dated) == 1, "the mock engine produced one dated action item")
    check(len(undated) == 1, "...and one undated one, with no API key present")
    check(dated[0]["due_date"] is not None, "the dated item has a due_date")
    check(dated[0]["due_from_transcript"] is True, "...labelled as heard in the transcript")
    check(undated[0]["due_date"] is None, "the undated item has none")
    check(undated[0]["due_from_transcript"] is False, "...and carries no label")

    expected_friday = date(2026, 3, 4) + timedelta(days=(4 - date(2026, 3, 4).weekday()) % 7 or 7)
    check(dated[0]["due_date"] == expected_friday.isoformat(),
          "'by Friday' resolves to the Friday AFTER the recording's own date, not enrichment time")

    tid = dated[0]["id"]
    check(owner.patch(f"/api/todos/{tid}", json={"due_date": "2026-04-01"}).status_code == 200,
          "the user can edit a due date")
    edited = [t for t in owner.get("/api/todos").json() if t["id"] == tid][0]
    check(edited["due_date"] == "2026-04-01", "the edit stuck")
    check(edited["due_from_transcript"] is False,
          "editing an AI-heard date removes the 'heard in the transcript' label")

    check(owner.patch(f"/api/todos/{tid}", json={"due_date": None}).status_code == 200,
          "the user can clear a due date")
    check([t for t in owner.get("/api/todos").json() if t["id"] == tid][0]["due_date"] is None,
          "clearing it returns to no due date")
    check(owner.patch(f"/api/todos/{tid}", json={"due_date": "not-a-date"}).status_code == 400,
          "a malformed due_date is refused")

    # --- editing the label ----------------------------------------------------
    # The model's wording of a spoken action item is a starting point, not a
    # record. The phone edits these inline (MA-15), so the write has to exist.
    check(owner.patch(f"/api/todos/{tid}", json={"text": "  Send Sarah the report  "}
                      ).status_code == 200, "the user can rewrite a to-do's text")
    relabelled = [t for t in owner.get("/api/todos").json() if t["id"] == tid][0]
    check(relabelled["text"] == "Send Sarah the report",
          "the new text is stored, trimmed")
    check(owner.patch(f"/api/todos/{tid}", json={"text": "   "}).status_code == 400,
          "a blank label is refused: nobody can act on it or find it again")
    check(owner.patch(f"/api/todos/{tid}", json={"text": 7}).status_code == 400,
          "a non-string label is refused")
    check([t for t in owner.get("/api/todos").json() if t["id"] == tid][0]["text"]
          == "Send Sarah the report", "a refused edit left the old text alone")

    # --- provenance + grouping ------------------------------------------------
    check(all(t["note_id"] == n_id and t["note_title"] for t in owner.get("/api/todos").json()
              if t["id"] == tid), "every to-do names its source note")
    by_due = owner.get("/api/todos", params={"group": "due", "status": "all"}).json()
    dated_idx = [i for i, t in enumerate(by_due) if t["due_date"]]
    undated_idx = [i for i, t in enumerate(by_due) if not t["due_date"]]
    check((not dated_idx or not undated_idx or max(dated_idx) < min(undated_idx)),
          "'by due date' sorts dated items before undated ones")

    check(owner.patch(f"/api/todos/{dated[0]['id'] if dated else tid}",
                      json={"done": True}).status_code == 200,
          "'done' is accepted as well as legacy 'status'")

    # --- device card: only server-proven fields -------------------------------
    devices = owner.get("/api/devices").json()
    check(devices and "recordings_ingested" in devices[0], "device list reports recordings ingested")
    dev_id = devices[0]["id"]
    check(owner.patch(f"/api/devices/{dev_id}", json={"name": "Desk recorder"}).status_code == 200,
          "a device can be renamed")
    check(owner.get("/api/devices").json()[0]["name"] == "Desk recorder", "the rename stuck")
    check(owner.patch(f"/api/devices/{dev_id}", json={"name": "  "}).status_code == 400,
          "an empty name is refused")

    print("\nALL DASHBOARD v2 CHECKS PASSED")


if __name__ == "__main__":
    main()
