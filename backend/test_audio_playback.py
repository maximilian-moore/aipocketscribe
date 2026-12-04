"""On-device playback of a recording's audio (MA-21). Run: python test_audio_playback.py

The endpoints existed and were used only by the dashboard. The phone now plays
audio too, so the questions that matter are whether the bytes come back intact
and — the one that would be a breach rather than a bug — whether one account
can ever reach another's.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-audio-"))
os.environ.setdefault("ADMIN_EMAIL", "max@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "test-pass-1234")
os.environ.setdefault("DEVICE_PAIRING_TOKEN", "test-token")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

client = TestClient(app)
DEV = {"x-device-token": "test-token"}


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def make_wav(seconds=1, rate=16000):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x01\x02" * rate * seconds)
    return buf.getvalue()


def upload(uid, audio, headers=DEV):
    return client.post(
        "/ingest", headers=headers,
        data={"device_id": "phone-1", "recording_uid": uid, "mode": "quicknote",
              "seq": 0, "final": "true", "audio_ext": "wav", "duration_s": 1},
        files={"chunk": (f"{uid}.0.wav", audio, "audio/wav")},
    )


def main():
    audio = make_wav()
    uid = "rec-playback"
    check(upload(uid, audio).status_code == 200, "a recording is uploaded")

    # --- the phone's own endpoint, on a device token -------------------------
    got = client.get(f"/device/recordings/{uid}/audio", headers=DEV)
    check(got.status_code == 200, "the device endpoint serves the audio")
    check(got.headers["content-type"] == "audio/wav",
          "and says it is a WAV, which is what a player needs to hear")
    check(got.content == audio, "the bytes come back exactly as uploaded")

    check(client.get(f"/device/recordings/{uid}/audio").status_code == 401,
          "and it needs a device token")
    check(client.get("/device/recordings/no-such-uid/audio",
                     headers=DEV).status_code == 404,
          "a uid this account has nothing under is 404")

    # --- the session endpoint the dashboard uses -----------------------------
    # Its own client, so the two accounts below never share a cookie jar.
    owner = TestClient(app)
    check(owner.post("/api/login", json={"email": "max@example.com",
                                         "password": "test-pass-1234"}
                     ).status_code == 200, "the owner can sign in")
    check(owner.get(f"/api/audio/{uid}").status_code == 200,
          "and reach the same audio by cookie")

    # --- another account can never reach it ---------------------------------
    # The one failure here that would be a breach rather than a bug.
    created = owner.post("/api/admin/users", json={
        "email": "someone@example.com", "password": "other-pass-1234",
        "is_admin": False})
    check(created.status_code == 200, "a second account exists")

    other = TestClient(app)
    check(other.post("/api/login", json={"email": "someone@example.com",
                                         "password": "other-pass-1234"}
                     ).status_code == 200, "and can sign in")
    check(other.get(f"/api/audio/{uid}").status_code == 404,
          "that account's session gets 404, not audio")

    dev2 = other.post("/api/devices", json={"name": "another phone"})
    check(dev2.status_code == 200, "it can pair a device of its own")
    token2 = {"x-device-token": dev2.json()["token"]}
    check(client.get(f"/device/recordings/{uid}/audio",
                     headers=token2).status_code == 404,
          "and that device gets 404 for the first account's uid")

    # A uid is only unique within an account, so the same one under the second
    # account must be that account's recording and nobody else's.
    own = make_wav(seconds=2)
    check(upload(uid, own, headers=token2).status_code == 200,
          "the same uid can exist under both accounts")
    mine = client.get(f"/device/recordings/{uid}/audio", headers=token2)
    check(mine.content == own, "and each account gets its own audio back")
    theirs = client.get(f"/device/recordings/{uid}/audio", headers=DEV)
    check(theirs.content == audio, "the first account's is untouched")

    print("\nALL AUDIO PLAYBACK CHECKS PASSED")


if __name__ == "__main__":
    main()
