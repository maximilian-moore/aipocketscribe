# Working in this repo

AI PocketScribe: an ESP32-S3 voice recorder with an e-paper screen, a FastAPI
backend that transcribes and enriches what it captures, and a browser dashboard.

| Path | What it is |
|---|---|
| `firmware/pocketscribe/` | Arduino-ESP32 firmware (`.ino` + headers, flat — no `src/`) |
| `backend/app/` | FastAPI: device API, dashboard API, pipeline, storage |
| `dashboard/` | Single-file SPA served by the backend |
| `deploy/` | Install script, Caddy config, systemd unit, backups, model pull |
| `tools/device_sim.py` | Simulates the device over HTTP; the reference for the contract |

## Before changing firmware

**Read [`docs/FIRMWARE_FOR_AGENTS.md`](./docs/FIRMWARE_FOR_AGENTS.md) first.** CI
does not build the firmware, and you cannot flash the board, so a firmware
change is unverified unless you run the loop that file describes: compile for
the real target, render the screens on the host, and exercise the HTTP contract
against a running backend. It also lists the board's hard constraints (no PSRAM,
deep sleep wipes RAM, every e-paper refresh blocks the loop) and the sandbox
traps that otherwise cost hours.

## Testing

```bash
cd backend && for t in test_*.py; do TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python "$t"; done
```

Each test file is a standalone script with its own temp `DATA_DIR`. The suite is
keyless by design — if a change makes a test need an API key, the change is
wrong. This is what CI runs.

## Four things that are easy to get wrong

**Tenancy.** Every user-owned row carries `user_id`, and that column is the
boundary — no handler may query `Recording`, `Note`, `Todo` or `Device` without
filtering on it. A device-supplied `uid` is only unique *within* an account, so
it is never looked up without the owning account alongside it.

**The device is offline-first.** The radio comes up only on an explicit user
action or the guarded idle auto-sync. Anything the screen shows with the radio
off has to survive a deep sleep, which is a chip reset — so it lives in NVS or
on the card, never in a global.

**A quick note must never reach a remote provider.** Which providers a call may
use is passed in per call site: `note_providers()` is local-or-nothing, with
nothing behind it to fall through to. This is structural, not a guard — do not
"simplify" it back into a single provider chain shared with the meeting path.
`classify()` gates on the same predicate, because a category is derived from
note text too.

**A meeting never touches the keyword heuristic.** In a meeting the cue words
that mark a commitment in a note ("let's park that") mark a topic being closed,
so the heuristic invents action items nobody agreed to. A meeting with no
working LLM is stored with its transcript and an explicit `enrich_status`
(`no_engine` / `failed` / `too_long`) instead. Above
`settings.meeting_local_max_chars` the local model is dropped from the
candidate list rather than being handed a truncated transcript — a summary of
a meeting's tail presented as a summary of the whole is the bug that rule
exists to prevent. See `backend/app/engines/enrich.py`.
