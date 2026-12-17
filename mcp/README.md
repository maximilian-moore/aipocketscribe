# AI-Scribe MCP Server

The **AI-Scribe MCP Server** connects your AI coding assistants and agents (Claude Desktop, Cursor, Antigravity, Roo Code, Cline, etc.) directly to your personal **AI-Scribe** instance using the [Model Context Protocol (MCP)](https://modelcontextprotocol.io).

With this integration, your AI assistant can:
* 📋 **Manage To-Dos**: List, create, update, check off, or delete tasks. Create standalone general to-dos during coding sessions (which automatically appear on your Waveshare e-paper display!), or attach tasks to specific notes.
* 📝 **Access & Search Notes**: Search through audio transcripts, meeting summaries, key discussion topics, and open issues.
* ✍️ **Create & Edit Notes**: Have your AI agent save conversation summaries or research notes straight into your AI-Scribe knowledge base.

---

## 1. Quick Start

### Step 1: Generate an API Key
1. Open your AI-Scribe web dashboard and sign in.
2. Open the **avatar menu** (top right) and choose **Device & account**.
3. Scroll to **AI Agents & MCP Integration**, enter a key name (e.g. *"Claude Desktop"* or *"Work Laptop"*), and click **Generate Key**.
4. Copy the generated API key (it looks like `psk_live_example`). It is shown only once.

Revoke a key in the same section when a laptop or agent no longer needs access.

### Step 2: Install MCP Dependencies
From the repository root, create a virtualenv for the MCP server (requires Python 3.10+):
```bash
python3 -m venv mcp/.venv
mcp/.venv/bin/pip install -r mcp/requirements.txt
```

The client configurations below point at this virtualenv's interpreter, so the
`mcp` and `httpx` packages are always found.

---

## 2. Client Configurations

### Claude Desktop
Add this to your Claude Desktop configuration file:
* **macOS:** `~/Library/Application Support/Claude/claude_desktop_config.json`
* **Windows:** `%APPDATA%\Claude\claude_desktop_config.json`

```json
{
  "mcpServers": {
    "ai-scribe": {
      "command": "/ABSOLUTE/PATH/TO/aipocketscribe/mcp/.venv/bin/python",
      "args": ["/ABSOLUTE/PATH/TO/aipocketscribe/mcp/server.py"],
      "env": {
        "AI_SCRIBE_URL": "https://notes.yourdomain.com",
        "AI_SCRIBE_API_KEY": "psk_live_example"
      }
    }
  }
}
```

---

### Cursor (or VS Code)
Add to your project's `.cursor/mcp.json` or global Cursor settings (`~/.cursor/mcp.json`):

```json
{
  "mcpServers": {
    "ai-scribe": {
      "command": "/ABSOLUTE/PATH/TO/aipocketscribe/mcp/.venv/bin/python",
      "args": ["/ABSOLUTE/PATH/TO/aipocketscribe/mcp/server.py"],
      "env": {
        "AI_SCRIBE_URL": "https://notes.yourdomain.com",
        "AI_SCRIBE_API_KEY": "psk_live_example"
      }
    }
  }
}
```

---

### Antigravity / Gemini CLI
In your Antigravity MCP settings or sidecar configuration:

```json
{
  "mcpServers": {
    "ai-scribe": {
      "command": "/ABSOLUTE/PATH/TO/aipocketscribe/mcp/.venv/bin/python",
      "args": ["/ABSOLUTE/PATH/TO/aipocketscribe/mcp/server.py"],
      "env": {
        "AI_SCRIBE_URL": "https://notes.yourdomain.com",
        "AI_SCRIBE_API_KEY": "psk_live_example"
      }
    }
  }
}
```

---

## 3. Available Tools

### To-Do Tools
| Tool | Description | Arguments |
|---|---|---|
| `list_todos` | List to-dos filtered by status & group | `status` ('open', 'done', 'all'), `group` ('due', 'source') |
| `create_todo` | Add a new to-do (standalone or attached to a note) | `text` (required), `due_date` ('YYYY-MM-DD'), `note_id` |
| `complete_todo` | Quickly mark a to-do item as done | `todo_id` (required) |
| `update_todo` | Edit text, due date, or status of an existing task | `todo_id` (required), `text`, `due_date`, `status` |
| `delete_todo` | Permanently delete a task | `todo_id` (required) |

### Notes Tools
| Tool | Description | Arguments |
|---|---|---|
| `list_notes` | Search / filter notes | `query`, `tag`, `mode` ('quicknote' or its alias 'note', 'meeting', 'all'), `limit` (at least 1) |
| `get_note` | Get full transcript, summary, topics & action items | `note_id` (required) |
| `create_note` | Save a new text note directly from the AI | `title`, `text` (required), `category`, `tags` |
| `update_note` | Edit note title, body, category, or tags | `note_id` (required), `title`, `text`, `category`, `tags` |
| `delete_note` | Delete a note and its recordings/items | `note_id` (required) |

---

## 4. Testing with MCP Inspector

You can test the MCP server in a visual web inspector without calling an LLM:

```bash
read -r -s -p 'API key: ' AI_SCRIBE_API_KEY
printf '\n'
AI_SCRIBE_API_KEY="$AI_SCRIBE_API_KEY" npx @modelcontextprotocol/inspector \
  mcp/.venv/bin/python mcp/server.py --url https://notes.yourdomain.com
unset AI_SCRIBE_API_KEY
```

(Requires Node.js with `npx`.)

---

## 5. Running the Tests

`mcp/test_mcp_server.py` drives the real MCP server over stdio against a live
backend started on a random local port, with a throwaway data directory and the
mock transcription and AI engines. It needs the backend's dependencies too:

```bash
mcp/.venv/bin/pip install -r mcp/requirements-dev.txt -r backend/requirements.txt
TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock mcp/.venv/bin/python -m pytest mcp/test_mcp_server.py
```
