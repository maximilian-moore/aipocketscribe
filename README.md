# AI PocketScribe

A pocket voice recorder built on the **Waveshare ESP32-S3 1.54" e-Paper AIoT
board**, with a self-hosted backend that turns what it captures into clean
notes, action items and meeting summaries.

Press a button, speak a thought or record a meeting. Recordings buffer on
microSD and sync over Wi-Fi to a backend you run yourself, which transcribes
them — locally by default, with no API key and no audio leaving your network —
and files the results in a web dashboard behind a login.

![Infographic](docs/InfoAIScribe.png)

> **Status:** running on real hardware. The device records, browses, syncs, and
> the backend processes each recording end-to-end. One hardware item is still
> unverified: the onboard speaker is fixed in code but has not been heard yet.

**New here?** [`docs/GETTING_STARTED.md`](docs/GETTING_STARTED.md) takes you from
nothing to your first note on your own laptop, including flashing the board.
[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) explains how the whole thing
works, and is honest about where the limits are.

Want to better understand how it works as well as the parts list to build your own?
Checkout the AI PocketScribe website https://aipocketscribe.itero-digital.com/ 

---

## Try it in 2 minutes

No hardware. No API keys. No GPU. `tools/device_sim.py` speaks the **exact same
HTTP contract as the firmware**, so this exercises the real device's path.

```bash
git clone https://github.com/maximilian-moore/aipocketscribe.git
cd aipocketscribe

cp backend/.env.example backend/.env
sed -i 's/^TRANSCRIBE_ENGINE=.*/TRANSCRIBE_ENGINE=mock/' backend/.env   # skip the model download

docker compose up -d --build                            # backend + dashboard on :8080
docker compose logs backend | grep -A3 "FIRST RUN"      # your generated admin login

# pair a simulated recorder, then record with it
docker compose exec backend python -m app.manage pair-device you@example.com
python tools/device_sim.py --url http://localhost:8080 --token <that token> \
    record --mode quicknote --gen 3 \
    --text "Um, we agreed to ship Friday. I need to email the deck to the team."
```

Open <http://localhost:8080> and sign in. You should see a note titled *"we
agreed to ship Friday…"*, filed under **General**, with the filler stripped out
and one to-do extracted: *email the deck to the team*.

Two things to know about this run:

- `TRANSCRIBE_ENGINE=mock` skips the Whisper download and returns canned text.
  Drop it when you want real transcription.
- `--mode quicknote`, not `meeting`. A **meeting** with no LLM configured is
  stored with its transcript and *no summary*, on purpose — see
  [Notes and meetings are handled differently](#notes-and-meetings-are-handled-differently).

## The three pieces

1. **Device** — records audio and shows glanceable info (to-dos, notes,
   meetings) on e-paper. Offline-first: the radio only comes up on an explicit
   press or a guarded idle sync.
2. **Backend** — ingest, transcription, enrichment, accounts, API. Runs on your
   own machine.
3. **Dashboard** — read and manage everything from any browser. Open a note to
   correct whatever the AI got wrong — title, category, tags, the cleaned text,
   the summary, the transcript itself — or delete it, which takes its action
   items and the original recording with it.

## Transcription

`TRANSCRIBE_ENGINE` picks the speech-to-text engine. There is no remote
option — transcription always runs on your own hardware:

| Engine | Needs | Notes |
|---|---|---|
| **`local`** | nothing | faster-whisper on your CPU. Free, private. **The default.** |
| `mock` | nothing | Canned text. Proves the plumbing; never reads the audio. |

**16 GB RAM and no GPU is enough.** The pinned `large-v3` in int8 needs about
3.1 GB and runs at roughly real time; `small` is ~4× faster if you're on a
laptop. Sizing table and tuning knobs:
[`docs/LOCAL_WHISPER.md`](docs/LOCAL_WHISPER.md).

## Notes and meetings are handled differently

This is the one design decision worth understanding before you configure
anything, because it determines what — if anything — ever leaves your machine.

**Quick notes never leave the box.** They are enriched by a local model if you
have one, and otherwise by a deterministic keyword heuristic. There is no
remote provider behind that path to fall through to, by construction. You get a
cleaned note and its action items with no API key at all.

**Meetings need a real LLM, or they get none.** The keyword heuristic is never
allowed to run on a meeting: the cue words that mark a commitment in a short
note mark a topic being *closed* in a meeting — "let's park that", "let's not
decide today" — so it invents action items nobody agreed to. Measured on a
realistic one-hour fixture, it produced 25 to-dos against 14 real ones. So a
meeting with no working LLM is stored with its full transcript and an explicit
"no summary" notice in the dashboard, rather than something plausible and wrong.

`LLM_ENGINE` picks the engine:

| Engine | Needs | Notes |
|---|---|---|
| `mock` | nothing | Keyword heuristics on notes. Meetings get no summary. **The default.** |
| `local` | Ollama + ~6 GB RAM | `gemma4:e4b`, pulled by `./deploy/pull-model.sh`. Free and private. See [`docs/LOCAL_LLM.md`](docs/LOCAL_LLM.md). |
| `cloud` | `CORTECS_API_KEY` | Cortecs — EU-hosted, zero data retention. **Meetings only**, and only the transcript text is sent, never the audio. |

Cortecs is the *only* remote enrichment provider supported at the moment, since I have some data privacy concerns with openrounter.

**Very long meetings.** A single-shot summary has a real context ceiling, and
silently summarising a meeting from only its tail would be worse than not
summarising it. Above `MEETING_LOCAL_MAX_CHARS` (90,000 — about a two-hour
meeting) the local model is dropped from the candidate list: the meeting goes to
Cortecs if you have a key, and is otherwise kept with its transcript and a
`too_long` notice explaining that a cloud provider is what unblocks it.

> **If you set a Cortecs key**, watch the first boot. The startup check resolves
> `CORTECS_MODEL` against Cortecs's Models API and logs either `Cortecs ready`
> or a warning listing the IDs it actually returns. The default
> (`deepseek-v4-flash:latest`) since it has shown the best results balancing quality and cost.

## Run it on a permanent server

[`docs/GETTING_STARTED.md`](docs/GETTING_STARTED.md) covers a laptop.
[`docs/SETUP_GUIDE.md`](docs/SETUP_GUIDE.md) covers an always-on box over SSH,
one command at a time. The short version:

```bash
git clone https://github.com/maximilian-moore/aipocketscribe.git ~/pocketscribe
cd ~/pocketscribe
./deploy/install.sh
```

Installs Docker if needed, generates your secrets, builds, starts, and prints
your admin login. Then put it on your own domain with automatic HTTPS:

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
[`docs/DEPLOY_HOME_SERVER.md`](docs/DEPLOY_HOME_SERVER.md).

## Accounts

Real user accounts with per-account data isolation. Everyone signs in with an
email and password and sees **only their own** notes, to-dos, recordings and
devices — enforced on every query, not by hiding things in the UI.

- Admins add people from **Settings → Users**; `ALLOW_REGISTRATION=true` opens
  self-service sign-up if you want it.
- Each recorder gets its own pairing token from **Settings → Devices**. Whatever
  it uploads lands in that account. Revoke one without touching the rest.
- Passwords are PBKDF2-SHA256 (600k iterations); sessions are signed HttpOnly
  cookies; device tokens are stored only as keyed hashes; sign-in is
  rate-limited.

Details in [`docs/USERS_AND_AUTH.md`](docs/USERS_AND_AUTH.md).

## Building the recorder

[`docs/HARDWARE.md`](docs/HARDWARE.md) lists what to buy — the board, a microSD
card, a LiPo cell — and what the board actually has on it. Then
[`docs/FLASHING.md`](docs/FLASHING.md) and [`docs/WIFI.md`](docs/WIFI.md).

## Tests

```bash
cd backend
for t in test_*.py; do TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python "$t"; done
```

16 standalone scripts, each with its own temp `DATA_DIR`, all keyless. This is
what CI runs. Highlights: `test_e2e.py` (device → transcript → note →
dashboard), `test_multiuser.py` (two accounts cannot reach each other's data),
`test_enrich_routing.py` (the heuristic never touches a meeting, and a note
never reaches a remote provider).

## Repository layout

| Path | What it is |
|---|---|
| `firmware/pocketscribe/` | Arduino-ESP32 firmware — capture, microSD, Wi-Fi sync, e-paper |
| `hardware/case/` | 3D-printable v2 case STL files (slim + MagSafe-ready) |
| `backend/` | FastAPI service: ingest, transcription, enrichment, accounts, API |
| `dashboard/` | Single-page dashboard, served by the backend |
| `deploy/` | Install script, Caddy config, systemd unit, backups, model pull |
| `tools/device_sim.py` | Simulates the device over HTTP — the reference for the contract |
| `docs/` | Setup, architecture, deployment, auth and hardware guides |

## Docs

| Guide | For |
|---|---|
| [`GETTING_STARTED.md`](docs/GETTING_STARTED.md) | **Start here** — zero to your first note on your own laptop, including flashing the board |
| [`ARCHITECTURE.md`](docs/ARCHITECTURE.md) | How it all works, and exactly where the current limits are |
| [`SETUP_GUIDE.md`](docs/SETUP_GUIDE.md) | The same setup on a permanent home server, over SSH |
| [`HARDWARE.md`](docs/HARDWARE.md) | What to buy, and what the board has |
| [`DEPLOY_HOME_SERVER.md`](docs/DEPLOY_HOME_SERVER.md) | Condensed ops: HTTPS, remote access, firewall, backups |
| [`USERS_AND_AUTH.md`](docs/USERS_AND_AUTH.md) | Accounts, device pairing, what the isolation guarantees |
| [`LOCAL_WHISPER.md`](docs/LOCAL_WHISPER.md) | Which Whisper model fits your server, and how to tune it |
| [`LOCAL_LLM.md`](docs/LOCAL_LLM.md) | Running enrichment on your own hardware via Ollama |
| [`HARDWARE_BRINGUP.md`](docs/HARDWARE_BRINGUP.md) | What actually happened on the real board — peripheral status and root causes |
| [`END_TO_END.md`](docs/END_TO_END.md) | Full test runbook (simulator → device) |
| [`FIRMWARE_BUILD_ENV.md`](docs/FIRMWARE_BUILD_ENV.md) | What to install to build the firmware |
| [`FLASHING.md`](docs/FLASHING.md) | Flashing the firmware |
| [`WIFI.md`](docs/WIFI.md) | Connecting the device to Wi-Fi |

Backend internals — module map, the full route list, the `DATA_DIR` layout —
are in [`backend/README.md`](backend/README.md).

## Contributing

Issues, questions and pull requests are welcome — see
[`CONTRIBUTING.md`](CONTRIBUTING.md). Security reports go through
[`SECURITY.md`](SECURITY.md), not the public issue tracker.

## Licence

[GNU AGPL-3.0](LICENSE). You can run it, modify it and use it commercially; if
you distribute it or offer a modified version as a network service, you have to
publish your source under the same terms.

The firmware links [GxEPD2](https://github.com/ZinggJM/GxEPD2), which is
GPL-3.0 — see [`NOTICE`](NOTICE) for the third-party components and why the
whole project is licensed this way.
