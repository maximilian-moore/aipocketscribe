"""Database engine, session helper, and the multi-user schema migration.

SQLite with one writer is exactly right for this workload (a handful of users,
a recording every few minutes) — but it means the backend must run as a
*single* uvicorn worker, because the processing queue lives in-process as
FastAPI BackgroundTasks. See docs/DEPLOY_HOME_SERVER.md.
"""
import logging
from pathlib import Path
from contextlib import contextmanager

from sqlalchemy import text
from sqlmodel import SQLModel, create_engine, Session

from .config import settings

log = logging.getLogger("pocketscribe.db")

Path(settings.data_dir).mkdir(parents=True, exist_ok=True)

_engine = create_engine(
    f"sqlite:///{settings.data_dir}/pocketscribe.db",
    connect_args={"check_same_thread": False},
)


def init_db() -> None:
    # import models so metadata is populated before create_all
    from . import models  # noqa: F401
    SQLModel.metadata.create_all(_engine)
    _migrate()


def get_engine():
    return _engine


@contextmanager
def session_scope() -> Session:
    s = Session(_engine)
    try:
        yield s
        s.commit()
    except Exception:
        s.rollback()
        raise
    finally:
        s.close()


# --- migration ---------------------------------------------------------------
# create_all() adds new *tables* but never touches existing ones, so a database
# written by the single-user build needs its tenancy columns added by hand.
# Everything here is idempotent, and a no-op on a fresh database.
_TENANT_TABLES = ("recording", "note", "todo")

# Columns added to existing tables after the first release. Each one is
# nullable with no default, so adding it to a populated table is safe and the
# existing rows simply read as NULL ("never deleted", "never edited by hand").
_ADDED_COLUMNS = {
    # note_rev takes a DEFAULT so existing rows read as 0 rather than NULL —
    # every device cache predates it and will read as -1, so one refresh per
    # cached note settles the difference.
    "recording": {"deleted_at": "DATETIME", "note_rev": "INTEGER NOT NULL DEFAULT 0"},
    "note": {
        "edited_at": "DATETIME", "read_at": "DATETIME",
        "topics_json": "TEXT NOT NULL DEFAULT ''",
        "open_json": "TEXT NOT NULL DEFAULT ''",
        # Existing rows predate meeting-status tracking and were all produced
        # by a path that did return something, so "ok" is the honest backfill.
        "enrich_status": "TEXT NOT NULL DEFAULT 'ok'",
    },
    "todo": {"due_date": "DATE", "due_from_transcript": "BOOLEAN NOT NULL DEFAULT 0"},
}


def _columns(conn, table: str) -> set[str]:
    return {row[1] for row in conn.execute(text(f"PRAGMA table_info({table})"))}


def _migrate() -> None:
    with _engine.begin() as conn:
        tables = {
            row[0] for row in conn.execute(
                text("SELECT name FROM sqlite_master WHERE type='table'")
            )
        }
        for table in _TENANT_TABLES:
            if table not in tables:
                continue
            if "user_id" not in _columns(conn, table):
                log.info("migrating: adding %s.user_id", table)
                conn.execute(
                    text(f"ALTER TABLE {table} ADD COLUMN user_id INTEGER NOT NULL DEFAULT 0")
                )
                conn.execute(
                    text(f"CREATE INDEX IF NOT EXISTS ix_{table}_user_id ON {table} (user_id)")
                )

        for table, columns in _ADDED_COLUMNS.items():
            if table not in tables:
                continue
            present = _columns(conn, table)
            for name, ddl in columns.items():
                if name in present:
                    continue
                log.info("migrating: adding %s.%s", table, name)
                conn.execute(text(f"ALTER TABLE {table} ADD COLUMN {name} {ddl}"))
                if table == "note" and name == "read_at":
                    # Backfill only right now, at the moment the column is
                    # born: every row that exists at this instant predates the
                    # unread feature and must not light up as new. A note
                    # created after this point is inserted with read_at=NULL
                    # by the model default and must stay that way, so this
                    # UPDATE must never run again on a later boot.
                    conn.execute(text("UPDATE note SET read_at = created_at WHERE read_at IS NULL"))

        if "note" in tables:
            conn.execute(text("CREATE INDEX IF NOT EXISTS ix_note_user_read ON note (user_id, read_at)"))
        if "todo" in tables:
            conn.execute(text("CREATE INDEX IF NOT EXISTS ix_todo_user_due ON todo (user_id, due_date)"))

        if "recording" in tables:
            # The single-user build made recording.uid globally unique. Two
            # accounts can legitimately hold the same device-generated uid, so
            # replace that with a per-account rule. Both are plain indexes, so
            # the swap needs no table rebuild.
            conn.execute(text("DROP INDEX IF EXISTS ix_recording_uid"))
            conn.execute(text("CREATE INDEX IF NOT EXISTS ix_recording_uid ON recording (uid)"))
            conn.execute(text(
                "CREATE UNIQUE INDEX IF NOT EXISTS uq_recording_user_uid "
                "ON recording (user_id, uid)"
            ))


def adopt_orphan_rows(user_id: int) -> int:
    """Hand every pre-multi-user row (user_id = 0) to `user_id`.

    Called once, right after the bootstrap admin is created, so the notes an
    existing install already has show up for its owner instead of vanishing.
    Returns the number of rows adopted.
    """
    adopted = 0
    with _engine.begin() as conn:
        for table in _TENANT_TABLES:
            result = conn.execute(
                text(f"UPDATE {table} SET user_id = :uid WHERE user_id = 0"), {"uid": user_id}
            )
            adopted += result.rowcount or 0
    if adopted:
        log.info("adopted %d pre-existing row(s) into user #%d", adopted, user_id)
    return adopted
