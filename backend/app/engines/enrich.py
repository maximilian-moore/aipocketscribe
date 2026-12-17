"""LLM enrichment: turn a transcript into title/category/tags/cleaned_text/
summary/todos. Provider-agnostic via engines.llm (local Ollama, or Cortecs for
a meeting too long to summarise locally), with a keyless mock heuristic
fallback so the stack always runs.

Steps are exposed individually so they can be re-run without re-transcribing:
- `enrich()`   : full analysis in one LLM call (cost-efficient main path) —
                 or, above enrich_chunk_threshold_chars (a long meeting), a
                 map-reduce pass over overlapping chunks so a small model
                 never has to hold the whole transcript in context at once.
- `classify()` : (re-)assign a category on its own — used by Phase 2 when the
                 user edits their category set.
"""
from __future__ import annotations

import json
import logging
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta, timezone

from ..config import settings
from ..db import CATEGORY_CAP
from . import llm

log = logging.getLogger("pocketscribe.enrich")

_FILLERS = re.compile(
    r"\b(um+|uh+|erm+|ähm*|äh|halt|sozusagen|like|you know|kind of|i mean)\b[,]?\s*",
    re.IGNORECASE,
)
_ACTION_CUES = (
    "need to", "i should", "i have to", "must ", "todo", "to-do", "follow up",
    "follow-up", "action item", "let's", "remember to", "send ", "schedule ",
    "ich muss", "ich soll", "ich sollte", "erinnere", "nicht vergessen", "bezahlen",
)

# --- JSON schemas for grammar-constrained decoding ---------------------------
# Ollama (engines/llm.py's local provider) enforces these structurally — the
# model cannot emit invalid JSON, a missing key, or a category outside the
# enum. Cloud providers ignore `schema` and rely on the prompt text alone, so
# these are a local-only reliability fix, not a rewrite of the prompts above.
_TODO_ITEM_SCHEMA = {
    "type": "object",
    "properties": {
        "text": {"type": "string"},
        "owner": {"type": ["string", "null"]},
        "due_date": {"type": ["string", "null"]},
    },
    "required": ["text", "owner", "due_date"],
}


def _category_schema(categories: list[str] | None) -> dict:
    return {"type": "string", "enum": [*categories, "Uncategorised"]} if categories else {"type": "string"}


def _full_schema(categories: list[str] | None) -> dict:
    return {
        "type": "object",
        "properties": {
            "title": {"type": "string"},
            "category": _category_schema(categories),
            "cleaned_text": {"type": "string"},
            "tags": {"type": "array", "items": {"type": "string"}},
            "summary": {"type": "string"},
            "todos": {"type": "array", "items": _TODO_ITEM_SCHEMA},
        },
        "required": ["title", "category", "cleaned_text", "tags", "summary", "todos"],
    }


_MAP_SCHEMA = {
    "type": "object",
    "properties": {
        "cleaned_text": {"type": "string"},
        "key_points": {"type": "array", "items": {"type": "string"}},
        "todos": {"type": "array", "items": _TODO_ITEM_SCHEMA},
    },
    "required": ["cleaned_text", "key_points", "todos"],
}


def _reduce_schema(categories: list[str] | None) -> dict:
    return {
        "type": "object",
        "properties": {
            "title": {"type": "string"},
            "category": _category_schema(categories),
            "tags": {"type": "array", "items": {"type": "string"}},
            "summary": {"type": "string"},
            "todos": {"type": "array", "items": _TODO_ITEM_SCHEMA},
        },
        "required": ["title", "category", "tags", "summary", "todos"],
    }


# --- v5 meeting schema (validated in August 2026) ---------------------------
# Differs from _full_schema deliberately, and only for meetings:
#   * topics[] replaces cleaned_text + summary — a topic-by-topic write-up is
#     the deliverable; no full cleaned transcript is required.
#   * todos[] are PLAIN STRINGS, owner and spoken deadline inline. The eval
#     measured owner capture *improving* when the "<task> - <Name>" format
#     contract was removed: gemma4:e4b violated it on 9 of 17 items, and
#     capture went to 21/21 once nothing had to be parsed back out.
#   * open[] is GLOBAL. Nested inside each topic it got ~24 slots instead of
#     one and filled several with real action items, costing 3 to-dos
#     including two firm ones.
#   * numbers[] and category are dropped (~20% of output, score-neutral).
_MEETING_TOPIC_SCHEMA = {
    "type": "object",
    "properties": {
        "headline": {"type": "string"},
        "discussion": {"type": "string"},
        "decisions": {"type": "array", "items": {"type": "string"}},
    },
    "required": ["headline", "discussion", "decisions"],
}

_MEETING_SCHEMA = {
    "type": "object",
    "properties": {
        "title": {"type": "string"},
        "tags": {"type": "array", "items": {"type": "string"}},
        "topics": {"type": "array", "items": _MEETING_TOPIC_SCHEMA},
        "todos": {"type": "array", "items": {"type": "string"}},
        "open": {"type": "array", "items": {"type": "string"}},
    },
    "required": ["title", "tags", "topics", "todos", "open"],
}


def _meeting_system_prompt(language: str) -> str:
    return (
        "You summarize meeting recordings. Respond with a single JSON object and nothing else. "
        "No full cleaned-up transcript is needed — a well-structured summary is the deliverable. "
        "Keys: "
        "title (short — the meeting has no stated title, so derive one from what was actually "
        "discussed; never leave it generic like \"Meeting\"); "
        "tags (array of short strings); "
        "topics (array of objects, one per distinct subject discussed, in the order raised. "
        "A topic is a subject that got real discussion — not a stray sentence inside another "
        "one, and not every turn of the conversation. Let the meeting decide how many there "
        "are: some meetings work through five subjects in an hour and some cover twenty-five, "
        "so do NOT aim for any particular number. Cover every subject that was genuinely "
        "discussed and do not stop early, but never split one subject into several to pad the "
        "list, and never promote a passing remark into a topic. Merge fragments of the SAME "
        "subject raised at different points into one topic rather than writing it up twice — "
        "each has: headline (short topic name), discussion (AT MOST 4 sentences on what was "
        "actually said under this topic — never more than 4, and fewer is fine for a short "
        "topic; preserve every concrete number, dollar figure, percentage, deadline, or date "
        "mentioned; never round off or drop a stated figure, and never state something as "
        "still-open if the transcript says it was already done, or vice versa), "
        "decisions (array of short strings, one per decision actually made under this topic — "
        "empty array if the topic was discussed but nothing was decided; do not invent a "
        "decision that wasn't actually made, and do not present an idea that was explicitly "
        "raised-but-rejected or explicitly deferred as if it were decided)); "
        "todos (array of plain strings across ALL topics, one per action item — NOT objects, "
        "just text. Write each one as a single readable sentence naming who is responsible and "
        "by when, exactly as those were spoken. Do NOT convert a spoken deadline into a "
        "calendar date and do NOT do any date arithmetic — \"before Wednesday\", \"two weeks "
        "from today\", \"end of next month\" stay in those words. If no deadline was spoken, "
        "leave it out rather than guessing one; if no owner was named, leave the owner out "
        "rather than guessing one. There is no required field order or punctuation — a person "
        "reads these, nothing parses them. Examples: \"Maya to prepare the customer advisory "
        "board deck before Wednesday\"; \"Ben to right-size the staging cluster\" (no deadline "
        "was given); \"Complete the GDPR review by end of quarter\" (no owner was named). "
        "EVERY action somebody committed to belongs here, including ones where the speaker "
        "explicitly refused to commit to a deadline — those are still real to-dos, just "
        "without a date. Never leave a committed action out of this array because it has no "
        "date or no owner); "
        "open (array of short strings for the WHOLE meeting — anything raised but NOT settled: "
        "an option explicitly deferred, a suggestion explicitly rejected, a real concern "
        "nobody was assigned, a question left hanging. Say briefly why it is still open. An "
        "item belongs here ONLY if nobody committed to doing it — if somebody took it on, it "
        "is a to-do and belongs in todos, even when no deadline was given. Never put the same "
        "item in both). "
        "Write title, topic headlines/discussion, and todo text in the same language as the "
        f"transcript (detected: {language})."
    )


def _normalise_meeting(data: dict, transcript: str) -> dict:
    """Coerce a model's meeting JSON into the stored shape. Drops anything
    unusable rather than inventing a placeholder for it — an empty topic is
    less misleading than one with a fabricated headline."""
    tags = data.get("tags") or []
    if isinstance(tags, str):
        tags = [t.strip() for t in tags.split(",") if t.strip()]

    topics = []
    for t in data.get("topics") or []:
        if not isinstance(t, dict):
            continue
        headline = (t.get("headline") or "").strip()
        if not headline:
            continue
        decisions = [d.strip() for d in (t.get("decisions") or [])
                     if isinstance(d, str) and d.strip()]
        topics.append({
            "headline": headline[:200],
            "discussion": (t.get("discussion") or "").strip(),
            "decisions": decisions,
        })

    def _strings(key: str) -> list[str]:
        return [s.strip() for s in (data.get(key) or [])
                if isinstance(s, str) and s.strip()]

    return {
        "title": (data.get("title") or "Untitled meeting").strip()[:120],
        "tags": [str(t).strip() for t in tags if str(t).strip()],
        "topics": topics,
        "todos": _strings("todos"),
        "open": _strings("open"),
    }


# --- public API --------------------------------------------------------------
ENRICH_OK = "ok"
ENRICH_NO_ENGINE = "no_engine"
ENRICH_FAILED = "failed"
# The meeting is longer than the local model can summarise (see
# settings.meeting_local_max_chars) and no remote provider is configured.
# Distinct from "failed" on purpose: nothing went wrong, and re-running will
# not help — the user has to configure a provider. The transcript is intact.
ENRICH_TOO_LONG = "too_long"

# Keys every result carries, so a caller written against the note shape never
# KeyErrors on a meeting result (and vice versa). The two paths return
# genuinely different content — see PRD R1a — and this is the seam.
_EMPTY_RESULT = {
    "title": "", "category": "", "cleaned_text": "", "summary": "",
    "tags": [], "todos": [], "topics": [], "open": [],
}


def _unenriched(status: str, title: str) -> dict:
    """A meeting we could not summarise. Deliberately empty: the caller keeps
    the transcript, and `status` says why there is nothing else."""
    return {**_EMPTY_RESULT, "title": title, "enrich_status": status}


def enrich(
    transcript: str, mode: str, language: str, categories: list[str] | None = None,
    recorded_at: datetime | None = None,
) -> dict:
    """Full analysis, routed by mode (PRD R1/R2).

    Notes always come back enriched: a local model if one is configured, the
    keyword heuristic otherwise. Remote providers are not used for notes —
    they are too short to be worth shipping to a third-party API.

    Meetings are enriched by an LLM (local or remote) or not at all. The
    keyword heuristic must NEVER run on a meeting: it emits a to-do for every
    sentence containing an action cue, and in a meeting those same cues mark a
    topic being *closed* — "let's park that", "let's not decide today" — so it
    manufactures commitments nobody made. In a realistic meeting fixture,
    it produced 25 keyword to-dos against 14 real ones,
    including explicitly-parked items. For an auto-populating to-do list that
    is worse than returning nothing, which is why this path refuses instead.

    A meeting longer than settings.meeting_local_max_chars drops the local
    model from its candidate list — it cannot hold that much in context, and
    the resulting summary would cover only the tail while still reporting
    success. If a remote provider is configured it takes over; if not, the
    meeting is stored with ENRICH_TOO_LONG and the user is told to configure
    one. Either way the transcript is kept in full.

    `recorded_at` is the recording's own timestamp, used as the reference date
    for the note path's due-date guessing. The meeting path does no date
    resolution at all — spoken deadlines stay as words inside the to-do text.
    """
    reference = (recorded_at or datetime.now(timezone.utc)).date()

    if mode == "meeting":
        providers = llm.meeting_providers()
        if len(transcript) > settings.meeting_local_max_chars:
            providers = [p for p in providers if p != "local"]
            if not providers:
                log.info(
                    "enrich: meeting of %d chars exceeds the %d-char local limit "
                    "and no remote provider is configured; leaving it un-enriched",
                    len(transcript), settings.meeting_local_max_chars)
                return _unenriched(ENRICH_TOO_LONG, "Untitled meeting")
            log.info(
                "enrich: meeting of %d chars exceeds the %d-char local limit; "
                "summarising with %s instead",
                len(transcript), settings.meeting_local_max_chars, providers[0])
        if not providers:
            log.info("enrich: meeting left un-enriched, no LLM provider configured")
            return _unenriched(ENRICH_NO_ENGINE, "Untitled meeting")
        try:
            return {**_EMPTY_RESULT,
                    **_analyze_meeting_llm(transcript, language, reference, providers),
                    "enrich_status": ENRICH_OK}
        except Exception as e:
            # Deliberately NOT falling through to the heuristic (PRD R2).
            log.exception("meeting enrichment failed, leaving it un-enriched: %s", e)
            return _unenriched(ENRICH_FAILED, "Untitled meeting")

    # Notes: the local model, or the deterministic heuristic. Never a remote
    # one — _analyze_llm passes llm.note_providers() down to every call it
    # makes, so a local failure lands here rather than at a third-party API.
    if llm.local_available():
        try:
            return {**_EMPTY_RESULT,
                    **_analyze_llm(transcript, mode, language, categories, reference),
                    "enrich_status": ENRICH_OK}
        except Exception as e:  # never lose a note over an LLM hiccup
            log.exception("LLM note enrichment failed, falling back to mock: %s", e)
    return {**_EMPTY_RESULT,
            **_enrich_mock(transcript, mode, language, categories, reference),
            "enrich_status": ENRICH_OK}


def classify(text: str, language: str, categories: list[str] | None = None) -> str:
    """(Re-)assign a single category. If `categories` is given, the model must
    pick from that set (or 'Uncategorised'); else it's free-form. Mock fallback
    uses keyword heuristics.

    Local model or heuristic only, never a remote provider: this runs on note
    text, and note text does not leave the box (PRD R1)."""
    if llm.local_available():
        try:
            return _classify_llm(text, language, categories)
        except Exception as e:
            log.exception("LLM classify failed, falling back to mock: %s", e)
    cat = _guess_category(text)
    if categories and cat not in categories:
        return "Uncategorised"
    return cat


# --- LLM implementations -----------------------------------------------------
def _analyze_llm(
    transcript: str, mode: str, language: str, categories: list[str] | None, reference: date,
) -> dict:
    if len(transcript) > settings.enrich_chunk_threshold_chars:
        return _analyze_llm_chunked(transcript, mode, language, categories, reference)
    is_meeting = mode == "meeting"
    cat_rule = ("one word" if not categories else
                "EXACTLY one of: " + ", ".join(categories) + " (or 'Uncategorised' if none fit)")
    system = (
        "You clean up voice notes. Respond with a single JSON object and nothing else. "
        f"Keys: title (short), category ({cat_rule}), cleaned_text (the note with fillers, "
        "false starts and rambling removed but meaning preserved — DO NOT invent content), "
        "tags (array of short strings), summary (" +
        ("2-4 sentence summary of key points and decisions" if is_meeting else "empty string") +
        "), todos (array of objects with keys text, owner, due_date — owner may be null; "
        "due_date is an ISO YYYY-MM-DD date, but ONLY when a date or weekday is actually "
        f"spoken for that item. Resolve relative dates (\"before Thursday\", \"in two weeks\") "
        f"against the recording date given below, NOT today. If no date is spoken, or you are "
        "not confident, due_date MUST be null — never guess). "
        "Write title, cleaned_text and summary in the same language as the transcript "
        f"(detected: {language})."
    )
    user = f"Recording date: {reference.isoformat()}\nMode: {mode}\n\nTranscript:\n{transcript}"
    # cleaned_text alone can be nearly as long as the transcript, on top of
    # the JSON wrapper and tags/summary/todos — same reasoning as
    # _map_chunk's budget below, now that this single-shot path (not just
    # the map step) routinely handles a full meeting transcript.
    max_tokens = max(2000, len(transcript) // 3 + 500)
    text = llm.complete(system, user, tier="strong", max_tokens=max_tokens,
                        schema=_full_schema(categories), providers=llm.note_providers())
    result = _normalise(json.loads(_extract_json(text)), transcript, mode)
    if categories and result["category"] not in categories:
        result["category"] = "Uncategorised"
    return result


def _analyze_meeting_llm(transcript: str, language: str, reference: date,
                         providers: list[str]) -> dict:
    """Single-shot v5 meeting analysis. No chunking: the eval measured a
    ~43k-char hour-long transcript at 94% of a 32k context window, so a
    typical meeting fits comfortably. There is NO chunking fallback for a
    meeting beyond that — settings.enrich_chunk_threshold_chars only gates the
    separate note path's chunker, which this function never calls. Chunking
    for meetings is out of scope (PRD 2026-08-23) and would need its own
    design: decisions merge cleanly across chunks, but topics do not (a
    subject spanning a chunk boundary becomes two half-topics).

    Because there is no chunker to catch it, an over-long transcript is
    handled by the caller, not here: enrich() drops "local" from `providers`
    above settings.meeting_local_max_chars and refuses outright if that leaves
    nothing. So this function may assume its transcript fits whatever provider
    it was handed. `providers` is a list, not a bool, precisely so that
    decision survives the call — passing the deployment's full chain here
    would let a dropped local model back in.
    """
    system = _meeting_system_prompt(language)
    user = f"Recording date: {reference.isoformat()}\nMode: meeting\n\nTranscript:\n{transcript}"
    # Capped, not scaled: no observed run exceeded ~4,600 tokens, while the old
    # unbounded formula would have asked a 2h meeting for 29,333 — slack that
    # num_ctx must reserve and a non-terminating model is free to spend.
    max_tokens = min(8000, max(2000, len(transcript) // 3 + 500))
    text = llm.complete(system, user, tier="strong", max_tokens=max_tokens,
                        schema=_MEETING_SCHEMA, providers=providers)
    return _normalise_meeting(json.loads(_extract_json(text)), transcript)


def _classify_llm(text: str, language: str, categories: list[str] | None) -> str:
    if categories:
        allowed = ", ".join(categories)
        system = (
            "Classify the note into exactly one of these categories: "
            f"{allowed}. If none fit, answer 'Uncategorised'. "
            "Respond with ONLY the category name, nothing else."
        )
    else:
        system = ("Assign one short category (a single word) to the note. "
                  "Respond with ONLY the category name.")
    out = llm.complete(system, text, tier="cheap", max_tokens=20,
                       providers=llm.note_providers()).strip().strip(".\"'")
    if categories and out not in categories:
        return "Uncategorised"
    return out[:40] or "General"


def _extract_json(text: str) -> str:
    start, end = text.find("{"), text.rfind("}")
    return text[start:end + 1] if start != -1 and end != -1 else "{}"


def _split_sentences(text: str) -> list[str]:
    """Shared by chunking and the mock heuristic, so a future tweak to
    sentence-boundary handling (German abbreviations, ellipses, ...) can't
    apply to one and silently miss the other."""
    return [s.strip() for s in re.split(r"(?<=[.!?])\s+", text) if s.strip()]


# --- map-reduce chunking (long transcripts, e.g. a 1.5h meeting) -------------
# A small model can't reliably hold a whole long meeting in context at once,
# and even a large one shouldn't be trusted to extract action items from deep
# in the middle of a giant prompt. So above enrich_chunk_threshold_chars we
# split into overlapping chunks (map), extract candidate todos/key points from
# each independently, then make ONE more call over just those bullets (reduce)
# to write the final title/category/tags/summary. Generic — not local-only.
def _split_chunks(transcript: str, chunk_chars: int, overlap_chars: int) -> list[str]:
    """Sentence-boundary split into overlapping chunks. Char-based, not
    token-based: no tokenizer dependency, and the approximation is fine here."""
    sentences = _split_sentences(transcript)
    if not sentences:
        return [transcript]
    chunks: list[str] = []
    current = ""
    for s in sentences:
        if current and len(current) + len(s) + 1 > chunk_chars:
            chunks.append(current)
            tail = current[-overlap_chars:] if overlap_chars else ""
            current = (tail + " " + s).strip()
        else:
            current = (current + " " + s).strip()
    if current:
        chunks.append(current)
    return chunks or [transcript]


def _map_chunk(chunk: str, mode: str, language: str, reference: date) -> dict:
    """One cheap-tier call per chunk: clean this part's text and pull out any
    key points / candidate todos it contains. No title/category/summary here
    — those are written once, in _reduce(), from every chunk's output."""
    system = (
        "You clean up ONE PART of a longer transcript. Respond with a single "
        "JSON object and nothing else. Keys: cleaned_text (this part with "
        "fillers, false starts and rambling removed but meaning preserved — "
        "DO NOT invent content, DO NOT summarise, keep it as full sentences), "
        "key_points (array of short strings for any notable point or decision "
        "in this part; empty array if there are none), todos (array of "
        "objects with keys text, owner, due_date — owner may be null; "
        "due_date is an ISO YYYY-MM-DD date, but ONLY when a date or weekday "
        "is actually spoken for that item, resolved against the recording "
        "date given below, NOT today. If no date is spoken, or you are not "
        "confident, due_date MUST be null — never guess. Write cleaned_text "
        f"and key_points in the transcript's language (detected: {language})."
    )
    user = f"Recording date: {reference.isoformat()}\nMode: {mode}\n\nTranscript part:\n{chunk}"
    # cleaned_text alone can be nearly as long as the chunk, on top of the
    # JSON wrapper and key_points/todos — a flat budget truncates the
    # response (and with it, the whole chunk's output) on any real-size
    # chunk. len(chunk)//3 is a deliberately conservative chars-per-token
    # estimate; +500 covers the rest of the JSON.
    max_tokens = max(1500, len(chunk) // 3 + 500)
    data = json.loads(_extract_json(
        llm.complete(system, user, tier="cheap", max_tokens=max_tokens,
                     schema=_MAP_SCHEMA, providers=llm.note_providers())))
    todos = []
    for t in data.get("todos") or []:
        if isinstance(t, dict) and t.get("text"):
            due_date = t.get("due_date")
            if not (isinstance(due_date, str) and _DATE_RE.match(due_date)):
                due_date = None
            todos.append({"text": t["text"], "owner": t.get("owner"), "due_date": due_date})
    return {
        "cleaned_text": (data.get("cleaned_text") or chunk).strip(),
        "key_points": [str(k).strip() for k in (data.get("key_points") or []) if str(k).strip()],
        "todos": todos,
    }


def _reduce(bullets: list[str], todos: list[dict], mode: str, categories: list[str] | None) -> dict:
    """One strong-tier call over the collected bullets/candidate todos ONLY —
    never the raw transcript again — to write the final title/category/tags
    and, for meetings, a summary of key points AND decisions (PRD FR-B3)."""
    is_meeting = mode == "meeting"
    cat_rule = ("one word" if not categories else
                "EXACTLY one of: " + ", ".join(categories) + " (or 'Uncategorised' if none fit)")
    system = (
        "You are given key points and candidate action items extracted from "
        "separate parts of one long transcript, in order. Merge and "
        "deduplicate them into a final result. Do not invent points or "
        "action items that are not present below. Respond with a single "
        f"JSON object and nothing else. Keys: title (short), category "
        f"({cat_rule}), tags (array of short strings), summary (" +
        ("2-4 sentence summary of the meeting's key points AND decisions, "
         "drawn only from the key points given below" if is_meeting else "empty string") +
        "), todos (array of objects with keys text, owner, due_date — the "
        "same action item mentioned more than once must appear only once; "
        "when duplicates disagree, keep whichever owner/due_date is more "
        "complete; due_date must already be an ISO YYYY-MM-DD date or null "
        "— never invent one)."
    )
    user = json.dumps({"mode": mode, "key_points": bullets, "candidate_todos": todos})
    # The categories check happens in _analyze_llm_chunked(), after
    # _normalise() has stripped the value — same ordering as the single-shot
    # path — so a trailing-whitespace artifact in the model's output can't
    # cause a valid category to be wrongly rejected.
    return json.loads(_extract_json(
        llm.complete(system, user, tier="strong", max_tokens=1500,
                     schema=_reduce_schema(categories), providers=llm.note_providers())))


def _analyze_llm_chunked(
    transcript: str, mode: str, language: str, categories: list[str] | None, reference: date,
) -> dict:
    chunks = _split_chunks(transcript, settings.enrich_chunk_chars, settings.enrich_chunk_overlap_chars)
    log.info("enrich: %d-char transcript split into %d chunk(s)", len(transcript), len(chunks))
    mapped = [_map_chunk(c, mode, language, reference) for c in chunks]
    bullets = [b for m in mapped for b in m["key_points"]]
    all_todos = [t for m in mapped for t in m["todos"]]
    result = _reduce(bullets, all_todos, mode, categories)
    # Assembled in code from the map outputs, never regenerated by the reduce
    # call — a full 1.5h cleaned transcript is too much to ask a model to
    # reproduce as output without truncation or paraphrasing risk.
    result["cleaned_text"] = " ".join(m["cleaned_text"] for m in mapped).strip()
    result = _normalise(result, transcript, mode)
    if categories and result["category"] not in categories:
        result["category"] = "Uncategorised"
    return result


# --- mock (heuristic, no network) -------------------------------------------
def _enrich_mock(
    transcript: str, mode: str, language: str, categories: list[str] | None, reference: date,
) -> dict:
    cleaned = _FILLERS.sub("", transcript)
    cleaned = re.sub(r"\s{2,}", " ", cleaned).strip()
    cleaned = re.sub(r"\s+([,.])", r"\1", cleaned)

    sentences = _split_sentences(cleaned)
    words = cleaned.split()
    title = " ".join(words[:6]) + ("…" if len(words) > 6 else "") or "Untitled note"

    todos = []
    for s in sentences:
        low = s.lower()
        if any(cue in low for cue in _ACTION_CUES):
            todos.append({"text": s.rstrip("."), "owner": None, "due_date": _guess_due_date(s, reference)})

    summary = " ".join(sentences[:2]) if mode == "meeting" else ""
    category = _guess_category(cleaned)
    if categories and category not in categories:
        category = "Uncategorised"
    return _normalise(
        {"title": title, "category": category, "cleaned_text": cleaned,
         "tags": _guess_tags(cleaned), "summary": summary, "todos": todos},
        transcript, mode,
    )


# --- due-date heuristic (mock engine only; the LLM path resolves this itself) -
_WEEKDAYS = {
    "monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3,
    "friday": 4, "saturday": 5, "sunday": 6,
}
_WEEKDAY_RE = re.compile(
    r"\b(?:by|before|on)\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b",
    re.IGNORECASE,
)
_ORDINAL_RE = re.compile(r"\b(?:by|before|on)\s+the\s+(\d{1,2})(?:st|nd|rd|th)\b", re.IGNORECASE)
_TOMORROW_RE = re.compile(r"\btomorrow\b", re.IGNORECASE)


def _guess_due_date(sentence: str, reference: date) -> str | None:
    """A deliberately narrow parser: only the patterns the PRD names as
    'actually spoken' (a weekday, an ordinal day-of-month, 'tomorrow'). No
    date found means null — the mock engine must never guess either."""
    m = _WEEKDAY_RE.search(sentence)
    if m:
        target = _WEEKDAYS[m.group(1).lower()]
        days_ahead = (target - reference.weekday()) % 7 or 7
        return (reference + timedelta(days=days_ahead)).isoformat()

    m = _ORDINAL_RE.search(sentence)
    if m:
        day = int(m.group(1))
        if not 1 <= day <= 31:
            return None
        year, month = reference.year, reference.month
        candidate = _safe_date(year, month, day)
        if candidate and candidate <= reference:
            month += 1
            if month > 12:
                month, year = 1, year + 1
            candidate = _safe_date(year, month, day)
        return candidate.isoformat() if candidate else None

    if _TOMORROW_RE.search(sentence):
        return (reference + timedelta(days=1)).isoformat()

    return None


def _safe_date(year: int, month: int, day: int) -> date | None:
    try:
        return date(year, month, day)
    except ValueError:
        return None


def _guess_category(text: str) -> str:
    low = text.lower()
    table = {
        "Meeting": ("meeting", "call", "standup", "sync"),
        "Finance": ("invoice", "payment", "rechnung", "budget", "bezahlen"),
        "Design": ("design", "logo", "layout", "ui"),
        "Personal": ("buy", "groceries", "einkaufen", "family"),
    }
    for cat, kws in table.items():
        if any(k in low for k in kws):
            return cat
    return "General"


def _guess_tags(text: str) -> list[str]:
    low = text.lower()
    tags = []
    for kw in ("report", "logo", "invoice", "meeting", "design", "deadline", "rechnung"):
        if kw in low:
            tags.append(kw)
    return tags[:5]


_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def _normalise(data: dict, transcript: str, mode: str) -> dict:
    tags = data.get("tags") or []
    if isinstance(tags, str):
        tags = [t.strip() for t in tags.split(",") if t.strip()]
    todos = []
    for t in data.get("todos") or []:
        if isinstance(t, str):
            todos.append({"text": t, "owner": None, "due_date": None})
        elif isinstance(t, dict) and t.get("text"):
            due_date = t.get("due_date")
            if not (isinstance(due_date, str) and _DATE_RE.match(due_date)):
                due_date = None   # an LLM that ignores the format is treated as "no date"
            owner = t.get("owner")
            # A schema's `["string", "null"]` type only constrains the JSON
            # *shape* — grammar-constrained decoding still lets the model
            # write the literal word "none" as a valid string instead of
            # using real null, seen in practice with the local provider.
            if isinstance(owner, str) and owner.strip().lower() in ("", "none", "null", "n/a"):
                owner = None
            todos.append({"text": t["text"], "owner": owner, "due_date": due_date})
    return {
        "title": (data.get("title") or "Untitled note").strip()[:120],
        "category": (data.get("category") or "General").strip()[:40],
        "cleaned_text": (data.get("cleaned_text") or transcript).strip(),
        "summary": (data.get("summary") or "").strip(),
        "tags": tags,
        "todos": todos,
    }


# --- to-do categories (BL-013) ------------------------------------------------
# One call per note, not one per to-do. `llm_fn` is the test seam: production
# leaves it None and this module calls the local model, or returns [] when
# the engine is mock or the call fails. A timed-out call is abandoned rather
# than cancelled — shortcut: the HTTP request may outlive the timeout; upgrade
# if a hung model piles classify threads up.
_CLASSIFY_SCHEMA = {
    "type": "object",
    "properties": {
        "assignments": {
            "type": "array",
            "items": {"type": "array", "items": {"type": "string"}},
        }
    },
    "required": ["assignments"],
}


_CLASSIFY_CHUNK_SIZE = 20


def _classify_chunk(
    texts: list[str],
    note_context: str | None,
    names: list[str],
    by_name: dict[str, int],
    *,
    timeout_s: float,
    llm_fn,
) -> list[list[int]] | None:
    system = (
        "You assign to-dos to the user's categories. Respond with a single JSON "
        "object and nothing else. Key assignments: an array with one inner array "
        "per to-do, in the same order as the list you are given. Each inner array "
        f"holds 0 to {CATEGORY_CAP} category names copied exactly from this list: "
        + ", ".join(names)
        + ". If none fit, use an empty array. Do not invent names."
    )
    lines: list[str] = []
    if note_context:
        lines.append("Note context:\n" + note_context[:2000])
    lines.append("To-dos:")
    for index, text in enumerate(texts, start=1):
        lines.append(f"{index}. {text}")
    user = "\n".join(lines)

    max_tokens = max(400, len(texts) * 32)

    def _call(system: str, user: str) -> str:
        return llm.complete(
            system, user, tier="cheap", max_tokens=max_tokens,
            schema=_CLASSIFY_SCHEMA, providers=llm.note_providers(),
            timeout_s=timeout_s,
        )

    fn = llm_fn or _call
    pool = ThreadPoolExecutor(max_workers=1)
    future = pool.submit(fn, system, user)
    try:
        raw = future.result(timeout=timeout_s)
    except Exception as e:
        future.cancel()
        log.warning("todo classification fell back to unassigned: %s", e)
        return None
    finally:
        # Never wait on a hung model thread: shutdown(wait=True) would block
        # the caller for up to ollama_timeout_s and defeat timeout_s.
        pool.shutdown(wait=False, cancel_futures=True)
    return _parse_assignments(raw, len(texts), by_name)


def classify_todos_batch(
    texts: list[str],
    note_context: str | None,
    categories: list[dict],
    *,
    timeout_s: float = 10.0,
    llm_fn=None,
) -> list[list[int]]:
    """Map each to-do text to category ids. [] for an item that matches nothing.

    Names the model invents are dropped. Matching is case-insensitive against
    the names that were actually offered, so "work" still lands on Work.
    Large batches are split into chunks under one shared `timeout_s` deadline,
    and the first timeout/error aborts remaining chunks so hung model calls
    cannot pile up.
    """
    import time

    empty = [[] for _ in texts]
    if not texts:
        return []
    by_name: dict[str, int] = {}
    names: list[str] = []
    for cat in categories or []:
        name = str(cat.get("name") or "").strip()
        cid = cat.get("id")
        if not name or cid is None:
            continue
        by_name[name.casefold()] = int(cid)
        names.append(name)
    if not names:
        return empty
    if llm_fn is None and (settings.llm_engine == "mock" or not llm.local_available()):
        return empty

    deadline = time.monotonic() + timeout_s
    out: list[list[int]] = []
    for start in range(0, len(texts), _CLASSIFY_CHUNK_SIZE):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        chunk = texts[start:start + _CLASSIFY_CHUNK_SIZE]
        result = _classify_chunk(
            chunk, note_context, names, by_name,
            timeout_s=remaining, llm_fn=llm_fn,
        )
        if result is None:
            break
        out.extend(result)
    if len(out) < len(texts):
        out.extend([] for _ in range(len(texts) - len(out)))
    return out


def classify_todo_categories(
    text: str,
    note_context: str | None,
    categories: list[dict],
    *,
    timeout_s: float = 5.0,
    llm_fn=None,
) -> list[int]:
    """Single-item wrapper used when somebody types a to-do by hand."""
    rows = classify_todos_batch(
        [text], note_context, categories, timeout_s=timeout_s, llm_fn=llm_fn,
    )
    return rows[0] if rows else []


def _parse_assignments(raw: str, count: int, by_name: dict[str, int]) -> list[list[int]]:
    try:
        data = json.loads(_extract_classify_json(raw))
    except Exception:
        return [[] for _ in range(count)]
    rows = data.get("assignments") if isinstance(data, dict) else data
    if not isinstance(rows, list):
        return [[] for _ in range(count)]
    out: list[list[int]] = []
    for index in range(count):
        item = rows[index] if index < len(rows) else []
        if isinstance(item, str):
            item = [item]
        if not isinstance(item, list):
            out.append([])
            continue
        ids: list[int] = []
        for name in item:
            if not isinstance(name, str):
                continue
            cid = by_name.get(name.strip().casefold())
            if cid is None or cid in ids:
                continue
            ids.append(cid)
            if len(ids) == 3:
                break
        out.append(ids)
    return out


def _extract_classify_json(text: str) -> str:
    start = text.find("{")
    end = text.rfind("}")
    if start != -1 and end != -1 and end > start:
        return text[start:end + 1]
    start = text.find("[")
    end = text.rfind("]")
    if start != -1 and end != -1 and end > start:
        return text[start:end + 1]
    return "{}"
