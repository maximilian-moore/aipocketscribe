"""Local Whisper engine test, without downloading a model.

Run: python test_local_stt.py

faster-whisper's weights are gigabytes and come from the network, which makes
them a bad dependency for a test. What this checks is the code *around* the
model — the part that is ours to get wrong:

  * the model is constructed once and reused, not reloaded per recording;
  * the settings actually reach the constructor and the transcribe call;
  * `segments` is a lazy generator and must be drained while the lock is held;
  * a recording that yields no words fails loudly instead of becoming an
    empty note;
  * a missing faster-whisper install degrades to mock rather than 500ing.

The real model is exercised the first time you run the server with
TRANSCRIBE_ENGINE=local; see docs/LOCAL_WHISPER.md.
"""
import os
import sys
import tempfile
import types
import wave

os.environ["DATA_DIR"] = tempfile.mkdtemp(prefix="ps-stt-")
os.environ["TRANSCRIBE_ENGINE"] = "local"
os.environ["WHISPER_MODEL"] = "large-v3-turbo"
os.environ["WHISPER_COMPUTE_TYPE"] = "int8"
os.environ["WHISPER_THREADS"] = "4"
os.environ["WHISPER_BEAM_SIZE"] = "1"
os.environ["LANGUAGES"] = "de,en"
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from pathlib import Path  # noqa: E402


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


# --- a stand-in for faster_whisper -------------------------------------------
class FakeSegment:
    def __init__(self, text):
        self.text = text


class FakeInfo:
    def __init__(self, language, duration):
        self.language = language
        self.duration = duration


class FakeModel:
    instances = []          # every construction, so we can count reloads
    calls = []              # every transcribe() call's kwargs

    def __init__(self, name, **kwargs):
        self.name = name
        self.kwargs = kwargs
        FakeModel.instances.append(self)

    def transcribe(self, audio, **kwargs):
        FakeModel.calls.append({"audio": audio, **kwargs})
        words = FakeModel.next_text
        # Lazily, exactly like the real one: the work happens on iteration.
        return (FakeSegment(w) for w in words), FakeInfo("de", 12.5)


FakeModel.next_text = [" Ich muss", " die Rechnung", " bezahlen."]

fake_module = types.ModuleType("faster_whisper")
fake_module.WhisperModel = FakeModel
sys.modules["faster_whisper"] = fake_module

from app.engines import transcribe as stt  # noqa: E402


def make_wav(path: Path, seconds=2, rate=16000, channels=1):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x01\x00" * rate * seconds * channels)
    return path


def main():
    tmp = Path(os.environ["DATA_DIR"])
    audio = make_wav(tmp / "note.wav")

    check(stt._local_available(), "faster-whisper is importable")
    check(stt._effective_engine() == "local", "the local engine is selected")

    text, language = stt.transcribe(audio)
    check(text == "Ich muss die Rechnung bezahlen.",
          f"segments are joined and stripped ({text!r})")
    check(language == "de", "the detected language is returned")

    # Settings must actually reach the model, or they are decoration.
    built = FakeModel.instances[-1]
    check(built.name == "large-v3-turbo", "WHISPER_MODEL reaches the constructor")
    check(built.kwargs["compute_type"] == "int8", "WHISPER_COMPUTE_TYPE reaches the constructor")
    check(built.kwargs["cpu_threads"] == 4, "WHISPER_THREADS reaches the constructor")
    check(built.kwargs["device"] == "cpu", "WHISPER_DEVICE reaches the constructor")

    call = FakeModel.calls[-1]
    check(call["language"] is None, "LANGUAGES=de,en means auto-detect, not a pinned language")
    check(call["beam_size"] == 1, "WHISPER_BEAM_SIZE reaches the transcribe call")
    check(call["vad_filter"] is True, "the VAD filter is on by default")
    check(call["condition_on_previous_text"] is False,
          "conditioning is off, so one bad segment cannot cascade")

    # 16 kHz 16-bit mono is what the device records. Decode it in-process so
    # faster-whisper never calls av.open (PyAV 19 dropped metadata_errors).
    # The same assertions have to pass with numpy installed and without it.
    try:
        import numpy as np
    except ImportError:
        np = None
    heard = call["audio"]
    if np is not None:
        check(isinstance(heard, np.ndarray), "a 16 kHz mono WAV is decoded without PyAV")
        check(heard.dtype == np.float32 and heard.ndim == 1, "decoded audio is 1-D float32")
        check(float(heard.min()) >= -1.0 and float(heard.max()) <= 1.0,
              "decoded samples sit in [-1, 1]")
        check(abs(float(heard[0]) - 1 / 32768.0) < 1e-7, "int16 samples are divided by 32768")
    else:
        check(heard == str(audio), "without numpy the WAV path is passed through")
    stt._transcribe_draft(audio)
    draft_audio = FakeModel.calls[-1]["audio"]
    if np is not None:
        check(isinstance(draft_audio, np.ndarray), "the draft tier decodes a 16 kHz mono WAV too")
    else:
        check(draft_audio == str(audio), "without numpy the draft tier passes the path")

    low = make_wav(tmp / "low.wav", rate=8000)
    stt.transcribe(low)
    check(FakeModel.calls[-1]["audio"] == str(low), "an 8 kHz WAV falls back to the file path")
    stereo = make_wav(tmp / "stereo.wav", channels=2)
    stt.transcribe(stereo)
    check(FakeModel.calls[-1]["audio"] == str(stereo), "a stereo WAV falls back to the file path")

    # Truncated odd-byte WAV and corrupt WAV must not crash the loader.
    odd = tmp / "odd.wav"
    odd.write_bytes(audio.read_bytes()[:-1])
    stt.transcribe(odd)
    if np is not None:
        check(isinstance(FakeModel.calls[-1]["audio"], np.ndarray),
              "an odd-byte truncated WAV trims cleanly instead of raising ValueError")
    else:
        check(FakeModel.calls[-1]["audio"] == str(odd),
              "without numpy an odd-byte WAV falls back to the file path")

    corrupt = tmp / "corrupt.wav"
    corrupt.write_bytes(b"NOT_A_RIFF_WAV" * 10)
    check(stt._load_pcm16_wav_16k_mono(corrupt) is None, "a corrupt WAV returns None cleanly")

    # Loading this model costs seconds and gigabytes; doing it per recording
    # would dominate the runtime.
    before = len(FakeModel.instances)
    stt.transcribe(make_wav(tmp / "note2.wav"))
    check(len(FakeModel.instances) == before, "the model is reused, not reloaded")

    # Silence must fail visibly rather than produce an empty note.
    FakeModel.next_text = ["   "]
    try:
        stt.transcribe(make_wav(tmp / "silence.wav"))
        check(False, "a wordless recording raises NoAudioError")
    except stt.NoAudioError as e:
        check("no words" in str(e), f"a wordless recording raises NoAudioError ({e})")
    FakeModel.next_text = [" back to normal."]

    # A single language pins the decoder instead of auto-detecting.
    stt.settings.languages = "de"
    stt.transcribe(make_wav(tmp / "de.wav"))
    check(FakeModel.calls[-1]["language"] == "de", "LANGUAGES=de pins the decoder to German")
    stt.settings.languages = "de,en"

    # An install without faster-whisper must degrade, not crash.
    del sys.modules["faster_whisper"]
    sys.modules["faster_whisper"] = None     # import raises ImportError
    check(not stt._local_available(), "a missing faster-whisper is detected")
    check(stt._effective_engine() == "mock", "and the engine falls back to mock")
    del sys.modules["faster_whisper"]
    sys.modules["faster_whisper"] = fake_module

    # warmup_local loads the model at startup so the first note doesn't wait.
    stt._model = None
    stt.warmup_local()
    check(stt._model is not None, "warmup_local preloads the model at startup")

    print("\nALL LOCAL STT CHECKS PASSED")


if __name__ == "__main__":
    main()
