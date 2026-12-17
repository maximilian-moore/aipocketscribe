"""A phone-shaped upload has to end up transcribable (MA-08).

Run: TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python test_pcm_upload.py

The recorder sends WAV with a header in chunk 0; the phone sends headerless
PCM, because raw PCM concatenates by byte-append and that is what makes a
half-uploaded recording transcribable (MA-ADR-04). The cost is that the
*assembled* file is not a container — and everything downstream assumes one.
faster-whisper decodes through ffmpeg, which cannot sniff a raw stream; the
cloud engine uploads the file to an API that rejects `.pcm`; and
GET /api/audio/{uid} serves it as `audio/wav`.

This is the test that would have caught that: it asserts the stored file is a
readable WAV with the right format, which is a claim `TRANSCRIBE_ENGINE=mock`
alone never makes.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-pcm-"))
os.environ.setdefault("ADMIN_EMAIL", "alice@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "alice-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402

ALICE = {"email": "alice@example.com", "password": "alice-pass-1234"}
CHUNK = 160_000          # 5 s of PCM16 / 16 kHz / mono


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def pcm(seconds: float) -> bytes:
    return b"\x00\x01" * int(16000 * seconds)


def make_wav(seconds=1) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(16000)
        w.writeframes(b"\x00\x01" * 16000 * seconds)
    return buf.getvalue()


def send(client, token, uid, seq, data, final, ext):
    return client.post(
        "/ingest", headers={"x-device-token": token},
        data={"device_id": "phone", "recording_uid": uid, "mode": "quicknote",
              "seq": seq, "final": str(final).lower(), "audio_ext": ext,
              "duration_s": 15},
        files={"chunk": (f"{seq}.bin", data, "application/octet-stream")},
    )


def main():
    alice = TestClient(app)
    check(alice.post("/api/login", json=ALICE).status_code == 200, "alice signs in")
    token = alice.post("/api/devices", json={"name": "phone"}).json()["token"]

    # --- the phone's shape: raw PCM, no header anywhere -----------------------
    uid = "pcm-upload"
    for seq in range(3):
        r = send(alice, token, uid, seq, pcm(5), seq == 2, "pcm")
        check(r.status_code == 200, f"chunk {seq} accepted")

    audio_dir = os.path.join(os.environ["DATA_DIR"], "audio", "u1")
    stored = sorted(os.listdir(audio_dir))
    check(f"{uid}.wav" in stored,
          "a raw-PCM upload is stored as a WAV, not a bare .pcm")
    check(f"{uid}.pcm" not in stored, "and the headerless file is not left behind")

    path = os.path.join(audio_dir, f"{uid}.wav")
    with wave.open(path, "rb") as w:
        check(w.getframerate() == 16000, "the header says 16 kHz")
        check(w.getnchannels() == 1, "mono")
        check(w.getsampwidth() == 2, "16-bit")
        check(w.getnframes() == 3 * 80_000,
              "and every uploaded sample is there")

    # This is the thing that was actually broken: a real engine gets a file it
    # can decode, and the dashboard gets one it can play.
    r = alice.get(f"/api/audio/{uid}")
    check(r.status_code == 200, "the audio endpoint serves it")
    check(r.content[:4] == b"RIFF",
          "and what it serves really is a WAV, as its content type claims")

    # --- the recorder's shape is untouched ------------------------------------
    wav_uid = "wav-upload"
    r = send(alice, token, wav_uid, 0, make_wav(2), True, "wav")
    check(r.status_code == 200, "a WAV upload is accepted")
    stored = sorted(os.listdir(audio_dir))
    check(f"{wav_uid}.wav" in stored, "and stored as it arrived")
    with wave.open(os.path.join(audio_dir, f"{wav_uid}.wav"), "rb") as w:
        check(w.getnframes() == 32_000,
              "with its own header intact, not wrapped a second time")

    # --- an odd trailing byte cannot make an unreadable file ------------------
    odd_uid = "pcm-odd"
    send(alice, token, odd_uid, 0, pcm(1) + b"\x7f", True, "pcm")
    with wave.open(os.path.join(audio_dir, f"{odd_uid}.wav"), "rb") as w:
        check(w.getnframes() == 16_000,
              "a recording ending mid-sample is truncated to whole frames")

    print("\nALL PCM UPLOAD CHECKS PASSED")


if __name__ == "__main__":
    main()
