# End-to-end test runbook

Two stages: **(1) prove the whole cloud flow today with the simulator** (no
hardware needed), then **(2) repeat it with the real device** once it arrives.
Same backend, same API, same result in the dashboard.

---

## Stage 1 — Test the full flow now (no device)

### 1. Start the backend
```bash
cp backend/.env.example backend/.env
# Set ADMIN_EMAIL. Leave ADMIN_PASSWORD blank and one is generated for you.
# Set TRANSCRIBE_ENGINE=mock for now — it needs no keys and no model download.
docker compose up -d --build
curl localhost:8080/health          # -> {"ok": true, ...}
```
(No Docker? Run it directly: `cd backend && python -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt && DATA_DIR=./data uvicorn app.main:app --port 8080`.)

Your admin login, if you let it generate the password:
```bash
docker compose logs backend | grep -A4 "FIRST RUN"
```

### 2. Pair a device
Recordings belong to an account, so the simulator needs a pairing token —
exactly like the real hardware. Either sign in and use **Settings → Devices**,
or from the shell:
```bash
docker compose exec backend python -m app.manage pair-device admin@localhost
```
The token is printed once. Copy it.

### 3. "Record" and sync with the simulator
The simulator does exactly what the firmware does over HTTP.
```bash
python tools/device_sim.py --url http://localhost:8080 --token <that token> \
  record --mode meeting --gen 3 \
  --text "Um, in today's sync we agreed to ship Friday. I need to email the deck to the team."
```
You'll see the chunked upload, the "Sync now" pull, the device-screen preview,
and the transcript + to-dos coming back.

To exercise the resumable upload the way a dropped Wi-Fi would, cut the upload
short and then run the same command again:
```bash
python tools/device_sim.py --url http://localhost:8080 --token <token> \
  record --gen 60 --uid demo --stop-after 2
python tools/device_sim.py --url http://localhost:8080 --token <token> \
  record --gen 60 --uid demo
```
The second run prints `backend already has 2 chunk(s), resuming there` — it asks
`GET /device/uploads/demo` first, exactly as the firmware does.

### 4. See it in the dashboard
Open **http://localhost:8080**, sign in with your admin email and password, and
you'll find the note with its cleaned text, transcript, summary, to-dos, and
audio player.

### 5. Turn on real transcription
Free, private, no key — and the only transcription engine there is:
```
TRANSCRIBE_ENGINE=local
WHISPER_MODEL=large-v3-turbo
```
The first start downloads ~3.1 GB of weights; watch
`docker compose logs -f backend` for `whisper model ... ready`. Model sizing is
in [LOCAL_WHISPER.md](./LOCAL_WHISPER.md). There is no remote transcription
option: audio never leaves this machine.

Meetings can optionally use a remote LLM for enrichment (never for
transcription):
```
LLM_ENGINE=cloud
CORTECS_API_KEY=ck-...       # meeting enrichment (meetings only)
```

`docker compose up -d` to restart, then record a **real** WAV (16 kHz mono):
```bash
python tools/device_sim.py --url http://localhost:8080 --token <token> record --wav my-voice.wav
```
Now the transcript is your actual words, cleaned up by the enrichment model.

---

## Stage 2 — The real device

1. **Flash** it: [FLASHING.md](./FLASHING.md) (browser flasher = easiest).
2. **Connect Wi-Fi**: [WIFI.md](./WIFI.md) — join `PocketScribe-Setup`, enter your
   Wi-Fi + the same **Backend URL** and **pairing token** as the backend.
3. **Record**: press **Button B** (short = Quick Note, long = Meeting), speak, press again to stop.
4. **Sync**: **Button A → Sync → Button B**. The screen shows `Uploading 2/5`, the
   length of the recording going up, and a percentage bar over the whole job
   (it advances in 10% steps — every e-paper repaint costs ~0.5s, so the bar is
   deliberately not smooth). Then it pulls down any finished transcripts.
   You rarely need to do this by hand: after **2 minutes** on the Home screen the
   device syncs by itself, as long as there is something to send or fetch and the
   battery is above 20%. It deep-sleeps after **5 minutes** idle.
5. **Read on device**: **Button A** opens the Menu (Home → Sync → To-dos → Notes → Meetings → Recordings → Config); open a
   note to read the transcript and **Button B** to play the audio.
6. **Dashboard**: everything the device captured is at your backend URL in the browser.

> The backend can't tell a real device from the simulator — they use the same
> endpoints — so anything you verified in Stage 1 will behave the same with hardware.

---

## Troubleshooting
| Symptom | Check |
|---|---|
| Device won't connect | Wi-Fi password, or re-run setup: **Button A → `Config` → Button B**, or hold **Button B** (PWR) while powering on. Never Button A at power-on — that is the BOOT strap and it enters USB download mode. |
| Sync says **No Wi-Fi** / fails | Backend URL reachable from the device's network? Server running? Is the pairing token still valid (Settings → Devices)? |
| Sync returns **401** | The token was revoked, or the account was disabled. Mint a new one in Settings → Devices and re-provision the device. |
| Note stuck on **Processing** | Backend logs (`docker compose logs -f backend`). In `local` mode the first run is downloading the model; if a meeting is using `LLM_ENGINE=cloud`, check the Cortecs API key/quota. |
| Dashboard **wrong email or password** | Reset it: `docker compose exec backend python -m app.manage reset-password you@example.com`. |
| No audio playback on device | Confirm the audio output path + ES8311 pins at bring-up (see firmware README). |
| Categories/to-dos look rough in **mock** mode | Expected — mock uses simple heuristics. Switch to `TRANSCRIBE_ENGINE=local` (and `LLM_ENGINE=local`) for real quality. |
