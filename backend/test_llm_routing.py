"""Which providers a given kind of text is allowed to reach.

Two separate guarantees are tested here:

1. local_available() is true only when Ollama is in the chain. A deployment
   holding only an API key must take the deterministic path for notes while
   still getting an AI path for meetings, so the two predicates cannot be the
   same check.
2. note_providers() never contains a remote one. This is the part that used to
   leak: gating on local_available() before calling complete() only decides
   whether to start down the LLM path, and complete() then walked the whole
   chain — so an Ollama hiccup on a box that also held a cloud key handed the
   note to that cloud provider anyway.
"""
import os
import sys
from pathlib import Path

os.environ.setdefault("DATA_DIR", str(Path(__file__).parent / ".tmp_llm_routing"))
sys.path.insert(0, str(Path(__file__).parent))

from app.config import settings
from app.engines import llm


def reset():
    settings.llm_engine = "mock"
    settings.cortecs_api_key = ""
    settings.cortecs_model = "deepseek-v4-flash:latest"


def test_local_engine_is_local_available():
    reset()
    settings.llm_engine = "local"
    assert llm.local_available() is True
    assert llm.available() is True


def test_remote_only_is_not_local_available():
    reset()
    settings.llm_engine = "cortecs"
    settings.cortecs_api_key = "ck-test"
    assert llm.local_available() is False, "an API key is not a local model"
    assert llm.available() is True, "meetings must still get an AI path"
    assert llm.remote_available() is True


def test_mock_is_neither():
    reset()
    assert llm.local_available() is False
    assert llm.available() is False
    assert llm.remote_available() is False


def test_local_with_remote_fallback_is_still_local():
    # providers_in_order() appends a remote fallback behind "local"; the note
    # path only cares that local is reachable at all.
    reset()
    settings.llm_engine = "local"
    settings.cortecs_api_key = "ck-test"
    assert llm.local_available() is True


def test_notes_never_get_a_remote_provider():
    reset()
    settings.llm_engine = "local"
    settings.cortecs_api_key = "ck-test"
    # The deployment can reach both...
    assert llm.providers_in_order() == ["local", "cortecs"]
    # ...but a note may only ever reach the local one, with nothing behind it
    # to fall through to when Ollama is down.
    assert llm.note_providers() == ["local"]
    assert llm.meeting_providers() == ["local", "cortecs"]


def test_notes_get_nothing_when_only_a_key_is_configured():
    reset()
    settings.llm_engine = "cortecs"
    settings.cortecs_api_key = "ck-test"
    assert llm.note_providers() == [], "a remote key must not enrich notes"
    assert llm.meeting_providers() == ["cortecs"]


def test_cortecs_needs_a_model_not_just_a_key():
    reset()
    settings.llm_engine = "cortecs"
    settings.cortecs_api_key = "ck-test"
    settings.cortecs_model = ""
    assert llm.remote_available() is False, "a key with no model ID is not usable"
    assert llm.providers_in_order() == []


def test_complete_refuses_an_empty_provider_list():
    # note_providers() returns [] on a box with no local model. complete() must
    # treat that as "no provider" and raise, so the caller's heuristic runs —
    # never as "unrestricted" and silently fall back to the global chain.
    reset()
    settings.llm_engine = "cortecs"
    settings.cortecs_api_key = "ck-test"
    try:
        llm.complete("sys", "user", providers=llm.note_providers())
    except RuntimeError as e:
        assert "no LLM provider configured" in str(e)
    else:
        raise AssertionError("complete() ran with an empty provider list")


if __name__ == "__main__":
    test_local_engine_is_local_available()
    test_remote_only_is_not_local_available()
    test_mock_is_neither()
    test_local_with_remote_fallback_is_still_local()
    test_notes_never_get_a_remote_provider()
    test_notes_get_nothing_when_only_a_key_is_configured()
    test_cortecs_needs_a_model_not_just_a_key()
    test_complete_refuses_an_empty_provider_list()
    reset()
    print("ok test_llm_routing")
