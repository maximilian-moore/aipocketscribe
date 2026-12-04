"""Test MCP & API Key integrations, standalone todos, and manual note creation.

Run: python test_mcp_api.py
"""
import os
import tempfile

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-mcp-test-"))
os.environ.setdefault("ADMIN_EMAIL", "owner@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "owner-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402

OWNER = {"email": "owner@example.com", "password": "owner-pass-1234"}
STRANGER = {"email": "stranger@example.com", "password": "stranger-pass-1234"}


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def main():
    owner = TestClient(app)
    check(owner.post("/api/login", json=OWNER).status_code == 200, "owner signs in")

    # Create stranger account
    owner.post("/api/admin/users", json={**STRANGER, "is_admin": False})
    stranger = TestClient(app)
    check(stranger.post("/api/login", json=STRANGER).status_code == 200, "stranger signs in")

    # 1. Mint an API key
    res = owner.post("/api/keys", json={"name": "Claude Desktop"})
    check(res.status_code == 200, "API key creation succeeds")
    key_data = res.json()
    check("key" in key_data and key_data["key"].startswith("psk_live_"), "plaintext key returned")
    api_key = key_data["key"]
    key_id = key_data["id"]

    # 2. List API keys
    keys = owner.get("/api/keys").json()
    check(len(keys) == 1 and keys[0]["id"] == key_id and not keys[0]["revoked"], "listed keys contain new key")

    # 3. Test API Key Auth via Bearer and X-API-Key
    anon = TestClient(app)  # no cookies
    res_unauth = anon.get("/api/todos")
    check(res_unauth.status_code == 401, "unauthenticated request is blocked")

    res_bearer = anon.get("/api/todos", headers={"Authorization": f"Bearer {api_key}"})
    check(res_bearer.status_code == 200, "Bearer token authorizes request")

    res_header = anon.get("/api/todos", headers={"X-API-Key": api_key})
    check(res_header.status_code == 200, "X-API-Key header authorizes request")

    res_bad = anon.get("/api/todos", headers={"Authorization": "Bearer bad-token-123"})
    check(res_bad.status_code == 401, "invalid API key is rejected")

    # 4. Create Standalone To-Do (note_id = None)
    res_todo = anon.post(
        "/api/todos",
        headers={"Authorization": f"Bearer {api_key}"},
        json={"text": "Review architecture PR", "due_date": "2026-10-15"},
    )
    check(res_todo.status_code == 200, "standalone to-do created")
    todo1 = res_todo.json()
    check(todo1["note_id"] is None, "standalone to-do has note_id None")
    check(todo1["text"] == "Review architecture PR", "to-do text matches")

    # Verify listing standalone to-do
    todos = anon.get("/api/todos", headers={"Authorization": f"Bearer {api_key}"}).json()
    check(len(todos) == 1, "to-dos list contains 1 item")
    check(todos[0]["note_title"] == "General Tasks", "standalone to-do labeled 'General Tasks'")

    # 5. Create Text Note directly
    res_note = anon.post(
        "/api/notes",
        headers={"Authorization": f"Bearer {api_key}"},
        json={
            "title": "Meeting with Sarah",
            "cleaned_text": "Discussed e-paper refresh latency and sync timers.",
            "category": "work",
            "tags": ["hardware", "epaper"],
        },
    )
    check(res_note.status_code == 200, "text note created successfully")
    note = res_note.json()
    note_id = note["id"]
    check(note["title"] == "Meeting with Sarah", "note title matches")
    check("epaper" in note["tags"], "note tags match")

    # 6. Create To-Do attached to the note
    res_todo2 = anon.post(
        "/api/todos",
        headers={"Authorization": f"Bearer {api_key}"},
        json={"text": "Benchmark e-paper partial refresh", "note_id": note_id},
    )
    check(res_todo2.status_code == 200, "attached to-do created")
    todo2 = res_todo2.json()
    check(todo2["note_id"] == note_id, "attached to-do references note_id")

    # Verify listing both todos
    todos_all = anon.get("/api/todos", headers={"Authorization": f"Bearer {api_key}"}).json()
    check(len(todos_all) == 2, "to-dos list now has 2 items")

    # 7. Update To-Do status (mark done)
    res_done = anon.patch(
        f"/api/todos/{todo1['id']}",
        headers={"Authorization": f"Bearer {api_key}"},
        json={"done": True},
    )
    check(res_done.status_code == 200 and res_done.json()["status"] == "done", "marked to-do as done")

    # 8. Delete To-Do
    res_del_todo = anon.delete(f"/api/todos/{todo1['id']}", headers={"Authorization": f"Bearer {api_key}"})
    check(res_del_todo.status_code == 200, "to-do deleted")
    remaining_todos = anon.get("/api/todos", headers={"Authorization": f"Bearer {api_key}"}).json()
    check(len(remaining_todos) == 1 and remaining_todos[0]["id"] == todo2["id"], "only 1 to-do remains")

    # 9. Delete Note
    res_del_note = anon.delete(f"/api/notes/{note_id}", headers={"Authorization": f"Bearer {api_key}"})
    check(res_del_note.status_code == 200, "note deleted")

    # 10. Multi-user isolation
    stranger_anon = TestClient(app)
    res_stranger = stranger.get("/api/keys")
    check(len(res_stranger.json()) == 0, "stranger sees no API keys")

    res_hijack = stranger.delete(f"/api/keys/{key_id}")
    check(res_hijack.status_code == 404, "stranger cannot revoke owner's key")

    # 11. Revoke API Key
    res_revoke = owner.delete(f"/api/keys/{key_id}")
    check(res_revoke.status_code == 200 and res_revoke.json()["revoked"] is True, "key marked revoked")
    res_revoked = anon.get("/api/todos", headers={"Authorization": f"Bearer {api_key}"})
    check(res_revoked.status_code == 401, "revoked API key cannot authenticate")

    # 12. Delete revoked API key permanently
    res_del_key = owner.delete(f"/api/keys/{key_id}")
    check(res_del_key.status_code == 200 and res_del_key.json()["deleted"] is True, "permanently delete revoked key")
    check(len(owner.get("/api/keys").json()) == 0, "key is completely removed from database")

    print("\nALL MCP API TESTS PASSED SUCCESSFULLY!")


if __name__ == "__main__":
    main()
