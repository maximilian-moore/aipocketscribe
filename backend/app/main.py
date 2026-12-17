"""
AI PocketScribe backend — API + dashboard host.

Runs end-to-end with NO API keys (engines default to "mock"); set
TRANSCRIBE_ENGINE=local for on-server Whisper, or "cloud" for OpenAI/Claude.

Every route below belongs to exactly one account. Device routes get theirs
from the pairing token, dashboard routes from the session cookie, and no query
against recording/note/todo runs without a user_id filter — that filter is the
only thing standing between two users' notes.
"""
from __future__ import annotations

import json
import logging
import re
import secrets
import threading
from datetime import datetime, timezone
from pathlib import Path

from fastapi import (
    FastAPI, Depends, HTTPException, UploadFile, File, Form,
    BackgroundTasks, Request, Response, Body,
)
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from sqlmodel import select

from .config import settings
from .db import (
    CATEGORY_CAP,
    CategoryError, CategoryNotFound, apply_links_if_untagged, categories_by_todo,
    create_category, delete_category, delete_todo_links, immediate_session_scope,
    init_db, list_categories, replace_todo_links, session_scope, update_category,
)
from .models import ApiKey, Device, Recording, Note, Todo, Mode, SyncStatus, User, now
from . import storage, auth, users, draft
from .engines import transcribe as stt
from .engines import llm
from .engines import enrich
from .pipeline import (
    process_recording, pending_recording_ids, reprocess_note_from_transcript,
    resume_unfinished,
)

logging.basicConfig(level=logging.INFO)
log = logging.getLogger("pocketscribe")

# No interactive API docs or schema: the server is reachable from the internet,
# and nothing (dashboard, app, MCP server) reads them. Keep them off.
app = FastAPI(
    title="AI PocketScribe", version="0.3.0",
    docs_url=None, redoc_url=None, openapi_url=None,
)

DASHBOARD_DIR = Path(__file__).resolve().parent.parent.parent / "dashboard"

# Initialize the schema at import time so it's ready under uvicorn, gunicorn,
# and the test client alike (startup events don't fire without a lifespan ctx).
init_db()
users.bootstrap()
log.info("AI PocketScribe up. transcribe=%s llm=%s", settings.transcribe_engine, settings.llm_engine)
if settings.transcribe_engine == "mock":
    log.warning(
        "TRANSCRIBE_ENGINE=mock is not doing real speech-to-text — every note will "
        "carry the same canned transcript regardless of what was recorded. Set "
        "TRANSCRIBE_ENGINE=local (see docs/LOCAL_WHISPER.md) or =cloud to transcribe "
        "actual audio."
    )


def _startup_work() -> None:
    # Load the local Whisper model before the backlog, so the first recording
    # of the run isn't also the one that waits for a multi-gigabyte download.
    stt.warmup_local()
    llm.warmup_local()
    llm.warmup_remote()
    resume_unfinished()


# In a background thread so neither the model load nor a backlog of unprocessed
# recordings delays the port binding (and with it the device's first sync).
threading.Thread(target=_startup_work, name="startup-work", daemon=True).start()


# --- health ------------------------------------------------------------------
@app.get("/health")
def health() -> dict:
    """Unauthenticated on purpose — this is what the container healthcheck and
    your uptime monitor poll. It reports configuration, never data."""
    return {
        "ok": True,
        "transcribe_engine": settings.transcribe_engine,
        "llm_engine": settings.llm_engine,
        "cloud_ready": {
            "transcribe": bool(settings.openai_api_key),
            "llm": llm.remote_available(),
        },
        "local_whisper_model": (
            settings.whisper_model if settings.transcribe_engine == "local" else None
        ),
        # The dashboard needs both: meetings need *any* provider (local or
        # remote), notes need a LOCAL one specifically — a remote key does
        # not enrich notes (PRD R1).
        "meeting_enrichment_available": llm.available(),
        "local_model_available": llm.local_available(),
        "meeting_local_max_chars": settings.meeting_local_max_chars,
    }


# =============================================================================
# DEVICE API (pairing-token auth)
# =============================================================================
@app.post("/ingest")
async def ingest(
    background: BackgroundTasks,
    chunk: UploadFile = File(...),
    device_id: str = Form(...),
    recording_uid: str = Form(...),
    mode: str = Form("quicknote"),
    seq: int = Form(0),
    final: bool = Form(False),
    audio_ext: str = Form("wav"),
    duration_s: int = Form(0),
    started_at: str | None = Form(None),
    checksum: str = Form(""),
    mock_transcript: str | None = Form(None),
    device: Device = Depends(auth.current_device),
) -> dict:
    """Accept a chunked audio upload (FR-B1). Idempotent on (uid, seq).
    On the final chunk: reassemble, create the Recording, enqueue processing.

    The recording lands in the account the pairing token belongs to — the
    device never says whose it is, and could not be believed if it did.
    """
    owner_id = device.user_id
    data = await chunk.read()
    # Serialize every chunk write with cancellation, including seq 0 arriving
    # after a cancel and a final write that hasn't created its Recording yet.
    with immediate_session_scope() as s:
        rec = _recording_by_uid(s, owner_id, recording_uid)
        if rec is not None and rec.upload_cancelled:
            raise HTTPException(status_code=410, detail="recording upload was cancelled")
        # seq 0 always means "start this recording from the beginning". Dropping
        # whatever was buffered before is what makes a restart safe: a previous
        # attempt at a different chunk size leaves a longer tail of parts behind,
        # and assemble() would concatenate those onto the end of the new upload.
        if seq == 0:
            storage.reset_chunks(owner_id, recording_uid)
        storage.save_chunk(owner_id, recording_uid, seq, data)

        if not final:
            return {"received": True, "recording_uid": recording_uid, "seq": seq, "final": False}

        audio = storage.assemble(owner_id, recording_uid, ext=audio_ext)
        # The phone uploads headerless PCM (MA-ADR-04). Nothing downstream can read
        # that: the transcription engines decode through ffmpeg or hand the file to
        # a hosted API, and /api/audio serves it as audio/wav. The header goes on
        # here, at the first moment the total length is known.
        audio = stt.wrap_pcm_as_wav(audio)
        if mock_transcript:  # lets the simulator inject known text for mock STT
            audio.with_suffix(audio.suffix + ".mock.txt").write_text(mock_transcript, encoding="utf-8")

        try:
            # sqlmodel>=0.0.50 rejects a naive started_at against the aware
            # values now() writes. A device clock with no offset is UTC.
            started = _aware(datetime.fromisoformat(started_at)) if started_at else now()
        except ValueError:
            started = now()

        if rec is None:
            rec = Recording(uid=recording_uid, user_id=owner_id)
        rec.device_id = device_id
        rec.mode = Mode(mode) if mode in Mode._value2member_map_ else Mode.quicknote
        rec.duration_s = duration_s
        rec.started_at = started
        rec.audio_path = str(audio)
        rec.checksum = checksum or None
        rec.status = SyncStatus.received
        # An upload under a deleted uid can only be a deliberate re-send: the
        # tombstone keeps the uid in /device/uids, so an unmodified recorder
        # never re-uploads one by itself. Take the new audio at its word.
        rec.deleted_at = None
        s.add(rec)
        s.flush()
        recording_id = rec.id

        dev = s.exec(select(Device).where(
            Device.user_id == owner_id, Device.id == device.id
        )).first()
        if dev is not None and dev.device_id != device_id:
            dev.device_id = device_id
            s.add(dev)

    # (Audio is kept until processed; retention pruning per KEEP_AUDIO is a Phase 2 job.)
    storage.cleanup_chunks(owner_id, recording_uid)
    background.add_task(process_recording, recording_id)
    return {"received": True, "recording_uid": recording_uid, "final": True, "status": "processing"}


def _recording_by_uid(s, user_id: int, uid: str) -> Recording | None:
    """The one lookup allowed to take a device-supplied uid — and it always
    takes the owning account alongside it."""
    return s.exec(
        select(Recording).where(Recording.user_id == user_id, Recording.uid == uid)
    ).first()


def _aware(dt: datetime | None) -> datetime | None:
    """Normalise to tz-aware UTC so naive+aware values can be compared/sorted."""
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _iso(dt: datetime | None) -> str | None:
    dt = _aware(dt)
    return dt.isoformat() if dt else None


def _recorded_at(note: Note, recording: Recording | None) -> datetime:
    """When the note was recorded, or when it was stored if no recording exists."""
    stamp = _aware(recording.started_at) if recording else _aware(note.created_at)
    return stamp or datetime.min.replace(tzinfo=timezone.utc)


@app.get("/device/state")
def device_state(device: Device = Depends(auth.current_device)) -> dict:
    """Payload the e-paper browses (FR-B5): counts, to-dos, notes, meetings."""
    limit = settings.device_list_limit
    owner_id = device.user_id
    with session_scope() as s:
        recs = s.exec(
            select(Recording)
            .where(Recording.user_id == owner_id, Recording.deleted_at.is_(None))
            .order_by(Recording.started_at.desc())
        ).all()
        notes_by_rec = {
            n.recording_id: n
            for n in s.exec(select(Note).where(Note.user_id == owner_id)).all()
        }
        open_todos = s.exec(
            select(Todo).where(Todo.user_id == owner_id, Todo.status == "open")
        ).all()

        def entry(r: Recording) -> dict:
            n = notes_by_rec.get(r.id)
            return {
                "uid": r.uid,
                "title": n.title if n else None,
                "category": n.category if n else None,
                "date": _iso(r.started_at),
                "duration_s": r.duration_s,
                "status": r.status.value,
            }

        notes = [entry(r) for r in recs if r.mode == Mode.quicknote][:limit]
        meetings = [entry(r) for r in recs if r.mode == Mode.meeting][:limit]
        processing = sum(1 for r in recs if r.status in (SyncStatus.received, SyncStatus.processing))
        done = sum(1 for r in recs if r.status == SyncStatus.done)
        last = max((_aware(r.processed_at or r.started_at) for r in recs), default=None)

        return {
            "counts": {
                "processing": processing, "done": done,
                "open_todos": len(open_todos),
                "notes": sum(1 for r in recs if r.mode == Mode.quicknote),
                "meetings": sum(1 for r in recs if r.mode == Mode.meeting),
            },
            "open_todos": [{"id": t.id, "text": t.text, "due": t.due} for t in open_todos[:limit]],
            "notes": notes,
            "meetings": meetings,
            "last_sync_at": _iso(last),
            "backend_ok": True,
        }


@app.get("/device/uids")
def device_uids(device: Device = Depends(auth.current_device)) -> dict:
    """All recording UIDs and statuses the server knows for this account.

    The device uses this as the source of truth — any local recording whose UID
    appears here is already on the server and does not need to be re-uploaded.
    UIDs that are NOT in this list are pending upload.

    Deleted recordings are therefore still listed, carrying `deleted: true`.
    Leaving one out would tell the recorder the server has never seen it, and
    the next sync would upload the audio again — undoing the delete.

    A deleted recording always reports `done`, whatever its row still says.
    Nothing will ever process it again, and the device only asks for the text
    of a recording it has been told is finished — so a note deleted while it
    happened to be `processing` would otherwise stay "processing" forever,
    never get its tombstone cached, and keep the device counting it as one
    still awaiting a transcript. That count is what turns the radio on for an
    idle sync, so the entry the delete was supposed to settle would instead
    wake the device for the rest of the card's life.

    `rev` is the note's revision: it changes whenever this recording's note
    content does — transcribed, re-run, edited in the dashboard, deleted. The
    device caches notes on its card and reads them with the radio off, so
    comparing this against the rev it stored is the only way it can tell that a
    note it already holds is no longer what the server has.
    """
    with session_scope() as s:
        recs = s.exec(
            select(Recording.uid, Recording.status,
                   Recording.deleted_at, Recording.note_rev)
            .where(Recording.user_id == device.user_id)
        ).all()
        return {"uids": [
            # `deleted` is only emitted when true — a small saving on a list
            # that carries every recording in the account. (It is not a buffer
            # constraint: ArduinoJson 7's DynamicJsonDocument size argument caps
            # nothing, as the firmware itself notes.)
            {"uid": r[0],
             "status": SyncStatus.done.value if r[2] else r[1].value,
             "rev": r[3],
             **({"deleted": True} if r[2] else {})}
            for r in recs
        ]}


@app.get("/device/uploads/{uid}")
def device_upload_progress(uid: str, device: Device = Depends(auth.current_device)) -> dict:
    """How much of an in-flight upload already arrived, so the device can resume.

    Without this a Wi-Fi drop 11 minutes into a 12-minute meeting costs the
    whole file: the recording only gets a database row on the final chunk, so
    from `/device/uids` it looks like nothing was ever sent.

    `next_seq` is the first chunk we do NOT have, counting from 0 and stopping
    at the first gap. `bytes` is the size of that contiguous run — the device
    checks it against its own chunk size before trusting the offset, because
    parts written by a different chunk size cannot be resumed onto.
    """
    owner_id = device.user_id
    with session_scope() as s:
        rec = _recording_by_uid(s, owner_id, uid)
        complete = rec is not None
    if complete:
        # Already assembled; the parts are long gone. Nothing to resume.
        return {"uid": uid, "next_seq": 0, "bytes": 0, "complete": True}
    next_seq, size = storage.chunk_progress(owner_id, uid)
    return {"uid": uid, "next_seq": next_seq, "bytes": size, "complete": False}


@app.delete("/device/uploads/{uid}")
def device_upload_discard(uid: str, device: Device = Depends(auth.current_device)) -> dict:
    """Drop chunks buffered under `uid`, for an upload that will never finish.

    Written for the app's connection check (MA-27), which proves `/ingest`
    works end to end by sending one real chunk to a throwaway uid. Without a
    way to take that chunk back, running the check would leave a few seconds of
    audio in `incoming/` on every run, for ever.

    **It refuses once a Recording exists for the uid.** An assembled recording
    has no chunks left to drop, so a request naming one is either confused or
    aimed at the wrong uid — and the one thing this must never become is a way
    to interfere with an upload that is genuinely in flight for a real
    recording. Chunks are per-account by construction: they live under
    `incoming/u<user_id>/`, so one account can never reach another's.
    """
    owner_id = device.user_id
    with immediate_session_scope() as s:
        if _recording_by_uid(s, owner_id, uid) is not None:
            raise HTTPException(status_code=409, detail="that recording is already stored")
        return {"uid": uid, "discarded": storage.discard_chunks(owner_id, uid)}


@app.get("/device/notes/{uid}")
def device_note(uid: str, device: Device = Depends(auth.current_device)) -> dict:
    """Full content of one item for on-device reading (FR-B9)."""
    owner_id = device.user_id
    with session_scope() as s:
        rec = _recording_by_uid(s, owner_id, uid)
        if rec is None:
            raise HTTPException(status_code=404, detail="unknown recording")
        if rec.deleted_at is not None:
            # Answered as a readable note rather than a 404 so the device can
            # cache it and stop asking. The alternative — an error, or a
            # not-ready status — leaves the recorder counting this recording as
            # still awaiting its transcript, which is what decides whether an
            # idle sync is worth turning the radio on for.
            return {
                # `done` for the same reason /device/uids says it: this is the
                # end of the road for the recording, whatever its row records
                # about the run that was interrupted by the delete.
                "uid": uid, "ready": True, "status": SyncStatus.done.value,
                "mode": rec.mode.value, "deleted": True, "rev": rec.note_rev,
                "title": "Deleted", "category": "",
                "cleaned_text": "This note was deleted in the dashboard.",
                "raw_transcript": "", "summary": "", "tags": [],
                "todos": [], "has_audio": False,
            }
        note = s.exec(
            select(Note).where(Note.user_id == owner_id, Note.recording_id == rec.id)
        ).first()
        if note is None:
            return {"uid": uid, "status": rec.status.value, "ready": False,
                    "rev": rec.note_rev}
        todos = s.exec(
            select(Todo).where(Todo.user_id == owner_id, Todo.note_id == note.id)
        ).all()
        return {
            "uid": uid, "ready": True, "status": rec.status.value, "mode": rec.mode.value,
            # Cached verbatim by the device alongside the text, and compared
            # against /device/uids on the next sync to spot a changed note.
            "rev": rec.note_rev,
            "title": note.title, "category": note.category,
            # A meeting stores no cleaned_text — _display_body renders its
            # topics (or the reason it has none) so the screen is never blank.
            "cleaned_text": _display_body(note), "raw_transcript": note.raw_transcript,
            "summary": note.summary, "tags": note.tags.split(",") if note.tags else [],
            "todos": [{"id": t.id, "text": t.text, "status": t.status} for t in todos],
            "has_audio": bool(rec.audio_path and Path(rec.audio_path).exists()),
        }


@app.get("/device/recordings/{uid}/audio")
def device_audio(uid: str, device: Device = Depends(auth.current_device)):
    """Stream original audio for on-device playback (FR-B10)."""
    return _audio_response(device.user_id, uid)


def _audio_response(user_id: int, uid: str):
    with session_scope() as s:
        rec = _recording_by_uid(s, user_id, uid)
        audio_path = rec.audio_path if rec and rec.deleted_at is None else None
    # The row already proved ownership; the path check also catches a row whose
    # audio_path was written before per-user directories existed.
    if not audio_path or not storage.owns(user_id, audio_path) or not Path(audio_path).exists():
        raise HTTPException(status_code=404, detail="no audio")
    return FileResponse(audio_path, media_type="audio/wav")


# =============================================================================
# AUTH / ACCOUNT
# =============================================================================
@app.post("/api/login")
def login(request: Request, response: Response, payload: dict = Body(...)) -> dict:
    key = auth.client_key(request)
    auth.check_login_rate(key)
    with session_scope() as s:
        user = users.authenticate(s, payload.get("email", ""), payload.get("password", ""))
        if user is None:
            auth.record_login_failure(key)
            raise HTTPException(status_code=401, detail="wrong email or password")
        profile = _profile(user)
        auth.set_session_cookie(response, user)
    auth.clear_login_failures(key)
    return {"ok": True, "user": profile}


@app.post("/api/register")
def register(request: Request, response: Response, payload: dict = Body(...)) -> dict:
    """Self-service sign-up. Disabled unless ALLOW_REGISTRATION=true."""
    if not settings.allow_registration:
        raise HTTPException(status_code=403, detail="registration is disabled on this server")
    key = auth.client_key(request)
    auth.check_login_rate(key)
    # Count every attempt, not just failures: the throttle is here to cap how
    # fast one client can mint accounts, and a *successful* sign-up is exactly
    # the thing being capped.
    auth.record_login_failure(key)
    with session_scope() as s:
        try:
            user = users.create_user(
                s, payload.get("email", ""), payload.get("password", ""),
                display_name=payload.get("display_name", ""),
            )
        except users.UserError as e:
            raise HTTPException(status_code=400, detail=str(e))
        profile = _profile(user)
        auth.set_session_cookie(response, user)
    return {"ok": True, "user": profile}


@app.post("/api/logout")
def logout(response: Response) -> dict:
    auth.clear_session_cookie(response)
    return {"ok": True}


@app.get("/api/session")
def session_info(request: Request) -> dict:
    """Who am I? Deliberately 200-with-false rather than 401 — the dashboard
    calls this on boot to decide which screen to draw."""
    user = auth.optional_user(request)
    return {
        "authenticated": user is not None,
        "user": _profile(user) if user else None,
        "registration_open": settings.allow_registration,
        "transcribe_engine": stt.effective_engine(),
        "llm_engine": llm.effective_provider() or "mock",
        # Mirrors /health's two fields — the dashboard's account panel reads
        # session, not health, for the same reason transcribe/llm_engine are
        # already duplicated here.
        "meeting_enrichment_available": llm.available(),
        "local_model_available": llm.local_available(),
        # So the dashboard can name the limit in the "too long" notice rather
        # than hardcoding a number that would drift from config.py.
        "meeting_local_max_chars": settings.meeting_local_max_chars,
    }


@app.post("/api/account/password")
def change_password(
    response: Response, payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    with session_scope() as s:
        fresh = s.get(User, user.id)
        if fresh is None:      # deleted between authenticating and here
            raise HTTPException(status_code=401, detail="login required")
        if users.authenticate(s, fresh.email, payload.get("current_password", "")) is None:
            raise HTTPException(status_code=403, detail="current password is wrong")
        try:
            users.set_password(s, fresh, payload.get("new_password", ""))
        except users.UserError as e:
            raise HTTPException(status_code=400, detail=str(e))
        s.flush()
        # set_password bumped token_version, so every other browser is now
        # signed out. Re-issue this one so you aren't logged out mid-change.
        auth.set_session_cookie(response, fresh)
    return {"ok": True}


def _profile(user: User) -> dict:
    return {
        "id": user.id, "email": user.email, "display_name": user.display_name,
        "is_admin": user.is_admin,
    }


# =============================================================================
# DEVICE PAIRING (own account)
# =============================================================================
@app.get("/api/devices")
def api_devices(user: User = Depends(auth.current_user)) -> list[dict]:
    with session_scope() as s:
        devices = s.exec(
            select(Device).where(Device.user_id == user.id).order_by(Device.created_at.desc())
        ).all()
        recordings = s.exec(select(Recording).where(Recording.user_id == user.id)).all()
        out = []
        for d in devices:
            # Only what the server can prove from requests it has actually
            # received (PRD §6.4) — recordings this pairing's device_id ingested.
            ingested = sum(1 for r in recordings if d.device_id and r.device_id == d.device_id)
            out.append({
                "id": d.id, "name": d.name, "token_prefix": d.token_prefix,
                "device_id": d.device_id, "revoked": d.revoked,
                "last_seen_at": _iso(d.last_seen_at), "created_at": _iso(d.created_at),
                "recordings_ingested": ingested,
            })
        return out


@app.post("/api/devices")
def api_device_create(
    payload: dict = Body(default={}), user: User = Depends(auth.current_user)
) -> dict:
    """Mint a pairing token. The plaintext comes back exactly once — type it
    into the device's captive portal now, because it is not recoverable."""
    with session_scope() as s:
        owner = s.get(User, user.id)
        if owner is None:      # deleted between authenticating and here
            raise HTTPException(status_code=401, detail="login required")
        device, token = users.create_device(s, owner, payload.get("name", "AI PocketScribe"))
        return {"ok": True, "id": device.id, "name": device.name, "token": token}


@app.patch("/api/devices/{device_id}")
def api_device_rename(
    device_id: int, payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    with session_scope() as s:
        device = s.get(Device, device_id)
        if device is None or device.user_id != user.id:
            raise HTTPException(status_code=404, detail="not found")
        name = str(payload.get("name", "")).strip()[:60]
        if not name:
            raise HTTPException(status_code=400, detail="name cannot be empty")
        device.name = name
        s.add(device)
        s.flush()
        return {"ok": True, "id": device.id, "name": device.name}


@app.delete("/api/devices/{device_id}")
def api_device_revoke(device_id: int, user: User = Depends(auth.current_user)) -> dict:
    with session_scope() as s:
        device = s.get(Device, device_id)
        if device is None or device.user_id != user.id:
            raise HTTPException(status_code=404, detail="not found")
        s.delete(device)
    return {"ok": True}


# =============================================================================
# API KEYS (MCP & AI Agents)
# =============================================================================
@app.get("/api/keys")
def api_keys(user: User = Depends(auth.current_user)) -> list[dict]:
    with session_scope() as s:
        keys = s.exec(
            select(ApiKey).where(ApiKey.user_id == user.id).order_by(ApiKey.created_at.desc())
        ).all()
        return [
            {
                "id": k.id,
                "name": k.name,
                "key_prefix": k.key_prefix,
                "revoked": k.revoked,
                "last_used_at": _iso(k.last_used_at),
                "created_at": _iso(k.created_at),
            }
            for k in keys
        ]


@app.post("/api/keys")
def api_key_create(
    payload: dict = Body(default={}), user: User = Depends(auth.current_user)
) -> dict:
    """Mint an API key for MCP clients / AI agents.
    The plaintext token comes back exactly once."""
    with session_scope() as s:
        owner = s.get(User, user.id)
        if owner is None:
            raise HTTPException(status_code=401, detail="login required")
        name = str(payload.get("name", "AI Agent / MCP")).strip()[:60]
        key_record, raw_key = users.create_api_key(s, owner, name=name)
        return {
            "ok": True,
            "id": key_record.id,
            "name": key_record.name,
            "key_prefix": key_record.key_prefix,
            "key": raw_key,
        }


@app.delete("/api/keys/{key_id}")
def api_key_revoke(
    key_id: int, permanent: bool = False, user: User = Depends(auth.current_user)
) -> dict:
    """Revoke or permanently delete an API key."""
    with session_scope() as s:
        k = s.get(ApiKey, key_id)
        if k is None or k.user_id != user.id:
            raise HTTPException(status_code=404, detail="not found")
        if permanent or k.revoked:
            s.delete(k)
            return {"ok": True, "id": key_id, "deleted": True}
        k.revoked = True
        s.add(k)
        s.flush()
    return {"ok": True, "id": key_id, "revoked": True}



# =============================================================================
# ADMIN — user management
# =============================================================================
@app.get("/api/admin/users")
def admin_list_users(_: User = Depends(auth.current_admin)) -> list[dict]:
    with session_scope() as s:
        out = []
        for u in s.exec(select(User).order_by(User.created_at)).all():
            notes = len(s.exec(select(Note).where(Note.user_id == u.id)).all())
            out.append({
                **_profile(u), "is_active": u.is_active,
                "created_at": _iso(u.created_at), "last_login_at": _iso(u.last_login_at),
                "notes": notes,
            })
        return out


@app.post("/api/admin/users")
def admin_create_user(payload: dict = Body(...), _: User = Depends(auth.current_admin)) -> dict:
    with session_scope() as s:
        try:
            user = users.create_user(
                s, payload.get("email", ""), payload.get("password", ""),
                is_admin=bool(payload.get("is_admin")),
                display_name=payload.get("display_name", ""),
            )
        except users.UserError as e:
            raise HTTPException(status_code=400, detail=str(e))
        return {"ok": True, "user": _profile(user)}


@app.patch("/api/admin/users/{user_id}")
def admin_update_user(
    user_id: int, payload: dict = Body(...), admin: User = Depends(auth.current_admin)
) -> dict:
    with session_scope() as s:
        target = s.get(User, user_id)
        if target is None:
            raise HTTPException(status_code=404, detail="not found")

        if "is_admin" in payload:
            new_admin = bool(payload["is_admin"])
            if not new_admin and users.is_last_usable_admin(s, target):
                raise HTTPException(status_code=400, detail="that is the last admin")
            target.is_admin = new_admin
        if "is_active" in payload:
            active = bool(payload["is_active"])
            if not active and users.is_last_usable_admin(s, target):
                raise HTTPException(status_code=400, detail="that is the last admin")
            if target.is_active and not active:
                target.token_version += 1   # kick their browsers out immediately
            target.is_active = active
        if payload.get("password"):
            try:
                users.set_password(s, target, payload["password"])
            except users.UserError as e:
                raise HTTPException(status_code=400, detail=str(e))
        if "display_name" in payload:
            target.display_name = str(payload["display_name"]).strip()[:80]

        s.add(target)
        s.flush()
        return {"ok": True, "user": _profile(target)}


@app.delete("/api/admin/users/{user_id}")
def admin_delete_user(user_id: int, admin: User = Depends(auth.current_admin)) -> dict:
    """Delete an account and every note, to-do, recording and audio file in it."""
    if user_id == admin.id:
        raise HTTPException(status_code=400, detail="you cannot delete your own account")
    with session_scope() as s:
        target = s.get(User, user_id)
        if target is None:
            raise HTTPException(status_code=404, detail="not found")
        if users.is_last_usable_admin(s, target):
            raise HTTPException(status_code=400, detail="that is the last admin")
        users.delete_user(s, target)
    # Only once the rows are actually gone: a failed commit above must not
    # leave surviving rows pointing at audio that has been deleted.
    storage.delete_user_data(user_id)
    # The in-memory draft cache holds real speech and is not a database row, so
    # nothing above touches it. It has to go too — User.id is a plain rowid
    # alias with no AUTOINCREMENT, so this id will be handed to somebody else.
    draft.discard_user(user_id)
    return {"ok": True}


# =============================================================================
# DASHBOARD API (session-cookie auth, scoped to the signed-in account)
# =============================================================================
@app.get("/api/notes")
def api_notes(
    q: str | None = None,
    mode: str = "all",
    tag: str | None = None,
    has_open_todos: bool = False,
    sort: str = "newest",
    user: User = Depends(auth.current_user),
) -> list[dict]:
    with session_scope() as s:
        recs = {
            r.id: r for r in s.exec(select(Recording).where(Recording.user_id == user.id)).all()
        }
        notes = list(s.exec(select(Note).where(Note.user_id == user.id)).all())
        # Recording time, not upload time, so an offline note lands on the day
        # it was spoken. unread_first below is a stable partition of this order.
        notes.sort(
            key=lambda n: _recorded_at(n, recs.get(n.recording_id)),
            reverse=True,
        )
        # One query for every to-do this user has, reused below for both the
        # open count and the search text — a per-note query in the loop would
        # be one extra SELECT per note (N+1) on every search request.
        open_counts: dict[int, int] = {}
        todo_text_by_note: dict[int, str] = {}
        for t in s.exec(select(Todo).where(Todo.user_id == user.id)).all():
            if t.note_id is not None:
                if t.status == "open":
                    open_counts[t.note_id] = open_counts.get(t.note_id, 0) + 1
                todo_text_by_note[t.note_id] = todo_text_by_note.get(t.note_id, "") + " " + t.text

        out = []
        for n in notes:
            r = recs.get(n.recording_id)
            note_mode = r.mode.value if r else "quicknote"
            if mode in ("note", "quicknote") and note_mode != "quicknote":
                continue
            if mode == "meeting" and note_mode != "meeting":
                continue

            tags = [t for t in n.tags.split(",") if t]
            if tag and tag.lower() not in tags:
                continue

            open_count = open_counts.get(n.id, 0)
            if has_open_todos and open_count == 0:
                continue

            # Search covers the transcript and action items, not just the
            # title/category/tags — a spoken detail should be findable even
            # when the AI's title didn't mention it.
            if q:
                todo_text = todo_text_by_note.get(n.id, "")
                hay = (
                    f"{n.title} {n.category} {n.tags} {n.cleaned_text} "
                    f"{n.summary} {n.raw_transcript} {todo_text}"
                ).lower()
                if q.lower() not in hay:
                    continue

            out.append({
                "id": n.id, "uid": n.uid, "title": n.title, "category": n.category,
                "tags": tags,
                "mode": note_mode,
                "date": _iso(r.started_at if r else n.created_at),
                "duration_seconds": r.duration_s if r else 0,
                "has_summary": bool(n.summary),
                "enrich_status": n.enrich_status or "ok",
                "unread": n.read_at is None,
                "open_todo_count": open_count,
                "snippet": _display_body(n)[:180],
            })

        if sort == "unread_first":
            # Stable partition: unread first, recording-time order kept in each group.
            out.sort(key=lambda c: not c["unread"])
        return out


@app.get("/api/notes/{note_id}")
def api_note(note_id: int, user: User = Depends(auth.current_user)) -> dict:
    with session_scope() as s:
        return _note_detail(s, user.id, _own_note(s, user.id, note_id))


def _json_list(raw: str) -> list:
    """Stored JSON text -> list. Blank or corrupt reads as empty: a note is
    still worth showing when its topic blob is unreadable, not worth a 500."""
    if not raw:
        return []
    try:
        val = json.loads(raw)
    except ValueError:
        log.warning("unreadable JSON column, treating as empty")
        return []
    return val if isinstance(val, list) else []


# What to show instead of a summary when there is none. The device screen and
# the library card both render a single body string, so a meeting with no
# cleaned_text would otherwise be a blank note with no hint as to why.
_BLOCKED_BODY = {
    enrich.ENRICH_NO_ENGINE: "No meeting summary — no AI model is configured.",
    enrich.ENRICH_FAILED: "Summarising this meeting failed. The transcript was kept.",
    enrich.ENRICH_TOO_LONG: (
        "This meeting is too long to summarise with the local model. "
        "Configure a cloud provider to summarise meetings this long. "
        "The transcript was kept in full."),
}


def _meeting_body(n: Note) -> str:
    """A meeting's stored topics/open items flattened to plain text.

    Meetings keep their content as structured topics/decisions/open items and
    leave cleaned_text empty (PRD R1a). The dashboard drawer renders that
    structure, but the device screen and the library card take a plain body
    string — so without this they show an empty meeting. Plain text, not
    markup: the e-paper renderer draws a wrapped string.
    """
    parts: list[str] = []
    for t in _json_list(n.topics_json):
        if not isinstance(t, dict):
            continue
        headline = str(t.get("headline") or "").strip()
        discussion = str(t.get("discussion") or "").strip()
        if headline:
            parts.append(headline)
        if discussion:
            parts.append(discussion)
        parts += [f"- {d}" for d in (t.get("decisions") or [])
                  if isinstance(d, str) and d.strip()]
    open_items = [o for o in _json_list(n.open_json) if isinstance(o, str) and o.strip()]
    if open_items:
        parts.append("Open:")
        parts += [f"- {o}" for o in open_items]
    return "\n".join(parts)


def _display_body(n: Note) -> str:
    """The note body for a caller that can only show one string: the cleaned
    text if there is one, else a meeting's topics, else why there is neither."""
    return (n.cleaned_text
            or _meeting_body(n)
            or _BLOCKED_BODY.get(n.enrich_status or "ok", ""))


def _can_restore_summary(n: Note) -> bool:
    if not n.original_summary_saved:
        return False
    return bool(
        n.summary != (n.original_summary or "")
        or n.cleaned_text != (n.original_cleaned_text or "")
        or n.topics_json != (n.original_topics_json or "")
        or n.open_json != (n.original_open_json or "")
        or (n.enrich_status or "ok") != (n.original_enrich_status or "ok")
    )


def _note_detail(s, user_id: int, n: Note) -> dict:
    r = _own_recording(s, user_id, n.recording_id)
    todos = s.exec(select(Todo).where(Todo.user_id == user_id, Todo.note_id == n.id)).all()
    return {
        "id": n.id, "uid": n.uid, "title": n.title, "category": n.category,
        "tags": n.tags.split(",") if n.tags else [],
        "cleaned_text": n.cleaned_text, "raw_transcript": n.raw_transcript,
        "summary": n.summary,
        "topics": _json_list(n.topics_json),
        "open": _json_list(n.open_json),
        "enrich_status": n.enrich_status or "ok",
        "mode": r.mode.value if r else "quicknote",
        "language": r.language if r else None,
        "duration_s": r.duration_s if r else 0,
        "date": _iso(r.started_at if r else n.created_at),
        "has_audio": bool(r and r.audio_path and Path(r.audio_path).exists()),
        # So the dashboard can warn that re-running the AI throws hand edits away.
        "edited": n.edited_at is not None,
        "edited_at": _iso(n.edited_at),
        "note_rev": r.note_rev if r else 0,
        "can_restore_original_transcript": (
            n.original_raw_transcript is not None
            and n.raw_transcript != n.original_raw_transcript
        ),
        "can_restore_original_summary": _can_restore_summary(n),
        "unread": n.read_at is None,
        "todos": [{
            "id": t.id, "text": t.text, "owner": t.owner, "status": t.status,
            "due_date": t.due_date, "due_from_transcript": t.due_from_transcript,
        } for t in todos],
    }


@app.post("/api/notes/{note_id}/read")
def api_note_mark_read(note_id: int, user: User = Depends(auth.current_user)) -> dict:
    """Opening the note detail marks it read. Idempotent — a second call on an
    already-read note is a no-op, not an error."""
    with session_scope() as s:
        n = _own_note(s, user.id, note_id)
        if n.read_at is None:
            n.read_at = now()
            s.add(n)
        return {"ok": True, "read_at": _iso(n.read_at)}


@app.post("/api/notes/read-all")
def api_notes_read_all(user: User = Depends(auth.current_user)) -> dict:
    with session_scope() as s:
        unread = s.exec(
            select(Note).where(Note.user_id == user.id, Note.read_at.is_(None))
        ).all()
        stamp = now()
        for n in unread:
            n.read_at = stamp
            s.add(n)
        return {"ok": True, "count": len(unread)}


@app.get("/api/tags")
def api_tags(user: User = Depends(auth.current_user)) -> list[dict]:
    """Every tag this user has, ordered by how often it's used — drives the
    autocomplete when editing a note's tags."""
    with session_scope() as s:
        notes = s.exec(select(Note).where(Note.user_id == user.id)).all()
        counts: dict[str, int] = {}
        for n in notes:
            for t in n.tags.split(","):
                if t:
                    counts[t] = counts.get(t, 0) + 1
        return sorted(
            ({"tag": t, "count": c} for t, c in counts.items()),
            key=lambda row: (-row["count"], row["tag"]),
        )


def _own_note(s, user_id: int, note_id: int) -> Note:
    """Fetch a note by id *and* owner. Someone else's note is a 404, not a
    403 — there is no reason to confirm to a stranger that it exists."""
    n = s.exec(
        select(Note).where(Note.id == note_id, Note.user_id == user_id)
    ).first()
    if n is None:
        raise HTTPException(status_code=404, detail="not found")
    return n


def _own_recording(s, user_id: int, recording_id: int) -> Recording | None:
    """The recording behind a note, only if this account owns it.

    A bare ``s.get`` would hand back another account's row when the ids
    happen to match. No owned row means the note is treated as a quick note
    with ``note_rev`` 0 — the caller does not learn that a foreign recording
    exists.
    """
    return s.exec(
        select(Recording).where(
            Recording.id == recording_id, Recording.user_id == user_id,
        )
    ).first()


def _parse_expected_rev(payload: dict) -> int | None:
    """Omitted or null keeps last-write-wins. Anything else must be a
    non-negative int. ``bool`` is an ``int`` in Python, so it is rejected."""
    if "expected_rev" not in payload or payload["expected_rev"] is None:
        return None
    value = payload["expected_rev"]
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise HTTPException(
            status_code=400, detail="expected_rev must be a non-negative integer",
        )
    return value


def _conflict(s, user_id: int, n: Note) -> JSONResponse:
    return JSONResponse(
        status_code=409,
        content={
            "detail": "This note was updated on another device.",
            "current": _note_detail(s, user_id, n),
        },
    )


def _capture_transcript_original(n: Note) -> None:
    if n.original_raw_transcript is None:
        n.original_raw_transcript = n.raw_transcript


def _capture_summary_original(n: Note) -> None:
    if n.original_summary_saved:
        return
    n.original_summary = n.summary
    n.original_cleaned_text = n.cleaned_text
    n.original_topics_json = n.topics_json
    n.original_open_json = n.open_json
    n.original_enrich_status = n.enrich_status
    n.original_summary_saved = True


# What a person is allowed to rewrite by hand, and how much of it we keep.
# The transcript is editable too: it is the record of what was said, and the
# whole reason to correct it is that speech-to-text got a name or a number
# wrong. The caps are there so one request cannot write an unbounded blob.
_EDITABLE_TEXT = {
    "title": 200, "category": 80,
    "cleaned_text": 200_000, "raw_transcript": 200_000, "summary": 50_000,
}
_MAX_TAGS, _MAX_TAG_LEN = 12, 32
_TAG_WS = re.compile(r"\s+")
_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def _normalise_tag(raw: str) -> str:
    """#Work, ' work ' and WORK all become 'work' (PRD §3.2): drop a leading
    '#', lowercase, trim, and collapse inner whitespace to a single '-'."""
    t = raw.strip().lstrip("#").strip().lower()
    return _TAG_WS.sub("-", t)[:_MAX_TAG_LEN]


@app.patch("/api/notes/{note_id}")
def api_note_update(
    note_id: int, payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    """Edit a note by hand (title, category, tags, and the text itself).

    Only the fields present in the body change, so the dashboard can send one
    of them or all of them. Returns the note in the same shape as GET, which is
    what the drawer re-renders itself from.

    ``expected_rev`` omitted or null is last-write-wins. A stale rev is a 409
    and writes nothing. A no-op (the same text sent back) does not bump
    ``note_rev``, stamp ``edited_at``, or capture originals.
    """
    with immediate_session_scope() as s:
        n = _own_note(s, user.id, note_id)
        # Two different questions, and conflating them costs real work. `present`
        # is "did the caller send anything editable" — an empty body is a bad
        # request. `changed` is "is anything actually different", and only that
        # earns a new revision: the drawer PATCHes all six fields every time you
        # press Save, so treating presence as a change meant re-opening a note
        # and pressing Save re-marked it hand-edited and made every paired
        # device re-download a byte-identical note (and stay awake an extra idle
        # period to do it).
        present = False
        updates: dict[str, str] = {}

        for field, cap in _EDITABLE_TEXT.items():
            if field not in payload:
                continue
            value = payload[field]
            if not isinstance(value, str):
                raise HTTPException(status_code=400, detail=f"{field} must be text")
            present = True
            updates[field] = value.strip()[:cap]

        tags_value = None
        if "tags" in payload:
            tags = payload["tags"]
            if isinstance(tags, str):        # "a, b, c" is as valid as ["a","b","c"]
                tags = tags.split(",")
            if not isinstance(tags, list):
                raise HTTPException(status_code=400, detail="tags must be a list or a comma-separated string")
            present = True
            cleaned: list[str] = []
            for raw in tags:
                t = _normalise_tag(str(raw))
                if t and t not in cleaned:      # duplicates within a note are silently ignored
                    cleaned.append(t)
            if len(cleaned) > _MAX_TAGS:
                raise HTTPException(
                    status_code=422, detail=f"a note can carry at most {_MAX_TAGS} tags"
                )
            tags_value = ",".join(cleaned)

        if not present:
            raise HTTPException(status_code=400, detail="nothing to change")

        expected = _parse_expected_rev(payload)
        rec = _own_recording(s, user.id, n.recording_id)
        current_rev = rec.note_rev if rec else 0
        if expected is not None and expected != current_rev:
            return _conflict(s, user.id, n)

        changed = False
        if "raw_transcript" in updates and n.raw_transcript != updates["raw_transcript"]:
            _capture_transcript_original(n)
        summary_changing = (
            ("summary" in updates and n.summary != updates["summary"])
            or ("cleaned_text" in updates and n.cleaned_text != updates["cleaned_text"])
        )
        if summary_changing:
            _capture_summary_original(n)

        for field, value in updates.items():
            if getattr(n, field) != value:
                setattr(n, field, value)
                changed = True
        if tags_value is not None and n.tags != tags_value:
            n.tags = tags_value
            changed = True

        if changed:
            n.updated_at = n.edited_at = now()
            s.add(n)

            # Tell the recorder its cached copy is out of date. Without this an
            # edit made in the dashboard never reaches a device that already
            # synced the note — it would go on showing the AI's version for the
            # life of the card.
            if rec is not None:
                rec.note_rev += 1
                s.add(rec)

        s.flush()
        return _note_detail(s, user.id, n)


def _delete_note_and_todos(s, user_id: int, note: Note) -> None:
    doomed = s.exec(
        select(Todo).where(Todo.user_id == user_id, Todo.note_id == note.id)
    ).all()
    delete_todo_links(s, user_id, [t.id for t in doomed if t.id is not None])
    for todo in doomed:
        s.delete(todo)
    s.delete(note)


@app.delete("/api/notes/{note_id}")
def api_note_delete(note_id: int, user: User = Depends(auth.current_user)) -> dict:
    """Delete a note, its to-dos, and the audio it was made from.

    The Recording row is kept as a tombstone rather than deleted — see
    Recording.deleted_at. Without it the recorder would see the uid missing
    from /device/uids, conclude the server never got that recording, and upload
    the audio again on the next sync.
    """
    with session_scope() as s:
        n = _own_note(s, user.id, note_id)
        uid = n.uid
        _delete_note_and_todos(s, user.id, n)

        audio_path = None
        rec = _own_recording(s, user.id, n.recording_id)
        if rec is not None:
            audio_path = rec.audio_path
            rec.deleted_at = now()
            rec.note_rev += 1        # the cached copy is now a tombstone
            # audio_path is deliberately left alone. deleted_at is already what
            # stops the file being served or re-processed, and if the unlink
            # below is refused (a row whose absolute path predates a moved
            # DATA_DIR) then blanking it would strand the file with nothing
            # left pointing at it.
            s.add(rec)

    # Only after the transaction commits, for the same reason as deleting an
    # account: a rollback here must not leave a surviving row pointing at audio
    # that is already gone.
    if audio_path:
        storage.delete_audio(user.id, audio_path)
    log.info("user #%s deleted note #%s (%s)", user.id, note_id, uid)
    return {"ok": True, "uid": uid}


@app.post("/api/notes/{note_id}/reprocess")
def api_reprocess(
    note_id: int, background: BackgroundTasks, user: User = Depends(auth.current_user)
) -> dict:
    """Re-run AI. A non-empty transcript is enriched as it stands now, so a
    name the user corrected is not overwritten by Whisper. Empty transcript
    with audio on disk falls back to the full transcribe path."""
    with session_scope() as s:
        n = _own_note(s, user.id, note_id)
        recording_id, uid = n.recording_id, n.uid
        transcript = n.raw_transcript or ""
        rec = _own_recording(s, user.id, n.recording_id)
        has_audio = bool(rec and rec.audio_path and Path(rec.audio_path).exists())
    if transcript.strip():
        background.add_task(reprocess_note_from_transcript, user.id, note_id)
        return {"ok": True, "uid": uid}
    if has_audio:
        background.add_task(process_recording, recording_id)
        return {"ok": True, "uid": uid}
    raise HTTPException(status_code=400, detail="No transcript or audio to re-run.")


@app.post("/api/notes/{note_id}/restore-original")
def api_note_restore_original(
    note_id: int, payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    """Put back the original transcript or the original AI summary.

    Only the requested side changes. To-dos are left alone. A stale
    ``expected_rev`` is a 409 and writes nothing.
    """
    target = payload.get("target")
    if target not in ("transcript", "summary"):
        raise HTTPException(
            status_code=400, detail="target must be transcript or summary",
        )
    with immediate_session_scope() as s:
        n = _own_note(s, user.id, note_id)
        expected = _parse_expected_rev(payload)
        rec = _own_recording(s, user.id, n.recording_id)
        current_rev = rec.note_rev if rec else 0
        if expected is not None and expected != current_rev:
            return _conflict(s, user.id, n)
        changed = False
        if target == "transcript":
            if n.original_raw_transcript is None:
                raise HTTPException(
                    status_code=400, detail="No original transcript to restore.",
                )
            if n.raw_transcript != n.original_raw_transcript:
                n.raw_transcript = n.original_raw_transcript
                changed = True
        else:
            if not n.original_summary_saved:
                raise HTTPException(
                    status_code=400, detail="No original summary to restore.",
                )
            restored = {
                "summary": n.original_summary or "",
                "cleaned_text": n.original_cleaned_text or "",
                "topics_json": n.original_topics_json or "",
                "open_json": n.original_open_json or "",
                "enrich_status": n.original_enrich_status or "ok",
            }
            for field, value in restored.items():
                if getattr(n, field) != value:
                    setattr(n, field, value)
                    changed = True
        if changed:
            n.updated_at = n.edited_at = now()
            s.add(n)
            if rec is not None:
                rec.note_rev += 1
                s.add(rec)
        s.flush()
        return _note_detail(s, user.id, n)


@app.post("/api/notes")
def api_note_create(
    payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    """Create a new text note directly (e.g. from an AI agent or scratchpad)."""
    title = str(payload.get("title", "Untitled Note")).strip()[:200]
    cleaned_text = str(payload.get("cleaned_text") or payload.get("text") or "").strip()
    category = str(payload.get("category", "note")).strip()[:80]
    raw_tags = payload.get("tags", "")
    if isinstance(raw_tags, list):
        tag_list = [_normalise_tag(t) for t in raw_tags if t][:_MAX_TAGS]
        tags = ",".join(tag_list)
    elif isinstance(raw_tags, str) and raw_tags:
        tag_list = [_normalise_tag(t) for t in raw_tags.split(",") if t.strip()][:_MAX_TAGS]
        tags = ",".join(tag_list)
    else:
        tags = ""

    uid = f"note-{secrets.token_hex(8)}"
    with session_scope() as s:
        rec = Recording(
            user_id=user.id,
            uid=uid,
            mode=Mode.quicknote,
            status=SyncStatus.done,
            duration_s=0,
            note_rev=1,
        )
        s.add(rec)
        s.flush()

        n = Note(
            user_id=user.id,
            recording_id=rec.id,
            uid=uid,
            title=title or "Untitled Note",
            category=category or "note",
            cleaned_text=cleaned_text,
            raw_transcript=cleaned_text,
            tags=tags,
            summary=str(payload.get("summary", "")).strip()[:50000],
            enrich_status="ok",
        )
        s.add(n)
        s.flush()
        return _note_detail(s, user.id, n)


@app.get("/api/recordings")
def api_recordings(user: User = Depends(auth.current_user)) -> list[dict]:
    """Every uploaded recording and what became of it.

    This is the view that answers "I recorded 15 things, where are they?" — it
    lists each one individually with its processing status and, for the ones
    that failed, why.
    """
    with session_scope() as s:
        recs = s.exec(
            select(Recording)
            .where(Recording.user_id == user.id, Recording.deleted_at.is_(None))
            .order_by(Recording.started_at.desc())
        ).all()
        notes_by_rec = {
            n.recording_id: n
            for n in s.exec(select(Note).where(Note.user_id == user.id)).all()
        }
        out = []
        for r in recs:
            n = notes_by_rec.get(r.id)
            path = Path(r.audio_path) if r.audio_path else None
            out.append({
                "uid": r.uid, "mode": r.mode.value, "status": r.status.value,
                "duration_s": r.duration_s, "date": _iso(r.started_at),
                "processed_at": _iso(r.processed_at), "error": r.error,
                "audio_bytes": path.stat().st_size if path and path.exists() else 0,
                "note_id": n.id if n else None,
                "title": n.title if n else None,
            })
        return out


@app.delete("/api/recordings/{uid}/upload")
def api_cancel_upload(uid: str, account_id: int, user: User = Depends(auth.current_user)) -> dict:
    """Cancel a phone recording, even if its final chunk or note arrived first."""
    if account_id != user.id:
        raise HTTPException(status_code=409, detail="different signed-in account")
    if not re.fullmatch(r"ph-[a-z0-9]{1,61}", uid):
        raise HTTPException(status_code=400, detail="invalid phone recording UID")

    with immediate_session_scope() as s:
        rec = _recording_by_uid(s, user.id, uid)
        if rec is None:
            rec = Recording(uid=uid, user_id=user.id)
        elif not rec.upload_cancelled:
            notes = s.exec(
                select(Note).where(Note.user_id == user.id, Note.recording_id == rec.id)
            ).all()
            for note in notes:
                _delete_note_and_todos(s, user.id, note)
        if not rec.upload_cancelled:
            rec.deleted_at = now()
            rec.note_rev += 1
            rec.upload_cancelled = True
            s.add(rec)
        audio_path = rec.audio_path

    # Commit the tombstone first so a cleanup failure cannot reopen the UID.
    # A previous final request may have stopped between writing PCM/WAV and
    # committing its Recording, so cover both phone formats even without a row.
    draft.discard(user.id, uid)
    paths = {storage.user_audio_dir(user.id) / f"{uid}.{ext}" for ext in ("pcm", "wav")}
    if audio_path:
        paths.add(Path(audio_path))
    paths.update(path.with_suffix(path.suffix + ".mock.txt") for path in tuple(paths))
    try:
        storage.discard_chunks(user.id, uid, strict=True)
        removed = [storage.delete_audio(user.id, path) for path in paths]
    except OSError as exc:
        raise HTTPException(status_code=503, detail="recording cleanup will need a retry") from exc
    if not all(removed):
        raise HTTPException(status_code=503, detail="recording cleanup will need a retry")
    return {"uid": uid, "cancelled": True}


def _live_recording(
    s, user_id: int, uid: str, *, require_known: bool = True
) -> tuple[Recording | None, Note | None]:
    """Resolve a uid the phone is asking about.

    Two states are legitimate and only one of them has a database row. While
    chunks are still arriving there is no Recording at all — the row is created
    by the request carrying the final chunk — so "does this account have
    buffered chunks under that uid" is the other half of the lookup.

    Both halves are scoped to the account: the row by (user_id, uid), and the
    chunk directory because it lives under `incoming/u<user_id>/`. Nothing here
    ever looks a uid up without the owning account alongside it, so one
    account's answer can never come from another's recording.

    `require_known=False` returns `(None, None)` for a uid this account has
    nothing under, instead of raising 404. The draft endpoint wants that: the
    phone generates the uid itself and starts polling the moment recording
    begins, but the first 5-second chunk cannot land before 5 seconds have
    passed — and with *Upload meetings on Wi-Fi only* set and no Wi-Fi, no
    chunk arrives for the whole meeting. "Nothing yet" is the honest answer
    there, and it is the same answer for every uid the account has nothing
    under, so it tells a caller nothing about anyone else's recordings.
    """
    rec = _recording_by_uid(s, user_id, uid)
    if rec is None:
        if require_known and not storage.has_pending_chunks(user_id, uid):
            raise HTTPException(status_code=404, detail="no such recording")
        return None, None
    if rec.deleted_at is not None:
        if require_known:
            raise HTTPException(status_code=404, detail="no such recording")
        return rec, None
    note = s.exec(
        select(Note).where(Note.user_id == user_id, Note.recording_id == rec.id)
    ).first()
    return rec, note


@app.get("/api/recordings/{uid}/draft")
def api_recording_draft(
    uid: str,
    background: BackgroundTasks,
    user: User = Depends(auth.current_user),
) -> dict:
    """Draft transcript of what has been uploaded so far (MA-09).

    The recording screen calls this every 3 seconds so a speaker can see their
    own words while still talking. It is a *draft*: a fast model over the chunk
    prefix, thrown away and replaced word for word once the final pass runs
    (MA-ADR-05). `final` says which of the two the caller is holding, and the
    UI is required to render them differently — a draft mistaken for a final is
    the failure this endpoint has to avoid.

    Cheap by construction: the model runs at most once per DRAFT_INTERVAL_S per
    recording, decodes only the audio that arrived since its last run, and runs
    in the background — the request itself only reads a cache. So the first
    poll of a recording legitimately returns empty text.

    A uid this account has nothing under is empty text too, not a 404. See
    `_live_recording`: the phone starts polling before its first chunk can
    possibly have landed, and "nothing yet" is the honest answer.
    """
    with session_scope() as s:
        rec, note = _live_recording(s, user.id, uid, require_known=False)
        if note is not None:
            # The real transcript exists. Serve that and drop the draft — there
            # is no reason left to keep a worse copy of the same words.
            draft.discard(user.id, uid)
            return {
                "uid": uid, "text": note.raw_transcript,
                "through_s": rec.duration_s if rec else 0,
                "model": settings.whisper_model, "final": True,
            }

        if rec is not None and rec.deleted_at is not None:
            return {"uid": uid, "text": "", "through_s": 0,
                    "model": settings.whisper_draft_model, "final": False}

    if draft.is_due(user.id, uid):
        # After the response, so a poll never waits on the model.
        background.add_task(draft.refresh, user.id, uid)
    text, through_s = draft.current(user.id, uid)
    return {
        "uid": uid, "text": text, "through_s": through_s,
        "model": settings.whisper_draft_model, "final": False,
    }


# note.enrich_status -> the stage the processing screen shows. "too_long" and
# "no_engine" are both "we are not going to summarise this", differing only in
# why; the note detail carries the reason, this endpoint only drives a row.
_ENRICH_STAGE = {
    enrich.ENRICH_OK: "done",
    enrich.ENRICH_NO_ENGINE: "unavailable",
    enrich.ENRICH_TOO_LONG: "unavailable",
    enrich.ENRICH_FAILED: "failed",
}

# Recording.status -> the transcript stage. No percent: faster-whisper reports
# no progress while it runs, and an invented percentage that sticks at 99% is
# worse than none at all (MA-10).
_TRANSCRIPT_STAGE = {
    SyncStatus.received: "final",
    SyncStatus.processing: "final",
    SyncStatus.done: "done",
    SyncStatus.failed: "failed",
}


@app.get("/api/recordings/{uid}/progress")
def api_recording_progress(uid: str, user: User = Depends(auth.current_user)) -> dict:
    """Four-stage progress for one recording (MA-10).

    Drives the app's "writing it up" screen. Reads counters and row state only
    — it never starts transcription, never touches a model, and is safe to
    poll every 3 seconds.
    """
    with session_scope() as s:
        rec, note = _live_recording(s, user.id, uid)

        if rec is None:
            # Chunks still arriving; no row yet.
            received, _ = storage.chunk_progress(user.id, uid)
            return {
                "uid": uid,
                "upload": {"received_chunks": received, "total_chunks": None,
                           "complete": False},
                "transcript": {"stage": "draft", "percent": None},
                "enrich": {"stage": "waiting"},
                "note_id": None,
            }

        transcript_stage = _TRANSCRIPT_STAGE.get(rec.status, "final")
        if note is not None:
            enrich_stage = _ENRICH_STAGE.get(note.enrich_status or "ok", "done")
        elif rec.status == SyncStatus.failed:
            # Transcription failed, so enrichment never got a transcript to run
            # on. Reported as failed rather than left waiting forever.
            enrich_stage = "failed"
        elif rec.mode == Mode.meeting and not llm.available():
            # A meeting is never keyword-extracted (PRD R2), so with no model
            # configured there will be no summary — say so now instead of
            # showing a row that waits and then quietly gives up.
            enrich_stage = "unavailable"
        else:
            enrich_stage = "waiting"

        return {
            "uid": uid,
            # received_chunks/total_chunks are only meaningful while the upload
            # is in flight: the parts are deleted once assembled, so after that
            # the honest answer to "how many chunks" is that we no longer know.
            "upload": {"received_chunks": None, "total_chunks": None,
                       "complete": True},
            "transcript": {
                "stage": transcript_stage,
                "percent": 100 if transcript_stage == "done" else None,
            },
            "enrich": {"stage": enrich_stage},
            "note_id": note.id if note is not None else None,
        }


@app.post("/api/reprocess-pending")
def api_reprocess_pending(
    background: BackgroundTasks, user: User = Depends(auth.current_user)
) -> dict:
    """Re-run the pipeline for everything still stuck in received/processing."""
    ids = pending_recording_ids(user.id)
    for rid in ids:
        background.add_task(process_recording, rid)
    return {"ok": True, "queued": len(ids)}


def _category_http(err: Exception) -> None:
    if isinstance(err, CategoryNotFound):
        raise HTTPException(status_code=404, detail="not found") from err
    if isinstance(err, CategoryError):
        raise HTTPException(status_code=400, detail=str(err)) from err
    raise err


def _parse_category_ids(value: object) -> list[int]:
    """[] and null both mean no categories. Duplicates collapse, order stays."""
    if value is None:
        return []
    if not isinstance(value, list):
        raise HTTPException(status_code=400, detail="category_ids must be a list of ids or null")
    out: list[int] = []
    for item in value:
        if isinstance(item, bool) or not isinstance(item, int):
            raise HTTPException(status_code=400, detail="category_ids must be a list of ids or null")
        if item not in out:
            out.append(item)
    if len(out) > CATEGORY_CAP:
        raise HTTPException(
            status_code=400,
            detail=f"A to-do can have at most {CATEGORY_CAP} categories",
        )
    return out


def _todo_dict(t: Todo, note: Note | None, rec: Recording | None, categories: list[dict]) -> dict:
    return {
        "id": t.id, "text": t.text, "owner": t.owner, "status": t.status,
        "due_date": t.due_date, "due_from_transcript": t.due_from_transcript,
        "note_id": t.note_id,
        "note_title": note.title if note else ("General Tasks" if t.note_id is None else ""),
        "note_mode": rec.mode.value if rec else "quicknote",
        "categories": categories,
        # source_quote is omitted: enrichment does not store one, and
        # the PRD is explicit that this endpoint must not fabricate it.
    }


def _load_todo_view(s, user_id: int, t: Todo) -> dict:
    note = s.get(Note, t.note_id) if t.note_id is not None else None
    if note is not None and note.user_id != user_id:
        note = None
    rec = s.get(Recording, note.recording_id) if note is not None else None
    if rec is not None and rec.user_id != user_id:
        rec = None
    cats = categories_by_todo(s, user_id, [t.id]).get(t.id, [])
    return _todo_dict(t, note, rec, cats)


@app.get("/api/todo-categories")
def api_todo_categories(user: User = Depends(auth.current_user)) -> list[dict]:
    return list_categories(user.id)


@app.post("/api/todo-categories")
def api_todo_category_create(
    payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    try:
        return create_category(
            user.id, payload.get("name"), payload.get("color_key", "slate"),
        )
    except (CategoryError, CategoryNotFound) as err:
        _category_http(err)


@app.patch("/api/todo-categories/{category_id}")
def api_todo_category_update(
    category_id: int, payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    if "name" not in payload and "color_key" not in payload:
        raise HTTPException(status_code=400, detail="nothing to change")
    try:
        return update_category(
            user.id,
            category_id,
            name=payload.get("name") if "name" in payload else None,
            color_key=payload.get("color_key") if "color_key" in payload else None,
        )
    except (CategoryError, CategoryNotFound) as err:
        _category_http(err)


@app.delete("/api/todo-categories/{category_id}")
def api_todo_category_delete(
    category_id: int, user: User = Depends(auth.current_user)
) -> dict:
    try:
        delete_category(user.id, category_id)
    except (CategoryError, CategoryNotFound) as err:
        _category_http(err)
    return {"ok": True, "id": category_id}


@app.get("/api/todos")
def api_todos(
    status: str = "open",
    group: str = "source",
    category_id: str | None = None,
    user: User = Depends(auth.current_user),
) -> list[dict]:
    from .models import TodoCategoryLink

    with session_scope() as s:
        notes = {n.id: n for n in s.exec(select(Note).where(Note.user_id == user.id)).all()}
        recs = {
            r.id: r for r in s.exec(select(Recording).where(Recording.user_id == user.id)).all()
        }
        q = select(Todo).where(Todo.user_id == user.id)
        if status in ("open", "done"):
            q = q.where(Todo.status == status)
        if category_id is not None:
            if category_id == "unassigned":
                from .models import TodoCategory
                linked = (
                    select(TodoCategoryLink.todo_id)
                    .join(
                        TodoCategory,
                        (TodoCategory.id == TodoCategoryLink.category_id)
                        & (TodoCategory.user_id == user.id),
                    )
                    .where(TodoCategoryLink.user_id == user.id)
                )
                q = q.where(Todo.id.not_in(linked))
            else:
                try:
                    cid = int(category_id)
                except ValueError:
                    raise HTTPException(
                        status_code=400,
                        detail="category_id must be an integer or 'unassigned'",
                    )
                q = q.where(Todo.id.in_(
                    select(TodoCategoryLink.todo_id).where(
                        TodoCategoryLink.user_id == user.id,
                        TodoCategoryLink.category_id == cid,
                    )
                ))
        todos = s.exec(q.order_by(Todo.created_at.desc())).all()
        cat_map = categories_by_todo(s, user.id, [t.id for t in todos if t.id is not None])

        out = []
        for t in todos:
            note = notes.get(t.note_id) if t.note_id is not None else None
            rec = recs.get(note.recording_id) if note else None
            out.append(_todo_dict(t, note, rec, cat_map.get(t.id, [])))

        if group == "due":
            # Ascending by due date, undated items last (PRD §6.3).
            out.sort(key=lambda r: (r["due_date"] is None, r["due_date"] or "", r["id"]))
        return out


@app.post("/api/todos")
def api_todo_create(
    payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    """Create a new to-do item. Can be attached to a note or standalone (general task).

    `category_ids` omitted runs auto-tagging. `[]` or null stores the to-do
    with no category and does not call the model.
    """
    text = payload.get("text")
    if not isinstance(text, str) or not text.strip():
        raise HTTPException(status_code=400, detail="text must not be blank")

    due_date = payload.get("due_date")
    if due_date is not None:
        if not isinstance(due_date, str) or not _DATE_RE.match(due_date):
            raise HTTPException(status_code=400, detail="due_date must be YYYY-MM-DD or null")

    explicit = "category_ids" in payload
    category_ids = _parse_category_ids(payload.get("category_ids")) if explicit else None
    note_id = payload.get("note_id")
    with session_scope() as s:
        if note_id is not None:
            _own_note(s, user.id, int(note_id))

        t = Todo(
            user_id=user.id,
            note_id=int(note_id) if note_id is not None else None,
            text=text.strip(),
            owner=payload.get("owner"),
            due_date=due_date,
            status="open",
            due_from_transcript=False,
        )
        s.add(t)
        s.flush()
        if category_ids:
            try:
                replace_todo_links(s, user.id, t.id, category_ids)
            except (CategoryError, CategoryNotFound) as err:
                _category_http(err)
        if explicit:
            s.flush()
            body = _load_todo_view(s, user.id, t)
            body["ok"] = True
            return body
        todo_id = t.id
        label = t.text

    # Omitted category_ids: classify outside the write lock. Mock and errors
    # leave the to-do untagged rather than failing the create.
    categories = list_categories(user.id)
    chosen = enrich.classify_todo_categories(label, None, categories, timeout_s=5.0)
    if chosen:
        apply_links_if_untagged(user.id, [(todo_id, chosen)])
    with session_scope() as s:
        t = s.get(Todo, todo_id)
        body = _load_todo_view(s, user.id, t)
        body["ok"] = True
        return body


_BACKFILL_CAP = 50
_backfill_lock = threading.Lock()
_backfill_in_flight: set[int] = set()


@app.post("/api/todos/backfill-categories")
def api_todo_backfill(user: User = Depends(auth.current_user)) -> dict:
    """Classify to-dos that still have no category. Already-tagged rows stay.

    Idempotent: a second call does not retag anything the first call tagged,
    and a manual category_ids write is never overwritten. Bounded to the newest
    50 untagged to-dos (open first) per run and rejects concurrent runs per user.
    """
    from .models import TodoCategory, TodoCategoryLink

    with _backfill_lock:
        if user.id in _backfill_in_flight:
            raise HTTPException(
                status_code=409,
                detail="Category backfill is already running for this account",
            )
        _backfill_in_flight.add(user.id)

    try:
        categories = list_categories(user.id)
        with session_scope() as s:
            todos = s.exec(
                select(Todo)
                .where(Todo.user_id == user.id)
                .order_by(Todo.id.desc())
            ).all()
            linked = {
                link.todo_id
                for link in s.exec(
                    select(TodoCategoryLink)
                    .join(
                        TodoCategory,
                        (TodoCategory.id == TodoCategoryLink.category_id)
                        & (TodoCategory.user_id == user.id),
                    )
                    .where(TodoCategoryLink.user_id == user.id)
                ).all()
            }
            all_untagged = [t for t in todos if t.id not in linked]
            # Prioritize open to-dos first, newest first within each status.
            all_untagged.sort(key=lambda t: (t.status != "open", -(t.id or 0)))
            batch = [(t.id, t.text) for t in all_untagged[:_BACKFILL_CAP]]
        if not batch or not categories:
            return {"ok": True, "tagged": 0, "untagged": len(all_untagged)}
        assignments = enrich.classify_todos_batch(
            [text for _, text in batch], None, categories, timeout_s=10.0,
        )
        tagged = apply_links_if_untagged(
            user.id, list(zip((todo_id for todo_id, _ in batch), assignments)),
        )
        return {"ok": True, "tagged": tagged, "untagged": len(all_untagged)}
    finally:
        with _backfill_lock:
            _backfill_in_flight.discard(user.id)


@app.patch("/api/todos/{todo_id}")
def api_todo_update(
    todo_id: int, payload: dict = Body(...), user: User = Depends(auth.current_user)
) -> dict:
    with session_scope() as s:
        t = s.get(Todo, todo_id)
        if t is None or t.user_id != user.id:
            raise HTTPException(status_code=404, detail="not found")

        present = False
        category_ids = None
        if "category_ids" in payload:
            # Validate before any other field changes, so a bad id does not
            # half-apply a tick or a rename.
            category_ids = _parse_category_ids(payload.get("category_ids"))
            present = True

        if "done" in payload:
            present = True
            t.status = "done" if payload["done"] else "open"
        elif "status" in payload:      # kept for existing callers
            new_status = payload["status"]
            if new_status not in ("open", "done"):
                raise HTTPException(status_code=400, detail="status must be open|done")
            present = True
            t.status = new_status

        if "text" in payload:
            # The label is the user's own words to keep or fix — the model's
            # wording of a spoken action item is a starting point, not a
            # record. Blank is refused rather than stored: a to-do with no text
            # is a row nobody can act on and nobody can find again to delete.
            text = payload["text"]
            if not isinstance(text, str) or not text.strip():
                raise HTTPException(status_code=400, detail="text must not be blank")
            present = True
            t.text = text.strip()

        if "due_date" in payload:
            present = True
            due_date = payload["due_date"]
            if due_date is not None:
                if not isinstance(due_date, str) or not _DATE_RE.match(due_date):
                    raise HTTPException(status_code=400, detail="due_date must be YYYY-MM-DD or null")
            # A user-supplied write — set or clear — means this is no longer
            # the AI's guess, so the "heard in the transcript" label must go.
            t.due_date = due_date
            t.due_from_transcript = False

        if not present:
            raise HTTPException(status_code=400, detail="nothing to change")

        if category_ids is not None:
            try:
                replace_todo_links(s, user.id, t.id, category_ids)
            except (CategoryError, CategoryNotFound) as err:
                _category_http(err)

        t.updated_at = now()
        s.add(t)
        s.flush()
        body = _load_todo_view(s, user.id, t)
        body["ok"] = True
        return body


@app.delete("/api/todos/{todo_id}")
def api_todo_delete(todo_id: int, user: User = Depends(auth.current_user)) -> dict:
    """Permanently delete a single to-do item."""
    with session_scope() as s:
        t = s.get(Todo, todo_id)
        if t is None or t.user_id != user.id:
            raise HTTPException(status_code=404, detail="not found")
        delete_todo_links(s, user.id, [todo_id])
        s.delete(t)
    return {"ok": True, "id": todo_id}



@app.get("/api/audio/{uid}")
def api_audio(uid: str, user: User = Depends(auth.current_user)):
    return _audio_response(user.id, uid)


# --- serve the dashboard SPA (must be mounted last) --------------------------
if DASHBOARD_DIR.exists():
    app.mount("/", StaticFiles(directory=str(DASHBOARD_DIR), html=True), name="dashboard")
