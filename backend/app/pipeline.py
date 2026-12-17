"""Processing pipeline: transcribe -> enrich -> persist Note/Todos (PRD §9).

Recordings are addressed by primary key, never by the device-supplied `uid`.
A uid is only unique within an account, so looking one up without also knowing
whose it is would be a way to process — or overwrite — someone else's note.
"""
from __future__ import annotations

import json
import logging
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from sqlmodel import select

from .db import (
    apply_links_if_untagged, delete_todo_links, immediate_session_scope,
    list_categories, session_scope,
)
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
    with immediate_session_scope() as s:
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
        _fail(recording_id, user_id, f"no audio captured: {e}")
        return
    except Exception as e:
        log.exception("processing failed for %s: %s", uid, e)
        _fail(recording_id, user_id, str(e))
        return

    with immediate_session_scope() as s:
        rec = s.exec(select(Recording).where(
            Recording.user_id == user_id, Recording.id == recording_id
        )).first()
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
        old = s.exec(select(Note).where(Note.user_id == user_id, Note.recording_id == rec.id)).all()
        prior_read_at = next((n.read_at for n in old), None)
        for n in old:
            old_todos = s.exec(
                select(Todo).where(Todo.note_id == n.id, Todo.user_id == user_id)
            ).all()
            delete_todo_links(s, user_id, [td.id for td in old_todos if td.id is not None])
            for td in old_todos:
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
        created: list[tuple[int, str]] = []
        for t in result["todos"]:
            if isinstance(t, str):
                # Meeting to-do: one readable sentence, owner and spoken
                # deadline inline. No parsed owner/due_date on purpose — the
                # eval measured spoken-deadline resolution as the single
                # largest error source, so the user sets the date (PRD R1a).
                row = Todo(user_id=user_id, note_id=note.id, text=t[:2000])
            else:
                # Note to-do: keeps its guessed date, flagged as a guess so a user
                # edit can never be mistaken for the AI's own value.
                due_date = t.get("due_date")
                row = Todo(
                    user_id=user_id, note_id=note.id, text=t["text"],
                    owner=t.get("owner"), due_date=due_date,
                    due_from_transcript=due_date is not None,
                )
            s.add(row)
            s.flush()
            created.append((row.id, row.text))
        note_context = (result.get("title") or "")[:500]

    _classify_created(user_id, created, note_context)
    log.info("processed %s: %d todos, enrichment=%s",
             uid, len(result["todos"]), result["enrich_status"])


def reprocess_note_from_transcript(
    user_id: int, note_id: int, *, timeout_s: float = 60.0, enrich_fn=None,
) -> None:
    """Rebuild summary, topics, and note to-dos from the current transcript.

    Does not call Whisper and does not replace ``raw_transcript`` or the note
    id. A non-ok enrichment (raised, timed out, ``failed`` / ``no_engine`` /
    ``too_long``) leaves the note and its to-dos as they were. A note_rev that
    moved while the model ran means somebody else saved; that result is dropped.
    """
    with session_scope() as s:
        note = s.exec(
            select(Note).where(Note.id == note_id, Note.user_id == user_id)
        ).first()
        if note is None:
            log.info("reprocess: note #%s is not owned by user #%s", note_id, user_id)
            return
        transcript = note.raw_transcript or ""
        rec = s.exec(
            select(Recording).where(
                Recording.id == note.recording_id, Recording.user_id == user_id,
            )
        ).first()
        start_rev = rec.note_rev if rec else 0
        mode = rec.mode.value if rec else "quicknote"
        language = (rec.language if rec and rec.language else "") or ""
        started_at = rec.started_at if rec else None
    if not transcript.strip():
        return

    fn = enrich_fn or llm.enrich
    pool = ThreadPoolExecutor(max_workers=1)
    future = pool.submit(fn, transcript, mode, language, recorded_at=started_at)
    try:
        try:
            result = future.result(timeout=timeout_s)
        except Exception as e:
            log.warning("reprocess note #%s left unchanged: %s", note_id, e)
            return
    finally:
        # shutdown(wait=True) would sit on a hung model and defeat timeout_s.
        pool.shutdown(wait=False, cancel_futures=True)

    if not isinstance(result, dict) or result.get("enrich_status") != "ok":
        status = result.get("enrich_status") if isinstance(result, dict) else None
        log.warning(
            "reprocess note #%s left unchanged: enrich_status=%s", note_id, status,
        )
        return

    with immediate_session_scope() as s:
        note = s.exec(
            select(Note).where(Note.id == note_id, Note.user_id == user_id)
        ).first()
        if note is None:
            log.info("reprocess: note #%s was deleted while enriching", note_id)
            return
        rec = s.exec(
            select(Recording).where(
                Recording.id == note.recording_id, Recording.user_id == user_id,
            )
        ).first()
        if (rec.note_rev if rec else 0) != start_rev:
            log.info("reprocess: dropping stale result for note #%s", note_id)
            return
        if not note.original_summary_saved:
            note.original_summary = note.summary
            note.original_cleaned_text = note.cleaned_text
            note.original_topics_json = note.topics_json
            note.original_open_json = note.open_json
            note.original_enrich_status = note.enrich_status
            note.original_summary_saved = True
        summary = result.get("summary")
        cleaned = result.get("cleaned_text")
        note.summary = summary if isinstance(summary, str) else ""
        note.cleaned_text = cleaned if isinstance(cleaned, str) else ""
        topics = result.get("topics") if isinstance(result.get("topics"), list) else []
        open_items = result.get("open") if isinstance(result.get("open"), list) else []
        note.topics_json = json.dumps(topics) if topics else ""
        note.open_json = json.dumps(open_items) if open_items else ""
        note.enrich_status = "ok"
        incoming_title = result.get("title")
        if not (note.title or "").strip() and isinstance(incoming_title, str):
            note.title = incoming_title
        note.updated_at = now()
        if rec is not None:
            rec.note_rev += 1
            s.add(rec)
        s.add(note)

        old_todos = s.exec(
            select(Todo).where(Todo.note_id == note.id, Todo.user_id == user_id)
        ).all()
        delete_todo_links(s, user_id, [td.id for td in old_todos if td.id is not None])
        for td in old_todos:
            s.delete(td)
        s.flush()
        created: list[tuple[int, str]] = []
        for t in result.get("todos") or []:
            if isinstance(t, str):
                row = Todo(user_id=user_id, note_id=note.id, text=t[:2000])
            elif isinstance(t, dict) and t.get("text"):
                due_date = t.get("due_date")
                row = Todo(
                    user_id=user_id, note_id=note.id, text=str(t["text"])[:2000],
                    owner=t.get("owner"), due_date=due_date,
                    due_from_transcript=due_date is not None,
                )
            else:
                continue
            s.add(row)
            s.flush()
            created.append((row.id, row.text))
        note_context = (note.title or "")[:500]

    _classify_created(user_id, created, note_context)


def _classify_created(user_id: int, created: list[tuple[int, str]], note_context: str) -> None:
    """Tag the to-dos this note just produced. Failure leaves them untagged.

    Runs after the note transaction commits, so a slow model does not hold
    the SQLite write lock, and a failure here cannot roll back the note.
    Standalone to-dos (no note) are never in `created`.
    """
    if not created:
        return
    try:
        categories = list_categories(user_id)
        assignments = llm.classify_todos_batch(
            [text for _, text in created],
            note_context or None,
            categories,
            timeout_s=10.0,
        )
    except Exception as e:
        log.warning("leaving new to-dos untagged: %s", e)
        return
    apply_links_if_untagged(user_id, list(zip((todo_id for todo_id, _ in created), assignments)))


def _fail(recording_id: int, user_id: int, message: str) -> None:
    with immediate_session_scope() as s:
        rec = s.exec(select(Recording).where(
            Recording.user_id == user_id, Recording.id == recording_id
        )).first()
        if rec is not None and rec.deleted_at is None:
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
