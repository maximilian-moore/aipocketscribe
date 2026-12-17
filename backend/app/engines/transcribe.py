"""Speech-to-text engines: local (faster-whisper), cloud (OpenAI), mock.

Pluggable per PRD.md §6.6 (FR-B2). All three return (text, language). The
engine is chosen by settings.transcribe_engine, and an engine that cannot run
falls back to "mock" rather than failing the recording, so the stack always
comes up.

  local — faster-whisper on this machine's CPU. No API key, no audio leaves
          the house, no per-minute cost. Slower than real time on a small
          server, which is fine: processing is a background task.
  cloud — OpenAI's hosted Whisper. Fastest and most accurate, but the audio
          goes to a third party and it bills per minute.
  mock  — canned text, for running the stack with nothing configured.
"""
from __future__ import annotations

import logging
import struct
import tempfile
import threading
import wave
from pathlib import Path

from .. import storage
from ..config import settings

log = logging.getLogger("pocketscribe.transcribe")

_DEFAULT_MOCK = (
    "Okay, so this is a quick note. Um, I need to send the quarterly report to Sarah "
    "by Friday, and I should also follow up with the design team about the new logo. "
    "Ich muss noch die Rechnung bezahlen. That's it for now."
)


def _wav_seconds(path: Path) -> int:
    try:
        with wave.open(str(path), "rb") as w:
            frames, rate = w.getnframes(), w.getframerate()
            return int(frames / rate) if rate else 0
    except Exception:
        return 0


class NoAudioError(RuntimeError):
    """The uploaded file carries no audio samples, so there is nothing to transcribe."""


def audio_bytes(path: Path) -> int:
    """Bytes of actual audio payload, excluding any container header.

    A WAV that is exactly its 44-byte header is the signature of a capture that
    ran but recorded nothing. Transcribing it produces a note out of silence —
    and with the mock engine, the *same* note every time — so callers check this
    first and fail the recording loudly instead.
    """
    if not path.exists():
        return 0
    try:
        with wave.open(str(path), "rb") as w:
            return w.getnframes() * w.getnchannels() * w.getsampwidth()
    except Exception:
        size = path.stat().st_size
        return max(0, size - 44)


def _effective_engine() -> str:
    engine = settings.transcribe_engine
    if engine == "cloud" and not settings.openai_api_key:
        log.warning("transcribe_engine=cloud but OPENAI_API_KEY is empty; using mock")
        return "mock"
    if engine == "local" and not _local_available():
        log.warning(
            "transcribe_engine=local but faster-whisper is not installed; using mock. "
            "Rebuild with WITH_LOCAL_STT=1, or pip install -r requirements-local.txt"
        )
        return "mock"
    return engine


def effective_engine() -> str:
    """The transcription engine actually in use, after fallback — what the
    dashboard's account panel shows, since the configured value can silently
    fall back to mock when a dependency or key is missing."""
    return _effective_engine()


def transcribe(audio_path: Path, mock_text: str | None = None) -> tuple[str, str]:
    """Return (transcript_text, detected_language).

    Raises NoAudioError if the file holds no samples — better a visibly failed
    recording than a note invented from silence.
    """
    if audio_bytes(audio_path) == 0:
        raise NoAudioError(
            f"{audio_path.name} contains no audio samples "
            "(header-only file — the device captured nothing)"
        )
    engine = _effective_engine()
    if engine == "cloud":
        return _transcribe_cloud(audio_path)
    if engine == "local":
        return _transcribe_local(audio_path)
    return _transcribe_mock(audio_path, mock_text)


# --- local (faster-whisper on CPU) -------------------------------------------
# One model, loaded once, reused for every recording: loading `large-v3-turbo`
# costs several seconds and ~1.5 GB, and doing that per note would dominate the
# runtime. The lock serialises transcriptions — CTranslate2 already uses every
# core for one job, so running two at once is slower than running them in turn,
# and it is what keeps peak memory at one model rather than two.
_model = None
_model_key: tuple | None = None
_model_lock = threading.Lock()


def _local_available() -> bool:
    try:
        import faster_whisper  # noqa: F401
        return True
    except ImportError:
        return False


def _get_model():
    global _model, _model_key
    from faster_whisper import WhisperModel

    key = (
        settings.whisper_model, settings.whisper_device,
        settings.whisper_compute_type, settings.whisper_threads,
    )
    if _model is None or _model_key != key:
        log.info(
            "loading whisper model %r (device=%s compute=%s) — the first run "
            "downloads it, which takes a few minutes",
            settings.whisper_model, settings.whisper_device, settings.whisper_compute_type,
        )
        kwargs = {
            "device": settings.whisper_device,
            "compute_type": settings.whisper_compute_type,
        }
        if settings.whisper_threads > 0:
            kwargs["cpu_threads"] = settings.whisper_threads
        if settings.whisper_download_root:
            kwargs["download_root"] = settings.whisper_download_root
        _model = WhisperModel(settings.whisper_model, **kwargs)
        _model_key = key
        log.info("whisper model %r ready", settings.whisper_model)
    return _model


def warmup_local() -> None:
    """Load the model ahead of the first recording.

    Called at startup so the first note of the day isn't also the one that
    pays for a cold download.
    """
    if settings.transcribe_engine != "local" or not _local_available():
        return
    try:
        with _model_lock:
            _get_model()
    except Exception as e:
        log.exception("could not preload the whisper model: %s", e)


def _load_pcm16_wav_16k_mono(audio_path: Path):
    """16 kHz 16-bit mono WAV as float32 in [-1, 1], otherwise None.

    faster-whisper 1.2.1 passes metadata_errors to av.open, and PyAV 19.0.0
    removed that argument. The device already records this exact format, so
    decoding it here never calls av. None — any other file, an unreadable
    WAV, or no numpy — tells the caller to hand the path over instead.
    """
    if audio_path.suffix.lower() != ".wav":
        return None
    try:
        with wave.open(str(audio_path), "rb") as w:
            if w.getnchannels() != 1 or w.getsampwidth() != 2 or w.getframerate() != 16000:
                return None
            raw = w.readframes(w.getnframes())
    except Exception:
        return None
    usable = len(raw) & ~1
    if usable < 2:
        return None
    try:
        import numpy as np
        samples = np.frombuffer(raw, dtype="<i2", count=usable // 2).astype(np.float32)
        del raw
        samples /= 32768.0
        return samples
    except Exception:
        return None


def _transcribe_local(audio_path: Path) -> tuple[str, str]:
    with _model_lock:
        model = _get_model()
        # `pcm or str(path)` is wrong: a numpy array raises on bool().
        pcm = _load_pcm16_wav_16k_mono(audio_path)
        segments, info = model.transcribe(
            str(audio_path) if pcm is None else pcm,
            language=settings.whisper_language,   # None = auto-detect
            beam_size=max(1, settings.whisper_beam_size),
            vad_filter=settings.whisper_vad,
            condition_on_previous_text=False,     # stops one bad segment cascading
        )
        # `segments` is a generator: the actual work happens while consuming it,
        # so it must be drained inside the lock.
        text = "".join(seg.text for seg in segments).strip()

    language = getattr(info, "language", None) or "en"
    log.info(
        "local whisper: %s -> %d chars, language=%s (%.0fs of audio)",
        audio_path.name, len(text), language, getattr(info, "duration", 0.0),
    )
    if not text:
        # Real silence, or speech too quiet for the VAD. Either way there is no
        # note to make, and the pipeline records the reason.
        raise NoAudioError(
            f"{audio_path.name} produced no words — the recording is silence, "
            "or the microphone gain is too low"
        )
    return text, language


# --- cloud (OpenAI Whisper) --------------------------------------------------
def _transcribe_cloud(audio_path: Path) -> tuple[str, str]:
    from openai import OpenAI  # imported lazily so mock mode needs no dep

    client = OpenAI(api_key=settings.openai_api_key)
    with audio_path.open("rb") as f:
        resp = client.audio.transcriptions.create(
            model=settings.openai_transcribe_model,
            file=f,
            response_format="verbose_json",
        )
    text = getattr(resp, "text", "") or ""
    language = getattr(resp, "language", None) or (settings.language_hints[0] if settings.language_hints else "en")
    return text.strip(), language


# --- mock --------------------------------------------------------------------
def _transcribe_mock(audio_path: Path, mock_text: str | None) -> tuple[str, str]:
    # Prefer an injected transcript (sidecar written at ingest) so the
    # end-to-end demo shows *your* text flowing back to the device/dashboard.
    sidecar = audio_path.with_suffix(audio_path.suffix + ".mock.txt")
    if mock_text:
        text = mock_text
    elif sidecar.exists():
        text = sidecar.read_text(encoding="utf-8")
    else:
        # The canned text is the same for every recording, so stamp it with the
        # recording's own id and length. Otherwise a whole card's worth of notes
        # comes back byte-identical and looks like the pipeline dropped them,
        # when in fact each one really was transcribed — by a mock engine that
        # never listened to the audio. Set TRANSCRIBE_ENGINE=local (or cloud)
        # for transcripts of what was actually said.
        secs = _wav_seconds(audio_path)
        log.warning(
            "mock transcript for %s — this text is canned, not the recording's "
            "contents; set TRANSCRIBE_ENGINE=local for real speech-to-text",
            audio_path.name,
        )
        text = f"{_DEFAULT_MOCK} (MOCK transcript for {audio_path.stem}, {secs}s of audio)"
    language = "de" if any(w in text.lower() for w in ("ich", "muss", "und", "nicht")) else "en"
    return text.strip(), language


# =============================================================================
# Live draft transcript (MA-09 / MA-ADR-05)
# =============================================================================
# A second, fast tier that runs while the recording is still in progress, so
# the phone can show a speaker their own words. Disposable by construction: the
# draft is never enriched, never becomes a note or a to-do, and is replaced word
# for word by the final pass.
#
# This works at all only because of the upload format. Raw PCM concatenates by
# byte-append, so any byte range of the buffered chunks is itself valid audio —
# put a WAV header in front of it and it plays. A codec with container framing
# would not give that for free (MA-ADR-04).
#
# **The draft decodes only the new audio, never the whole recording again.**
# That is the difference between a feature that works for 38 minutes and one
# that works for 60 seconds. Re-transcribing the accumulated prefix on every
# refresh costs time proportional to the recording's length while the refresh
# interval stays fixed, so the total work is quadratic in duration: with `small`
# at roughly 4x real time, a run over T seconds of audio costs T/4 seconds of
# CPU, which passes the 15-second interval at T = 60s. Past a minute the model
# can never catch up, the text on screen falls further behind every cycle, and
# the server pins a core for the rest of the meeting — the same core the final
# large-v3 pass needs. Decoding just the tail keeps the cost per run bounded by
# the interval instead, no matter how long the recording runs.

# What the phone streams (MA-ADR-04). Not settings: it is the client contract,
# and a server that "configured" it differently would simply decode noise.
DRAFT_PCM_RATE = 16000
DRAFT_PCM_CHANNELS = 1
DRAFT_PCM_SAMPLE_WIDTH = 2      # 16-bit

_WAV_HEADER_BYTES = 44


class DraftUnavailable(RuntimeError):
    """A draft run could not be completed.

    Distinct from a run that succeeded and found no speech: silence is a real
    answer that should advance past the audio it covered, whereas a failure
    must not be allowed to overwrite a good draft with an empty one.
    """


def wav_header(pcm_bytes: int, rate: int, channels: int, sample_width: int) -> bytes:
    """A canonical 44-byte RIFF/WAVE header for `pcm_bytes` of PCM payload.

    Written by hand rather than through `wave` because the payload is streamed
    in afterwards: the header has to be laid down first, with the final sizes
    already known, so nothing has to be buffered in memory to write it.
    """
    byte_rate = rate * channels * sample_width
    return b"".join((
        b"RIFF",
        struct.pack("<I", 36 + pcm_bytes),      # size of everything after this field
        b"WAVEfmt ",
        struct.pack("<IHHIIHH",
                    16,                          # fmt chunk size
                    1,                           # PCM, uncompressed
                    channels,
                    rate,
                    byte_rate,
                    channels * sample_width,     # block align
                    sample_width * 8),           # bits per sample
        b"data",
        struct.pack("<I", pcm_bytes),
    ))


def _parse_wav_head(head: bytes) -> tuple[int, int, int, int] | None:
    """Read a RIFF/WAVE header: (data_offset, rate, channels, sample_width).

    None when `head` is not a WAV we can read — which includes the phone's raw
    PCM upload, the common case for this endpoint.

    The recorder's own header declares sizes for a recording that has not
    finished arriving, so those fields are worthless here and are deliberately
    ignored; only the sample format and where the samples start are taken from
    it. Anything that is not plain PCM is refused rather than guessed at: a
    compressed or extensible payload relabelled as 16 kHz PCM decodes as noise,
    which is a worse answer than no draft.
    """
    if len(head) < 12 or head[:4] != b"RIFF" or head[8:12] != b"WAVE":
        return None
    pos = 12
    rate = channels = width = 0
    while pos + 8 <= len(head):
        cid = head[pos:pos + 4]
        size = struct.unpack("<I", head[pos + 4:pos + 8])[0]
        body = pos + 8
        if cid == b"fmt " and body + 16 <= len(head):
            fmt, channels, rate, _, _, bits = struct.unpack(
                "<HHIIHH", head[body:body + 16])
            if fmt != 1:            # 1 == WAVE_FORMAT_PCM
                return None
            width = max(1, bits // 8)
        elif cid == b"data":
            if not rate or not channels or not width:
                return None            # data before fmt: not something we can read
            return body, rate, channels, width
        pos = body + size + (size & 1)   # RIFF chunks are word-aligned
    return None


def _prefix_format(parts: list[Path]) -> tuple[int, int, int, int]:
    """(header_bytes_in_part_0, rate, channels, sample_width) for this upload.

    Two shapes reach here: the recorder sends WAV with the header in chunk 0,
    the phone sends bare PCM16 / 16 kHz / mono.
    """
    try:
        with parts[0].open("rb") as f:
            head = f.read(4096)
    except OSError:
        head = b""
    parsed = _parse_wav_head(head)
    if parsed is None:
        return 0, DRAFT_PCM_RATE, DRAFT_PCM_CHANNELS, DRAFT_PCM_SAMPLE_WIDTH
    return parsed


def build_segment_wav(
    parts: list[Path],
    dest: Path,
    *,
    skip_pcm: int = 0,
    max_pcm: int | None = None,
) -> tuple[int, float]:
    """Write one byte range of the buffered audio to `dest` as a playable WAV.

    Offsets are in *payload* bytes — chunk 0's container header, if it has one,
    is stripped first and does not count — so a caller can say "the 15 seconds I
    have not decoded yet" without knowing which chunk that lands in.

    Returns (pcm_bytes_written, seconds). Streams part by part: a 38-minute PCM
    recording is ~73 MB, and this runs behind a poll.

    A part that disappears mid-read is skipped rather than raised on. The
    upload path deletes these files when the recording completes or restarts,
    and a draft read must never be able to disturb a live recording.
    """
    if not parts:
        return 0, 0.0

    header_bytes, rate, channels, width = _prefix_format(parts)

    remaining_skip = skip_pcm
    budget = max_pcm
    pcm_bytes = 0
    with dest.open("wb") as out:
        out.write(bytes(_WAV_HEADER_BYTES))    # placeholder, rewritten below
        for i, part in enumerate(parts):
            if budget is not None and budget <= 0:
                break
            try:
                data = part.read_bytes()
            except OSError:
                continue
            if i == 0:
                data = data[header_bytes:]
            if remaining_skip:
                if len(data) <= remaining_skip:
                    remaining_skip -= len(data)
                    continue
                data = data[remaining_skip:]
                remaining_skip = 0
            if budget is not None and len(data) > budget:
                data = data[:budget]
            out.write(data)
            pcm_bytes += len(data)
            if budget is not None:
                budget -= len(data)
        # A range can end mid-sample, and a WAV whose data size is not a whole
        # number of frames is rejected by some readers.
        frame = channels * width
        drop = pcm_bytes % frame
        if drop:
            out.truncate(_WAV_HEADER_BYTES + pcm_bytes - drop)
            pcm_bytes -= drop
        out.seek(0)
        out.write(wav_header(pcm_bytes, rate, channels, width))

    byte_rate = rate * channels * width
    return pcm_bytes, (pcm_bytes / byte_rate if byte_rate else 0.0)


def draft_byte_rate(parts: list[Path]) -> int:
    """Payload bytes per second for this upload, so a caller can turn a byte
    offset into a position in the recording."""
    if not parts:
        return DRAFT_PCM_RATE * DRAFT_PCM_CHANNELS * DRAFT_PCM_SAMPLE_WIDTH
    _, rate, channels, width = _prefix_format(parts)
    return rate * channels * width


# The draft tier gets its own model and its own lock, so it does not queue
# behind the final pass: a 40-minute meeting's large-v3 run holds _model_lock
# for the whole of it, and a draft waiting on that lock would be useless by the
# time it ran. The two compete for CPU instead, which is a load question rather
# than a correctness one — and on a box too small for both, DRAFT_ENABLED=0 is
# the switch.
#
# The exception is a deployment that configures both tiers to the SAME model.
# There is then one model object and one set of globals, so it has to be the
# one lock as well; using _draft_lock there would let two threads race
# _get_model()'s lazy construction and drive one CTranslate2 instance
# concurrently, which is exactly what _model_lock exists to prevent.
_draft_model = None
_draft_model_key: tuple | None = None
_draft_lock = threading.Lock()


def _draft_shares_final_model() -> bool:
    return settings.whisper_draft_model == settings.whisper_model


def _get_draft_model():
    """The fast tier's model — or the main one when the two are configured the
    same, so a single-model deployment does not hold two copies in RAM.

    The caller holds the appropriate lock; see `_draft_lock_for()`.
    """
    global _draft_model, _draft_model_key
    if _draft_shares_final_model():
        return _get_model()

    from faster_whisper import WhisperModel

    key = (
        settings.whisper_draft_model, settings.whisper_device,
        settings.whisper_compute_type, settings.whisper_threads,
    )
    if _draft_model is None or _draft_model_key != key:
        log.info("loading draft whisper model %r", settings.whisper_draft_model)
        kwargs = {
            "device": settings.whisper_device,
            "compute_type": settings.whisper_compute_type,
        }
        if settings.whisper_threads > 0:
            kwargs["cpu_threads"] = settings.whisper_threads
        if settings.whisper_download_root:
            kwargs["download_root"] = settings.whisper_download_root
        _draft_model = WhisperModel(settings.whisper_draft_model, **kwargs)
        _draft_model_key = key
    return _draft_model


def _draft_lock_for() -> threading.Lock:
    return _model_lock if _draft_shares_final_model() else _draft_lock


def draft_available() -> bool:
    """Is there a draft tier on this deployment at all?

    False for a cloud transcription engine on purpose: re-sending a growing
    recording to a paid per-minute API every 15 seconds would bill the same
    meeting dozens of times over. A cloud deployment gets its transcript from
    the final pass and no draft.
    """
    return settings.draft_enabled and _effective_engine() != "cloud"


def wrap_pcm_as_wav(pcm_path: Path, *, rate: int = DRAFT_PCM_RATE,
                    channels: int = DRAFT_PCM_CHANNELS,
                    sample_width: int = DRAFT_PCM_SAMPLE_WIDTH) -> Path:
    """Turn an assembled raw-PCM upload into a playable WAV, in place.

    The phone streams headerless PCM (MA-ADR-04) because raw PCM concatenates
    by byte-append, which is what makes a half-uploaded recording transcribable
    and a dropped chunk harmless. The cost is that the *assembled* file is not
    a container, and everything downstream assumes one: `_transcribe_local`
    hands the path to faster-whisper, which decodes through ffmpeg and cannot
    sniff a raw stream; `_transcribe_cloud` uploads the file to an API that
    rejects `.pcm`; and `GET /api/audio/{uid}` serves it as `audio/wav`.

    So the header goes on here, at assembly, which is the first moment the
    total length is known. Returns the new path; the raw file is removed.

    A file that already has a RIFF header — the recorder's uploads — is left
    exactly as it is.
    """
    if not pcm_path.exists():
        return pcm_path
    with pcm_path.open("rb") as f:
        head = f.read(4096)
    if _parse_wav_head(head) is not None:
        return pcm_path          # already a container; nothing to do

    pcm_bytes = pcm_path.stat().st_size
    frame = channels * sample_width
    usable = pcm_bytes - (pcm_bytes % frame)
    out = pcm_path.with_suffix(".wav")
    with pcm_path.open("rb") as src, out.open("wb") as dst:
        dst.write(wav_header(usable, rate, channels, sample_width))
        remaining = usable
        while remaining > 0:
            block = src.read(min(1 << 20, remaining))
            if not block:
                break
            dst.write(block)
            remaining -= len(block)
    pcm_path.unlink(missing_ok=True)
    log.info("wrapped %s as WAV (%d bytes of PCM)", out.name, usable)
    return out


def transcribe_segment(
    parts: list[Path], *, skip_pcm: int, max_pcm: int
) -> tuple[str, int]:
    """Transcribe ONE byte range of a recording: (text, pcm_bytes_consumed).

    `skip_pcm` is how much payload the caller has already decoded, `max_pcm`
    the ceiling on how much more to decode in this run. The ceiling is what
    keeps the cost of a refresh bounded by the refresh interval rather than by
    the length of the recording.

    Empty text with a non-zero byte count is a real answer — that stretch of
    audio held no speech — and the caller should advance past it. A run that
    could not be completed raises [DraftUnavailable] instead, so a transient
    failure cannot be mistaken for silence and wipe a good draft.
    """
    if not parts:
        return "", 0

    tmp_dir = tempfile.TemporaryDirectory(prefix="ps-draft-")
    try:
        tmp = Path(tmp_dir.name) / "segment.wav"
        try:
            pcm_bytes, _ = build_segment_wav(
                parts, tmp, skip_pcm=skip_pcm, max_pcm=max_pcm)
        except OSError as e:
            raise DraftUnavailable(f"could not stage the draft audio: {e}") from e
        if pcm_bytes == 0:
            return "", 0
        try:
            return _transcribe_draft(tmp), pcm_bytes
        except Exception as e:
            raise DraftUnavailable(f"the draft model failed: {e}") from e
    finally:
        # TemporaryDirectory cleans itself up, including on the error paths.
        tmp_dir.cleanup()


def _transcribe_draft(path: Path) -> str:
    if _effective_engine() != "local":
        return _draft_mock(path)
    with _draft_lock_for():
        model = _get_draft_model()
        pcm = _load_pcm16_wav_16k_mono(path)
        segments, _ = model.transcribe(
            str(path) if pcm is None else pcm,
            language=settings.whisper_language,
            beam_size=1,                       # greedy: this is the fast tier
            vad_filter=settings.whisper_vad,
            condition_on_previous_text=False,
        )
        return "".join(seg.text for seg in segments).strip()


def _draft_mock(path: Path) -> str:
    """Canned draft, stamped with how much audio it covers.

    Deliberately different text from the final mock transcript: the UI's whole
    job here is to stop a draft being mistaken for a final, and a mock that
    returned the same string for both would let that bug through testing.
    """
    return f"draft transcript of {_wav_seconds(path)}s of audio (MOCK)"
