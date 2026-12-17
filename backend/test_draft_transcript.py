"""Live draft transcript over a half-uploaded recording (MA-09).

Run: TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python test_draft_transcript.py

The thing under test is what the server can say about a recording that has NOT
finished uploading. Everywhere else in this backend a recording only becomes
real on its final chunk; here the phone is still talking and wants its own
words back. Four properties matter and each has checks below:

  * the buffered audio is transcribable at all — raw PCM chunks concatenate
    into valid audio, which is the whole reason MA-ADR-04 picked PCM over a
    codec;
  * **each run decodes only the new audio.** Re-transcribing the whole
    recording every 15 s would cost time proportional to its length, making the
    total work quadratic in duration, so the model would fall permanently
    behind about a minute in. This is the property that decides whether the
    feature works on a 38-minute meeting, so it is asserted directly;
  * a failed run never erases a draft the user is already reading;
  * a uid belongs to exactly one account, upload in flight or not.
"""
import io
import os
import tempfile
import wave
from pathlib import Path

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-draft-"))
os.environ.setdefault("ADMIN_EMAIL", "alice@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "alice-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
# The shipped default is off (the feature is deprecated), so this test pins the
# flag on rather than inheriting it — it is the suite that proves the draft
# still behaves for as long as the code is here.
os.environ.setdefault("DRAFT_ENABLED", "true")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402

from app import draft, storage  # noqa: E402
from app.config import settings  # noqa: E402
from app.engines import transcribe as stt  # noqa: E402
from app.main import app  # noqa: E402

ALICE = {"email": "alice@example.com", "password": "alice-pass-1234"}
BOB = {"email": "bob@example.com", "password": "bob-pass-1234"}

# 5 seconds of PCM16 / 16 kHz / mono, exactly what the phone sends (MA-ADR-04).
CHUNK_BYTES = 160_000
BYTES_PER_S = 32_000


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def pcm(seconds: float) -> bytes:
    """Raw PCM16 mono at 16 kHz — no header, the way the phone uploads it."""
    return b"\x00\x01" * int(16000 * seconds)


def make_wav(seconds=1, rate=16000) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x00\x01" * rate * seconds)
    return buf.getvalue()


def send(client, token, uid, seq, data, final=False, mode="meeting", ext="pcm"):
    return client.post(
        "/ingest", headers={"x-device-token": token},
        data={"device_id": "phone", "recording_uid": uid, "mode": mode,
              "seq": seq, "final": str(final).lower(), "audio_ext": ext,
              "duration_s": 0},
        files={"chunk": (f"{seq}.bin", data, "application/octet-stream")},
    )


def main():
    alice = TestClient(app)
    check(alice.post("/api/login", json=ALICE).status_code == 200, "alice signs in")
    alice.post("/api/admin/users", json={**BOB, "is_admin": False})
    bob = TestClient(app)
    check(bob.post("/api/login", json=BOB).status_code == 200, "bob signs in")

    a_token = alice.post("/api/devices", json={"name": "alice's phone"}).json()["token"]

    check(TestClient(app).get("/api/recordings/x/draft").status_code == 401,
          "the draft endpoint needs a signed-in account")

    # --- prefix WAV header reports the correct duration ----------------------
    # Unit-level, because everything above it is built on the header being
    # right: a wrong sample rate here does not error, it produces a transcript
    # of speech played back at the wrong speed.
    tmp = Path(tempfile.mkdtemp(prefix="ps-hdr-"))
    parts = []
    for i in range(3):
        p = tmp / f"{i:06d}.part"
        p.write_bytes(pcm(5))
        parts.append(p)
    dest = tmp / "out.wav"
    pcm_bytes, seconds = stt.build_segment_wav(parts, dest)
    check(pcm_bytes == 3 * CHUNK_BYTES, "the prefix WAV holds every buffered byte")
    check(abs(seconds - 15.0) < 0.01, "prefix WAV header reports the correct duration")
    with wave.open(str(dest), "rb") as w:
        check(w.getframerate() == 16000, "and the correct sample rate")
        check(w.getnchannels() == 1 and w.getsampwidth() == 2, "and the correct format")
        check(w.getnframes() == 3 * 80_000, "and the correct frame count")

    # A byte range from the middle, which is what an incremental run asks for.
    seg_bytes, seg_s = stt.build_segment_wav(
        parts, tmp / "seg.wav", skip_pcm=CHUNK_BYTES, max_pcm=CHUNK_BYTES)
    check(seg_bytes == CHUNK_BYTES and abs(seg_s - 5.0) < 0.01,
          "a segment can start and end part-way through the buffered audio")
    seg_bytes, _ = stt.build_segment_wav(
        parts, tmp / "seg2.wav", skip_pcm=2 * CHUNK_BYTES + 1000,
        max_pcm=10 * CHUNK_BYTES)
    check(seg_bytes == CHUNK_BYTES - 1000,
          "a segment reaching past the end stops at what is there")

    # A recorder-style upload carries a WAV header in chunk 0. That header
    # describes a file that has not finished arriving, so it must be replaced
    # rather than passed through — otherwise the declared length is a lie.
    wav_parts = [tmp / "w000000.part", tmp / "w000001.part"]
    wav_parts[0].write_bytes(make_wav(1))
    wav_parts[1].write_bytes(pcm(1))
    wav_pcm, wav_secs = stt.build_segment_wav(wav_parts, tmp / "outw.wav")
    check(wav_pcm == 2 * 32_000,
          "a WAV-headed prefix has its header stripped, not counted")
    check(abs(wav_secs - 2.0) < 0.01, "and reports the duration of its samples")

    # An odd-sized range ends mid-sample; the header must describe whole frames.
    odd = [tmp / "o000000.part"]
    odd[0].write_bytes(pcm(1) + b"\x7f")
    odd_pcm, _ = stt.build_segment_wav(odd, tmp / "odd.wav")
    check(odd_pcm % 2 == 0, "a range ending mid-sample is truncated to whole frames")

    # A part deleted while a draft reads it is skipped, not raised on: the
    # upload path removes these files and a draft must never break a recording.
    gone = [tmp / "g000000.part", tmp / "g000001.part"]
    gone[0].write_bytes(pcm(1))
    gone_pcm, _ = stt.build_segment_wav(gone, tmp / "gone.wav")
    check(gone_pcm == 32_000, "a part that vanishes mid-read is skipped, not fatal")

    # --- draft is empty, not an error, when no chunks have arrived -----------
    # The real case: the phone generates its own uid and starts polling the
    # moment recording begins, but the first 5-second chunk cannot land for
    # 5 seconds. "Nothing yet" has to be an answer.
    r = alice.get("/api/recordings/rec-not-started/draft")
    check(r.status_code == 200, "draft is not an error before any chunk has arrived")
    body = r.json()
    check(body["text"] == "" and body["through_s"] == 0,
          "draft is empty, not an error, when no chunks have arrived")
    check(body["final"] is False, "and is marked as not final")

    # A chunk landing out of order is the same answer: the directory exists but
    # there is no contiguous run to read.
    gap_uid = "rec-gap"
    check(send(alice, a_token, gap_uid, 1, pcm(5)).status_code == 200,
          "a chunk arriving out of order is accepted")
    check(alice.get(f"/api/recordings/{gap_uid}/draft").json()["text"] == "",
          "a gap at seq 0 leaves nothing to transcribe yet")

    # --- draft returns text for a partially uploaded recording ---------------
    uid = "rec-live"
    for seq in range(3):
        check(send(alice, a_token, uid, seq, pcm(5)).status_code == 200,
              f"chunk {seq} of a live recording is accepted")

    first = alice.get(f"/api/recordings/{uid}/draft").json()
    check(first["final"] is False, "a live recording's transcript is marked draft")
    check(first["model"] == settings.whisper_draft_model,
          "and names the draft model, not the final one")
    # The first poll schedules the run rather than waiting on it, so the text
    # arrives on the next one. TestClient runs background tasks before the
    # response returns, which is what makes this deterministic here.
    second = alice.get(f"/api/recordings/{uid}/draft").json()
    check(second["text"] != "", "draft returns text for a partially uploaded recording")
    check(second["through_s"] == 15,
          "and says how much audio it covers (3 x 5s chunks)")

    check(storage.prefix_state(1, uid)[1] == 3 * CHUNK_BYTES,
          "reading the draft leaves the buffered chunks untouched")

    # --- each run transcribes only the new audio -----------------------------
    # The property the whole design turns on. Without it the cost of a run
    # grows with the recording while the interval stays at 15 s, so the model
    # falls permanently behind about a minute in and pins a core — the same
    # core the final large-v3 pass needs — for the rest of the meeting.
    calls = []
    real_segment = stt.transcribe_segment

    def recording_segment(parts, *, skip_pcm, max_pcm):
        calls.append((skip_pcm, max_pcm))
        return real_segment(parts, skip_pcm=skip_pcm, max_pcm=max_pcm)

    stt.transcribe_segment = recording_segment
    try:
        check(send(alice, a_token, uid, 3, pcm(5)).status_code == 200,
              "more audio arrives")
        for _ in range(5):
            alice.get(f"/api/recordings/{uid}/draft")
        check(calls == [], "draft does not re-run the model inside the interval")

        settings.draft_interval_s = 0
        alice.get(f"/api/recordings/{uid}/draft")
        check(len(calls) == 1, "past the interval it runs again")
        check(calls[0][0] == 3 * CHUNK_BYTES,
              "and starts from where the last run stopped, not from zero")
        check(calls[0][1] <= 120 * BYTES_PER_S,
              "with a ceiling on how much audio one run may decode")

        grown = alice.get(f"/api/recordings/{uid}/draft").json()
        check(grown["through_s"] == 20, "the draft now covers the new audio")
        check(grown["text"].startswith(second["text"]),
              "and the new text is appended to the old, not a fresh transcript")

        # New audio is the other half of the condition: with the interval
        # elapsed but nothing added, a run would produce the same string at
        # full CPU cost.
        before = len(calls)
        for _ in range(3):
            alice.get(f"/api/recordings/{uid}/draft")
        check(len(calls) == before,
              "draft does not re-run when no new audio has arrived")
    finally:
        stt.transcribe_segment = real_segment
        settings.draft_interval_s = 15

    # --- a failed run keeps the draft the user is reading --------------------
    held = alice.get(f"/api/recordings/{uid}/draft").json()["text"]
    check(held != "", "there is a draft to protect")

    def failing_segment(parts, *, skip_pcm, max_pcm):
        raise stt.DraftUnavailable("disk full")

    stt.transcribe_segment = failing_segment
    settings.draft_interval_s = 0
    try:
        send(alice, a_token, uid, 4, pcm(5))
        for _ in range(3):
            alice.get(f"/api/recordings/{uid}/draft")
        after = alice.get(f"/api/recordings/{uid}/draft").json()
        check(after["text"] == held,
              "a failed run leaves the existing draft intact, not blanked")
    finally:
        stt.transcribe_segment = real_segment
        settings.draft_interval_s = 15

    # Silence is not failure: a successful run over speechless audio returns no
    # text and still advances past the audio it covered.
    quiet_uid = "rec-quiet"
    send(alice, a_token, quiet_uid, 0, pcm(5))

    def silent_segment(parts, *, skip_pcm, max_pcm):
        return "", min(CHUNK_BYTES, max_pcm)

    stt.transcribe_segment = silent_segment
    try:
        alice.get(f"/api/recordings/{quiet_uid}/draft")
        quiet = alice.get(f"/api/recordings/{quiet_uid}/draft").json()
        check(quiet["text"] == "" and quiet["through_s"] == 5,
              "silence advances the cursor without adding text")
    finally:
        stt.transcribe_segment = real_segment

    # --- draft never runs enrichment -----------------------------------------
    before_notes = len(alice.get("/api/notes").json())
    before_todos = len(alice.get("/api/todos").json())
    for _ in range(3):
        alice.get(f"/api/recordings/{uid}/draft")
    check(len(alice.get("/api/notes").json()) == before_notes,
          "draft never creates a note")
    check(len(alice.get("/api/todos").json()) == before_todos,
          "draft never runs enrichment")

    # --- another user's uid never yields their draft -------------------------
    # MA-09 names this check as "returns 404". It is served as 200-with-empty
    # instead, deliberately: the same shape comes back for every uid an account
    # has nothing under, so it distinguishes nothing about anyone else's
    # recordings — whereas a 404/200 split would itself be the oracle. What the
    # check is for, that Bob never sees Alice's words, holds either way and is
    # asserted directly.
    stolen = bob.get(f"/api/recordings/{uid}/draft")
    check(stolen.status_code == 200, "another user's uid is answered, not errored")
    check(stolen.json()["text"] == "", "and it never returns the owner's draft text")
    check(bob.get(f"/api/recordings/{gap_uid}/draft").json()["text"] == "",
          "which holds for an upload that has not produced a row yet")

    # The progress endpoint keeps the 404: there, "which recording?" is a real
    # question, and the phone has local state of its own to fall back on.
    check(bob.get(f"/api/recordings/{uid}/progress").status_code == 404,
          "progress for another user's uid is still a 404")

    # --- a deleted account's drafts do not outlive it ------------------------
    bob_id = [u for u in alice.get("/api/admin/users").json()
              if u["email"] == BOB["email"]][0]["id"]
    bob_token = bob.post("/api/devices", json={"name": "bob's phone"}).json()["token"]
    send(bob, bob_token, "bob-live", 0, pcm(5))
    bob.get("/api/recordings/bob-live/draft")
    bob.get("/api/recordings/bob-live/draft")
    check(draft.current(bob_id, "bob-live")[0] != "", "bob has a cached draft")
    check(alice.delete(f"/api/admin/users/{bob_id}").status_code == 200,
          "alice deletes bob's account")
    check(draft.current(bob_id, "bob-live")[0] == "",
          "deleting an account drops its drafts from memory too")

    # --- once the final transcript exists, the draft steps aside -------------
    check(send(alice, a_token, uid, 5, pcm(5), final=True).status_code == 200,
          "the final chunk completes the recording")
    done = alice.get(f"/api/recordings/{uid}/draft").json()
    check(done["final"] is True, "a completed recording serves the final transcript")
    check(done["model"] == settings.whisper_model, "named as the final model")
    check(done["text"] and "MOCK" in done["text"] and "draft" not in done["text"],
          "and the text is the pipeline's transcript, not the draft")
    check(draft.current(1, uid)[0] == "",
          "and the draft is dropped once something better exists")

    print("\nALL DRAFT TRANSCRIPT CHECKS PASSED")


if __name__ == "__main__":
    main()
