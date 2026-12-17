"""Tenancy test: two accounts on one server must never see each other's data.

Run: python test_multiuser.py

This is the test that has to pass before the backend goes on the open
internet. Every check below is an attempt by user B to reach user A's data —
by note id, by to-do id, by recording uid, by audio uid, and by uploading a
recording under a uid A already used. All of them must fail.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-multiuser-"))
os.environ.setdefault("ADMIN_EMAIL", "alice@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "alice-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

ALICE = {"email": "alice@example.com", "password": "alice-pass-1234"}
BOB = {"email": "bob@example.com", "password": "bob-pass-1234"}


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


def upload(token, uid, text, seconds=1, mode="quicknote"):
    return TestClient(app).post(
        "/ingest", headers={"x-device-token": token},
        data={"device_id": "d", "recording_uid": uid, "mode": mode, "seq": 0,
              "final": "true", "audio_ext": "wav", "duration_s": seconds,
              "mock_transcript": text},
        files={"chunk": ("c0.wav", make_wav(seconds), "audio/wav")},
    )


def main():
    alice = TestClient(app)
    check(alice.post("/api/login", json=ALICE).status_code == 200, "alice (bootstrap admin) signs in")

    # Alice adds Bob, who is a plain user.
    r = alice.post("/api/admin/users", json={**BOB, "is_admin": False})
    check(r.status_code == 200, "alice creates bob's account")

    bob = TestClient(app)
    check(bob.post("/api/login", json=BOB).status_code == 200, "bob signs in")
    check(bob.get("/api/admin/users").status_code == 403, "bob cannot list users — he is not an admin")
    check(bob.post("/api/admin/users", json={"email": "x@example.test", "password": "0123456789"}).status_code == 403,
          "bob cannot create users")

    # Each pairs their own recorder.
    a_token = alice.post("/api/devices", json={"name": "alice's device"}).json()["token"]
    b_token = bob.post("/api/devices", json={"name": "bob's device"}).json()["token"]
    check(a_token != b_token, "the two pairing tokens differ")

    # --- the same uid, uploaded by both devices ------------------------------
    # The device picks the uid. Two recorders will collide sooner or later, and
    # a collision must produce two independent recordings, not one overwritten.
    SHARED_UID = "rec-0001"
    check(upload(a_token, SHARED_UID,
                 "Alice's secret: the vault code is 4815. "
                 "I need to change it before Friday.").status_code == 200,
          "alice uploads rec-0001")
    check(upload(b_token, SHARED_UID,
                 "Bob's own note about the garden shed. "
                 "I should buy more paint.").status_code == 200,
          "bob uploads a recording with the SAME uid")

    a_notes = alice.get("/api/notes").json()
    b_notes = bob.get("/api/notes").json()
    check(len(a_notes) == 1 and len(b_notes) == 1, "each account has exactly one note")
    a_detail = alice.get(f"/api/notes/{a_notes[0]['id']}").json()
    b_detail = bob.get(f"/api/notes/{b_notes[0]['id']}").json()
    check("vault code" in a_detail["raw_transcript"], "alice's note kept her own transcript")
    check("garden shed" in b_detail["raw_transcript"], "bob's note kept his own transcript")
    check("vault code" not in b_detail["raw_transcript"], "bob's note is NOT alice's")

    # --- the audio files did not collide either ------------------------------
    a_audio = alice.get(f"/api/audio/{SHARED_UID}")
    b_audio = bob.get(f"/api/audio/{SHARED_UID}")
    check(a_audio.status_code == 200 and b_audio.status_code == 200, "both can play their own audio")

    # --- a uid of ".." must not escape the per-user directory ----------------
    # `.` and `..` are not filenames, they name a directory and its parent, so
    # incoming/u<N>/.. is the shared incoming/ directory. A device sending
    # recording_uid=.. once put its chunks somewhere every account could reach,
    # and the next account to use that uid assembled audio out of them.
    from app import storage  # noqa: E402
    check(storage.chunk_dir(1, "..").resolve() != storage.chunk_dir(2, "..").resolve(),
          "uid '..' resolves to a DIFFERENT directory for each account")
    check(storage.chunk_dir(1, "..").resolve().is_relative_to(
              (storage._INCOMING / "u1").resolve()),
          "uid '..' stays inside its own account's directory")
    check(storage.audio_path(1, ".").resolve().is_relative_to(
              storage.user_audio_dir(1).resolve()),
          "uid '.' stays inside its own account's audio directory")

    check(upload(a_token, "..", "Alice dot-dot recording. I must remember this.").status_code == 200,
          "alice uploads with the literal uid '..'")
    check(upload(b_token, "..", "Bob dot-dot recording. I should check the fence.").status_code == 200,
          "bob uploads with the literal uid '..'")

    # Read them back by note id, not by URL: a literal ".." in a request path
    # is resolved away by the URL parser long before it reaches the app, so
    # /device/notes/.. would test the HTTP client rather than the backend.
    def transcript_for(client, uid):
        rec = [r for r in client.get("/api/recordings").json() if r["uid"] == uid]
        check(len(rec) == 1, f"exactly one '{uid}' recording in this account")
        return client.get(f"/api/notes/{rec[0]['note_id']}").json()["raw_transcript"]

    a_dotdot = transcript_for(alice, "..")
    b_dotdot = transcript_for(bob, "..")
    check("dot-dot" in a_dotdot and "Alice" in a_dotdot, "alice's '..' note is hers")
    check("fence" in b_dotdot, "bob's '..' note is his")
    check("Alice" not in b_dotdot,
          "bob's '..' recording did NOT pick up alice's chunks")

    # --- direct object access across the boundary ----------------------------
    a_note_id = a_notes[0]["id"]
    check(bob.get(f"/api/notes/{a_note_id}").status_code == 404,
          "bob cannot open alice's note by id")
    check(bob.post(f"/api/notes/{a_note_id}/reprocess").status_code == 404,
          "bob cannot reprocess alice's note")

    a_todos = alice.get("/api/todos?status=open").json()
    check(a_todos, "alice has at least one to-do to try to reach")
    check(bob.patch(f"/api/todos/{a_todos[0]['id']}", json={"status": "done"}).status_code == 404,
          "bob cannot tick off alice's to-do")
    check(alice.get("/api/todos?status=open").json()[0]["status"] == "open",
          "alice's to-do is untouched")

    # --- dashboard v2 routes are scoped the same way --------------------------
    check(bob.post(f"/api/notes/{a_note_id}/read").status_code == 404,
          "bob cannot mark alice's note read")
    check(alice.get(f"/api/notes/{a_note_id}").json()["unread"] is True,
          "alice's note is still unread after bob's attempt")
    check(alice.post(f"/api/notes/{a_note_id}/read").status_code == 200,
          "alice can mark her own note read")
    check(bob.post("/api/notes/read-all").status_code == 200,
          "bob can run his own mark-all-read")
    check(alice.get(f"/api/notes/{a_note_id}").json()["unread"] is False,
          "alice's note stayed read — bob's mark-all-read did not touch it")

    check(bob.patch(f"/api/todos/{a_todos[0]['id']}", json={"due_date": "2026-01-01"}).status_code == 404,
          "bob cannot set a due date on alice's to-do")
    check(alice.get("/api/todos?status=open").json()[0]["due_date"] is None,
          "alice's to-do due date is untouched by bob's attempt")

    check(alice.patch(f"/api/notes/{a_note_id}", json={"tags": ["alice-only"]}).status_code == 200,
          "alice tags her own note")
    check("alice-only" in {t["tag"] for t in alice.get("/api/tags").json()},
          "alice's tag shows up in her own tag list")
    check("alice-only" not in {t["tag"] for t in bob.get("/api/tags").json()},
          "alice's tag does not leak into bob's tag list")

    a_dev_id = alice.get("/api/devices").json()[0]["id"]
    check(bob.patch(f"/api/devices/{a_dev_id}", json={"name": "pwned"}).status_code == 404,
          "bob cannot rename alice's device")

    # --- the device API is scoped the same way -------------------------------
    a_state = TestClient(app).get("/device/state", headers={"x-device-token": a_token}).json()
    b_state = TestClient(app).get("/device/state", headers={"x-device-token": b_token}).json()
    # Each account owns two quick notes by now (rec-0001 and ".."), and each
    # device must see exactly its own owner's — no more, no fewer.
    check(a_state["counts"]["notes"] == 2 and b_state["counts"]["notes"] == 2,
          "each device sees only its owner's notes")
    check(a_state["counts"]["notes"] == len(alice.get("/api/notes").json()),
          "the device count matches what the dashboard shows for that account")
    b_reads_a = TestClient(app).get(
        f"/device/notes/{SHARED_UID}", headers={"x-device-token": b_token}).json()
    check("garden shed" in b_reads_a["raw_transcript"],
          "bob's device reading rec-0001 gets BOB's recording")

    # Alice has notes; a device with no valid token has nothing.
    check(TestClient(app).get("/device/state", headers={"x-device-token": "made-up"}).status_code == 401,
          "an invented pairing token is rejected")

    # --- revoking bob's device does not touch alice's ------------------------
    bob_devs = bob.get("/api/devices").json()
    check(len(bob_devs) == 1, "bob sees only his own device")
    alice_devs = alice.get("/api/devices").json()
    check(len(alice_devs) == 1 and alice_devs[0]["id"] != bob_devs[0]["id"],
          "alice sees only her own device")
    check(bob.delete(f"/api/devices/{alice_devs[0]['id']}").status_code == 404,
          "bob cannot revoke alice's device")
    check(TestClient(app).get("/device/state", headers={"x-device-token": a_token}).status_code == 200,
          "alice's device still syncs")

    # --- disabling an account cuts off both doors ----------------------------
    bob_id = [u for u in alice.get("/api/admin/users").json() if u["email"] == BOB["email"]][0]["id"]
    check(alice.patch(f"/api/admin/users/{bob_id}", json={"is_active": False}).status_code == 200,
          "alice disables bob")
    check(bob.get("/api/notes").status_code == 401, "bob's browser session is dead")
    check(TestClient(app).post("/api/login", json=BOB).status_code == 401, "bob cannot sign back in")
    check(TestClient(app).get("/device/state", headers={"x-device-token": b_token}).status_code == 401,
          "bob's device is cut off too")

    # --- the last admin cannot lock everyone out -----------------------------
    alice_id = alice.get("/api/session").json()["user"]["id"]
    check(alice.patch(f"/api/admin/users/{alice_id}", json={"is_admin": False}).status_code == 400,
          "the last admin cannot demote themselves")
    check(alice.delete(f"/api/admin/users/{alice_id}").status_code == 400,
          "the last admin cannot delete themselves")

    # ...but a DISABLED admin is not "the last admin", because they cannot sign
    # in. The guard used to compare against a count that excluded them, so it
    # refused to demote or delete an account it had not counted — leaving a
    # disabled admin that could not be cleaned up through the UI at all.
    r = alice.post("/api/admin/users",
                   json={"email": "carol@example.com", "password": "carol-pass-1234",
                         "is_admin": True})
    check(r.status_code == 200, "alice creates a second admin, carol")
    carol_id = r.json()["user"]["id"]
    check(alice.patch(f"/api/admin/users/{carol_id}", json={"is_active": False}).status_code == 200,
          "carol is disabled")
    check(alice.patch(f"/api/admin/users/{carol_id}", json={"is_admin": False}).status_code == 200,
          "a disabled admin CAN be demoted")
    check(alice.delete(f"/api/admin/users/{carol_id}").status_code == 200,
          "a disabled admin CAN be deleted")

    # --- deleting an account takes its data with it --------------------------
    check(alice.patch(f"/api/admin/users/{bob_id}", json={"is_active": True}).status_code == 200,
          "alice re-enables bob")
    check(alice.delete(f"/api/admin/users/{bob_id}").status_code == 200, "alice deletes bob")
    check(TestClient(app).post("/api/login", json=BOB).status_code == 401, "bob's account is gone")
    check(TestClient(app).get("/device/state", headers={"x-device-token": b_token}).status_code == 401,
          "bob's device token died with the account")
    check(len(alice.get("/api/notes").json()) == 2, "alice's notes survived bob's deletion")
    check(alice.get(f"/api/audio/{SHARED_UID}").status_code == 200, "alice's audio survived too")

    print("\nALL MULTI-USER ISOLATION CHECKS PASSED")


if __name__ == "__main__":
    main()
