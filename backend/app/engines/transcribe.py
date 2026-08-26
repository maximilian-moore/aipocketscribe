"""Speech-to-text engines: local (faster-whisper), cloud (OpenAI), mock.

All three return (text, language). The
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
import threading
import wave
from pathlib import Path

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


def _transcribe_local(audio_path: Path) -> tuple[str, str]:
    with _model_lock:
        model = _get_model()
        segments, info = model.transcribe(
            str(audio_path),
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
