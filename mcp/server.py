#!/usr/bin/env python3
"""AI-Scribe Model Context Protocol (MCP) Server.

Connects AI coding assistants and agents (Claude Desktop, Cursor, Antigravity, etc.)
to an AI-Scribe backend for bidirectional notes and to-dos management.

Configuration via Environment Variables:
  AI_SCRIBE_URL: Base URL of the AI-Scribe instance (e.g. https://notes.example.com or http://localhost:8000)
  AI_SCRIBE_API_KEY: Personal API key generated from the AI-Scribe dashboard (avatar menu -> Device & account -> AI Agents & MCP Integration)

Command Line Flags:
  --url <url>      Override AI_SCRIBE_URL
  --key <key>      Override AI_SCRIBE_API_KEY
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.parse
from typing import Any, Optional

try:
    from mcp.server.mcpserver import MCPServer as FastMCP
except ImportError:
    from mcp.server.fastmcp import FastMCP

import httpx

# --- CLI & ENV Configuration -------------------------------------------------
parser = argparse.ArgumentParser(description="AI-Scribe MCP Server")
parser.add_argument("--url", default=os.environ.get("AI_SCRIBE_URL", "http://localhost:8000"),
                    help="AI-Scribe backend URL (default: http://localhost:8000)")
parser.add_argument("--key", default=os.environ.get("AI_SCRIBE_API_KEY", ""),
                    help="AI-Scribe API Key (psk_live_...)")
args, _ = parser.parse_known_args()

BASE_URL = args.url.rstrip("/")
API_KEY = args.key

mcp = FastMCP(
    name="ai-scribe",
    instructions="Manage AI-Scribe notes, audio transcripts, meetings, and to-do items.",
)


def _headers() -> dict[str, str]:
    h = {"Content-Type": "application/json"}
    if API_KEY:
        h["Authorization"] = f"Bearer {API_KEY}"
        h["X-API-Key"] = API_KEY
    return h


async def _api_request(method: str, path: str, **kwargs) -> Any:
    url = f"{BASE_URL}{path}"
    headers = _headers()
    if "headers" in kwargs:
        headers.update(kwargs.pop("headers"))

    async with httpx.AsyncClient(timeout=20.0) as client:
        try:
            res = await client.request(method, url, headers=headers, **kwargs)
        except httpx.RequestError as exc:
            return {"_error": f"Failed to connect to AI-Scribe at {BASE_URL}: {str(exc)}"}

        if res.status_code == 401:
            return {"_error": "Authentication failed (401 Unauthorized). Please verify your AI_SCRIBE_API_KEY."}
        if res.status_code == 404:
            return {"_error": f"Resource not found (404) at {path}."}
        if not res.is_success:
            return {"_error": f"AI-Scribe API error ({res.status_code}): {res.text}"}

        try:
            return res.json()
        except json.JSONDecodeError:
            return {"text": res.text}


# =============================================================================
# TO-DOS TOOLS
# =============================================================================

@mcp.tool()
async def list_todos(status: str = "open", group: str = "due") -> str:
    """List to-do items from AI-Scribe.

    Args:
        status: Filter by status: 'open', 'done', or 'all' (default: 'open')
        group: Ordering: 'due' (ascending by due date, undated last) or 'source'
            (newest first, each annotated with its source note or 'General Tasks')
    """
    if status not in ("open", "done", "all"):
        return f"Error: invalid status '{status}'. Expected 'open', 'done', or 'all'."
    if group not in ("due", "source"):
        return f"Error: invalid group '{group}'. Expected 'due' or 'source'."
    qs = urllib.parse.urlencode({"status": status, "group": group})
    data = await _api_request("GET", f"/api/todos?{qs}")
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    if not isinstance(data, list) or not data:
        return f"No {status} to-dos found."

    lines = [f"Found {len(data)} {status} to-do(s):"]
    for t in data:
        check = "✓" if t.get("status") == "done" else "○"
        due = f" [Due: {t.get('due_date')}]" if t.get("due_date") else ""
        note = f" (from: {t.get('note_title')})" if t.get("note_title") else ""
        lines.append(f"  [{t.get('id')}] {check} {t.get('text')}{due}{note}")
    return "\n".join(lines)


@mcp.tool()
async def create_todo(text: str, due_date: Optional[str] = None, note_id: Optional[int] = None) -> str:
    """Create a new to-do item in AI-Scribe.

    Can create standalone general tasks (without note_id) or attach to an existing note.

    Args:
        text: The description or title of the action item / task.
        due_date: Optional due date in ISO format YYYY-MM-DD.
        note_id: Optional integer ID of a note to associate this to-do with.
    """
    payload = {"text": text}
    if due_date:
        payload["due_date"] = due_date
    if note_id is not None:
        payload["note_id"] = note_id

    data = await _api_request("POST", "/api/todos", json=payload)
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"

    tid = data.get("id")
    due_str = f", due {data.get('due_date')}" if data.get("due_date") else ""
    return f"Created to-do #{tid}: '{data.get('text')}'{due_str}"


@mcp.tool()
async def complete_todo(todo_id: int) -> str:
    """Mark an existing to-do item as completed (done).

    Args:
        todo_id: The integer ID of the to-do item to close.
    """
    data = await _api_request("PATCH", f"/api/todos/{todo_id}", json={"done": True})
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    return f"To-do #{todo_id} marked as completed (done)."


@mcp.tool()
async def update_todo(
    todo_id: int,
    text: Optional[str] = None,
    due_date: Optional[str] = None,
    status: Optional[str] = None,
) -> str:
    """Update an existing to-do item.

    Args:
        todo_id: The integer ID of the to-do item.
        text: New text/description for the to-do.
        due_date: New due date in YYYY-MM-DD format (or pass empty string to clear).
        status: Set status to 'open' or 'done'.
    """
    payload: dict[str, Any] = {}
    if text is not None:
        payload["text"] = text
    if due_date is not None:
        payload["due_date"] = due_date if due_date else None
    if status is not None:
        payload["status"] = status

    if not payload:
        return "No update parameters provided."

    data = await _api_request("PATCH", f"/api/todos/{todo_id}", json=payload)
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    return f"To-do #{todo_id} updated successfully: text='{data.get('text')}', status='{data.get('status')}', due='{data.get('due_date')}'"


@mcp.tool()
async def delete_todo(todo_id: int) -> str:
    """Permanently delete a to-do item from AI-Scribe.

    Args:
        todo_id: The integer ID of the to-do to delete.
    """
    data = await _api_request("DELETE", f"/api/todos/{todo_id}")
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    return f"To-do #{todo_id} permanently deleted."


# =============================================================================
# NOTES TOOLS
# =============================================================================

@mcp.tool()
async def list_notes(
    query: Optional[str] = None,
    tag: Optional[str] = None,
    mode: str = "all",
    limit: int = 20,
) -> str:
    """Search and list notes recorded in AI-Scribe.

    Args:
        query: Search keyword to filter notes by title, transcript, or topic text.
        tag: Filter notes by a specific tag.
        mode: Filter by mode: 'quicknote' (or 'note'), 'meeting', or 'all' (default: 'all').
        limit: Maximum number of notes to return (default: 20, must be at least 1).
    """
    if limit < 1:
        return "Error: limit must be at least 1."
    if mode not in ("all", "quicknote", "note", "meeting"):
        return f"Error: invalid mode '{mode}'. Expected 'all', 'quicknote', 'note', or 'meeting'."
    # Older backends only understand mode=note for quick notes.
    api_mode = "note" if mode == "quicknote" else mode
    params: dict[str, str] = {"mode": api_mode}
    if query:
        params["q"] = query
    if tag:
        params["tag"] = tag

    data = await _api_request("GET", f"/api/notes?{urllib.parse.urlencode(params)}")
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    if not isinstance(data, list) or not data:
        return "No notes found matching criteria."

    notes_subset = data[:limit]
    lines = [f"Found {len(data)} note(s) (showing top {len(notes_subset)}):"]
    for n in notes_subset:
        m = n.get("mode", "note").upper()
        date = n.get("date", "")[:10]
        tags = f" [{', '.join(n.get('tags', []))}]" if n.get("tags") else ""
        open_count = n.get("open_todo_count", n.get("open_todos", 0))
        open_todos = f" ({open_count} open tasks)" if open_count and open_count > 0 else ""
        lines.append(f"  [{n.get('id')}] {m} {date} - {n.get('title')}{tags}{open_todos}")
    return "\n".join(lines)


@mcp.tool()
async def get_note(note_id: int) -> str:
    """Retrieve full details of a specific note, including transcript, summary, topics, and action items.

    Args:
        note_id: The integer ID of the note.
    """
    data = await _api_request("GET", f"/api/notes/{note_id}")
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"

    lines = [
        f"Note #{data.get('id')}: {data.get('title')}",
        f"Mode: {data.get('mode')} | Date: {data.get('date')} | Category: {data.get('category')}",
        f"Tags: {', '.join(data.get('tags', []))}",
        "",
    ]

    if data.get("summary"):
        lines.append(f"Summary:\n{data.get('summary')}\n")

    if data.get("topics"):
        lines.append("Key Topics Discussed:")
        for t in data.get("topics", []):
            lines.append(f"  • {t.get('headline')}: {t.get('discussion')}")
            for d in t.get("decisions", []):
                lines.append(f"    - Decision: {d}")
        lines.append("")

    if data.get("open"):
        lines.append("Open Issues / Unresolved:")
        for o in data.get("open", []):
            lines.append(f"  • {o}")
        lines.append("")

    if data.get("todos"):
        lines.append("Associated To-Dos:")
        for t in data.get("todos", []):
            check = "✓" if t.get("status") == "done" else "○"
            due = f" (due: {t.get('due_date')})" if t.get("due_date") else ""
            lines.append(f"  [{t.get('id')}] {check} {t.get('text')}{due}")
        lines.append("")

    if data.get("cleaned_text"):
        lines.append(f"Content / Cleaned Text:\n{data.get('cleaned_text')}\n")
    elif data.get("raw_transcript"):
        lines.append(f"Raw Transcript:\n{data.get('raw_transcript')}\n")

    return "\n".join(lines)


@mcp.tool()
async def create_note(
    title: str,
    text: str,
    category: str = "note",
    tags: str = "",
) -> str:
    """Create a new text note in AI-Scribe directly from the AI assistant.

    Args:
        title: The title of the note.
        text: The main note content or body text.
        category: Category or topic (e.g. 'dev', 'meeting', 'scratchpad').
        tags: Comma-separated tags (e.g. 'work,architecture,mcp').
    """
    payload = {
        "title": title,
        "cleaned_text": text,
        "category": category,
        "tags": [t.strip() for t in tags.split(",") if t.strip()] if tags else [],
    }
    data = await _api_request("POST", "/api/notes", json=payload)
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    return f"Created note #{data.get('id')}: '{data.get('title')}' with {len(data.get('cleaned_text', ''))} characters."


@mcp.tool()
async def update_note(
    note_id: int,
    title: Optional[str] = None,
    text: Optional[str] = None,
    category: Optional[str] = None,
    tags: Optional[str] = None,
) -> str:
    """Update fields of an existing note in AI-Scribe.

    Args:
        note_id: The integer ID of the note to update.
        title: New title.
        text: New cleaned text / body.
        category: New category.
        tags: New comma-separated list of tags.
    """
    payload: dict[str, Any] = {}
    if title is not None:
        payload["title"] = title
    if text is not None:
        payload["cleaned_text"] = text
    if category is not None:
        payload["category"] = category
    if tags is not None:
        payload["tags"] = [t.strip() for t in tags.split(",") if t.strip()]

    if not payload:
        return "No update parameters provided."

    data = await _api_request("PATCH", f"/api/notes/{note_id}", json=payload)
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    return f"Note #{note_id} updated successfully."


@mcp.tool()
async def delete_note(note_id: int) -> str:
    """Delete a note and its attached action items from AI-Scribe.

    Args:
        note_id: The integer ID of the note to delete.
    """
    data = await _api_request("DELETE", f"/api/notes/{note_id}")
    if isinstance(data, dict) and "_error" in data:
        return f"Error: {data['_error']}"
    return f"Note #{note_id} and its associated items deleted."


# =============================================================================
# MAIN RUNNER
# =============================================================================

def main():
    if not API_KEY:
        sys.stderr.write(
            "WARNING: AI_SCRIBE_API_KEY is not set. Most requests will fail with 401 Unauthorized.\n"
            "Generate an API key in the AI-Scribe dashboard (avatar menu -> Device & account -> AI Agents & MCP Integration).\n"
        )
    mcp.run(transport="stdio")


if __name__ == "__main__":
    main()
