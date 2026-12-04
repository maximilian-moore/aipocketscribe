"""End-to-end backend test (mock engines, no keys). Run: python test_e2e.py"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-test-"))
os.environ.setdefault("ADMIN_EMAIL", "max@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "test-pass-1234")
os.environ.setdefault("DEVICE_PAIRING_TOKEN", "test-token")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

client = TestClient(app)
DEV = {"x-device-token": "test-token"}
ADMIN = {"email": "max@example.com", "password": "test-pass-1234"}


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


def upload(uid, wav, mode="quicknote", headers=DEV, mock_transcript=None):
    """Upload a whole recording as a single final chunk."""
    data = {"device_id": "dev1", "recording_uid": uid, "mode": mode,
            "seq": 0, "final": "true", "audio_ext": "wav", "duration_s": 1}
    if mock_transcript is not None:
        data["mock_transcript"] = mock_transcript
    return client.post(
        "/ingest", headers=headers, data=data,
        files={"chunk": ("c0.wav", wav, "audio/wav")},
    )


def main():
    r = client.get("/health")
    check(r.status_code == 200 and r.json()["ok"], "health ok")

    # auth is enforced
    check(client.get("/device/state").status_code == 401, "device auth enforced")
    check(client.get("/device/state", headers={"x-device-token": "nope"}).status_code == 401,
          "an unknown pairing token is rejected")

    # the pairing token from .env survived the multi-user upgrade
    check(client.get("/device/state", headers=DEV).status_code == 200,
          "DEVICE_PAIRING_TOKEN still pairs the existing device")

    # ingest a two-chunk meeting recording with an injected transcript
    uid = "rec-abc-123"
    transcript = ("Um, in today's meeting we decided to ship on Friday. "
                  "I need to send the report to Sarah. Ich muss die Rechnung bezahlen.")
    wav = make_wav(2)
    half = len(wav) // 2
    r1 = client.post("/ingest", headers=DEV,
                     data={"device_id": "dev1", "recording_uid": uid, "mode": "meeting",
                           "seq": 0, "final": "false", "audio_ext": "wav"},
                     files={"chunk": ("c0.wav", wav[:half], "audio/wav")})
    check(r1.status_code == 200 and not r1.json()["final"], "chunk 0 accepted")
    r2 = client.post("/ingest", headers=DEV,
                     data={"device_id": "dev1", "recording_uid": uid, "mode": "meeting",
                           "seq": 1, "final": "true", "audio_ext": "wav",
                           "duration_s": 2, "mock_transcript": transcript},
                     files={"chunk": ("c1.wav", wav[half:], "audio/wav")})
    check(r2.status_code == 200 and r2.json()["final"], "final chunk -> processing")

    # device state reflects the processed recording. LLM_ENGINE=mock means no
    # engine is configured, so under PRD R2 this meeting is refused rather
    # than run through the keyword heuristic — 0 todos is the CORRECT count
    # here, not a bug: the heuristic would have manufactured to-dos out of
    # "we decided to ship on Friday", which is exactly the failure R2 exists
    # to prevent on a meeting.
    st = client.get("/device/state", headers=DEV).json()
    check(st["counts"]["meetings"] == 1, "one meeting counted")
    check(st["counts"]["done"] == 1, "recording processed (done)")
    check(st["counts"]["open_todos"] == 0, f"no todos without an engine ({st['counts']['open_todos']})")
    check(st["last_sync_at"] is not None, "last_sync_at set")

    # device reads the note back — transcript is preserved even though there
    # was nothing to enrich it with
    note = client.get(f"/device/notes/{uid}", headers=DEV).json()
    check(note["ready"] and note["title"], "note ready with title")
    # The device screen renders one body string. A meeting stores no
    # cleaned_text (PRD R1a), so the API substitutes the reason there is none
    # — the screen must never be blank with no explanation.
    check("no AI model is configured" in note["cleaned_text"],
          "device is told WHY the meeting has no summary")
    check(note["raw_transcript"].startswith("Um,"), "raw transcript preserved")
    check(note["summary"] == "", "no summary without an engine (PRD R2)")
    check(note["has_audio"], "audio available for playback")

    # a SHORT note (not a meeting) still gets the deterministic heuristic —
    # this is the coverage the meeting recording above used to provide, before
    # meetings stopped falling back to it (PRD R1 vs R2)
    note_uid = "note-def-456"
    note_transcript = ("Um, I need to send the report to Sarah tomorrow. "
                       "Let's also schedule a follow-up call next week.")
    r3 = upload(note_uid, make_wav(1), mode="quicknote", mock_transcript=note_transcript)
    check(r3.status_code == 200, "quicknote uploaded")
    qnote = client.get(f"/device/notes/{note_uid}", headers=DEV).json()
    check(qnote["ready"], "quicknote ready")
    check("um" not in qnote["cleaned_text"].lower().split(), "filler removed from cleaned text")
    check(len(qnote["todos"]) >= 1, f"heuristic todo extracted ({len(qnote['todos'])})")

    # device audio streams AND is byte-identical to what was uploaded
    ra = client.get(f"/device/recordings/{uid}/audio", headers=DEV)
    check(ra.status_code == 200 and ra.headers["content-type"] == "audio/wav", "audio streams")
    check(ra.content == wav, "reassembled audio is byte-identical to the upload")

    # dashboard: login gate
    check(client.get("/api/notes").status_code == 401, "dashboard auth enforced")
    check(client.post("/api/login", json={"email": ADMIN["email"], "password": "wrong"}).status_code == 401,
          "bad password rejected")
    check(client.post("/api/login", json={"email": "nobody@example.com",
                                          "password": "test-pass-1234"}).status_code == 401,
          "unknown email rejected")
    lr = client.post("/api/login", json=ADMIN)
    check(lr.status_code == 200, "login ok")
    check(lr.json()["user"]["is_admin"], "bootstrap account is an admin")
    check(client.get("/api/session").json()["authenticated"], "session survives the login")

    # two notes now: the un-enriched meeting and the heuristic-enriched
    # quicknote. Look each up by uid rather than assuming list order.
    notes = client.get("/api/notes").json()
    check(len(notes) == 2, "dashboard lists both notes")
    by_uid = {n["uid"]: n for n in notes}
    check(uid in by_uid and note_uid in by_uid, "dashboard lists the meeting and the quicknote")

    qdetail = client.get(f"/api/notes/{by_uid[note_uid]['id']}").json()
    check(qdetail["todos"], "dashboard note detail complete")

    # search — "tomorrow" appears only in the quicknote transcript, so this
    # also exercises that raw_transcript is searched even for the meeting
    # note, which stored none (both notes would otherwise match on "report",
    # which both transcripts contain)
    check(len(client.get("/api/notes", params={"q": "tomorrow"}).json()) == 1, "search hits")
    check(len(client.get("/api/notes", params={"q": "zzzznope"}).json()) == 0, "search misses")

    # todos: list + check off
    todos = client.get("/api/todos").json()
    check(len(todos) >= 2, "todos listed")
    tid = todos[0]["id"]
    check(client.patch(f"/api/todos/{tid}", json={"status": "done"}).status_code == 200, "todo checked off")
    check(len(client.get("/api/todos", params={"status": "open"}).json()) == len(todos) - 1, "open count drops")

    # reprocess is idempotent (no duplicate notes)
    client.post(f"/api/notes/{by_uid[note_uid]['id']}/reprocess")
    check(len(client.get("/api/notes").json()) == 2, "reprocess does not duplicate")

    # --- every recording is processed on its own -----------------------------
    # Upload several, each with its own uid, and confirm each one ends up with
    # its own note rather than being merged, skipped, or overwritten.
    uids = [f"rec-batch-{i}" for i in range(5)]
    for i, u in enumerate(uids):
        upload(u, make_wav(seconds=1 + i), mode="quicknote")
    recs = {r["uid"]: r for r in client.get("/api/recordings").json()}
    check(all(u in recs for u in uids), "every uploaded recording has its own row")
    check(all(recs[u]["status"] == "done" for u in uids), "every recording processed")
    check(len({recs[u]["note_id"] for u in uids}) == len(uids), "each got a distinct note")

    # --- a header-only WAV must fail loudly, not become a note ---------------
    # This is the failure that produced a card full of identical notes: the
    # device wrote 44-byte WAVs, and the mock transcriber happily returned its
    # canned text for every one of them.
    empty = make_wav(seconds=0)
    check(len(empty) == 44, "a zero-sample WAV is just its header")
    upload("rec-silent", empty)
    silent = {r["uid"]: r for r in client.get("/api/recordings").json()}["rec-silent"]
    check(silent["status"] == "failed", "empty recording is marked failed")
    check("no audio" in (silent["error"] or ""), "failure says why")
    check(silent["note_id"] is None, "empty recording produced no note")

    # nothing is left stuck: pending sweep has no work after all that
    check(client.post("/api/reprocess-pending").json()["queued"] == 0, "no recordings left pending")

    # --- devices are managed from the dashboard ------------------------------
    devices = client.get("/api/devices").json()
    check(len(devices) == 1, "the legacy pairing token shows up as a device")
    check(devices[0]["last_seen_at"], "device last_seen_at is stamped by /ingest")

    made = client.post("/api/devices", json={"name": "second recorder"}).json()
    check(made["ok"] and len(made["token"]) > 30, "a new pairing token is minted")
    new_dev = {"x-device-token": made["token"]}
    check(client.get("/device/state", headers=new_dev).status_code == 200,
          "the new token works immediately")
    check(client.get("/device/state", headers=new_dev).json()["counts"]["notes"]
          == client.get("/device/state", headers=DEV).json()["counts"]["notes"],
          "both devices of one account see the same notes")

    check(client.delete(f"/api/devices/{made['id']}").status_code == 200, "token revoked")
    check(client.get("/device/state", headers=new_dev).status_code == 401,
          "a revoked token stops working")

    # --- revoking the legacy token must SURVIVE a restart --------------------
    # bootstrap() runs on every start. It used to re-adopt DEVICE_PAIRING_TOKEN
    # whenever no device matched it, so revoking a lost recorder lasted exactly
    # until the next `docker compose restart`.
    from app import users as users_mod  # noqa: E402
    legacy = [d for d in client.get("/api/devices").json() if d["token_prefix"] == "test-t"][0]
    check(client.delete(f"/api/devices/{legacy['id']}").status_code == 200,
          "the legacy device is revoked")
    check(client.get("/device/state", headers=DEV).status_code == 401,
          "the legacy token stops working")
    users_mod.bootstrap()          # simulates a container restart
    check(client.get("/device/state", headers=DEV).status_code == 401,
          "and it is STILL revoked after a restart")

    # --- changing the password signs other browsers out ----------------------
    other = TestClient(app)
    other.post("/api/login", json=ADMIN)
    check(other.get("/api/notes").status_code == 200, "second browser is signed in")
    check(client.post("/api/account/password", json={
        "current_password": "wrong-one", "new_password": "brand-new-pass"}).status_code == 403,
        "password change needs the current password")
    check(client.post("/api/account/password", json={
        "current_password": "test-pass-1234", "new_password": "short"}).status_code == 400,
        "a too-short password is refused")
    check(client.post("/api/account/password", json={
        "current_password": "test-pass-1234", "new_password": "brand-new-pass"}).status_code == 200,
        "password changed")
    check(other.get("/api/notes").status_code == 401, "the other browser was signed out")
    check(client.get("/api/notes").status_code == 200, "the browser that changed it stays in")

    # --- brute force is throttled --------------------------------------------
    from app import auth  # noqa: E402
    auth._ATTEMPTS.clear()
    guesser = TestClient(app)
    codes = [guesser.post("/api/login", json={"email": ADMIN["email"],
                                              "password": f"guess-{i}"}).status_code
             for i in range(12)]
    check(codes[:10] == [401] * 10, "the first 10 wrong guesses are plain 401s")
    check(429 in codes, "further guesses are rate-limited (429)")
    check(guesser.post("/api/login", json={"email": ADMIN["email"],
                                           "password": "brand-new-pass"}).status_code == 429,
          "the throttle holds even for the CORRECT password")

    # A successful sign-in clears the counter for that address.
    auth._ATTEMPTS.clear()
    check(guesser.post("/api/login", json={"email": ADMIN["email"],
                                           "password": "brand-new-pass"}).status_code == 200,
          "the throttle lets go once the window passes")
    check(guesser.post("/api/login", json={"email": ADMIN["email"],
                                           "password": "nope"}).status_code == 401,
          "and a success reset the failure count")

    # Registration is off by default, and says so rather than 404ing.
    check(TestClient(app).post("/api/register", json={
        "email": "stranger@example.com", "password": "0123456789"}).status_code == 403,
        "registration is refused while ALLOW_REGISTRATION is false")
    check(client.get("/api/session").json()["registration_open"] is False,
          "the dashboard is told registration is closed")

    print("\nALL BACKEND E2E CHECKS PASSED")


if __name__ == "__main__":
    main()
