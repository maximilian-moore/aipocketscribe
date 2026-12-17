"""Resumable chunked upload (mock engines, no keys). Run: python test_resume.py

Covers GET /device/uploads/{uid} and the restart semantics of seq 0. The thing
under test is not "does a chunk arrive" — test_e2e.py has that — but what the
server reports about a HALF-finished upload, because that is what decides
whether a Wi-Fi drop 11 minutes into a 12-minute meeting costs the whole file.
"""
import io
import os
import tempfile
import wave

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-resume-"))
os.environ.setdefault("ADMIN_EMAIL", "max@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "test-pass-1234")
os.environ.setdefault("DEVICE_PAIRING_TOKEN", "test-token")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

client = TestClient(app)
DEV = {"x-device-token": "test-token"}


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


def send(uid, seq, data, final=False, duration=0):
    return client.post(
        "/ingest", headers=DEV,
        data={"device_id": "dev1", "recording_uid": uid, "mode": "meeting",
              "seq": seq, "final": str(final).lower(), "audio_ext": "wav",
              "duration_s": duration},
        files={"chunk": (f"{uid}.{seq}.wav", data, "audio/wav")},
    )


def progress(uid):
    r = client.get(f"/device/uploads/{uid}", headers=DEV)
    assert r.status_code == 200, r.text
    return r.json()


def chunks(data, size):
    return [data[i:i + size] for i in range(0, len(data), size)] or [b""]


def main():
    check(client.get("/device/uploads/anything").status_code == 401,
          "upload progress needs a pairing token")

    # --- nothing sent yet ----------------------------------------------------
    p = progress("rec-unknown")
    check(p["next_seq"] == 0 and p["bytes"] == 0, "an unstarted upload resumes at 0")
    check(p["complete"] is False, "and is not reported complete")
    incoming = os.path.join(os.environ["DATA_DIR"], "incoming")
    check(not os.path.exists(os.path.join(incoming, "u1", "rec-unknown")),
          "asking about an unknown upload creates no directory")

    # --- an interrupted upload is resumable ----------------------------------
    uid = "rec-resume"
    wav = make_wav(4)
    size = 8 * 1024
    parts = chunks(wav, size)
    check(len(parts) > 3, f"the test recording is worth splitting ({len(parts)} chunks)")

    for seq, part in enumerate(parts[:2]):        # then the Wi-Fi dies
        check(send(uid, seq, part).status_code == 200, f"chunk {seq} accepted")

    p = progress(uid)
    check(p["next_seq"] == 2, "server reports the first chunk it does NOT have")
    check(p["bytes"] == len(parts[0]) + len(parts[1]), "and how many bytes that run is")
    check(p["complete"] is False, "an unfinished upload is not complete")

    # The device checks bytes == next_seq * chunk_size before trusting the
    # offset. That has to hold, or it would resume onto a misaligned file.
    check(p["bytes"] == p["next_seq"] * size, "the run is aligned to the chunk size")

    # No Recording row exists yet — which is exactly why /device/uids cannot
    # answer this question and /device/uploads has to.
    known = {u["uid"] for u in client.get("/device/uids", headers=DEV).json()["uids"]}
    check(uid not in known, "a half-uploaded recording is not in /device/uids")

    for seq in range(p["next_seq"], len(parts)):  # resume where it stopped
        final = seq == len(parts) - 1
        check(send(uid, seq, parts[seq], final=final, duration=4).status_code == 200,
              f"resumed chunk {seq} accepted")

    audio = client.get(f"/device/recordings/{uid}/audio", headers=DEV)
    check(audio.status_code == 200, "the resumed recording has audio")
    check(audio.content == wav, "a resumed upload reassembles byte-identically")
    check(progress(uid)["complete"] is True, "a finished recording reports complete")

    # --- a gap stops the resumable run ---------------------------------------
    # Parts sitting past a hole cannot be resumed onto: the device would skip
    # the missing piece and the audio would be silently wrong.
    gap = "rec-gap"
    send(gap, 0, b"A" * 100)
    send(gap, 2, b"C" * 100)
    p = progress(gap)
    check(p["next_seq"] == 1, "the run stops at the first missing chunk")
    check(p["bytes"] == 100, "and counts only the contiguous part")

    # --- seq 0 restarts the file, discarding stale parts ----------------------
    # The corruption case: an attempt at one chunk size leaves more parts behind
    # than the next attempt writes, and assemble() would concatenate the leftover
    # tail onto the end of the new upload.
    uid2 = "rec-restart"
    small = make_wav(3)
    for seq, part in enumerate(chunks(small, 4 * 1024)):   # many small parts
        send(uid2, seq, part)
    check(progress(uid2)["next_seq"] > 2, "the abandoned attempt left several parts")

    big = make_wav(1)                                       # fewer, larger parts
    big_parts = chunks(big, 64 * 1024)
    for seq, part in enumerate(big_parts):
        send(uid2, seq, part, final=(seq == len(big_parts) - 1), duration=1)

    audio2 = client.get(f"/device/recordings/{uid2}/audio", headers=DEV)
    check(audio2.status_code == 200, "the restarted recording has audio")
    check(audio2.content == big, "restarting at seq 0 discards the earlier attempt")
    check(len(audio2.content) < len(small), "no stale tail was concatenated on")

    # --- discarding a probe upload (MA-27) ------------------------------------
    # The app's connection check proves /ingest works end to end by sending one
    # real chunk to a throwaway uid. Without a way to take that chunk back,
    # every run of the check would leave audio in incoming/ for ever.
    probe = "probe-abc123"
    send(probe, 0, b"P" * 512)
    check(progress(probe)["bytes"] == 512, "the probe chunk arrived")

    dropped = client.delete(f"/device/uploads/{probe}", headers=DEV)
    check(dropped.status_code == 200, "the probe upload can be discarded")
    check(dropped.json()["discarded"] is True, "and it says it dropped something")
    check(progress(probe)["bytes"] == 0, "nothing is left buffered")
    check(progress(probe)["complete"] is False, "and no recording was created")

    again = client.delete(f"/device/uploads/{probe}", headers=DEV)
    check(again.status_code == 200, "discarding twice is not an error")
    check(again.json()["discarded"] is False, "and it says there was nothing left")

    # It must never become a way to interfere with a real recording.
    stored = client.delete(f"/device/uploads/{uid2}", headers=DEV)
    check(stored.status_code == 409, "an assembled recording is refused")
    check(client.get(f"/device/recordings/{uid2}/audio", headers=DEV).status_code == 200,
          "and its audio is untouched")

    check(client.delete(f"/device/uploads/{probe}").status_code == 401,
          "discarding needs a device token")

    print("\nALL RESUME CHECKS PASSED")


if __name__ == "__main__":
    main()
