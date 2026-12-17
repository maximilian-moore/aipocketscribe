"""BL-013-T07: an existing database gains categories without losing to-dos.

Run: python test_bl013_upgrade.py

The file is built in the pre-BL-013 shape — a user and a to-do, no
todocategory table, no categories_initialized column — and then the current
app is imported against it.
"""
import os
import sqlite3
import sys
import tempfile

DATA = tempfile.mkdtemp(prefix="ps-bl013-upgrade-")
db = sqlite3.connect(f"{DATA}/pocketscribe.db")
db.executescript("""
CREATE TABLE user (
  id INTEGER PRIMARY KEY,
  email VARCHAR NOT NULL,
  password_hash VARCHAR NOT NULL DEFAULT '',
  display_name VARCHAR NOT NULL DEFAULT '',
  is_admin BOOLEAN NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT 1,
  token_version INTEGER NOT NULL DEFAULT 1,
  created_at DATETIME,
  last_login_at DATETIME
);
CREATE UNIQUE INDEX ix_user_email ON user (email);
INSERT INTO user (id, email, password_hash, display_name, is_admin, is_active, token_version)
VALUES (1, 'owner@example.com', 'x', 'owner', 1, 1, 1);
CREATE TABLE todo (
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL DEFAULT 0,
  note_id INTEGER,
  text VARCHAR NOT NULL,
  owner VARCHAR,
  due VARCHAR,
  status VARCHAR,
  created_at DATETIME,
  updated_at DATETIME,
  due_date DATE,
  due_from_transcript BOOLEAN NOT NULL DEFAULT 0
);
INSERT INTO todo (id, user_id, note_id, text, status)
VALUES (1, 1, NULL, 'pay the old invoice', 'open');
""")
db.commit()
db.close()

os.environ["DATA_DIR"] = DATA
os.environ["ADMIN_EMAIL"] = "owner@example.com"
os.environ["ADMIN_PASSWORD"] = "owner-pass-1234"
os.environ["TRANSCRIBE_ENGINE"] = "mock"
os.environ["LLM_ENGINE"] = "mock"
os.environ.pop("DEVICE_PAIRING_TOKEN", None)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402
from app.db import init_db  # noqa: E402
from app.security import hash_password  # noqa: E402


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def table_names(conn):
    return {
        row[0]
        for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
    }


def main():
    conn = sqlite3.connect(f"{DATA}/pocketscribe.db")
    check("todocategory" in table_names(conn), "BL-013-T07 migration creates todocategory")
    check("todocategorylink" in table_names(conn), "BL-013-T07 migration creates todocategorylink")
    user_cols = {row[1] for row in conn.execute("PRAGMA table_info(user)")}
    check("categories_initialized" in user_cols,
          "BL-013-T07 migration adds user.categories_initialized")
    seeded = conn.execute(
        "SELECT name FROM todocategory WHERE user_id = 1 ORDER BY position, id"
    ).fetchall()
    check([row[0] for row in seeded] == ["Private", "Work"],
          "BL-013-T07 a zero-category user is seeded with Private and Work")
    flag = conn.execute("SELECT categories_initialized FROM user WHERE id = 1").fetchone()[0]
    check(flag == 1, "BL-013-T07 seeding sets categories_initialized")
    kept = conn.execute("SELECT text FROM todo WHERE id = 1").fetchone()[0]
    check(kept == "pay the old invoice", "BL-013-T07 the pre-existing to-do is still there")

    # A user who already has a category must not also receive the defaults.
    conn.execute("DELETE FROM todocategory")
    conn.execute("UPDATE user SET categories_initialized = 0 WHERE id = 1")
    conn.execute(
        "INSERT INTO todocategory (user_id, name, color_key, position, created_at, updated_at) "
        "VALUES (1, 'Family', 'ochre', 0, '2026-01-01 00:00:00', '2026-01-01 00:00:00')"
    )
    conn.commit()
    conn.close()

    init_db()
    conn = sqlite3.connect(f"{DATA}/pocketscribe.db")
    names = [row[0] for row in conn.execute(
        "SELECT name FROM todocategory WHERE user_id = 1 ORDER BY position, id"
    )]
    check(names == ["Family"],
          "BL-013-T07 a user who already has a category is not re-seeded")
    check(conn.execute("SELECT text FROM todo WHERE id = 1").fetchone()[0] == "pay the old invoice",
          "BL-013-T07 the to-do is still there after the second migrate")

    init_db()
    names = [row[0] for row in conn.execute(
        "SELECT name FROM todocategory WHERE user_id = 1 ORDER BY name"
    )]
    check(names == ["Family"], "BL-013-T07 a repeat startup does not insert anything")
    conn.close()

    # The row is readable through the API, not only through sqlite.
    hashed = hash_password("owner-pass-1234")
    conn = sqlite3.connect(f"{DATA}/pocketscribe.db")
    conn.execute("UPDATE user SET password_hash = ? WHERE id = 1", (hashed,))
    conn.commit()
    conn.close()
    client = TestClient(app)
    check(client.post("/api/login", json={
        "email": "owner@example.com", "password": "owner-pass-1234",
    }).status_code == 200, "BL-013-T07 the migrated account can sign in")
    todos = client.get("/api/todos?status=all").json()
    check(len(todos) == 1 and todos[0]["text"] == "pay the old invoice",
          "BL-013-T07 GET /api/todos still returns the pre-existing to-do")
    check(todos[0]["categories"] == [],
          "BL-013-T07 the pre-existing to-do stays untagged")
    print("ALL PASS")


if __name__ == "__main__":
    main()
