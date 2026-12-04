"""MCP contract tests for mcp/server.py (BL-005-T01 .. BL-005-T08).

Each test talks to mcp/server.py over real MCP stdio (mcp.ClientSession) while
the server talks to a live FastAPI backend (uvicorn on 127.0.0.1, ephemeral
port, throwaway DATA_DIR, mock engines). Nothing on the HTTP side is mocked.

Run:
    pip install -r mcp/requirements-dev.txt -r backend/requirements.txt
    TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python -m pytest mcp/test_mcp_server.py

Never hardcode a full-length API key literal in this file: the public export
secret gate scans it. Build bogus keys at runtime instead.
"""
from __future__ import annotations

import asyncio
import atexit
import json
import os
import re
import shutil
import socket
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path

import pytest

MCP_DIR = Path(__file__).resolve().parent
SERVER_PY = MCP_DIR / "server.py"
BACKEND_DIR = MCP_DIR.parent / "backend"
sys.path.insert(0, str(BACKEND_DIR))

# The backend reads its settings at import time, so the isolated environment
# has to be in place before app.main is imported.
_DATA_DIR = tempfile.mkdtemp(prefix="ps-mcp-stdio-test-")
atexit.register(shutil.rmtree, _DATA_DIR, True)
os.environ["DATA_DIR"] = _DATA_DIR
os.environ["ADMIN_EMAIL"] = "owner@example.com"
os.environ["ADMIN_PASSWORD"] = "owner-pass-1234"
os.environ["TRANSCRIBE_ENGINE"] = "mock"
os.environ["LLM_ENGINE"] = "mock"
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

import uvicorn  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from mcp import ClientSession, StdioServerParameters  # noqa: E402
from mcp.client.stdio import stdio_client  # noqa: E402

from app.db import session_scope  # noqa: E402
from app.main import app  # noqa: E402
from app.models import Mode, Note, Recording, SyncStatus  # noqa: E402

OWNER = {"email": "owner@example.com", "password": "owner-pass-1234"}
ID_LINE = re.compile(r"^\s+\[(\d+)\]")
EXPECTED_TOOLS = {
    "list_todos": set(),
    "create_todo": {"text"},
    "complete_todo": {"todo_id"},
    "update_todo": {"todo_id"},
    "delete_todo": {"todo_id"},
    "list_notes": set(),
    "get_note": {"note_id"},
    "create_note": {"title", "text"},
    "update_note": {"note_id"},
    "delete_note": {"note_id"},
}
AUTH_ERR = "Error: Authentication failed (401 Unauthorized)"
NOT_FOUND = "Error: Resource not found (404)"


# --- fixtures ----------------------------------------------------------------

def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


@pytest.fixture(scope="session")
def backend_url():
    port = _free_port()
    server = uvicorn.Server(
        uvicorn.Config(app, host="127.0.0.1", port=port, log_level="warning", lifespan="on")
    )
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    deadline = time.time() + 20
    while not server.started:
        if time.time() > deadline or not thread.is_alive():
            raise RuntimeError("uvicorn did not start")
        time.sleep(0.05)
    yield f"http://127.0.0.1:{port}"
    server.should_exit = True
    thread.join(timeout=10)


@pytest.fixture(scope="session")
def admin(backend_url):
    client = TestClient(app)
    assert client.post("/api/login", json=OWNER).status_code == 200
    return client


class Account:
    def __init__(self, client: TestClient, user_id: int, key: str, key_id: int):
        self.client = client
        self.user_id = user_id
        self.key = key
        self.key_id = key_id

    def api(self, method: str, path: str, **kwargs):
        res = self.client.request(method, path, headers={"X-API-Key": self.key}, **kwargs)
        assert res.is_success, (path, res.status_code, res.text)
        return res.json()


@pytest.fixture
def new_account(admin):
    """A fresh account with its own API key, so tests never see each other's rows."""

    def make() -> Account:
        email = f"u-{uuid.uuid4().hex[:10]}@example.com"
        creds = {"email": email, "password": "account-pass-1234"}
        res = admin.post("/api/admin/users", json={**creds, "is_admin": False})
        assert res.status_code == 200, res.text
        user_id = res.json()["user"]["id"]
        client = TestClient(app)
        assert client.post("/api/login", json=creds).status_code == 200
        key_res = client.post("/api/keys", json={"name": "mcp-test"}).json()
        return Account(client, user_id, key_res["key"], key_res["id"])

    return make


def run_mcp(url: str, key: str, steps):
    """Start mcp/server.py over stdio, run `await steps(call, session)`, return its result."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("AI_SCRIBE_")}
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    params = StdioServerParameters(
        command=sys.executable,
        args=[str(SERVER_PY), "--url", url, "--key", key],
        env=env,
    )

    async def main():
        async with stdio_client(params) as (read, write):
            async with ClientSession(read, write) as session:
                await session.initialize()

                async def call(tool: str, **arguments) -> str:
                    result = await session.call_tool(tool, arguments)
                    return "\n".join(c.text for c in result.content if getattr(c, "text", None))

                return await steps(call, session)

    return asyncio.run(main())


def schema_of(tool) -> dict:
    """mcp 1.x calls it inputSchema, mcp 2.x input_schema."""
    schema = getattr(tool, "input_schema", None)
    return schema if schema is not None else tool.inputSchema


def ids(text: str) -> list[int]:
    return [int(m.group(1)) for line in text.splitlines() if (m := ID_LINE.match(line))]


def line_for(text: str, item_id: int) -> str:
    for line in text.splitlines():
        m = ID_LINE.match(line)
        if m and int(m.group(1)) == item_id:
            return line
    raise AssertionError(f"id {item_id} not in:\n{text}")


def created_id(text: str) -> int:
    m = re.search(r"#(\d+)", text)
    assert m, text
    return int(m.group(1))


def insert_meeting(user_id: int, title: str) -> int:
    """A processed meeting note. The API cannot create one, so it goes in directly."""
    with session_scope() as s:
        uid = f"mtg-{uuid.uuid4().hex[:8]}"
        rec = Recording(user_id=user_id, uid=uid, mode=Mode.meeting,
                        status=SyncStatus.done, duration_s=600, note_rev=1)
        s.add(rec)
        s.flush()
        note = Note(
            user_id=user_id, recording_id=rec.id, uid=uid, title=title,
            category="meeting", tags="standup",
            cleaned_text="", raw_transcript="Raw words spoken in the standup.",
            summary="Team agreed the release plan.",
            topics_json=json.dumps([{
                "headline": "Release plan", "discussion": "Ship on Friday",
                "decisions": ["Freeze main on Thursday"],
            }]),
            open_json=json.dumps(["Who owns the changelog?"]),
        )
        s.add(note)
        s.flush()
        return note.id


# --- tests -------------------------------------------------------------------

def test_BL_005_T01_tools_listed_with_schemas(backend_url, new_account):
    acct = new_account()

    async def steps(call, session):
        return (await session.list_tools()).tools

    tools = run_mcp(backend_url, acct.key, steps)
    by_name = {t.name: t for t in tools}
    assert set(by_name) == set(EXPECTED_TOOLS)
    for name, required in EXPECTED_TOOLS.items():
        tool = by_name[name]
        assert tool.description and tool.description.strip(), name
        schema = schema_of(tool)
        assert set(schema.get("required", [])) == required, name
        assert required <= set(schema.get("properties", {})), name
    assert set(schema_of(by_name["update_todo"])["properties"]) == {"todo_id", "text", "due_date", "status"}
    assert set(schema_of(by_name["list_notes"])["properties"]) == {"query", "tag", "mode", "limit"}
    assert set(schema_of(by_name["list_todos"])["properties"]) == {"status", "group"}
    assert set(schema_of(by_name["update_note"])["properties"]) == {"note_id", "title", "text", "category", "tags"}


def test_BL_005_T02_todo_lifecycle(backend_url, new_account):
    acct = new_account()
    note = acct.api("POST", "/api/notes", json={"title": "Project Alpha", "cleaned_text": "body"})

    async def steps(call, session):
        out = {}
        out["a"] = created_id(await call("create_todo", text="Due late", due_date="2026-10-15"))
        out["b"] = created_id(await call("create_todo", text="Undated standalone"))
        out["c"] = created_id(await call("create_todo", text="Due early", due_date="2026-01-05"))
        out["d"] = created_id(await call("create_todo", text="Attached", note_id=note["id"]))
        out["due"] = await call("list_todos", status="open", group="due")
        out["source"] = await call("list_todos", status="open", group="source")
        out["complete"] = await call("complete_todo", todo_id=out["a"])
        out["done"] = await call("list_todos", status="done")
        out["open_after"] = await call("list_todos", status="open")
        out["text"] = await call("update_todo", todo_id=out["c"], text="Due early, renamed")
        out["clear"] = await call("update_todo", todo_id=out["c"], due_date="")
        out["to_done"] = await call("update_todo", todo_id=out["c"], status="done")
        out["state_done"] = acct.api("GET", "/api/todos?status=all")
        out["to_open"] = await call("update_todo", todo_id=out["c"], status="open")
        out["delete"] = await call("delete_todo", todo_id=out["b"])
        out["all"] = await call("list_todos", status="all", group="source")
        return out

    r = run_mcp(backend_url, acct.key, steps)
    a, b, c, d = r["a"], r["b"], r["c"], r["d"]

    # group="due": ascending due date, undated last, ties by id.
    assert ids(r["due"]) == [c, a, b, d]
    assert "[Due: 2026-01-05]" in line_for(r["due"], c)
    # group="source": backend newest-first order, annotated, no grouping.
    assert ids(r["source"]) == [d, c, b, a]
    assert "(from: Project Alpha)" in line_for(r["source"], d)
    for t in (a, b, c):
        assert "(from: General Tasks)" in line_for(r["source"], t)

    assert r["complete"] == f"To-do #{a} marked as completed (done)."
    assert ids(r["done"]) == [a] and "✓" in line_for(r["done"], a)
    assert a not in ids(r["open_after"])

    assert "text='Due early, renamed'" in r["text"]
    assert "due='None'" in r["clear"]
    assert "status='done'" in r["to_done"]
    c_row = next(t for t in r["state_done"] if t["id"] == c)
    assert c_row["due_date"] is None and c_row["status"] == "done"
    assert "status='open'" in r["to_open"]

    assert r["delete"] == f"To-do #{b} permanently deleted."
    assert b not in ids(r["all"]) and {a, c, d} <= set(ids(r["all"]))
    rows = {t["id"]: t for t in acct.api("GET", "/api/todos?status=all")}
    assert rows[a]["status"] == "done" and rows[c]["status"] == "open"


def test_BL_005_T03_note_lifecycle(backend_url, new_account):
    acct = new_account()

    async def steps(call, session):
        out = {}
        out["create"] = await call("create_note", title="Project Beta", text="Beta body text",
                                   category="dev", tags="Work, MCP")
        nid = out["nid"] = created_id(out["create"])
        out["todo"] = created_id(await call("create_todo", text="Beta follow-up", note_id=nid))
        out["list"] = await call("list_notes")
        out["get"] = await call("get_note", note_id=nid)
        out["update"] = await call("update_note", note_id=nid, title="Project Beta v2",
                                   text="New body", category="ops", tags="")
        out["after_update"] = acct.api("GET", f"/api/notes/{nid}")
        out["delete"] = await call("delete_note", note_id=nid)
        out["get_after"] = await call("get_note", note_id=nid)
        out["todos_after"] = acct.api("GET", "/api/todos?status=all")
        return out

    r = run_mcp(backend_url, acct.key, steps)
    nid = r["nid"]
    assert r["create"] == f"Created note #{nid}: 'Project Beta' with 14 characters."
    line = line_for(r["list"], nid)
    assert "Project Beta" in line and "[work, mcp]" in line and "(1 open tasks)" in line

    got = r["get"]
    assert f"Note #{nid}: Project Beta" in got
    assert "Category: dev" in got and "Tags: work, mcp" in got
    assert "Associated To-Dos:" in got and f"[{r['todo']}] ○ Beta follow-up" in got
    assert "Content / Cleaned Text:\nBeta body text" in got

    assert r["update"] == f"Note #{nid} updated successfully."
    upd = r["after_update"]
    assert (upd["title"], upd["cleaned_text"], upd["category"], upd["tags"]) == (
        "Project Beta v2", "New body", "ops", [])

    assert r["delete"] == f"Note #{nid} and its associated items deleted."
    assert r["get_after"].startswith(NOT_FOUND)
    assert all(t["id"] != r["todo"] for t in r["todos_after"])


def test_BL_005_T04_modes_limit_and_meeting_render(backend_url, new_account):
    acct = new_account()
    quick = acct.api("POST", "/api/notes", json={"title": "Quick idea", "cleaned_text": "q"})["id"]
    quick2 = acct.api("POST", "/api/notes", json={"title": "Second idea", "cleaned_text": "q2"})["id"]
    meeting = insert_meeting(acct.user_id, "Weekly standup")

    async def steps(call, session):
        return {
            m: await call("list_notes", mode=m) for m in ("quicknote", "note", "meeting", "all")
        } | {
            "limit1": await call("list_notes", limit=1),
            "limit0": await call("list_notes", limit=0),
            "limit_neg": await call("list_notes", limit=-3),
            "bad_mode": await call("list_notes", mode="podcast"),
            "get": await call("get_note", note_id=meeting),
        }

    r = run_mcp(backend_url, acct.key, steps)
    assert set(ids(r["quicknote"])) == {quick, quick2}
    assert set(ids(r["note"])) == {quick, quick2}
    assert ids(r["meeting"]) == [meeting]
    assert "MEETING" in line_for(r["meeting"], meeting)
    assert set(ids(r["all"])) == {quick, quick2, meeting}

    assert r["limit1"].startswith("Found 3 note(s) (showing top 1):") and len(ids(r["limit1"])) == 1
    assert r["limit0"] == "Error: limit must be at least 1."
    assert r["limit_neg"] == "Error: limit must be at least 1."
    assert r["bad_mode"] == (
        "Error: invalid mode 'podcast'. Expected 'all', 'quicknote', 'note', or 'meeting'.")

    got = r["get"]
    assert "Mode: meeting" in got
    assert "Summary:\nTeam agreed the release plan." in got
    assert "Key Topics Discussed:" in got and "• Release plan: Ship on Friday" in got
    assert "- Decision: Freeze main on Thursday" in got
    assert "Open Issues / Unresolved:" in got and "• Who owns the changelog?" in got
    assert "Raw Transcript:\nRaw words spoken in the standup." in got
    assert "Content / Cleaned Text" not in got

    # The backend itself accepts mode=quicknote as an alias of mode=note.
    direct = acct.api("GET", "/api/notes?mode=quicknote")
    assert {n["id"] for n in direct} == {quick, quick2}


def test_BL_005_T04_quicknote_is_sent_as_note_on_the_wire(monkeypatch):
    """Older backends only know mode=note, so the client must not send mode=quicknote."""
    import importlib.util

    monkeypatch.setattr(sys, "argv", [str(SERVER_PY), "--key", ""])
    spec = importlib.util.spec_from_file_location("ai_scribe_mcp_server", SERVER_PY)
    server = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(server)
    sent: list[str] = []

    async def fake_request(method, path, **kwargs):
        sent.append(path)
        return []

    monkeypatch.setattr(server, "_api_request", fake_request)
    for mode in ("quicknote", "note", "meeting", "all"):
        asyncio.run(server.list_notes(mode=mode, query="a&b", tag="x y"))
    assert sent == [
        "/api/notes?mode=note&q=a%26b&tag=x+y",
        "/api/notes?mode=note&q=a%26b&tag=x+y",
        "/api/notes?mode=meeting&q=a%26b&tag=x+y",
        "/api/notes?mode=all&q=a%26b&tag=x+y",
    ]


def test_BL_005_T05_query_and_tag_are_url_encoded(backend_url, new_account):
    acct = new_account()
    target_title = "Q&A #1 = 100% café"
    target = acct.api("POST", "/api/notes", json={
        "title": target_title, "cleaned_text": "body", "tags": ["ops&dev"]})["id"]
    # Decoys that a broken query string would match instead (q=Q, tag=ops, 'C  ').
    acct.api("POST", "/api/notes", json={"title": "Q decoy", "cleaned_text": "x", "tags": ["ops"]})
    plus = acct.api("POST", "/api/notes", json={"title": "C++ tips", "cleaned_text": "x"})["id"]
    acct.api("POST", "/api/notes", json={"title": "C  spaced", "cleaned_text": "x"})

    async def steps(call, session):
        return {
            "query": await call("list_notes", query=target_title),
            "tag": await call("list_notes", tag="ops&dev"),
            "plus": await call("list_notes", query="C++"),
            "inject": await call("list_notes", query="zzz&mode=meeting&tag=ops"),
            "both": await call("list_notes", query="100% café", tag="ops&dev", mode="quicknote"),
        }

    r = run_mcp(backend_url, acct.key, steps)
    assert ids(r["query"]) == [target]
    assert target_title in line_for(r["query"], target)
    assert ids(r["tag"]) == [target]
    assert ids(r["plus"]) == [plus]
    assert r["inject"] == "No notes found matching criteria."
    assert ids(r["both"]) == [target]


def test_BL_005_T06_auth_errors_keep_session_alive(backend_url, new_account):
    acct = new_account()
    bogus = "psk_live_" + "x" * 24

    async def no_key(call, session):
        return [await call("list_todos"), await call("list_notes"), await call("get_note", note_id=1)]

    for res in run_mcp(backend_url, "", no_key):
        assert res.startswith(AUTH_ERR), res
    for res in run_mcp(backend_url, bogus, no_key):
        assert res.startswith(AUTH_ERR), res

    async def revoked(call, session):
        before = await call("list_todos")
        res = acct.client.delete(f"/api/keys/{acct.key_id}")
        assert res.status_code == 200 and res.json()["revoked"] is True
        after = [await call("list_todos"), await call("create_todo", text="should fail")]
        tools = (await session.list_tools()).tools   # session still answers
        return before, after, tools

    before, after, tools = run_mcp(backend_url, acct.key, revoked)
    assert before == "No open to-dos found."
    for res in after:
        assert res == (
            "Error: Authentication failed (401 Unauthorized). Please verify your AI_SCRIBE_API_KEY.")
    assert len(tools) == len(EXPECTED_TOOLS)


def test_BL_005_T07_not_found_and_tenant_isolation(backend_url, new_account):
    me, other = new_account(), new_account()
    other_note = other.api("POST", "/api/notes", json={
        "title": "Zebra secret plan", "cleaned_text": "private", "tags": ["secret"]})["id"]
    other_meeting = insert_meeting(other.user_id, "Zebra board meeting")
    other_todo = other.api("POST", "/api/todos", json={"text": "Zebra private task", "note_id": other_note})["id"]
    other_loose = other.api("POST", "/api/todos", json={"text": "Zebra loose task", "due_date": "2026-02-02"})["id"]
    mine = me.api("POST", "/api/notes", json={"title": "My own note", "cleaned_text": "mine"})["id"]
    my_todo = me.api("POST", "/api/todos", json={"text": "My own task"})["id"]
    missing = 987654

    async def probes(call, session):
        out = []
        for nid in (other_note, other_meeting, missing):
            out.append(await call("get_note", note_id=nid))
            out.append(await call("update_note", note_id=nid, title="hijacked"))
            out.append(await call("delete_note", note_id=nid))
            out.append(await call("create_todo", text="attach", note_id=nid))
        for tid in (other_todo, other_loose, missing):
            out.append(await call("complete_todo", todo_id=tid))
            out.append(await call("update_todo", todo_id=tid, text="hijacked"))
            out.append(await call("delete_todo", todo_id=tid))
        lists = [await call("list_notes", mode=m) for m in ("all", "quicknote", "note", "meeting")]
        lists.append(await call("list_notes", query="Zebra"))
        lists.append(await call("list_notes", tag="secret"))
        lists += [await call("list_todos", status="all", group=g) for g in ("due", "source")]
        return out, lists

    errors, lists = run_mcp(backend_url, me.key, probes)
    for res in errors:
        assert res.startswith(NOT_FOUND), res
    foreign = {other_note, other_meeting, other_todo, other_loose}
    for text in lists:
        assert "Zebra" not in text, text
        assert not foreign & set(ids(text)), text
    assert set(ids(lists[0])) == {mine}
    assert set(ids(lists[-1])) == {my_todo}

    async def owner_view(call, session):
        return [await call("list_notes"), await call("list_todos", status="all"),
                await call("get_note", note_id=other_note)]

    notes, todos, got = run_mcp(backend_url, other.key, owner_view)
    assert set(ids(notes)) == {other_note, other_meeting}
    assert set(ids(todos)) == {other_todo, other_loose}
    assert "Zebra secret plan" in got and "Zebra private task" in got
    assert all(t["status"] == "open" for t in other.api("GET", "/api/todos?status=all"))


def test_BL_005_T08_validation_and_backend_down(backend_url, new_account):
    acct = new_account()
    note = acct.api("POST", "/api/notes", json={"title": "Validate me", "cleaned_text": "x"})["id"]
    todo = acct.api("POST", "/api/todos", json={"text": "Validate task"})["id"]
    many_tags = ",".join(f"t{i}" for i in range(13))

    async def steps(call, session):
        return {
            "blank_create": await call("create_todo", text="   "),
            "bad_due_create": await call("create_todo", text="x", due_date="next-friday"),
            "blank_update": await call("update_todo", todo_id=todo, text="   "),
            "bad_due_update": await call("update_todo", todo_id=todo, due_date="not-a-date"),
            "bad_status_update": await call("update_todo", todo_id=todo, status="archived"),
            "noop_todo": await call("update_todo", todo_id=todo),
            "tags": await call("update_note", note_id=note, tags=many_tags),
            "noop_note": await call("update_note", note_id=note),
        }

    r = run_mcp(backend_url, acct.key, steps)
    for k in ("blank_create", "bad_due_create", "blank_update", "bad_due_update", "bad_status_update"):
        assert r[k].startswith("Error: AI-Scribe API error (400): "), (k, r[k])
    assert r["tags"].startswith("Error: AI-Scribe API error (422): "), r["tags"]
    assert r["noop_todo"] == "No update parameters provided."
    assert r["noop_note"] == "No update parameters provided."
    assert acct.api("GET", "/api/todos")[0]["text"] == "Validate task"
    assert acct.api("GET", f"/api/notes/{note}")["tags"] == []

    # Backend down. Local validation must answer before any HTTP call, so on a
    # dead port it still returns the validation error, not a connect error.
    dead = f"http://127.0.0.1:{_free_port()}"

    async def offline(call, session):
        return {
            "status": await call("list_todos", status="completed"),
            "group": await call("list_todos", group="priority"),
            "limit": await call("list_notes", limit=0),
            "mode": await call("list_notes", mode="podcast"),
            "list": await call("list_todos"),
            "get": await call("get_note", note_id=1),
        }

    o = run_mcp(dead, acct.key, offline)
    assert o["status"] == "Error: invalid status 'completed'. Expected 'open', 'done', or 'all'."
    assert o["group"] == "Error: invalid group 'priority'. Expected 'due' or 'source'."
    assert o["limit"] == "Error: limit must be at least 1."
    assert o["mode"].startswith("Error: invalid mode 'podcast'.")
    for k in ("list", "get"):
        assert o[k].startswith(f"Error: Failed to connect to AI-Scribe at {dead}"), o[k]
