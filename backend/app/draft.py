"""The live draft transcript's cache and scheduler (MA-09).

The phone polls `GET /api/recordings/{uid}/draft` every 3 seconds while it is
recording (MA-ADR-06). This module sits between that endpoint and the model,
and is what makes the feature affordable:

1. **The model decodes only the new audio.** Each run transcribes the stretch
   that arrived since the last one and appends it to the text already held.
   Re-transcribing the whole recording every time would cost time proportional
   to its length while the interval stayed fixed — quadratic in duration — and
   with `small` at roughly 4x real time that passes the 15-second interval at
   one minute of audio. Past that the draft could never catch up, the text on
   screen would fall further behind every cycle, and the server would pin a
   core for the rest of the meeting: the same core the final large-v3 pass
   needs. Decoding the tail keeps the cost of a run bounded by the interval.
2. **The model runs at most once per DRAFT_INTERVAL_S per recording**, and only
   when enough new audio has arrived to be worth a run.
3. **A poll never waits for the model.** A refresh runs as a background task
   and the request returns whatever is cached right now — empty, on the first
   poll of a recording. A draft that blocked its own poll would stall the
   recording screen for as long as transcription took, and the next poll would
   already be queued behind it.
4. **A failed run never erases a good draft.** Silence and failure are
   different answers: an empty stretch of audio advances the cursor past it, a
   failure keeps the text and tries again.

Everything here is keyed by `(user_id, uid)`. A device-supplied uid is only
unique within an account, so a cache keyed by uid alone would serve one
account's speech to another.
"""
from __future__ import annotations

import logging
import threading
import time
from dataclasses import dataclass, field

from . import storage
from .config import settings
from .engines import transcribe as stt

log = logging.getLogger("pocketscribe.draft")

# Bound on the table itself. Each entry is the transcript of one in-flight
# recording, so this is only ever "recordings being made right now" plus the
# ones that finished recently — but it is reachable by request, so it gets a
# ceiling rather than an assumption.
_MAX_ENTRIES = 256

# Ceiling on how much new audio one run may decode. Normally the tail is about
# one interval's worth; this bounds the catch-up case, where a phone that was
# briefly offline hands over several minutes at once. The backlog is then
# worked through over successive runs instead of in one long CPU-bound call.
_MAX_SEGMENT_S = 120

# Floor, so a run is not spent on a sliver: decoding two seconds of audio is
# mostly fixed overhead. Below this the tail waits for the next interval.
_MIN_SEGMENT_S = 3.0

# After this many consecutive failures on the same stretch, step over it. A
# permanently unreadable chunk must not pin the draft to one range forever.
_MAX_CONSECUTIVE_FAILURES = 3


@dataclass
class _Entry:
    """What is known about one recording's draft."""

    text: str = ""
    # Payload bytes already decoded — the cursor the next run starts from.
    consumed_bytes: int = 0
    # The contiguous run as last measured, so the next poll re-stats only what
    # is new instead of walking the whole chunk directory every three seconds.
    seen_seq: int = 0
    seen_bytes: int = 0
    ran_at: float = 0.0
    touched_at: float = field(default_factory=time.monotonic)
    failures: int = 0


_lock = threading.Lock()
_cache: dict[tuple[int, str], _Entry] = {}
_running: set[tuple[int, str]] = set()
_discarded_while_running: set[tuple[int, str]] = set()


def current(user_id: int, uid: str) -> tuple[str, int]:
    """The draft held for this recording right now: (text, through_seconds).

    Empty before the first run finishes. Does no work and never blocks.
    """
    with _lock:
        entry = _cache.get((user_id, uid))
        if entry is None:
            return "", 0
        entry.touched_at = time.monotonic()
        return entry.text, _through_s(entry.consumed_bytes)


def is_due(user_id: int, uid: str) -> bool:
    """Should the model run again for this recording?

    Three conditions, all of which have to hold: there is a draft tier on this
    deployment, enough time has passed, and enough new audio has arrived to be
    worth a run.
    """
    if not stt.draft_available():
        return False
    key = (user_id, uid)
    with _lock:
        if key in _running:
            return False
        entry = _cache.get(key)
        from_seq = entry.seen_seq if entry else 0
        from_bytes = entry.seen_bytes if entry else 0

    parts, total = storage.prefix_state(
        user_id, uid, from_seq=from_seq, from_bytes=from_bytes)
    if total == 0:
        return False

    with _lock:
        entry = _cache.get(key)
        if entry is None:
            return True
        if total < entry.seen_bytes:
            return True         # the upload restarted; so must the draft
        entry.seen_seq, entry.seen_bytes = len(parts), total
        if (time.monotonic() - entry.ran_at) < settings.draft_interval_s:
            return False
        return _through_s(total - entry.consumed_bytes) >= _MIN_SEGMENT_S


def refresh(user_id: int, uid: str) -> None:
    """Decode the audio that arrived since the last run and append it.

    Called as a background task, so it must not raise: there is no request left
    to fail, and a failed draft is not a failed recording.
    """
    key = (user_id, uid)
    with _lock:
        if key in _running:
            return
        _running.add(key)
    try:
        _run(user_id, uid, key)
    except Exception as e:                              # pragma: no cover
        log.warning("draft refresh for %s failed: %s", uid, e)
    finally:
        with _lock:
            _running.discard(key)
            _discarded_while_running.discard(key)


def _run(user_id: int, uid: str, key: tuple[int, str]) -> None:
    parts, total = storage.prefix_state(user_id, uid)
    if total == 0:
        return

    with _lock:
        entry = _cache.get(key)
        if entry is None or total < entry.seen_bytes:
            # No draft yet, or the upload restarted from seq 0 — the audio
            # under our cursor is no longer the audio we transcribed.
            entry = _Entry()
        consumed = entry.consumed_bytes
        carried_text = entry.text
        failures = entry.failures

    max_pcm = int(_MAX_SEGMENT_S * stt.draft_byte_rate(parts))
    pending = total - consumed
    if pending <= 0:
        return

    try:
        text, decoded = stt.transcribe_segment(
            parts, skip_pcm=consumed, max_pcm=max_pcm)
        failures = 0
    except stt.DraftUnavailable as e:
        # Keep the text we already have. A transient failure — a busy chunk, a
        # full disk, a model hiccup — must not blank a draft the user is
        # reading. Empty text from a *successful* run is different: that is
        # silence, and it advances the cursor.
        failures += 1
        skip = failures >= _MAX_CONSECUTIVE_FAILURES
        log.warning("draft for %s could not run (%d in a row)%s: %s", uid,
                    failures, "; stepping over that audio" if skip else "", e)
        text, decoded = "", (min(pending, max_pcm) if skip else 0)
        if skip:
            failures = 0

    now = time.monotonic()
    with _lock:
        if key in _discarded_while_running:
            return
        entry = _cache.get(key)
        if entry is None or entry.consumed_bytes != consumed:
            # Reset or overtaken while the model ran. Rebuild from what this
            # run actually started with, rather than stitching this text onto
            # a different recording's transcript.
            entry = _Entry(text=carried_text, consumed_bytes=consumed)
        entry.text = _join(entry.text, text)
        entry.consumed_bytes = consumed + decoded
        entry.seen_seq, entry.seen_bytes = len(parts), total
        entry.ran_at = now
        entry.touched_at = now
        entry.failures = failures
        _cache[key] = entry
        _evict_locked()


def discard(user_id: int, uid: str) -> None:
    """Forget this recording's draft.

    Called once the final transcript exists: the draft is disposable by design
    (MA-ADR-05), and keeping it only risks it being served after something
    better exists.
    """
    key = (user_id, uid)
    with _lock:
        _cache.pop(key, None)
        if key in _running:
            _discarded_while_running.add(key)


def discard_user(user_id: int) -> None:
    """Forget every draft belonging to one account.

    Called when the account is deleted, beside the row and file cleanup.
    Without it, real speech stays in server memory after the user is gone — and
    `User.id` is a plain SQLite rowid alias with no AUTOINCREMENT, so ids are
    reused and a new account could be handed a previous owner's text.
    """
    with _lock:
        for key in [k for k in _cache if k[0] == user_id]:
            _cache.pop(key, None)


def _through_s(pcm_bytes: int) -> int:
    rate = stt.DRAFT_PCM_RATE * stt.DRAFT_PCM_CHANNELS * stt.DRAFT_PCM_SAMPLE_WIDTH
    return int(pcm_bytes / rate) if rate else 0


def _join(existing: str, addition: str) -> str:
    """Append one segment's text to the running draft.

    A plain space, because the segments meet at a chunk boundary rather than at
    a sentence: the fast tier does no punctuation pass anyway, and the design
    already labels the draft "lower accuracy · no punctuation pass yet".
    """
    if not addition:
        return existing
    return f"{existing} {addition}".strip() if existing else addition


def _evict_locked() -> None:
    while len(_cache) > _MAX_ENTRIES:
        oldest = min(_cache, key=lambda k: _cache[k].touched_at)
        _cache.pop(oldest, None)


def reset_for_tests() -> None:
    """Drop all cached state. Only tests call this."""
    with _lock:
        _cache.clear()
        _running.clear()
