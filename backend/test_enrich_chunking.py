"""Map-reduce chunking test for long transcripts (e.g. a 1.5h meeting).

Run: python test_enrich_chunking.py

A small local model can't reliably hold an hour-plus transcript in context,
so above ENRICH_CHUNK_THRESHOLD_CHARS, enrich() switches to a map (per-chunk
cleanup + candidate todos/key points) then reduce (one merge call) path. This
checks the seams that are ours to get wrong, with no real LLM involved:

  * chunking splits on sentence boundaries and keeps an overlapping tail;
  * a short transcript still takes exactly one LLM call, unchanged;
  * a long transcript takes one call per chunk plus exactly one reduce call;
  * the final cleaned_text is the map outputs joined in code, never
    regenerated (and therefore never truncated/paraphrased) by the reduce call;
  * a map call's max_tokens scales with chunk size, so echoing back a
    realistic chunk's cleaned_text doesn't get cut off at a flat budget;
  * a category with incidental whitespace from the model still resolves
    against the user's allowed set instead of being wrongly rejected;
  * a failure anywhere in the chunked path still falls back to the mock
    heuristic for the whole note, same as the single-shot path.
"""
import json
import os
import sys
import tempfile
from datetime import date

os.environ["DATA_DIR"] = tempfile.mkdtemp(prefix="ps-chunk-")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from app.config import settings          # noqa: E402
from app.engines import llm, enrich      # noqa: E402


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def reset_settings():
    settings.llm_engine = "mock"
    settings.cortecs_api_key = ""
    settings.enrich_chunk_threshold_chars = 9000
    settings.enrich_chunk_chars = 6000
    settings.enrich_chunk_overlap_chars = 400


def test_split_chunks():
    sentences = [f"Sentence number {i} in the meeting." for i in range(200)]
    transcript = " ".join(sentences)
    chunks = enrich._split_chunks(transcript, chunk_chars=500, overlap_chars=50)

    check(len(chunks) > 1, "a long transcript is split into more than one chunk")
    check(all(len(c) <= 600 for c in chunks), "each chunk stays roughly within chunk_chars + overlap")
    check("Sentence number 0 " in chunks[0], "the first chunk starts at the beginning")
    check("Sentence number 199" in chunks[-1], "the last chunk reaches the end")
    # Every sentence should appear in full somewhere — the split never cuts mid-sentence.
    for s in sentences[::37]:
        check(any(s in c for c in chunks), f"sentence kept whole across chunk boundaries: {s!r}")
    # Overlap: the tail of one chunk reappears at the head of the next.
    tail = chunks[0][-50:]
    check(tail.strip() and tail.strip() in chunks[1],
          "an overlapping tail from one chunk carries into the next")

    single = enrich._split_chunks("Just one short sentence.", chunk_chars=500, overlap_chars=50)
    check(single == ["Just one short sentence."], "a transcript shorter than one chunk isn't split")


def test_short_transcript_takes_one_call():
    reset_settings()
    calls = []

    def fake_complete(system, user, **kw):
        calls.append((system, user, kw))
        return ('{"title":"Quick note","category":"General","cleaned_text":"Buy milk.",'
                '"tags":[],"summary":"","todos":[]}')

    orig_avail, orig_local, orig_complete = llm.available, llm.local_available, llm.complete
    llm.available, llm.local_available, llm.complete = (lambda: True), (lambda: True), fake_complete
    try:
        out = enrich.enrich("Buy milk.", "quicknote", "en")
    finally:
        llm.available, llm.local_available, llm.complete = orig_avail, orig_local, orig_complete

    check(len(calls) == 1, "a short transcript still takes exactly one LLM call")
    check(out["title"] == "Quick note", "the single-shot result passes through unchanged")


def test_long_transcript_map_reduces():
    reset_settings()
    settings.enrich_chunk_threshold_chars = 200
    settings.enrich_chunk_chars = 150
    settings.enrich_chunk_overlap_chars = 20

    long_transcript = " ".join(f"We discussed topic {i} at length today." for i in range(30))
    check(len(long_transcript) > settings.enrich_chunk_threshold_chars,
          "the synthetic transcript is actually long enough to trigger chunking")

    calls = []

    def fake_complete(system, user, *, tier="cheap", max_tokens=2000, schema=None,
                      providers=None):
        calls.append((tier, user))
        if "Transcript part:" in user:
            # A map call: echo back a trivially "cleaned" version plus one
            # key point and one candidate todo, so the reduce call has
            # something real to merge.
            part = user.split("Transcript part:\n", 1)[1]
            idx = len(calls)
            return json.dumps({
                "cleaned_text": part,
                "key_points": [f"point-{idx}"],
                "todos": [{"text": f"action-{idx}", "owner": "Sam" if idx == 1 else None,
                           "due_date": None}],
            })
        # The reduce call: input is bullets/todos, never the raw transcript.
        payload = json.loads(user)
        check("We discussed topic" not in user,
              "the reduce call never receives the raw transcript, only bullets/todos")
        return json.dumps({
            "title": "Team sync",
            "category": "Meeting",
            "tags": ["sync"],
            "summary": f"Covered {len(payload['key_points'])} points and decisions.",
            "todos": payload["candidate_todos"],
        })

    # "quicknote", not "meeting": since the v5 meeting split (PRD R1/R2),
    # meeting-mode enrichment always goes through _analyze_meeting_llm, which
    # is single-shot only (chunking meetings beyond ~2.5h is explicitly out
    # of scope for that change). This map-reduce chunker is still live code,
    # reachable only via a long quicknote now.
    orig_avail, orig_local, orig_complete = llm.available, llm.local_available, llm.complete
    llm.available, llm.local_available, llm.complete = (lambda: True), (lambda: True), fake_complete
    try:
        out = enrich.enrich(long_transcript, "quicknote", "en")
    finally:
        llm.available, llm.local_available, llm.complete = orig_avail, orig_local, orig_complete

    chunks = enrich._split_chunks(long_transcript, settings.enrich_chunk_chars,
                                   settings.enrich_chunk_overlap_chars)
    check(len(chunks) > 1, "the fixture really did split into multiple chunks")
    check(len(calls) == len(chunks) + 1,
          f"one map call per chunk ({len(chunks)}) plus exactly one reduce call")
    check(all(t == "cheap" for t, _ in calls[:-1]), "map calls use the cheap tier")
    check(calls[-1][0] == "strong", "the reduce call uses the strong tier")

    expected_cleaned = " ".join(chunks)
    check(out["cleaned_text"] == expected_cleaned,
          "cleaned_text is the map outputs joined in code, not regenerated by reduce")
    check(out["title"] == "Team sync", "the reduce call's title wins")
    check(len(out["todos"]) == len(chunks), "one merged todo per chunk survives to the final result")
    check(any(t["owner"] == "Sam" for t in out["todos"]), "an owner named in a chunk is preserved")


def test_map_chunk_max_tokens_scales_with_chunk_size():
    reset_settings()
    captured = {}

    def fake_complete(system, user, *, tier="cheap", max_tokens=2000, schema=None,
                      providers=None):
        captured["max_tokens"] = max_tokens
        return json.dumps({"cleaned_text": user, "key_points": [], "todos": []})

    orig_avail, orig_complete = llm.available, llm.complete
    llm.available, llm.complete = (lambda: True), fake_complete
    try:
        big_chunk = "word " * 3000   # ~15000 chars — a realistic upper-bound chunk
        enrich._map_chunk(big_chunk, "meeting", "en", date(2026, 1, 1))
    finally:
        llm.available, llm.complete = orig_avail, orig_complete

    check(captured["max_tokens"] > 1500,
          "max_tokens grows with chunk size instead of a flat 1500 that would truncate cleaned_text")
    check(captured["max_tokens"] >= len(big_chunk) // 3,
          "the budget covers at least a token-per-3-chars echo of the chunk")


def test_chunked_category_survives_trailing_whitespace():
    reset_settings()
    settings.enrich_chunk_threshold_chars = 50
    settings.enrich_chunk_chars = 40
    settings.enrich_chunk_overlap_chars = 5

    long_transcript = "We discussed the budget today. " * 5

    def fake_complete(system, user, *, tier="cheap", max_tokens=2000, schema=None,
                      providers=None):
        if "Transcript part:" in user:
            return json.dumps({"cleaned_text": "part", "key_points": [], "todos": []})
        # The reduce call returns a category with a trailing newline, as
        # some (especially local) models do.
        return json.dumps({"title": "t", "category": "Work\n", "tags": [], "summary": "", "todos": []})

    # "quicknote" for the same reason as test_long_transcript_map_reduces —
    # only the note path still reaches the map-reduce chunker.
    orig_avail, orig_local, orig_complete = llm.available, llm.local_available, llm.complete
    llm.available, llm.local_available, llm.complete = (lambda: True), (lambda: True), fake_complete
    try:
        out = enrich.enrich(long_transcript, "quicknote", "en", categories=["Work", "Personal"])
    finally:
        llm.available, llm.local_available, llm.complete = orig_avail, orig_local, orig_complete

    check(out["category"] == "Work",
          "a category with trailing whitespace from the model is stripped before the allowed-set "
          "check, not wrongly rejected as Uncategorised")


def test_chunked_failure_falls_back_to_mock():
    reset_settings()
    settings.enrich_chunk_threshold_chars = 50

    long_transcript = "I need to buy milk. " * 10   # > 50 chars, but simple mock-friendly text

    def boom(*a, **k):
        raise RuntimeError("provider down mid-chunk")

    # local_available must also be patched True, or `boom` is never even
    # called — enrich() would skip straight to the mock heuristic because no
    # local model is configured, which "passes" for the wrong reason and
    # stops testing the except-path fallback this test is named for.
    orig_avail, orig_local, orig_complete = llm.available, llm.local_available, llm.complete
    llm.available, llm.local_available, llm.complete = (lambda: True), (lambda: True), boom
    try:
        out = enrich.enrich(long_transcript, "quicknote", "en")
    finally:
        llm.available, llm.local_available, llm.complete = orig_avail, orig_local, orig_complete

    check(any("buy milk" in t["text"] for t in out["todos"]),
          "a failure anywhere in the chunked path falls back to the full mock heuristic")


if __name__ == "__main__":
    test_split_chunks()
    test_short_transcript_takes_one_call()
    test_long_transcript_map_reduces()
    test_map_chunk_max_tokens_scales_with_chunk_size()
    test_chunked_category_survives_trailing_whitespace()
    test_chunked_failure_falls_back_to_mock()
    print("\nALL ENRICH CHUNKING CHECKS PASSED")
