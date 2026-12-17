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
from sqlmodel import SQLModel, create_engine, Session, select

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


@contextmanager
def immediate_session_scope() -> Session:
    """A session that takes SQLite's write lock before its first read.

    A deferred BEGIN lets two saves both read the old ``note_rev`` and both
    commit. ``BEGIN IMMEDIATE`` reserves the lock first, so the second waits
    and then sees the new revision. SQLAlchemy does not track a BEGIN issued
    on the connection, and ``session.commit()`` would leave the write
    uncommitted — the pool then rolls it back on close. Flush, then COMMIT
    or ROLLBACK on this connection.
    """
    conn = _engine.connect()
    try:
        conn.exec_driver_sql("BEGIN IMMEDIATE")
        session = Session(bind=conn)
        try:
            yield session
            session.flush()
            conn.exec_driver_sql("COMMIT")
        except Exception:
            # Drop pending ORM changes so close() cannot flush them after the
            # rollback, which would write what this transaction just undid.
            session.expunge_all()
            try:
                conn.exec_driver_sql("ROLLBACK")
            except Exception:
                pass
            raise
        finally:
            session.close()
    finally:
        conn.close()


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
    "recording": {
        "deleted_at": "DATETIME", "note_rev": "INTEGER NOT NULL DEFAULT 0",
        "upload_cancelled": "BOOLEAN NOT NULL DEFAULT 0",
    },
    "note": {
        "edited_at": "DATETIME", "read_at": "DATETIME",
        "topics_json": "TEXT NOT NULL DEFAULT ''",
        "open_json": "TEXT NOT NULL DEFAULT ''",
        # Existing rows predate meeting-status tracking and were all produced
        # by a path that did return something, so "ok" is the honest backfill.
        "enrich_status": "TEXT NOT NULL DEFAULT 'ok'",
        # BL-002. Nullable text stays NULL on existing rows; the flag defaults
        # to 0 so a note edited before this column existed captures its
        # current summary as the original on the next real change.
        "original_raw_transcript": "TEXT",
        "original_summary_saved": "BOOLEAN NOT NULL DEFAULT 0",
        "original_summary": "TEXT",
        "original_cleaned_text": "TEXT",
        "original_topics_json": "TEXT",
        "original_open_json": "TEXT",
        "original_enrich_status": "TEXT",
    },
    "todo": {"due_date": "DATE", "due_from_transcript": "BOOLEAN NOT NULL DEFAULT 0"},
}


def _columns(conn, table: str) -> set[str]:
    return {row[1] for row in conn.execute(text(f"PRAGMA table_info({table})"))}


def _relax_todo_note_id() -> None:
    """Drop NOT NULL on todo.note_id for databases created before 1a0ae93.

    SQLite cannot change a column's nullability in place, and create_all
    will not alter a table that already exists, so a standalone to-do
    (note_id NULL) 500s on those files. No-op when note_id is already
    nullable.

    Runs on a raw DBAPI connection with ``isolation_level=None`` inside an
    explicit ``BEGIN IMMEDIATE ... COMMIT`` so pysqlite does not auto-commit
    before DDL — a crash mid-rebuild rolls back cleanly instead of leaving
    ``todo`` dropped or ``todo__note_id`` stranded.
    """
    raw_conn = _engine.raw_connection()
    dbapi_conn = raw_conn.driver_connection
    orig_isolation = dbapi_conn.isolation_level
    try:
        cur = raw_conn.cursor()
        tables = {
            row[0] for row in cur.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"
            )
        }
        if "todo" not in tables:
            return
        rows = list(cur.execute("PRAGMA table_info(todo)"))
        note = next((row for row in rows if row[1] == "note_id"), None)
        if note is None or note[3] != 1:
            return

        names: list[str] = []
        decls: list[str] = []
        for row in rows:
            name, typ, notnull, default, pk = row[1], row[2], row[3], row[4], row[5]
            qname = name.replace('"', '""')
            names.append(qname)
            if name == "note_id":
                decls.append('"note_id" INTEGER')
                continue
            decl = f'"{qname}" {typ}'.rstrip()
            if pk:
                decl += " PRIMARY KEY"
            if notnull:
                decl += " NOT NULL"
            if default is not None:
                decl += f" DEFAULT {default}"
            decls.append(decl)
        if "user_id" in names:
            decls.append('FOREIGN KEY("user_id") REFERENCES "user"("id")')
        decls.append('FOREIGN KEY("note_id") REFERENCES "note"("id")')

        log.info("migrating: rebuilding todo so note_id is nullable")
        raw_conn.commit()
        dbapi_conn.isolation_level = None
        cur.execute("BEGIN IMMEDIATE")
        try:
            cur.execute("DROP TABLE IF EXISTS todo__note_id")
            cur.execute("CREATE TABLE todo__note_id (" + ", ".join(decls) + ")")
            cols = ", ".join(f'"{name}"' for name in names)
            cur.execute(f"INSERT INTO todo__note_id ({cols}) SELECT {cols} FROM todo")
            cur.execute("DROP TABLE todo")
            cur.execute("ALTER TABLE todo__note_id RENAME TO todo")
            cur.execute("CREATE INDEX IF NOT EXISTS ix_todo_user_id ON todo (user_id)")
            cur.execute("CREATE INDEX IF NOT EXISTS ix_todo_note_id ON todo (note_id)")
            cur.execute("CREATE INDEX IF NOT EXISTS ix_todo_user_due ON todo (user_id, due_date)")
            cur.execute("COMMIT")
        except Exception:
            if dbapi_conn.in_transaction:
                cur.execute("ROLLBACK")
            raise
    finally:
        dbapi_conn.isolation_level = orig_isolation
        raw_conn.close()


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

        # BL-013 categories. create_all adds the new tables; an existing user
        # table does not grow a column on its own. Seeding runs only while
        # categories_initialized is still 0, so a later boot is a no-op and a
        # user who already has rows is not given Private/Work on top.
        if "user" in tables or "todocategory" in {
            row[0] for row in conn.execute(text("SELECT name FROM sqlite_master WHERE type='table'"))
        }:
            user_cols = _columns(conn, "user") if "user" in tables else set()
            if "user" in tables and "categories_initialized" not in user_cols:
                log.info("migrating: adding user.categories_initialized")
                conn.execute(text(
                    "ALTER TABLE user ADD COLUMN categories_initialized "
                    "BOOLEAN NOT NULL DEFAULT 0"
                ))
            conn.execute(text(
                "CREATE UNIQUE INDEX IF NOT EXISTS uq_todocategory_user_lower_name "
                "ON todocategory (user_id, lower(name))"
            ))
            conn.execute(text(
                "CREATE INDEX IF NOT EXISTS ix_todocategorylink_user_id "
                "ON todocategorylink (user_id)"
            ))
            if "user" in tables:
                pending = conn.execute(text(
                    "SELECT id FROM user WHERE categories_initialized = 0"
                )).fetchall()
                for (uid,) in pending:
                    count = conn.execute(
                        text("SELECT COUNT(*) FROM todocategory WHERE user_id = :uid"),
                        {"uid": uid},
                    ).scalar() or 0
                    if count == 0:
                        conn.execute(text(
                            "INSERT INTO todocategory "
                            "(user_id, name, color_key, position, created_at, updated_at) "
                            "VALUES (:uid, 'Private', 'sage', 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
                        ), {"uid": uid})
                        conn.execute(text(
                            "INSERT INTO todocategory "
                            "(user_id, name, color_key, position, created_at, updated_at) "
                            "VALUES (:uid, 'Work', 'terracotta', 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
                        ), {"uid": uid})
                    conn.execute(text(
                        "UPDATE user SET categories_initialized = 1 WHERE id = :uid"
                    ), {"uid": uid})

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

    _relax_todo_note_id()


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


# --- to-do categories (BL-013) -----------------------------------------------
# The cap has to be decided and written in one SQLite lock.
# BEGIN IMMEDIATE takes that lock before the count, so two requests that both
# see one free slot cannot both insert.
CATEGORY_CAP = 5
CATEGORY_COLORS = ("sage", "terracotta", "slate", "ochre", "plum")


class CategoryError(Exception):
    """A category write the client can fix. Mapped to HTTP 400."""


class CategoryNotFound(Exception):
    """No category with this id belongs to the caller. Mapped to HTTP 404."""


def _clean_category_name(name: object) -> str:
    if not isinstance(name, str):
        raise CategoryError("Category name must be 1-24 characters")
    cleaned = name.strip()
    if not cleaned or len(cleaned) > 24:
        raise CategoryError("Category name must be 1-24 characters")
    return cleaned


def _check_color(color_key: object) -> str:
    if not isinstance(color_key, str) or color_key not in CATEGORY_COLORS:
        listed = ", ".join(CATEGORY_COLORS[:-1]) + f", or {CATEGORY_COLORS[-1]}"
        raise CategoryError(f"color_key must be {listed}")
    return color_key


@contextmanager
def _immediate():
    """A write transaction that locks before the first read."""
    raw_conn = _engine.raw_connection()
    dbapi_conn = raw_conn.driver_connection
    orig_isolation = dbapi_conn.isolation_level
    try:
        dbapi_conn.isolation_level = None
        cur = raw_conn.cursor()
        cur.execute("BEGIN IMMEDIATE")
        try:
            yield cur
            cur.execute("COMMIT")
        except Exception:
            if dbapi_conn.in_transaction:
                cur.execute("ROLLBACK")
            raise
    finally:
        dbapi_conn.isolation_level = orig_isolation
        raw_conn.close()


def ensure_user_categories(user_id: int) -> None:
    """Seed Private and Work once per user.

    A user who already has categories, or who was seeded before, is left
    alone — deleting a default must not bring it back.
    """
    from .models import User, now as now_fn

    with session_scope() as s:
        user = s.get(User, user_id)
        if user is None or user.categories_initialized:
            return
    with _immediate() as cur:
        flag = cur.execute(
            "SELECT categories_initialized FROM user WHERE id = ?", (user_id,)
        ).fetchone()
        if flag is None or flag[0]:
            return
        count = cur.execute(
            "SELECT COUNT(*) FROM todocategory WHERE user_id = ?", (user_id,)
        ).fetchone()[0]
        if count == 0:
            ts = now_fn().strftime("%Y-%m-%d %H:%M:%S")
            cur.execute(
                "INSERT INTO todocategory "
                "(user_id, name, color_key, position, created_at, updated_at) "
                "VALUES (?, 'Private', 'sage', 0, ?, ?)",
                (user_id, ts, ts),
            )
            cur.execute(
                "INSERT INTO todocategory "
                "(user_id, name, color_key, position, created_at, updated_at) "
                "VALUES (?, 'Work', 'terracotta', 1, ?, ?)",
                (user_id, ts, ts),
            )
        cur.execute(
            "UPDATE user SET categories_initialized = 1 WHERE id = ?", (user_id,)
        )


def list_categories(user_id: int) -> list[dict]:
    from .models import TodoCategory

    ensure_user_categories(user_id)
    with session_scope() as s:
        rows = s.exec(
            select(TodoCategory)
            .where(TodoCategory.user_id == user_id)
            .order_by(TodoCategory.position, TodoCategory.id)
        ).all()
        return [_category_dict(row) for row in rows]


def _category_dict(row) -> dict:
    return {
        "id": row.id,
        "name": row.name,
        "color_key": row.color_key,
        "position": row.position,
    }


def create_category(user_id: int, name: object, color_key: object = "slate") -> dict:
    from .models import TodoCategory, now as now_fn

    cleaned = _clean_category_name(name)
    color = _check_color(color_key)
    ensure_user_categories(user_id)
    with _immediate() as cur:
        count = cur.execute(
            "SELECT COUNT(*) FROM todocategory WHERE user_id = ?", (user_id,)
        ).fetchone()[0]
        if count >= CATEGORY_CAP:
            raise CategoryError(f"Maximum of {CATEGORY_CAP} categories allowed")
        dup = cur.execute(
            "SELECT id FROM todocategory WHERE user_id = ? AND lower(name) = lower(?)",
            (user_id, cleaned),
        ).fetchone()
        if dup:
            raise CategoryError("Category name already exists")
        position = cur.execute(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM todocategory WHERE user_id = ?",
            (user_id,),
        ).fetchone()[0]
        ts = now_fn().strftime("%Y-%m-%d %H:%M:%S")
        cur.execute(
            "INSERT INTO todocategory "
            "(user_id, name, color_key, position, created_at, updated_at) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (user_id, cleaned, color, position, ts, ts),
        )
        new_id = cur.lastrowid
    with session_scope() as s:
        row = s.get(TodoCategory, new_id)
        return _category_dict(row)


def update_category(
    user_id: int, category_id: int, *, name: object = None, color_key: object = None,
) -> dict:
    from .models import TodoCategory, now as now_fn

    cleaned = _clean_category_name(name) if name is not None else None
    color = _check_color(color_key) if color_key is not None else None
    if cleaned is None and color is None:
        raise CategoryError("nothing to change")
    with _immediate() as cur:
        row = cur.execute(
            "SELECT id FROM todocategory WHERE id = ? AND user_id = ?",
            (category_id, user_id),
        ).fetchone()
        if row is None:
            raise CategoryNotFound()
        if cleaned is not None:
            dup = cur.execute(
                "SELECT id FROM todocategory "
                "WHERE user_id = ? AND lower(name) = lower(?) AND id != ?",
                (user_id, cleaned, category_id),
            ).fetchone()
            if dup:
                raise CategoryError("Category name already exists")
        ts = now_fn().strftime("%Y-%m-%d %H:%M:%S")
        if cleaned is not None and color is not None:
            cur.execute(
                "UPDATE todocategory SET name = ?, color_key = ?, updated_at = ? "
                "WHERE id = ? AND user_id = ?",
                (cleaned, color, ts, category_id, user_id),
            )
        elif cleaned is not None:
            cur.execute(
                "UPDATE todocategory SET name = ?, updated_at = ? "
                "WHERE id = ? AND user_id = ?",
                (cleaned, ts, category_id, user_id),
            )
        else:
            cur.execute(
                "UPDATE todocategory SET color_key = ?, updated_at = ? "
                "WHERE id = ? AND user_id = ?",
                (color, ts, category_id, user_id),
            )
    with session_scope() as s:
        updated = s.get(TodoCategory, category_id)
        return _category_dict(updated)


def delete_category(user_id: int, category_id: int) -> None:
    """Remove a category and its links. To-do rows stay."""
    with _immediate() as cur:
        row = cur.execute(
            "SELECT id FROM todocategory WHERE id = ? AND user_id = ?",
            (category_id, user_id),
        ).fetchone()
        if row is None:
            raise CategoryNotFound()
        count = cur.execute(
            "SELECT COUNT(*) FROM todocategory WHERE user_id = ?", (user_id,)
        ).fetchone()[0]
        if count <= 1:
            raise CategoryError("At least one category must remain")
        cur.execute(
            "DELETE FROM todocategorylink WHERE category_id = ? AND user_id = ?",
            (category_id, user_id),
        )
        cur.execute(
            "DELETE FROM todocategory WHERE id = ? AND user_id = ?",
            (category_id, user_id),
        )


def delete_todo_links(s: Session, user_id: int, todo_ids: list[int]) -> None:
    """Drop category links for these to-dos. The to-do rows are the caller's."""
    from .models import TodoCategoryLink

    if not todo_ids:
        return
    for link in s.exec(
        select(TodoCategoryLink).where(
            TodoCategoryLink.user_id == user_id,
            TodoCategoryLink.todo_id.in_(todo_ids),
        )
    ).all():
        s.delete(link)


def delete_user_categories(s: Session, user_id: int) -> None:
    """Remove an account's categories and links before the account itself goes.

    SQLite reuses row ids. Leaving these behind would hand the next account
    that lands on this id the previous one's tags.
    """
    from .models import TodoCategory, TodoCategoryLink

    for link in s.exec(
        select(TodoCategoryLink).where(TodoCategoryLink.user_id == user_id)
    ).all():
        s.delete(link)
    for cat in s.exec(
        select(TodoCategory).where(TodoCategory.user_id == user_id)
    ).all():
        s.delete(cat)


def replace_todo_links(s: Session, user_id: int, todo_id: int, category_ids: list[int]) -> None:
    """Replace a to-do's links. Every id must belong to `user_id`."""
    from .models import TodoCategory, TodoCategoryLink

    if len(category_ids) > CATEGORY_CAP:
        raise CategoryError(f"A to-do can have at most {CATEGORY_CAP} categories")
    owned = {
        row.id
        for row in s.exec(
            select(TodoCategory).where(TodoCategory.user_id == user_id)
        ).all()
    }
    if any(cid not in owned for cid in category_ids):
        raise CategoryError("Unknown category")
    for link in s.exec(
        select(TodoCategoryLink).where(
            TodoCategoryLink.user_id == user_id,
            TodoCategoryLink.todo_id == todo_id,
        )
    ).all():
        s.delete(link)
    s.flush()
    for cid in category_ids:
        s.add(TodoCategoryLink(todo_id=todo_id, category_id=cid, user_id=user_id))


def categories_by_todo(s: Session, user_id: int, todo_ids: list[int]) -> dict[int, list[dict]]:
    """Categories on each to-do, ordered by position then id. Stale ids dropped."""
    from .models import TodoCategory, TodoCategoryLink

    if not todo_ids:
        return {}
    cats = s.exec(
        select(TodoCategory)
        .where(TodoCategory.user_id == user_id)
        .order_by(TodoCategory.position, TodoCategory.id)
    ).all()
    by_id = {cat.id: cat for cat in cats}
    grouped: dict[int, list] = {todo_id: [] for todo_id in todo_ids}
    links = s.exec(
        select(TodoCategoryLink).where(
            TodoCategoryLink.user_id == user_id,
            TodoCategoryLink.todo_id.in_(todo_ids),
        )
    ).all()
    for link in links:
        cat = by_id.get(link.category_id)
        if cat is not None and link.todo_id in grouped:
            grouped[link.todo_id].append(cat)
    out: dict[int, list[dict]] = {}
    for todo_id, items in grouped.items():
        items.sort(key=lambda cat: (cat.position, cat.id or 0))
        out[todo_id] = [
            {"id": cat.id, "name": cat.name, "color_key": cat.color_key}
            for cat in items
        ]
    return out


def apply_links_if_untagged(user_id: int, pairs: list[tuple[int, list[int]]]) -> int:
    """Attach auto-tags only where the to-do still has none.

    A manual edit that landed while classification was in flight is left
    exactly as the user saved it. Returns how many to-dos gained a tag.
    """
    from .models import Todo, TodoCategory, TodoCategoryLink

    tagged = 0
    with session_scope() as s:
        for todo_id, category_ids in pairs:
            if not category_ids:
                continue
            todo = s.get(Todo, todo_id)
            if todo is None or todo.user_id != user_id:
                continue
            existing = s.exec(
                select(TodoCategoryLink)
                .join(
                    TodoCategory,
                    (TodoCategory.id == TodoCategoryLink.category_id)
                    & (TodoCategory.user_id == user_id),
                )
                .where(
                    TodoCategoryLink.user_id == user_id,
                    TodoCategoryLink.todo_id == todo_id,
                )
            ).first()
            if existing is not None:
                continue
            try:
                replace_todo_links(s, user_id, todo_id, category_ids)
            except CategoryError:
                continue
            tagged += 1
    return tagged
