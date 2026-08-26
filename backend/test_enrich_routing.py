"""Notes always enrich; meetings refuse rather than guess. PRD R1/R2."""
import os
import sys
from pathlib import Path

os.environ.setdefault("DATA_DIR", str(Path(__file__).parent / ".tmp_enrich_routing"))
sys.path.insert(0, str(Path(__file__).parent))

from app.config import settings
from app.engines import enrich, llm

NOTE = "I need to call the dentist tomorrow. Let's not forget the milk."
MEETING = (
    "Dana: Let's get started. Marcus, peak season.\n"
    "Marcus: We're seven percent under target. Let's park the shuttle idea.\n"
    "Dana: Let's not decide today then.\n"
)
LONG_MEETING = MEETING * 40   # comfortably over the cap the tests set below

_ORIG_AVAILABLE = llm.available
_ORIG_LOCAL = llm.local_available
_ORIG_MEETING_PROVIDERS = llm.meeting_providers
_ORIG_MAX_CHARS = settings.meeting_local_max_chars


def _no_engine():
    llm.available = lambda: False
    llm.local_available = lambda: False
    llm.meeting_providers = lambda: []


def _restore():
    llm.available = _ORIG_AVAILABLE
    llm.local_available = _ORIG_LOCAL
    llm.meeting_providers = _ORIG_MEETING_PROVIDERS
    settings.meeting_local_max_chars = _ORIG_MAX_CHARS


def test_note_without_engine_uses_heuristic():
    _no_engine()
    try:
        out = enrich.enrich(NOTE, "quicknote", "en")
    finally:
        _restore()
    assert out["enrich_status"] == enrich.ENRICH_OK
    assert out["cleaned_text"], "a note must always come back enriched"
    assert any("dentist" in t["text"] for t in out["todos"])


def test_meeting_without_engine_is_refused_not_guessed():
    _no_engine()
    try:
        out = enrich.enrich(MEETING, "meeting", "en")
    finally:
        _restore()
    assert out["enrich_status"] == enrich.ENRICH_NO_ENGINE
    assert out["todos"] == [], "the keyword heuristic must never run on a meeting"
    assert out["topics"] == []
    assert out["summary"] == ""
    # The transcript itself is the caller's to keep; enrich returns no prose.
    assert out["cleaned_text"] == ""


def test_meeting_heuristic_would_have_inverted_meaning():
    # Guard the reason R2 exists: the cues that mark a to-do in a note mark a
    # topic being CLOSED in a meeting. If someone reinstates the fallback,
    # this is what they are reinstating.
    hits = [s for s in enrich._split_sentences(MEETING)
            if any(c in s.lower() for c in enrich._ACTION_CUES)]
    assert any("park" in h.lower() for h in hits)
    assert any("not decide" in h.lower() for h in hits)


def test_meeting_llm_failure_reports_failed_not_no_engine():
    llm.available = lambda: True
    llm.local_available = lambda: True
    llm.meeting_providers = lambda: ["local"]

    def boom(*a, **k):
        raise RuntimeError("ollama unreachable")

    orig = enrich._analyze_meeting_llm
    enrich._analyze_meeting_llm = boom
    try:
        out = enrich.enrich(MEETING, "meeting", "en")
    finally:
        enrich._analyze_meeting_llm = orig
        _restore()
    assert out["enrich_status"] == enrich.ENRICH_FAILED
    assert out["todos"] == []


def test_note_with_api_key_only_still_uses_heuristic():
    # A remote key enables meetings but must NOT pull short notes off the box.
    llm.available = lambda: True
    llm.local_available = lambda: False
    try:
        out = enrich.enrich(NOTE, "quicknote", "en")
    finally:
        _restore()
    assert out["enrich_status"] == enrich.ENRICH_OK
    assert any("dentist" in t["text"] for t in out["todos"]), "should be heuristic output"


def test_long_meeting_without_a_remote_is_refused_not_truncated():
    # The bug this guards: the local model silently sees only as much of the
    # transcript as num_ctx holds, summarises the tail, and reports "ok".
    settings.meeting_local_max_chars = 200
    llm.available = lambda: True
    llm.local_available = lambda: True
    llm.meeting_providers = lambda: ["local"]

    def must_not_run(*a, **k):
        raise AssertionError("an over-long meeting reached the local model")

    orig = enrich._analyze_meeting_llm
    enrich._analyze_meeting_llm = must_not_run
    try:
        out = enrich.enrich(LONG_MEETING, "meeting", "en")
    finally:
        enrich._analyze_meeting_llm = orig
        _restore()
    assert out["enrich_status"] == enrich.ENRICH_TOO_LONG
    assert out["enrich_status"] != enrich.ENRICH_OK, "must not report success"
    assert out["topics"] == [] and out["todos"] == []


def test_long_meeting_goes_to_the_remote_provider_when_one_exists():
    settings.meeting_local_max_chars = 200
    llm.available = lambda: True
    llm.local_available = lambda: True
    llm.meeting_providers = lambda: ["local", "cortecs"]

    seen = {}

    def fake(transcript, language, reference, providers):
        seen["providers"] = providers
        return {"title": "Long one", "tags": [], "topics": [], "todos": [], "open": []}

    orig = enrich._analyze_meeting_llm
    enrich._analyze_meeting_llm = fake
    try:
        out = enrich.enrich(LONG_MEETING, "meeting", "en")
    finally:
        enrich._analyze_meeting_llm = orig
        _restore()
    assert out["enrich_status"] == enrich.ENRICH_OK
    assert seen["providers"] == ["cortecs"], \
        "the local model must be dropped, not merely de-preferred"


def test_short_meeting_still_prefers_the_local_model():
    settings.meeting_local_max_chars = 90_000
    llm.available = lambda: True
    llm.local_available = lambda: True
    llm.meeting_providers = lambda: ["local", "cortecs"]

    seen = {}

    def fake(transcript, language, reference, providers):
        seen["providers"] = providers
        return {"title": "Short one", "tags": [], "topics": [], "todos": [], "open": []}

    orig = enrich._analyze_meeting_llm
    enrich._analyze_meeting_llm = fake
    try:
        enrich.enrich(MEETING, "meeting", "en")
    finally:
        enrich._analyze_meeting_llm = orig
        _restore()
    assert seen["providers"][0] == "local", "a meeting that fits stays on the box"


def test_note_llm_failure_never_reaches_a_remote_provider():
    # The leak: local_available() gated entry to the LLM path, but complete()
    # then walked the whole chain, so a dead Ollama shipped the note onward.
    settings.llm_engine = "local"
    settings.cortecs_api_key = "ck-test"
    settings.cortecs_model = "deepseek-v4-flash:latest"
    tried = []

    def fake_dispatch(provider, *a, **k):
        tried.append(provider)
        raise RuntimeError("ollama unreachable")

    orig = llm._dispatch
    llm._dispatch = fake_dispatch
    try:
        out = enrich.enrich(NOTE, "quicknote", "en")
    finally:
        llm._dispatch = orig
        settings.cortecs_api_key = ""
        settings.llm_engine = "mock"
    assert tried == ["local"], f"a note was offered to {tried[1:]}"
    assert out["enrich_status"] == enrich.ENRICH_OK
    assert any("dentist" in t["text"] for t in out["todos"]), "heuristic took over"


def test_every_result_carries_both_shapes_keys():
    # Callers written against either shape must never KeyError.
    _no_engine()
    try:
        for mode in ("quicknote", "meeting"):
            out = enrich.enrich(NOTE, mode, "en")
            for key in ("title", "category", "cleaned_text", "summary",
                        "tags", "todos", "topics", "open", "enrich_status"):
                assert key in out, f"{mode} result missing {key}"
    finally:
        _restore()


if __name__ == "__main__":
    test_note_without_engine_uses_heuristic()
    test_meeting_without_engine_is_refused_not_guessed()
    test_meeting_heuristic_would_have_inverted_meaning()
    test_meeting_llm_failure_reports_failed_not_no_engine()
    test_note_with_api_key_only_still_uses_heuristic()
    test_long_meeting_without_a_remote_is_refused_not_truncated()
    test_long_meeting_goes_to_the_remote_provider_when_one_exists()
    test_short_meeting_still_prefers_the_local_model()
    test_note_llm_failure_never_reaches_a_remote_provider()
    test_every_result_carries_both_shapes_keys()
    print("ok test_enrich_routing")
