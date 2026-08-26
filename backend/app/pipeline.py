"""Processing pipeline: transcribe -> enrich -> persist Note/Todos (PRD §9).

Recordings are addressed by primary key, never by the device-supplied `uid`.
A uid is only unique within an account, so looking one up without also knowing
whose it is would be a way to process — or overwrite — someone else's note.
"""
from __future__ import annotations

import json
import logging
from pathlib import Path

from sqlmodel import select

from .db import session_scope
from .models import Recording, Note, Todo, SyncStatus, now
from .engines import transcribe as stt
from .engines import enrich as llm

log = logging.getLogger("pocketscribe.pipeline")


def process_recording(recording_id: int) -> None:
    """Run the full pipeline for ONE recording. Safe to retry.

    Every uploaded recording gets its own call: transcription and enrichment
    never batch across recordings, and a failure on one leaves the others
    untouched.
    """
    with session_scope() as s:
        rec = s.get(Recording, recording_id)
        if rec is None:
            log.error("process: no recording #%s", recording_id)
            return
        if rec.deleted_at is not None:
            log.info("process: #%s was deleted; nothing to do", recording_id)
            return
        rec.status = SyncStatus.processing
        rec.error = None
        s.add(rec)
        audio_path = Path(rec.audio_path)
        mode = rec.mode.value
        uid, user_id, started_at = rec.uid, rec.user_id, rec.started_at

    log.info("processing %s (%s) from %s", uid, mode, audio_path.name)
    try:
        transcript, language = stt.transcribe(audio_path)
        result = llm.enrich(transcript, mode, language, recorded_at=started_at)
    except stt.NoAudioError as e:
        # Not an infrastructure failure: the device uploaded a file with no
        # samples in it. Record it as such so the dashboard shows *why* this
        # recording never became a note, instead of a note made from silence.
        log.error("no audio in %s: %s", uid, e)
        _fail(recording_id, f"no audio captured: {e}")
        return
    except Exception as e:
        log.exception("processing failed for %s: %s", uid, e)
        _fail(recording_id, str(e))
        return

    with session_scope() as s:
        rec = s.get(Recording, recording_id)
        if rec is None:
            return
        if rec.deleted_at is not None:
            # Deleted while we were transcribing. Writing the note now would
            # undo the delete a few seconds after the user pressed the button.
            log.info("dropping the result for %s: deleted while processing", uid)
            return
        rec.language = language
        rec.status = SyncStatus.done
        rec.processed_at = now()
        # The note is about to be replaced, so any copy a device already cached
        # is now stale. This is what tells it to fetch the new one.
        rec.note_rev += 1
        s.add(rec)

        # replace any prior note/todos for idempotent re-processing. Carry the
        # old note's read_at forward: re-running the AI is something the user
        # triggered on a note they already know about, not a new arrival, so
        # it must not come back as unread (PRD §3.1). A note that was never
        # opened stays unread the same way, since None just carries through.
        old = s.exec(select(Note).where(Note.recording_id == rec.id)).all()
        prior_read_at = next((n.read_at for n in old), None)
        for n in old:
            for td in s.exec(select(Todo).where(Todo.note_id == n.id)).all():
                s.delete(td)
            s.delete(n)
        s.flush()

        note = Note(
            user_id=user_id, recording_id=rec.id, uid=rec.uid,
            title=result["title"], category=result["category"],
            cleaned_text=result["cleaned_text"], raw_transcript=transcript,
            summary=result["summary"], tags=",".join(result["tags"]),
            topics_json=json.dumps(result["topics"]) if result["topics"] else "",
            open_json=json.dumps(result["open"]) if result["open"] else "",
            enrich_status=result["enrich_status"],
            read_at=prior_read_at,
        )
        s.add(note)
        s.flush()
        for t in result["todos"]:
            if isinstance(t, str):
                # Meeting to-do: one readable sentence, owner and spoken
                # deadline inline. No parsed owner/due_date on purpose — the
                # eval measured spoken-deadline resolution as the single
                # largest error source, so the user sets the date (PRD R1a).
                s.add(Todo(user_id=user_id, note_id=note.id, text=t[:2000]))
                continue
            # Note to-do: keeps its guessed date, flagged as a guess so a user
            # edit can never be mistaken for the AI's own value.
            due_date = t.get("due_date")
            s.add(Todo(
                user_id=user_id, note_id=note.id, text=t["text"],
                owner=t.get("owner"), due_date=due_date,
                due_from_transcript=due_date is not None,
            ))
    log.info("processed %s: %d todos, enrichment=%s",
             uid, len(result["todos"]), result["enrich_status"])


def _fail(recording_id: int, message: str) -> None:
    with session_scope() as s:
        rec = s.get(Recording, recording_id)
        if rec:
            rec.status = SyncStatus.failed
            rec.error = message[:500]
            s.add(rec)


def pending_recording_ids(user_id: int | None = None) -> list[int]:
    """Recordings that were received but never finished processing.

    A recording is enqueued once, by the request that uploaded its final chunk.
    If the backend restarts (or dies) between those two moments the task is
    gone and the recording sits in `received`/`processing` forever, which looks
    from the device exactly like the upload was ignored.

    `user_id=None` means every account — only the startup sweep does that.
    """
    with session_scope() as s:
        q = select(Recording).where(
            Recording.status.in_([SyncStatus.received, SyncStatus.processing]),
            Recording.deleted_at.is_(None),      # a deleted one stays deleted
        )
        if user_id is not None:
            q = q.where(Recording.user_id == user_id)
        return [r.id for r in s.exec(q).all()]


def resume_unfinished() -> int:
    """Re-run the pipeline for every recording left mid-flight. Returns the count."""
    ids = pending_recording_ids()
    if not ids:
        return 0
    log.info("resuming %d unfinished recording(s)", len(ids))
    for rid in ids:
        process_recording(rid)
    return len(ids)
