# AI PocketScribe

A private, self-hosted voice note-taker. Record a quick thought or a whole
meeting on your phone or on a small ESP32 e-paper recorder. Your own server
turns the audio into a transcript, a cleaned-up note, a meeting summary, and a
to-do list. You can read all of it in the mobile app, the web dashboard, on the
recorder, or by asking your AI assistant.

![How a recording becomes a note: the phone app and the ESP32 recorder sync to your self-hosted server, which transcribes, cleans up and finds to-dos. A quick note becomes cleaned-up text with a title, tags and a to-do; a meeting gets a summary, decisions and action items.](docs/visuals/recording-flow.svg)

## What it does

Every recording is either a **quick note** or a **meeting**, and the server
treats them differently.

- **Quick notes** are for a thought you want to keep. You get the transcript
  plus a **cleaned-up version**: filler words, false starts and repeated words
  are removed, so the note reads like you wrote it. The server also adds a
  title, a category and tags, and turns anything you need to do into a
  **to-do**.
- **Meetings** start with a reminder to ask everyone for consent, and you can
  pause and resume them. You get the full transcript plus a **summary**, the
  **decisions** that were made, and the **action items**, which land in your
  to-do list. A deadline someone said out loud stays in the to-do's text, and
  you set the date yourself. Meeting summaries need an AI model (`local` or
  `cloud`, see below); without one, a meeting keeps its transcript only.
  You are responsible for following the recording and privacy laws that apply
  to you, and for getting everyone's consent before you record. This project
  does not give legal advice.
- **Every note keeps the original audio and transcript.** If the AI gets
  something wrong, fix the transcript and re-run the AI, or edit the title,
  tags, summary or text yourself. You can always restore the original.
- **To-dos are a small task app of their own.** Tick them off, add your own,
  set due dates, and sort them into up to five categories. To-dos found in a
  note stay linked to it.

## Where you can use it

![Feature map: which features work in the phone app, the web dashboard, the ESP32 recorder and an AI agent over MCP](docs/visuals/feature-map.svg)

- **Phone app (Android and iOS).** Does nearly everything the dashboard does,
  so you can run your day from the app alone: record, read and play back
  notes, edit them, search, and manage to-dos. Recordings are kept on the
  phone until the upload succeeds, so a dead zone doesn't lose anything.
  If you delete a recording before it becomes a note, the app removes the
  audio from the phone and keeps asking the server to delete its copy until
  the server confirms. On Android, the app's notes, audio and sign-in are
  left out of cloud backups and phone-to-phone transfers, so you sign in
  again on a new phone.
- **Web dashboard.** The same library and to-do list in any browser, plus the
  settings: pair recorders, create API keys, manage categories, and add users.
- **ESP32 recorder.** Two buttons and an e-paper screen. Press to record a
  quick note, or hold for a meeting. Recordings save to the microSD card and
  sync over Wi-Fi when you choose, or on their own when the device is idle. On
  the device you can read your notes and meetings, see your open to-dos, and
  play back recordings that are still on the card. The speaker output still
  needs to be verified on real hardware.
- **Your AI assistant.** The [MCP connector](mcp/README.md) lets Claude Code,
  Codex or any other MCP client search and read your notes, edit them, and
  list, add, update or complete your to-dos with a revocable API key.

Each account sees only its own recordings, notes, to-dos and devices, and that
is enforced on every query. [Accounts and pairing](docs/USERS_AND_AUTH.md)

## What you need to get started

| | What | Notes |
|---|---|---|
| **Required** | A computer or home server that stays on | Linux, macOS or Windows with Docker and Compose. 8 GB RAM works, and 16 GB is comfortable. No graphics card needed. |
| **Required** | One way to record | The phone app, the ESP32 recorder, or both. |
| Phone app | Flutter 3.47.2 to build it | Android needs the Android SDK and Java 17. iOS needs macOS and Xcode. There is no app store release, so you build and install it yourself. [Build the app](app/README.md) |
| ESP32 recorder | Waveshare ESP32-S3-ePaper-1.54 board | Plus a FAT32 microSD card (8–32 GB), a USB-C **data** cable, and an optional LiPo battery. Flash it with PlatformIO. A printable case is in [hardware/case](hardware/case/). [Hardware list](docs/GETTING_STARTED.md#1-before-you-start) |
| Optional | Local AI summaries | [Ollama](https://ollama.com) with `gemma4:e4b`, about a 9.6 GB download. [Local LLM setup](docs/LOCAL_LLM.md) |
| Optional | Cloud processing | An OpenAI key for cloud transcription, or a Cortecs key for cloud meeting summaries. Neither is required. |
| Optional | Access away from home | Your own domain with automatic HTTPS, or a Cloudflare Tunnel with no open ports. [Remote access](docs/SETUP_GUIDE.md#step-4--reach-it-from-anywhere) |

## Try it in five minutes

You don't need any hardware or API keys for this. You need Docker with
Compose and Python 3 for the device simulator. The demo uses mock engines and
generated audio and stays bound to localhost.

```bash
git clone https://github.com/maximilian-moore/aipocketscribe.git
cd aipocketscribe
cp backend/.env.example backend/.env
sed -i.bak 's/^TRANSCRIBE_ENGINE=local$/TRANSCRIBE_ENGINE=mock/' backend/.env
rm backend/.env.bak
BIND_ADDR=127.0.0.1 WITH_LOCAL_STT=0 docker compose up -d --build --wait
docker compose logs backend | grep -A4 'FIRST RUN'
```

Open [the local dashboard](http://localhost:8080) and sign in with the generated
credentials. Then pair a simulated recorder to the example account and paste
the pairing token at the prompt.

```bash
docker compose exec backend python -m app.manage pair-device you@example.com --name Demo
read -r -s -p 'Pairing token: ' PS_TOKEN
printf '\n'
PS_TOKEN="$PS_TOKEN" python3 tools/device_sim.py --url http://127.0.0.1:8080 \
  record --gen 3 --text 'Remember to print the wayfinding cards by Friday.'
unset PS_TOKEN
```

Refresh the library after processing to see the demo note and its to-do. The
simulator speaks the same HTTP protocol as the real firmware.

## Install it for real

On a Debian or Ubuntu home server, the installer sets up Docker if needed,
generates your secrets, starts the stack, and prints your admin login:

```bash
git clone https://github.com/maximilian-moore/aipocketscribe.git ~/pocketscribe
cd ~/pocketscribe
./deploy/install.sh
```

[The setup guide](docs/SETUP_GUIDE.md) walks through it one step at a time
over SSH. If you've never used a terminal or flashed a board, start with
[Getting started](docs/GETTING_STARTED.md), which goes from an empty desk to
your first note on the device in about two hours.

Then connect your recorders:

1. **Phone app.** Build and install it, enter your server address on the
   sign-in screen, and sign in with your dashboard account.
   [Flutter app](app/README.md)
2. **ESP32 recorder.** Flash the firmware, join it to your Wi-Fi, and pair it
   with a token from the dashboard's device settings.
   [Flashing](docs/FLASHING.md) · [Wi-Fi](docs/WIFI.md)
3. **AI assistant (optional).** Create an API key in the dashboard and add the
   MCP connector to your client. [MCP setup](mcp/README.md)

### Choose how audio is processed

Transcription and AI clean-up are separate stages, and you set each one in
`backend/.env`.

| Setting | Options | Where your data goes |
|---|---|---|
| `TRANSCRIBE_ENGINE` | **`local`** (default): faster-whisper on your server's CPU, about 0.8× real time with 6 cores for the default `large-v3` model (smaller models are faster) | Stays on your server |
| | `cloud`: hosted Whisper, needs `OPENAI_API_KEY` | Audio goes to OpenAI |
| `LLM_ENGINE` | **`mock`** (default): built-in rules strip filler words and find to-dos in quick notes, with no AI model. Meetings keep only their transcript. | Stays on your server |
| | `local`: Ollama with `gemma4:e4b` for titles, summaries and decisions | Stays on your server |
| | `cloud`: Cortecs, needs `CORTECS_API_KEY` | Meeting transcripts go to Cortecs. Quick notes never leave your server. |

[Choosing a Whisper model](docs/LOCAL_WHISPER.md) · [Local LLM setup](docs/LOCAL_LLM.md)

## Set it up with an AI agent

If you use a coding agent such as Claude Code or Codex, you can paste this
prompt into it on the computer that will run the server. The agent asks
before it installs anything or uses cloud services.

```text
Set up AI PocketScribe (https://github.com/maximilian-moore/aipocketscribe)
on this computer as my private, self-hosted server.

Before you change anything:
1. Clone the repository and read README.md, docs/GETTING_STARTED.md and
   docs/SETUP_GUIDE.md.
2. Ask me:
   - Will this machine stay on, and which OS is it?
   - Should everything stay local, or may audio or transcripts go to a cloud
     service (OpenAI for transcription, Cortecs for meeting summaries)?
   - How much RAM and free disk space are there, and is there a GPU?
   - Will I record with the phone app, the ESP32 recorder, or both?
   - Do I need access away from home (own domain with HTTPS, or Cloudflare
     Tunnel), or only on my home network?
3. Check for git, Docker with Compose, and Python 3. Tell me what is missing
   and ask before installing anything. Install only from official sources.

Then:
4. On Debian or Ubuntu, run ./deploy/install.sh. Elsewhere, copy
   backend/.env.example to backend/.env and run
   `docker compose up -d --build --wait`.
5. Configure the engines in backend/.env based on my answers. Use
   TRANSCRIBE_ENGINE=local. Use LLM_ENGINE=local with ./deploy/pull-model.sh
   only if there is enough RAM and disk for gemma4:e4b (about 9.6 GB),
   otherwise keep LLM_ENGINE=mock. Use cloud engines only if I said yes, and
   let me paste any API key into backend/.env myself. Never print, log or
   commit secrets.
6. Show me the first-run admin login
   (`docker compose logs backend | grep -A4 'FIRST RUN'`), and remind me to
   change the password and delete the saved credentials file.
7. Prove it works: check http://localhost:8080/health, pair a simulated
   device with `python -m app.manage pair-device` inside the backend
   container, record with tools/device_sim.py, and confirm the note appears
   in the dashboard. Then ask me to revoke the demo device in the dashboard.
8. If I want remote access, follow docs/SETUP_GUIDE.md step 4. Never expose
   port 8080 to the internet without HTTPS.
9. If I have the ESP32 board, guide me through docs/GETTING_STARTED.md
   sections 6 to 8 and let me do the physical steps. If I use the phone app,
   help me build it from app/README.md.

Finish with a short summary: what you installed, what you changed, the
dashboard address, and anything I still need to do.
```

## Code and tests

| Component | Source |
|---|---|
| Flutter app for Android and iOS | [app/](app/) |
| FastAPI service and web dashboard | [backend/](backend/) · [dashboard/](dashboard/) |
| ESP32 firmware and printable case | [firmware/](firmware/) · [hardware/](hardware/) |
| MCP connector | [mcp/](mcp/) |
| Home-server deployment | [deploy/](deploy/) |

Run the backend tests with its Python dependencies installed. The tests use
temporary data directories and mock engines.

```bash
cd backend
for test in test_*.py; do
  TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python3 "$test" || exit 1
done
```

See the [Flutter test commands](app/README.md#tests) and
[MCP test commands](mcp/README.md#5-running-the-tests) for the other suites.

## Documentation

| Guide | For |
|---|---|
| [Getting started](docs/GETTING_STARTED.md) | From nothing installed to your first note on the device |
| [Setup guide](docs/SETUP_GUIDE.md) | A permanent home server, step by step over SSH |
| [Home-server deployment](docs/DEPLOY_HOME_SERVER.md) | HTTPS, remote access, firewall, backups and updates |
| [Architecture](docs/ARCHITECTURE.md) | How it works, and where the current limits are |
| [Accounts and pairing](docs/USERS_AND_AUTH.md) | Users, device pairing and data isolation |
| [Local transcription](docs/LOCAL_WHISPER.md) | Which Whisper model fits your server |
| [Local LLM](docs/LOCAL_LLM.md) | Summaries and to-dos with Ollama |
| [Flashing](docs/FLASHING.md) · [Wi-Fi](docs/WIFI.md) · [Build environment](docs/FIRMWARE_BUILD_ENV.md) | Getting the firmware onto the board |
| [Hardware bring-up](docs/HARDWARE_BRINGUP.md) | What was verified on the real board |
| [End-to-end test runbook](docs/END_TO_END.md) | From the simulator to the device |

## About this repository

This public repository is an export of a private development repository; the
full commit history is not included.

AI PocketScribe is licensed under the GNU Affero General Public License v3. See
the `LICENSE` and `NOTICE` files.
