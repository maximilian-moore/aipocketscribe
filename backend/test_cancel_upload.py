"""Regression for a phone upload cancellation racing its final chunk."""
import io
import os
import tempfile
import threading
import wave
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

os.environ["DATA_DIR"] = tempfile.mkdtemp(prefix="ps-cancel-")
os.environ["ADMIN_EMAIL"] = "owner@example.test"
os.environ["ADMIN_PASSWORD"] = "test-pass-1234"
os.environ["DEVICE_PAIRING_TOKEN"] = "test-cancel-token"
os.environ["ALLOW_REGISTRATION"] = "true"
os.environ["TRANSCRIBE_ENGINE"] = "mock"
os.environ["LLM_ENGINE"] = "mock"

from fastapi.testclient import TestClient
from app import storage
from app.main import app
from app.pipeline import stt

DEV = {"x-device-token": "test-cancel-token"}


def send(client, uid, seq=0, final=True, headers=DEV):
    audio = io.BytesIO()
    with wave.open(audio, "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        w.writeframes(b"\x00\x01" * 16000)
    return client.post(
        "/ingest", headers=headers,
        data={"device_id": "test-phone", "recording_uid": uid, "seq": seq,
              "final": str(final).lower(), "mock_transcript": "Remember to call the test team."},
        files={"chunk": ("audio.wav", audio.getvalue(), "audio/wav")},
    )


def cancel(client, uid):
    return client.delete(f"/api/recordings/{uid}/upload?account_id=1")


def assert_cancelled(client, uid):
    assert client.get(f"/api/recordings/{uid}/progress").status_code == 404
    assert client.get(f"/device/recordings/{uid}/audio", headers=DEV).status_code == 404
    assert all(n["uid"] != uid for n in client.get("/api/notes").json())
    assert not list(Path(os.environ["DATA_DIR"]).glob(f"audio/u1/{uid}.*"))
    assert not storage.has_pending_chunks(1, uid)


def main():
    owner = TestClient(app)
    assert owner.post("/api/login", json={
        "email": os.environ["ADMIN_EMAIL"], "password": os.environ["ADMIN_PASSWORD"],
    }).status_code == 200
    foreign = TestClient(app)
    assert foreign.post("/api/register", json={
        "email": "other@example.test", "password": "test-pass-8765",
    }).status_code == 200
    paired = foreign.post("/api/devices", json={"name": "Other phone"})
    other_device = {"x-device-token": paired.json()["token"]}

    # Cancellation wins. A late chunk, including a retry beginning at seq 0,
    # cannot write audio or recreate a recording in this account.
    uid = "ph-cancelbefore"
    assert TestClient(app).delete(f"/api/recordings/{uid}/upload?account_id=1", headers=DEV).status_code == 401
    assert send(owner, uid, final=False).status_code == 200
    assert cancel(owner, uid).status_code == 200
    assert send(owner, uid, seq=1).status_code == 410
    assert send(owner, uid).status_code == 410
    assert_cancelled(owner, uid)
    assert cancel(foreign, uid).status_code == 409
    assert send(foreign, uid, headers=other_device).status_code == 200
    assert foreign.get(f"/device/recordings/{uid}/audio", headers=other_device).status_code == 200
    assert cancel(owner, uid).status_code == 200
    assert foreign.get(f"/device/recordings/{uid}/audio", headers=other_device).status_code == 200

    # No chunk has landed yet. Keep the tombstone even if filesystem
    # cleanup is interrupted, and allow the phone to repeat the cancellation.
    uid = "ph-cancelretry"
    with patch.object(storage, "discard_chunks", side_effect=PermissionError):
        assert cancel(owner, uid).status_code == 503
    assert send(owner, uid).status_code == 410
    assert cancel(owner, uid).json() == {"uid": uid, "cancelled": True}
    assert_cancelled(owner, uid)

    # Final ingest and processing both win. Cancellation still removes the
    # published note and its audio and prevents a subsequent resend.
    uid = "ph-cancelafter"
    assert send(owner, uid).status_code == 200
    note_id = next(n["id"] for n in owner.get("/api/notes").json() if n["uid"] == uid)
    todo_ids = {t["id"] for t in owner.get("/api/todos").json() if t["note_id"] == note_id}
    assert todo_ids
    assert owner.delete(f"/device/uploads/{uid}", headers=DEV).status_code == 409
    assert cancel(owner, uid).status_code == 200
    assert_cancelled(owner, uid)
    assert todo_ids.isdisjoint(t["id"] for t in owner.get("/api/todos").json())
    assert send(owner, uid).status_code == 410

    # The final chunk arrives first but the pipeline is still running.
    uid = "ph-cancelduring"
    entered, release = threading.Event(), threading.Event()

    def transcribe(_path):
        entered.set()
        assert release.wait(5)
        return "Remember to call the test team.", "en"

    with ThreadPoolExecutor(max_workers=1) as pool, patch.object(stt, "transcribe", transcribe):
        upload = pool.submit(send, owner, uid)
        try:
            assert entered.wait(5)
            assert cancel(owner, uid).status_code == 200
        finally:
            release.set()
        assert upload.result(5).status_code == 200
    assert_cancelled(owner, uid)
    print("PASS - BUG-001 cancellation before final ingest, during processing and after publication")


if __name__ == "__main__":
    main()
