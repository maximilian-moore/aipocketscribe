# Backend

FastAPI service: ingests audio from the recorder, transcribes it, enriches the
transcript, and serves both the dashboard API and the device sync API. It also
serves `dashboard/index.html` itself, so this one process is the whole server.

```bash
python -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt          # + requirements-local.txt for local Whisper
cp .env.example .env
uvicorn app.main:app --reload --port 8080
```

Every setting is documented inline in [`.env.example`](.env.example). Nothing is
read from anywhere else.

## Layout

| Module | Responsibility |
|---|---|
| `app/main.py` | Every HTTP route. The only place routes are defined. |
| `app/auth.py` | Resolves a request to the account that owns the data — session cookie (dashboard) or `X-Device-Token` (recorder). |
| `app/users.py` | Accounts, admin operations, device pairing and token hashing. |
| `app/models.py` | SQLModel tables. Every user-owned row carries `user_id`. |
| `app/db.py` | Engine, session scope, in-place schema migration on startup. |
| `app/storage.py` | Where audio files live on disk under `DATA_DIR`. |
| `app/pipeline.py` | Orchestrates a recording: transcribe → enrich → persist. |
| `app/engines/transcribe.py` | Speech-to-text: `local` / `mock`. No remote option. |
| `app/engines/llm.py` | Provider plumbing, per-call-site provider lists, startup warmup. |
| `app/engines/enrich.py` | Turns a transcript into a note or a meeting summary. |
| `app/config.py` | Settings, read from the environment via pydantic-settings. |
| `app/security.py` | Password hashing, session signing, rate limiting. |
| `app/manage.py` | CLI: `create-user`, `reset-password`, `pair-device`. |

## Enrichment routing

The rule that matters most, and the one most likely to be broken by a
well-meaning refactor:

- **Quick notes** are enriched by the local model or the keyword heuristic.
  `note_providers()` returns local-or-nothing — there is no remote candidate
  behind it to fall through to, so a dead local model cannot leak a note to a
  third party. `classify()` gates on the same predicate.
- **Meetings** are enriched by an LLM or not at all. The keyword heuristic is
  never a fallback here; it turns explicitly-parked items into fabricated
  to-dos. Above `meeting_local_max_chars` the local model is dropped from the
  candidate list rather than handed a truncated transcript.

Each note carries an `enrich_status`, surfaced by the API and the dashboard:

| Value | Meaning |
|---|---|
| `ok` | Enrichment ran and produced content. |
| `no_engine` | A meeting arrived with no LLM configured. Transcript kept. |
| `failed` | An LLM was configured but the call did not produce usable output. |
| `too_long` | Past `meeting_local_max_chars`, with no remote configured. |

`warmup_local()` and `warmup_remote()` run at startup, log what they found, and
never raise — a misconfigured provider degrades, it does not stop the server.

## API surface

33 routes, in three groups.

**Device** — authenticated by `X-Device-Token`, a per-device pairing token.

```
POST   /ingest                          chunked audio upload
GET    /device/state                    to-dos, counts, last-synced
GET    /device/uids                     what the server already has
GET    /device/uploads/{uid}            resume an interrupted upload
GET    /device/notes/{uid}              cached note text for the screen
GET    /device/recordings/{uid}/audio   play back from the device
```

**Dashboard** — authenticated by a signed HttpOnly session cookie.

```
POST   /api/login  /api/register  /api/logout      GET /api/session
POST   /api/account/password
GET    /api/notes            GET  /api/notes/{id}      PATCH /api/notes/{id}
DELETE /api/notes/{id}       POST /api/notes/{id}/read   POST /api/notes/read-all
POST   /api/notes/{id}/reprocess     POST /api/reprocess-pending
GET    /api/todos            PATCH /api/todos/{id}
GET    /api/recordings       GET  /api/audio/{uid}      GET /api/tags
GET/POST/PATCH/DELETE  /api/devices[/{id}]
GET/POST/PATCH/DELETE  /api/admin/users[/{id}]         (admin only)
```

**Unauthenticated** — `GET /health`, which also reports which engines are live.

`tools/device_sim.py` is the executable reference for the device half of this
contract; if the two disagree, the simulator is what the firmware does.

## Tenancy

`user_id` is the security boundary, not a convenience column. No handler queries
`Recording`, `Note`, `Todo` or `Device` without filtering on it, and a
device-supplied `uid` is only unique *within* an account — so it is never looked
up without the owning account alongside it, which is why its unique index is
composite. `test_multiuser.py` is the regression test for this.

## Data directory

`DATA_DIR` (default `/data`) holds everything worth backing up:

```
DATA_DIR/
  pocketscribe.db          SQLite: accounts, recordings, notes, to-dos, devices
  audio/                   the raw uploads, if KEEP_AUDIO=true
  .session_secret          generated on first start unless SECRET_KEY is set
  initial-admin-password.txt   first run only
```

## Tests

```bash
for t in test_*.py; do TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python "$t"; done
```

16 standalone scripts, no pytest, no shared fixtures — each builds its own
temporary `DATA_DIR` and can be run alone. The suite is keyless.

| Test | Proves |
|---|---|
| `test_e2e.py` | device → transcript → note → dashboard, end to end |
| `test_multiuser.py` | two accounts cannot reach each other's data |
| `test_enrich_routing.py` | the heuristic never runs on a meeting; a note never reaches a remote |
| `test_llm_routing.py` | which providers each call site may use |
| `test_llm.py` | Anthropic and OpenRouter are absent, not merely de-preferred |
| `test_llm_local.py` | the Cortecs request shape, bearer auth, and the model-ID warmup |
| `test_enrich_meeting_schema.py` | the meeting summary schema holds |
| `test_api_enrich_status.py` | the API reports why a meeting has no summary |
| `test_meeting_persistence.py` | meeting fields survive a round-trip |
| `test_enrich_chunking.py` | long transcripts split and reduce correctly |
| `test_local_stt.py` | the local Whisper glue, without a model download |
| `test_notes_edit.py` / `test_note_rev.py` | editing, deleting, and the revision the device syncs against |
| `test_library_v2.py` / `test_resume.py` | listing, filtering, interrupted uploads |
| `test_upgrade.py` | a single-user install survives the multi-user upgrade |
