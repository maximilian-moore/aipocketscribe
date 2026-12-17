"""Database models (see PRD.md §8).

Everything a user creates — recordings, notes, to-dos, devices — carries a
`user_id`. That column is the tenancy boundary: no API handler may query these
tables without filtering on it. `uid` is device-generated and therefore only
unique *within* an account, which is why its unique index is composite.
"""
from datetime import datetime, timezone
from enum import Enum
from typing import Optional

from sqlalchemy import Index
from sqlmodel import SQLModel, Field


def now() -> datetime:
    return datetime.now(timezone.utc)


class Mode(str, Enum):
    quicknote = "quicknote"
    meeting = "meeting"


class SyncStatus(str, Enum):
    received = "received"      # audio reassembled, not yet processed
    processing = "processing"  # transcription/enrichment running
    done = "done"              # transcript + results available
    failed = "failed"          # processing errored (retryable)


class User(SQLModel, table=True):
    id: Optional[int] = Field(default=None, primary_key=True)
    email: str = Field(index=True, unique=True)   # stored lower-cased
    password_hash: str = ""
    display_name: str = ""
    is_admin: bool = False
    is_active: bool = True
    # Bumped on password change / "sign out everywhere" / deactivation. Every
    # issued cookie carries the value it was signed with, so bumping this
    # invalidates all of them at once without needing a session table.
    token_version: int = 1
    created_at: datetime = Field(default_factory=now)
    last_login_at: Optional[datetime] = None
    # False until Private/Work have been considered for this account. A user
    # who deletes a default must not get it back on the next read, so the
    # flag stays True once seeding has run even if every default is gone.
    categories_initialized: bool = False


class Device(SQLModel, table=True):
    """A paired recorder. The plaintext token is shown once, then only its
    keyed hash is kept — same reasoning as a password."""
    id: Optional[int] = Field(default=None, primary_key=True)
    user_id: int = Field(foreign_key="user.id", index=True)
    name: str = "AI PocketScribe"
    token_hash: str = Field(index=True, unique=True)
    token_prefix: str = ""                 # first chars, so the UI can name it
    device_id: str = ""                    # last device_id seen on /ingest
    last_seen_at: Optional[datetime] = None
    created_at: datetime = Field(default_factory=now)
    revoked: bool = False


class ApiKey(SQLModel, table=True):
    """A scoped API key for AI agents and MCP clients. The plaintext token
    (psk_live_...) is shown once, then only its keyed hash is kept."""
    id: Optional[int] = Field(default=None, primary_key=True)
    user_id: int = Field(foreign_key="user.id", index=True)
    name: str = "AI Agent / MCP"
    key_hash: str = Field(index=True, unique=True)
    key_prefix: str = ""                   # e.g. "psk_live_a1b2..."
    created_at: datetime = Field(default_factory=now)
    last_used_at: Optional[datetime] = None
    revoked: bool = False



class Recording(SQLModel, table=True):
    __table_args__ = (
        Index("uq_recording_user_uid", "user_id", "uid", unique=True),
    )
    id: Optional[int] = Field(default=None, primary_key=True)
    user_id: int = Field(default=0, foreign_key="user.id", index=True)
    uid: str = Field(index=True)   # device-generated; unique within an account
    device_id: str = ""
    mode: Mode = Mode.quicknote
    started_at: datetime = Field(default_factory=now)
    duration_s: int = 0
    audio_path: str = ""
    language: Optional[str] = None
    status: SyncStatus = SyncStatus.received
    error: Optional[str] = None
    checksum: Optional[str] = None
    created_at: datetime = Field(default_factory=now)
    processed_at: Optional[datetime] = None
    # Set when the user deletes the note in the dashboard. The row stays behind
    # as a tombstone on purpose: the device decides what to upload by asking
    # which uids the server already knows (GET /device/uids), so dropping the
    # row would make the recorder helpfully upload the audio again and the
    # deleted note would come straight back. Everything user-facing filters it
    # out; only /device/uids still admits it exists.
    deleted_at: Optional[datetime] = None
    # Explicit phone upload cancellation also blocks late/retried chunks.
    upload_cancelled: bool = False
    # Bumped every time this recording's note content changes — transcribed,
    # re-run, edited by hand, deleted. The device caches notes on its card and
    # reads them with the radio off; this is the only way it can tell that a
    # note it already holds is no longer what the server has. It lives on
    # Recording rather than Note so /device/uids, which the recorder polls on
    # every sync, stays a single-table query and survives the note being
    # deleted out from under it.
    note_rev: int = 0


class Note(SQLModel, table=True):
    id: Optional[int] = Field(default=None, primary_key=True)
    user_id: int = Field(default=0, foreign_key="user.id", index=True)
    recording_id: int = Field(foreign_key="recording.id", index=True)
    uid: str = Field(index=True)          # mirrors recording.uid for device lookups
    title: str = ""
    category: str = ""                    # primary tag shown on the device
    cleaned_text: str = ""
    raw_transcript: str = ""
    summary: str = ""                     # meetings only
    tags: str = ""                        # comma-separated
    created_at: datetime = Field(default_factory=now)
    updated_at: datetime = Field(default_factory=now)
    # Stamped when a human edits the note in the dashboard. Re-running the AI
    # rebuilds the note from the audio and therefore discards those edits, so
    # the dashboard uses this to warn before it does.
    edited_at: Optional[datetime] = None
    # NULL = unread. Set once, when the user opens the note detail. Re-running
    # the AI does not touch it — the user triggered that, they know it changed.
    read_at: Optional[datetime] = None
    # v5 meeting output. JSON text rather than child tables: nothing queries
    # inside a topic, and a note's topics are always read as a whole.
    topics_json: str = ""                 # [{"headline","discussion","decisions":[...]}]
    open_json: str = ""                   # ["raised but not settled", ...]
    # Why this note has no summary/topics/todos. "ok" | "no_engine" | "failed".
    # A meeting is never keyword-extracted (PRD R2), so an un-enriched meeting
    # must say which of the two reasons applies — the dashboard renders a
    # different message for each.
    enrich_status: str = "ok"
    # First machine transcript and first AI summary, captured once and never
    # overwritten. NULL / False means the user has not edited that side yet,
    # so the next real change becomes the baseline they can restore.
    original_raw_transcript: Optional[str] = None
    original_summary_saved: bool = False
    original_summary: Optional[str] = None
    original_cleaned_text: Optional[str] = None
    original_topics_json: Optional[str] = None
    original_open_json: Optional[str] = None
    original_enrich_status: Optional[str] = None


class Todo(SQLModel, table=True):
    id: Optional[int] = Field(default=None, primary_key=True)
    user_id: int = Field(default=0, foreign_key="user.id", index=True)
    note_id: Optional[int] = Field(default=None, foreign_key="note.id", index=True, nullable=True)
    text: str
    owner: Optional[str] = None
    due: Optional[str] = None
    status: str = "open"                  # open | done
    created_at: datetime = Field(default_factory=now)
    updated_at: datetime = Field(default_factory=now)
    # Date-only, user-owned. NULL = no due date.
    due_date: Optional[str] = None        # ISO YYYY-MM-DD
    # True only while due_date is still the AI's untouched guess. Any user
    # write to due_date (including clearing it) sets this back to False, so a
    # guess can never be mistaken for the user's own decision.
    due_from_transcript: bool = False


class TodoCategory(SQLModel, table=True):
    """One of at most three labels a user files to-dos under.

    `user_id` is the tenancy boundary, same as Todo. The case-insensitive
    unique name is a SQLite expression index created in the migration; the
    three-row cap is enforced in a BEGIN IMMEDIATE transaction, which an
    index cannot do.
    """
    id: Optional[int] = Field(default=None, primary_key=True)
    user_id: int = Field(foreign_key="user.id", index=True)
    name: str
    color_key: str = "sage"
    position: int = 0
    created_at: datetime = Field(default_factory=now)
    updated_at: datetime = Field(default_factory=now)


class TodoCategoryLink(SQLModel, table=True):
    """A to-do's membership in a category. A to-do may have 0–3 of these.

    `user_id` is repeated here so a link can never be read or written without
    the owning account, even when the caller already knows the to-do id.
    """
    todo_id: int = Field(foreign_key="todo.id", primary_key=True)
    category_id: int = Field(foreign_key="todocategory.id", primary_key=True)
    user_id: int = Field(foreign_key="user.id", index=True)
