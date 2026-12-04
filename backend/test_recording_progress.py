"""Per-recording processing progress (MA-10).

Run: TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python test_recording_progress.py

This endpoint drives the app's "writing it up" screen, so its job is to be
honest and cheap. Honest: the stages advance in order and never claim a
percentage nobody measured — an invented bar that sticks at 99% is worse than
no bar. Cheap: it reads counters and row state, and polling it every three
seconds must never start work of its own.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-progress-"))
os.environ.setdefault("ADMIN_EMAIL", "alice@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "alice-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402

from app import pipeline  # noqa: E402
from app.engines import llm  # noqa: E402
from app.main import app  # noqa: E402

ALICE = {"email": "alice@example.com", "password": "alice-pass-1234"}
BOB = {"email": "bob@example.com", "password": "bob-pass-1234"}


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def pcm(seconds: float) -> bytes:
    return b"\x00\x01" * int(16000 * seconds)


def make_wav(seconds=1, rate=16000) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x00\x01" * rate * seconds)
    return buf.getvalue()


def send(client, token, uid, seq, data, final=False, mode="meeting",
         ext="pcm", text=None):
    form = {"device_id": "phone", "recording_uid": uid, "mode": mode,
            "seq": seq, "final": str(final).lower(), "audio_ext": ext,
            "duration_s": 5}
    if text is not None:
        form["mock_transcript"] = text
    return client.post(
        "/ingest", headers={"x-device-token": token}, data=form,
        files={"chunk": (f"{seq}.bin", data, "application/octet-stream")},
    )


def main():
    alice = TestClient(app)
    check(alice.post("/api/login", json=ALICE).status_code == 200, "alice signs in")
    alice.post("/api/admin/users", json={**BOB, "is_admin": False})
    bob = TestClient(app)
    check(bob.post("/api/login", json=BOB).status_code == 200, "bob signs in")
    token = alice.post("/api/devices", json={"name": "alice's phone"}).json()["token"]

    check(TestClient(app).get("/api/recordings/x/progress").status_code == 401,
          "progress needs a signed-in account")
    check(alice.get("/api/recordings/never-seen/progress").status_code == 404,
          "a uid nobody uploaded is a 404")

    # --- progress reports uploading while chunks are still arriving ----------
    uid = "rec-inflight"
    for seq in range(2):
        send(alice, token, uid, seq, pcm(5))
    p = alice.get(f"/api/recordings/{uid}/progress").json()
    check(p["upload"]["complete"] is False, "progress reports uploading while chunks are still arriving")
    check(p["upload"]["received_chunks"] == 2, "and counts the chunks that landed")
    check(p["upload"]["total_chunks"] is None,
          "and does not invent a total the client never sent")
    check(p["transcript"]["stage"] == "draft", "the transcript is still a draft")
    check(p["transcript"]["percent"] is None, "with no percentage invented for it")
    check(p["enrich"]["stage"] == "waiting", "and enrichment is waiting")
    check(p["note_id"] is None, "with no note yet")

    # --- progress does not start transcription -------------------------------
    # The endpoint must be a reader. If polling it could enqueue work, an app
    # on a 3-second timer would queue twenty pipeline runs a minute.
    calls = {"n": 0}
    real_process = pipeline.process_recording

    def counting_process(rid):
        calls["n"] += 1
        return real_process(rid)

    pipeline.process_recording = counting_process
    import app.main as main_mod
    main_mod.process_recording = counting_process
    try:
        for _ in range(5):
            alice.get(f"/api/recordings/{uid}/progress")
        check(calls["n"] == 0, "progress does not start transcription")

        # --- progress reports transcript stage after assembly ----------------
        done_uid = "rec-done"
        r = send(alice, token, done_uid, 0, make_wav(2), final=True,
                 mode="quicknote", ext="wav", text="Send the report to Sarah by Friday.")
        check(r.status_code == 200, "a recording completes its upload")
        check(calls["n"] == 1, "and the final chunk — not a poll — is what enqueued it")
    finally:
        pipeline.process_recording = real_process
        main_mod.process_recording = real_process

    p = alice.get(f"/api/recordings/{done_uid}/progress").json()
    check(p["upload"]["complete"] is True, "progress reports the upload complete after assembly")
    check(p["transcript"]["stage"] == "done", "progress reports transcript stage after assembly")
    check(p["transcript"]["percent"] == 100, "a finished transcript is 100%")
    check(p["enrich"]["stage"] == "done", "and enrichment is done")

    # --- progress returns note_id once the note exists -----------------------
    check(isinstance(p["note_id"], int), "progress returns note_id once the note exists")
    detail = alice.get(f"/api/notes/{p['note_id']}").json()
    check(detail["uid"] == done_uid, "and it is this recording's note")

    # --- stages never go backwards -------------------------------------------
    order = ["draft", "final", "done"]
    seen = order.index(p["transcript"]["stage"])
    for _ in range(3):
        again = alice.get(f"/api/recordings/{done_uid}/progress").json()
        idx = order.index(again["transcript"]["stage"])
        check(idx >= seen, "repeated polls never move the transcript stage backwards")
        seen = idx

    # --- progress reports enrich unavailable when no model is configured -----
    # A meeting is never keyword-extracted (PRD R2), so with no model the
    # summary is not coming. Saying so up front beats a row that waits and
    # then quietly gives up.
    meet_uid = "rec-meeting-noengine"
    for seq in range(2):
        send(alice, token, meet_uid, seq, pcm(5), mode="meeting")
    real_available = llm.available
    llm.available = lambda: False
    import app.main as m
    m.llm.available = lambda: False
    try:
        send(alice, token, meet_uid, 2, pcm(5), final=True, mode="meeting", ext="pcm")
        p = alice.get(f"/api/recordings/{meet_uid}/progress").json()
        check(p["enrich"]["stage"] == "unavailable",
              "progress reports enrich unavailable when no model is configured")
    finally:
        llm.available = real_available
        m.llm.available = real_available

    # --- progress for another user's uid returns 404 -------------------------
    check(bob.get(f"/api/recordings/{done_uid}/progress").status_code == 404,
          "progress for another user's uid returns 404")
    check(bob.get(f"/api/recordings/{uid}/progress").status_code == 404,
          "and that holds while the upload is still in flight")

    # A deleted note's recording keeps a tombstone row so the recorder does not
    # re-upload it (models.py). That tombstone is not a recording the phone may
    # still poll for progress.
    alice.delete(f"/api/notes/{detail['id']}")
    check(alice.get(f"/api/recordings/{done_uid}/progress").status_code == 404,
          "a deleted recording is a 404, not a stalled progress row")

    print("\nALL RECORDING PROGRESS CHECKS PASSED")


if __name__ == "__main__":
    main()
