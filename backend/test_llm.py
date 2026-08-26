"""Unit tests for the provider-agnostic LLM path + split enrichment.
Run: python test_llm.py   (no API keys needed — providers are faked)"""
import os
import tempfile
from datetime import datetime, timezone

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-llm-"))

from app.config import settings          # noqa: E402
from app.engines import llm, enrich      # noqa: E402


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def test_provider_selection():
    settings.llm_engine = "mock"
    settings.cortecs_api_key = ""
    check(llm.effective_provider() == "" and not llm.available(), "no keys -> no provider (mock)")

    settings.llm_engine = "cortecs"
    settings.cortecs_api_key = "ck-test"
    check(llm.effective_provider() == "cortecs", "cortecs selected when engine+key set")

    # implicit remote if a key exists but engine is something else
    settings.llm_engine = "mock"
    check(llm.effective_provider() == "cortecs", "cortecs used implicitly when key present")

    # reset to keyless mock for the rest
    settings.llm_engine = "mock"
    settings.cortecs_api_key = ""


def test_anthropic_provider_does_not_exist():
    """The product decision is "no transcript reaches Anthropic". The
    enforcement is that there is no such provider to reach — so this asserts
    absence, not de-preference. If someone reintroduces it, this fails."""
    check(not hasattr(llm, "_complete_anthropic"), "no Anthropic client remains")
    check("anthropic" not in llm.REMOTE_PROVIDERS, "anthropic is not a known remote")
    check(not hasattr(settings, "anthropic_api_key"), "no ANTHROPIC_API_KEY setting remains")
    # Same decision, same enforcement: OpenRouter is gone too, so Cortecs is
    # the only place a transcript can go once it leaves this machine.
    check("openrouter" not in llm.REMOTE_PROVIDERS, "openrouter is not a known remote")
    check(not hasattr(settings, "openrouter_api_key"), "no OPENROUTER_API_KEY setting remains")
    check(llm.REMOTE_PROVIDERS == ("cortecs",), "cortecs is the only remote provider")

    # A stale .env from before the removal names an engine that no longer
    # exists. With no other key set that resolves to nothing, i.e. the mock
    # heuristic — never to a silent substitute provider.
    settings.llm_engine = "anthropic"
    settings.cortecs_api_key = ""
    check(llm.providers_in_order() == [], "an anthropic engine setting selects nothing")
    settings.llm_engine = "mock"


def test_enrich_uses_llm(monkeypatch=None):
    # This exercises the single-shot v1 path, which since the v5 meeting
    # split (PRD R1/R2) only notes take — a "meeting" mode here would route
    # to _analyze_meeting_llm and never read this canned v1 JSON at all. See
    # test_enrich_routing.py / test_enrich_meeting_schema.py for the meeting
    # (v5) path.
    canned = ('{"title":"Ship plan","category":"Work","cleaned_text":"We ship Friday.",'
              '"tags":["release"],"summary":"Ship on Friday.",'
              '"todos":[{"text":"email the deck","owner":null,"due_date":"2026-03-06"},'
              '{"text":"file the ticket","owner":null,"due_date":null},'
              '{"text":"ignore malformed date","owner":null,"due_date":"not-a-date"}]}')
    orig_avail, orig_local, orig_complete = llm.available, llm.local_available, llm.complete
    llm.available = lambda: True
    llm.local_available = lambda: True
    llm.complete = lambda system, user, **kw: canned
    try:
        out = enrich.enrich("Um, we ship Friday.", "quicknote", "en")
    finally:
        llm.available, llm.local_available, llm.complete = orig_avail, orig_local, orig_complete
    check(out["title"] == "Ship plan", "enrich parses LLM JSON title")
    check(out["category"] == "Work", "enrich parses LLM category")
    check(len(out["todos"]) == 3 and out["todos"][0]["text"] == "email the deck", "enrich parses todos")
    check(out["todos"][0]["due_date"] == "2026-03-06", "a well-formed due_date passes through")
    check(out["todos"][1]["due_date"] is None, "a null due_date stays null")
    check(out["todos"][2]["due_date"] is None,
          "a malformed due_date from the LLM is treated as no date, not trusted verbatim")
    check(out["summary"] == "Ship on Friday.", "enrich parses summary")


def test_enrich_mock_due_dates():
    """PRD-dashboard-v2.md §5: the mock engine must produce one dated and one
    undated action item with no API key present, resolved against the
    RECORDING's date rather than whenever enrichment happens to run."""
    settings.llm_engine = "mock"
    settings.cortecs_api_key = ""
    recorded = datetime(2026, 3, 4, 9, 0, tzinfo=timezone.utc)  # a Wednesday
    out = enrich.enrich(
        "I need to send the quarterly report to Sarah by Friday. "
        "I should also follow up with the design team about the new logo.",
        "quicknote", "en", recorded_at=recorded,
    )
    dated = [t for t in out["todos"] if "sarah" in t["text"].lower()]
    undated = [t for t in out["todos"] if "logo" in t["text"].lower()]
    check(len(dated) == 1, "one action item carries a spoken date")
    check(len(undated) == 1, "one action item has no date at all")
    check(dated[0]["due_date"] == "2026-03-06",
          "'by Friday' resolves to the Friday after 4 Mar 2026, the recording's own date")
    check(undated[0]["due_date"] is None, "the undated item is never guessed at")

    # A date spoken on the recording's own weekday means the *next* one, not today.
    same_day = datetime(2026, 3, 6, 8, 0, tzinfo=timezone.utc)  # itself a Friday
    out2 = enrich.enrich("I need to ship it by Friday.", "quicknote", "en", recorded_at=same_day)
    check(len(out2["todos"]) == 1 and out2["todos"][0]["due_date"] == "2026-03-13",
          "'by Friday' spoken on a Friday means the NEXT Friday, not the same day")


def test_enrich_llm_failure_falls_back_to_mock():
    orig_avail, orig_complete = llm.available, llm.complete
    llm.available = lambda: True
    def boom(*a, **k): raise RuntimeError("provider down")
    llm.complete = boom
    try:
        out = enrich.enrich("Um, I need to buy milk.", "quicknote", "en")
    finally:
        llm.available, llm.complete = orig_avail, orig_complete
    check("um" not in out["cleaned_text"].lower().split(), "mock fallback cleans fillers on LLM failure")
    check(any("buy milk" in t["text"] for t in out["todos"]), "mock fallback still extracts todo")


def test_classify_constrained_to_user_categories():
    # No provider -> mock heuristic; 'buy' maps to 'Personal'.
    settings.cortecs_api_key = ""
    settings.llm_engine = "mock"
    cat = enrich.classify("I need to buy groceries", "en", categories=["Work", "Finance"])
    check(cat == "Uncategorised", "mock category not in user set -> Uncategorised")
    cat2 = enrich.classify("I need to buy groceries", "en", categories=["Personal", "Work"])
    check(cat2 == "Personal", "mock category kept when in user set")

    # Faked LLM must return a value from the allowed set. classify() gates on
    # local_available(), not available(): a category is derived from note text,
    # and note text never goes to a remote provider.
    orig_local, orig_complete = llm.local_available, llm.complete
    llm.local_available = lambda: True
    llm.complete = lambda system, user, **kw: "Finance"
    try:
        cat3 = enrich.classify("pay the invoice", "en", categories=["Work", "Finance"])
    finally:
        llm.local_available, llm.complete = orig_local, orig_complete
    check(cat3 == "Finance", "LLM classify returns an allowed category")

    # A remote key alone must not pull the category off the box.
    orig_local, orig_avail = llm.local_available, llm.available
    llm.local_available, llm.available = (lambda: False), (lambda: True)

    def must_not_run(*a, **k):
        raise AssertionError("classify reached an LLM with no local model")

    orig_complete, llm.complete = llm.complete, must_not_run
    try:
        cat4 = enrich.classify("I need to buy groceries", "en", categories=["Personal"])
    finally:
        llm.local_available, llm.available, llm.complete = orig_local, orig_avail, orig_complete
    check(cat4 == "Personal", "classify falls back to the heuristic without a local model")


if __name__ == "__main__":
    test_provider_selection()
    test_anthropic_provider_does_not_exist()
    test_enrich_uses_llm()
    test_enrich_llm_failure_falls_back_to_mock()
    test_classify_constrained_to_user_categories()
    test_enrich_mock_due_dates()
    print("\nALL LLM/ENRICH UNIT CHECKS PASSED")
