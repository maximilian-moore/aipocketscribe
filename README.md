# AI PocketScribe

Firmware + backend + web dashboard for the **Waveshare ESP32-S3 1.54" e-Paper AIoT board**.
Press a button, speak a thought or record a meeting. Recordings buffer on microSD and
sync over Wi-Fi to a self-hosted backend that transcribes them and uses AI to produce
**clean notes, action items, meeting summaries, and auto titles/tags** — all browsable
from a web dashboard behind a login.

> **Status:** running on real hardware, and ready to host on your own server.
> The device records, browses, syncs, and the backend processes each recording
> end-to-end. Transcription now runs **locally on the server** — no API key and
> no audio leaving the house. The one open hardware item is the speaker, which
> has not been heard yet. Architecture and current limits in
> [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md).

## Repository layout

| Path | What it is |
|---|---|
| `firmware/pocketscribe/` | Arduino-ESP32 firmware (capture, microSD, Wi-Fi sync, e-paper) |
| `hardware/case/` | 3D-printable v2 case STL files (slim + MagSafe-ready) |
| `backend/` | FastAPI service: ingest, transcription, AI enrichment, accounts, API |
| `dashboard/` | Web dashboard (served by the backend) |
| `mcp/` | MCP server that connects AI assistants to your notes and to-dos — see [mcp/README.md](./mcp/README.md) |
| `deploy/` | Home-server deployment: install script, Caddy config, systemd unit, backups |
| `docs/` | Deployment, auth, transcription and hardware guides |

## The 3 pieces

1. **Device** — records audio + shows glanceable info (to-dos, notes, meetings) on e-paper.
2. **Backend** — the "brain": local Whisper transcription + enrichment. Runs on your home server.
3. **Dashboard** — read/manage notes from any browser, on your own domain over HTTPS.
   Open a note to correct anything the AI got wrong — title, category, tags,
   the cleaned text, the summary, the transcript itself — or delete it, which
   takes its action items and the original recording with it.

## Host it on your home server

> **New to this?** [`docs/SETUP_GUIDE.md`](./docs/SETUP_GUIDE.md) walks through
> the whole thing over SSH, one command at a time, with what you should see
> after each step. Start there.

```bash
git clone https://github.com/maximilian-moore/aipocketscribe.git ~/pocketscribe
cd ~/pocketscribe
./deploy/install.sh
```

Installs Docker if needed, generates your secrets, builds, starts, and prints
your admin login. Then either put it on your own domain with automatic HTTPS:

```bash
echo "PS_DOMAIN=notes.example.com" >> .env
docker compose --profile https up -d          # Caddy + Let's Encrypt
```

…or expose it with **no open ports at all**, which is the better answer on most
home connections:

```bash
echo "TUNNEL_TOKEN=<from Cloudflare Zero Trust>" >> .env
docker compose --profile tunnel up -d
```

Full walkthrough — DNS, firewall, backups, updates, recovery:
**[`docs/DEPLOY_HOME_SERVER.md`](./docs/DEPLOY_HOME_SERVER.md)**.

## Accounts

Real user accounts with per-account data isolation. Everyone signs in with an
email and password and sees **only their own** notes, to-dos, recordings and
devices — enforced on every query, not by hiding things in the UI.

- Admins add people from **Settings → Users**; `ALLOW_REGISTRATION=true` opens
  self-service sign-up if you want it.
- Each recorder gets its own pairing token from **Settings → Devices**.
  Whatever it uploads lands in that account. Revoke one without touching the rest.
- Passwords are PBKDF2-SHA256 (600k iterations); sessions are signed HttpOnly
  cookies; device tokens are stored only as keyed hashes; sign-in is rate-limited.
- Upgrading from the single-user build is automatic — your old
  `DASHBOARD_PASSWORD` becomes your admin login, your paired device keeps
  working, and your existing notes come with you.

Details in [`docs/USERS_AND_AUTH.md`](./docs/USERS_AND_AUTH.md).

## Transcription

`TRANSCRIBE_ENGINE` picks the speech-to-text engine:

| Engine | Needs | Notes |
|---|---|---|
| **`local`** | nothing | faster-whisper on your server's CPU. Free, private, ~2.5× real time. **The default.** |
| `cloud` | `OPENAI_API_KEY` | Hosted Whisper. Fastest and most accurate, bills per minute, audio leaves the house. |
| `mock` | nothing | Canned text. Proves the plumbing; never reads the audio. |

**16 GB RAM and no GPU is plenty.** `large-v3-turbo` in int8 needs about
1.6 GB and runs at roughly 2.5× real time on 6 cores — a 10-minute meeting
takes ~4 minutes, in the background. The size/speed/quality table and the
tuning knobs are in [`docs/LOCAL_WHISPER.md`](./docs/LOCAL_WHISPER.md).

Enrichment (titles, summaries, to-dos) is a separate stage: `LLM_ENGINE=mock`
still strips fillers and extracts action items from a *real* transcript with no
key at all. Set `LLM_ENGINE=cloud` with `CORTECS_API_KEY` for better titles
and real meeting summaries — only the text is sent, never the audio, and only
for meetings: a quick note is enriched locally or not at all.

## Try the whole flow in 2 minutes (no hardware, no API keys)

```bash
cp backend/.env.example backend/.env
sed -i 's/^TRANSCRIBE_ENGINE=.*/TRANSCRIBE_ENGINE=mock/' backend/.env  # skip the model download
docker compose up -d --build              # backend + dashboard on :8080
docker compose logs backend | grep -A3 "FIRST RUN"     # your generated admin login

# pair a simulated device, then record with it
docker compose exec backend python -m app.manage pair-device admin@localhost
python tools/device_sim.py --url http://localhost:8080 --token <that token> \
    record --mode meeting --gen 3 \
    --text "Um, we agreed to ship Friday. I need to email the deck to the team."
# then open http://localhost:8080
```

The simulator uses the **exact same HTTP contract as the firmware**, so this
proves the real device's path.

## Tests

```bash
cd backend
python test_e2e.py         # device → transcript → note → dashboard, end to end
python test_multiuser.py   # two accounts cannot reach each other's data
python test_notes_edit.py  # editing and deleting notes, and the delete staying deleted
python test_note_rev.py    # the revision the device syncs its cached notes against
python test_upgrade.py     # a single-user install survives the multi-user upgrade
python test_local_stt.py   # the local Whisper engine's glue, without a model download
```

## Docs

| Guide | For |
|---|---|
| [`docs/GETTING_STARTED.md`](./docs/GETTING_STARTED.md) | **Start here** — zero to your first note, on your own laptop, including flashing the board |
| [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) | How it all works, and exactly where the current limits are |
| [`docs/SETUP_GUIDE.md`](./docs/SETUP_GUIDE.md) | The same setup on a permanent home server, over SSH |
| [`docs/DEPLOY_HOME_SERVER.md`](./docs/DEPLOY_HOME_SERVER.md) | The same ground, condensed: HTTPS, remote access, firewall, backups, updates |
| [`docs/USERS_AND_AUTH.md`](./docs/USERS_AND_AUTH.md) | Accounts, device pairing, what the isolation guarantees are |
| [`docs/LOCAL_WHISPER.md`](./docs/LOCAL_WHISPER.md) | **Which Whisper model fits your server**, and how to tune it |
| [`docs/HARDWARE_BRINGUP.md`](./docs/HARDWARE_BRINGUP.md) | What actually happened on the real board — peripheral status and root causes |
| [`docs/END_TO_END.md`](./docs/END_TO_END.md) | Full test runbook (simulator → device) |
| [`docs/FIRMWARE_BUILD_ENV.md`](./docs/FIRMWARE_BUILD_ENV.md) | What to install to build the firmware |
| [`docs/FLASHING.md`](./docs/FLASHING.md) | Flashing the firmware |
| [`docs/WIFI.md`](./docs/WIFI.md) | Connecting the device to Wi-Fi |
