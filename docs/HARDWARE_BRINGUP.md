# Hardware bring-up status — Waveshare ESP32-S3-ePaper-1.54

Living record of getting the PocketScribe firmware running on the real board.
Update the status table as peripherals are verified.

_Last updated: 2026-07-25, after commit `ecbd525` — mic capture verified working
on hardware; playback fixed in code but not yet heard._

---

## 1. Board summary

| Item | Value |
|---|---|
| Module | ESP32-S3-PICO-1-**N8** (8 MB flash, **no PSRAM** — see §2) |
| Display | 1.54" 200×200 B/W e-paper, GDEY0154D67 / SSD1681 |
| Audio | ES8311 codec + onboard mic, speaker amp |
| Storage | microSD (SD_MMC, 1-bit) |
| Sensors | PCF85063 RTC, SHTC3 temp/humidity |
| Touch | **None** — see §3 |
| Buttons | BOOT (GPIO0) + PWR (GPIO18), both active-LOW |
| USB | Native USB-CDC (VID `303A`, PID `1001`) |

---

## 2. Peripheral status

| Peripheral | Status | Notes |
|---|---|---|
| USB / flashing | ✅ Working | Native USB-CDC (VID `303A` PID `1001`); see build-env gotcha §5 |
| PSRAM | ❌ Not present | **This module has none.** `opi` and `qio` both fail; `ESP.getFreePsram()` = 0. It's an N8 part, not N8R8. `BOARD_HAS_PSRAM` removed |
| NTP clock | ✅ Working | `[ntp] clock set` on boot; stamps recordings for the Recordings screen |
| E-paper display | ✅ Working | Partial refresh ~0.5s, full ~1.8s; see §4 |
| Button A (BOOT / GPIO0) | ✅ Working | Navigate |
| Button B (PWR / GPIO18) | ✅ Working | Record; polarity was mis-mapped, now fixed |
| I2C bus (SDA 47 / SCL 48) | ✅ Working | 3 devices found — see §3 |
| PCF85063 RTC (`0x51`) | ✅ ACKs | Timekeeping across reboot not yet verified |
| SHTC3 sensor (`0x70`) | ✅ ACKs | Read values not yet verified |
| ES8311 codec control (`0x18`) | ✅ Working | Chip ID reads `83 11`; every register reads back as written |
| microSD mount | ✅ Working | 3802 MB card; **19 recordings still on it** — nothing was ever deleted, see §6b |
| Wi-Fi provisioning | ✅ Working | Captive portal; backend URL + token editable from Config |
| Backend sync (upload + state) | ✅ Working | `POST /ingest` + `GET /device/state` both 200 |
| Deep sleep (entry) | ✅ Working | Sleeps at `IDLE_SLEEP_MS`; **kills USB** — see §5 |
| Deep-sleep wake on B | ⬜ Untested | Board was replugged each time instead |
| ES8311 mic capture | ✅ Working | Measured 160768 bytes / 2.5 s, RMS 101 with speech. Was silent — see §6c |
| ES8311 speaker playback | 🔧 Fixed in code | Ran, but into a muted DAC (`REG32` never written) — see §6d. Not yet heard |
| Battery ADC (GPIO4) | ⬜ Untested | `VBAT_DIVIDER=2.0` is a guess — verify |

Legend: ✅ verified on hardware · ⬜ not yet tested · ❌ confirmed broken ·
🔧 fixed in code, awaiting hardware re-test.

**The caveat above turned out to be the bug.** The pipeline did move bytes
end-to-end, and every recording really was transcribed individually — but every
WAV was exactly 44 bytes (its header, no samples), so `mock` transcription
returned its canned text for all of them and 17 recordings came back as 17
identical notes. See §6b.

---

## 3. Touch: confirmed absent

Despite "Touch" in some product listings, this unit has **no touch digitizer**. An
I2C bus scan found exactly three devices — ES8311 `0x18`, PCF85063 RTC `0x51`,
SHTC3 `0x70` — and **no touch controller** (checked GT911 `0x5D`/`0x14`, CST816
`0x15`, FT6x36 `0x38`). The UI is buttons-only, which matches the PRD assumption.

---

## 4. Input & display design (important)

**Buttons.** Both BOOT (A) and PWR (B) are active-LOW (short to GND, internal
pull-up). The original board map guessed B was active-HIGH — it read `0` both idle
and pressed, so B never registered. Fixed in `board_pins.h`.

**GPIO0 is a boot strap.** Holding GPIO0 (Button A) low at reset drops the S3 into
USB download mode and the app never runs. So the **recovery portal** and the
**deep-sleep wake** both trigger on Button B (GPIO18, not a strap), never A.

Because they share a button, the two are told apart by
`esp_sleep_get_wakeup_cause()`: the recovery portal is a **cold-boot** gesture
only. Sampling B on a wake meant every wake opened Wi-Fi config, since B being
held is what woke the device in the first place. The starting press is then
handed to `buttons.consumeB()` so it cannot also reach the state machine — a
wake used to arrive on Home as a real B event and start a recording.

**Control map** (reworked 2026-07-25 — replaces the old "A cycles sections" model):

| Screen | A short | A long | B short | B long |
|---|---|---|---|---|
| Home | open Menu | open Menu | record Quick Note | consent, then Meeting |
| Menu | next item (revolving) | — | open item | Home |
| Recordings | next recording (wraps) | open Menu | play it | Home |
| Playing | **volume up** | volume up | **volume down** | **stop playback** |
| Notes / Meetings | next row (wraps) | open Menu | open note | Home |
| To-dos | open Menu | open Menu | — | Home |
| Note detail | next page | back to list | play audio | Home |
| Config | open Menu | open Menu | start setup hotspot | Home |
| Recording | **pause / resume** | — | stop + save | stop + save |
| Consent | **start recording** | start recording | **cancel** | cancel |

Menu order: **Home → Sync → To-dos → Notes → Meetings → Recordings → Config**. It
always opens highlighted on *Home*, so one A then one B is a no-op round trip,
and Sync sits one A tap below it — the only entry you open to make something
happen rather than to read.
The Menu is a **revolving** list — `MENU_WINDOW` (5) entries visible with the
selection held in the middle row, wrapping at both ends — so it stays legible at
double text size no matter how many entries it grows.

Playback is the one screen where B is not "act / back": it is volume down,
because adjusting level is the only thing you want while listening. Stop is a
long B, and playback ending (either way) returns to the Recordings list. Volume
persists in NVS across reboots.

Design rules baked into this map:

- **Recordings start only from Home.** B elsewhere means "open the thing in front
  of you", so there is no screen where a stray B silently starts recording.
- **Long B is the universal "back to Home"** everywhere except Home (where it is
  the Meeting recording) and Recording (where it stops).
- **Sync and Config are menu entries**, not gestures. Sync used to be a B
  double-tap; that forced *every* B short to wait out `BTN_DOUBLE_GAP_MS` before
  it could be classified, adding latency to the most common action. Doubles are
  now disabled entirely (`wantsDouble=false` on both buttons).
- Config is the **only** way to change Wi-Fi, backend URL or pairing token
  without a reflash. Before, the only route was holding B at power-on.
- Hold B at power-on still forces the setup portal (recovery path).

**Display responsiveness.** A full e-paper refresh takes ~1.8s and **blocks the
CPU** — during it, buttons aren't polled and taps are lost, which feels like dead
buttons. Fix: navigation uses **partial refresh** (~0.5s, verified visible on this
panel); `beginWindow()` forces a full refresh only on the first draw and every
`EPD_PARTIAL_MAX` draws to clear ghosting. **Do not revert nav to full refresh.**

**The recording screen is deliberately static.** It draws once — "Recording is
running / Press B to stop" — with no timer and no animation. The earlier 3s timer
tick cost a ~0.5s blind window every 3s, so Stop presses were regularly swallowed.
Nothing on that screen redraws until the user stops. **Do not add a timer back.**

---

## 5. Build / flash gotchas

- **PlatformIO** lives at `%USERPROFILE%\.platformio\penv\Scripts\pio.exe` (not on PATH).
  Uses the **pioarduino** platform fork (Arduino core 3.x / ESP-IDF v5) — the
  official platform ships core 2.0.17, which lacks `driver/i2s_std.h`.
- **cp1252 UnicodeEncodeError on Windows.** `pio run -t upload` can crash mid-flash
  printing esptool's progress-bar glyph (`█`) to a non-UTF-8 console; it then hangs
  for minutes before failing. It looks like a stuck board — it is not. **Fix:** set
  `PYTHONIOENCODING=utf-8` and `PYTHONUTF8=1` before invoking `pio`.
- **The board dropping off USB is deep sleep, not the serial tool.** This was
  previously blamed on a pyserial DTR/RTS reset script. That diagnosis was wrong.
  After `IDLE_SLEEP_MS` (120 s) of no button activity, `loop()` draws
  "Sleeping - press B" and calls `esp_deep_sleep_start()`; deep sleep powers down
  the native USB-serial-JTAG peripheral, so the device de-enumerates and the COM
  port vanishes mid-session. Observed directly: a 4-minute capture contained
  exactly one line — GxEPD2's `_Update_Full : 1778992`, the sleep screen's full
  refresh — after which `VID_303A` was gone from the bus.

  Consequence: **you get ~2 minutes per debugging round.** Press something, or the
  port disappears and the next `pio run -t upload` fails with
  `Could not open COM5, the port is busy or doesn't exist`. Fix is to press
  Button B to wake it, or replug (hold Button A while plugging in if it doesn't
  enumerate on its own).

  **Opt-out is now implemented:** `IDLE_SLEEP_MS = 0` in `config.h` means "never
  sleep". Set it to 0 for a bring-up session so the serial port stays alive, and
  restore a real value before battery testing.

- **Reading serial safely.** Opening the port with DTR and RTS held **deasserted**
  reads cleanly and does not disturb the board (verified over a 20 s capture):

  ```powershell
  $p = New-Object System.IO.Ports.SerialPort 'COM5',115200,'None',8,'One'
  $p.DtrEnable = $false; $p.RtsEnable = $false; $p.ReadTimeout = 500
  $p.Open()
  while ($true) { try { $p.ReadLine() } catch {} }
  ```

  Filter out `^\[raw\]` — `BTN_DEBUG` prints pin levels twice a second and drowns
  everything else.
- **`BTN_DEBUG`** in `pocketscribe.ino` is currently `1` — it dumps raw pin levels
  and button events on serial (115200). **Set to `0` before shipping.**

Flash command:
```bash
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1
pio run -d firmware/pocketscribe -t upload --upload-port COM5
```

---

## 6. Sync: why it failed, and the fix

Symptom: the device showed "Sync failed" while the backend log showed
`GET /device/state 200` from the device — reachable, authenticated, but **zero
`POST /ingest` requests ever arrived**. Uploads were failing before touching the
network.

Cause: `postChunk()` in `netsync.h` built its multipart body with `ps_malloc()`
and returned `false` on NULL. `ps_malloc` allocates from SPIRAM only and returns
NULL if SPIRAM didn't initialise — so every chunk failed silently, with no HTTP
request and nothing in any server log to point at.

**Follow-up (2026-07-25): SPIRAM never initialises on this board because there
is no PSRAM chip on it.** `board_build.psram_type` was tried as both `opi` and
`qio`; both log `quad_psram: PSRAM chip is not connected, or wrong PSRAM line
mode` and `ESP.getFreePsram()` returns 0. `BOARD_HAS_PSRAM` and the
`psram_type` line have been removed from `platformio.ini`. The internal-heap
fallback below is therefore not a fallback at all — it is the only path, and
~215 KB of DIRAM is free, which comfortably carries a 32 KB chunk.

Fix: fall back to the internal heap when PSRAM is unavailable, and log which
path was taken. Sync verified working on hardware afterwards.

**Update:** the buffer is now allocated **once per recording** rather than once
per chunk, and the WAV is read straight into it behind the multipart header —
the old code kept a static 32 KB buffer *and* malloc'd a second copy of
head+audio+tail every chunk. `uploadRecording()` starts at
`UPLOAD_CHUNK_BYTES_NOPSRAM` (64 KB on this board) and halves down to
`UPLOAD_CHUNK_BYTES_MIN` (32 KB) until the allocation succeeds, so a tight heap
means smaller chunks rather than a failed sync. Watch for
`[net] N B chunks (heap free=N)` on serial to see which size it settled on.

Diagnostics added alongside, all on serial at 115200:

| Line | Meaning |
|---|---|
| `[sd] mounted, N MB total / N MB used` | SD mount result at boot |
| `[mem] psram=N heap=N` | free PSRAM/heap at boot — NULL-PSRAM check |
| `[sync] N pending recording(s)` | manifests found unuploaded |
| `[sync] manifest open/parse failed: <uid>` | corrupt or missing `.json` |
| `[net] upload <path> (N bytes) uid=…` | per-file upload start |
| `[net] cannot open <path> on SD` | `.wav` missing for an existing manifest |
| `[net] chunk N using internal heap (no PSRAM)` | the fallback above fired |
| `[net] POST /ingest seq=N try=N -> code` | HTTP failure with error string |
| `[sync] sent=N failed=N state=N` | final tally driving the result screen |

The on-screen result banner distinguishes the failure modes: "No Wi-Fi
connection" (never tried), "Backend unreachable" (state fetch failed),
"N upload(s) failed", "N recording(s) sent", "Nothing to upload".

---

## 6b. Empty recordings: why 17 notes came back identical

Symptom: 17 recordings synced, all reached `status=done`, all produced a note —
and every note had the same title, the same category (`Finance`) and the same
215-character transcript. It looked like the pipeline was collapsing recordings
together.

It wasn't. Each recording was transcribed and enriched on its own. The problem
was upstream of all of it:

```
backend/data/audio/  ->  every .wav is exactly 44 bytes
```

44 bytes is a bare WAV header with **zero PCM samples** behind it. The mic
captured nothing, and `TRANSCRIBE_ENGINE=mock` returns a fixed canned string for
any input — so identical input produced identical output, 17 times.

**Root cause** — `Recorder::pump()` in `audio.h`:

```cpp
// before
if (i2s_channel_read(rx_handle, buf, sizeof(buf), &got, 20) == ESP_OK && got) { ... }
```

`i2s_channel_read()` returns `ESP_OK` only when it filled the **whole** buffer
inside the timeout. A short read returns `ESP_ERR_TIMEOUT` and still reports the
bytes it did get in `got`. `sizeof(buf)` is 2048 bytes = 64 ms of 16 kHz mono
16-bit audio, and the timeout was 20 ms — so the call could *never* return
`ESP_OK`, and the guard discarded every sample it was handed. `dataBytes_`
stayed 0 and `stop()` wrote a header-only file.

**Fix:** keep whatever the call returned, on either status. Plus three guards so
this class of failure can't be silent again:

- `stopRecording()` reports "No audio captured" on the device immediately.
- `uploadRecording()` refuses to send a ≤44-byte WAV.
- The backend raises `NoAudioError` and marks the recording `failed` with a
  reason, instead of transcribing silence into a note.

### Related: the "my recordings disappeared" report

Nothing in the firmware has ever called `SD_MMC.remove()` — neither sync nor
flashing deletes recordings (flashing writes ESP32 flash, not the SD card). Two
real mechanisms explain it, both now fixed:

1. **Leaked file handles.** `pendingCount()` and `doSync()` walked `/rec` with
   `openNextFile()` and never closed the handles. SD_MMC mounts with
   `maxOpenFiles = 5`; once exhausted, *every* subsequent `SD_MMC.open()` fails —
   listings come back empty and `Recorder::start()` can no longer create a file.
   `pendingCount()` ran on every Home redraw, so the budget went fast and never
   came back. Now: one shared index in `recordings.h` that closes every handle,
   and the mount asks for 10.
2. **Dirty FAT at power-cut.** Deep sleep cut power with the filesystem mounted
   (and handles open), which is how a card loses directory entries. Now
   `SD_MMC.end()` runs before `esp_deep_sleep_start()`.

The recordings are most likely still on the card. Read it in a PC card reader to
confirm, or just flash this build — the new **Recordings** screen lists
everything in `/rec` with date, duration and sync state.

---

## 6c. The silent microphone: three bugs, only one of them the codec

After §6b the device still reported "No audio captured" on every recording.
Three defects were stacked on top of each other; each one alone produces
silence, so fixing any one of them changed nothing visible.

### Bug 1 — the read guard threw every sample away (§6b)

Covered above. Necessary to fix first, otherwise nothing downstream is
measurable.

### Bug 2 — the ES8311 register sequence was wrong

`es8311Init()` was hand-written and marked `⚠ BENCH-VERIFY` from the start. It
has been replaced with a port of the driver Waveshare actually ships for this
board (`08_Audio_Test/src/esp_codec_dev/device/es8311/es8311.c`, `es8311_open`
plus the enable path). What the old sequence got wrong:

| Register | Was | Should be | Consequence |
|---|---|---|---|
| `0x01` | `0x30` | `0x3F & 0x7F` | **ADC clocks never enabled** — silent ADC on its own |
| `0x00` bit6 | never cleared | cleared | codec could stay I2S *master* while the ESP32 also drives BCLK/LRCK |
| `0x44` | never written | `0x58` | internal reference (ADCL + DACR) — ADC input not routed |
| `0x16` | `0x24` | `0..7` | not a valid mic gain; the field is a 0–7 enum for 0–42 dB |
| `0x15`, `0x1B` | never written | `0x40`, `0x0A` | — |

The chip is also documented to drop the **first** I2C write after power-up, so
the first register is now written twice.

The pin map was **not** at fault. Waveshare's own `codec_board` profile
confirms it exactly:

```
Board: S3_ePaper_1_54
i2c: {sda: 47, scl: 48}
i2s: {bclk: 15, ws: 38, dout: 45, din: 16, mclk: 14}
in_out: {codec: ES8311, pa: 46, use_mclk: 1, pa_gain: 6}
```

### Bug 3 — the RX channel was never clocked (the real blocker)

Even with correct registers the ADC produced **zero bytes** — not silence,
literally no data, every `i2s_channel_read()` timing out. In `I2S_ROLE_MASTER`
the ESP32 generates BCLK/WS itself, so the DMA should deliver *something* (even
all-zero samples) regardless of what the codec does. Zero bytes means the RX
channel is not running.

`audio.h` created TX **and** RX with a single `i2s_new_channel()` call, which
puts the port into full duplex, then enabled only RX. In duplex the two
channels share the clock and it does not run for RX alone. Measured, talking
near the board throughout:

| Topology | Bytes / 2.5 s | RMS | Verdict |
|---|---|---|---|
| RX-only channel, no TX created | 160768 | 101 | **audio** |
| duplex, TX *and* RX enabled | 160768 | 69 | audio |
| duplex, RX enabled only *(shipped code)* | **0** | 0 | **nothing** |
| RX-only, stereo slots | 159744 | 130 | audio |

Recording and playback never overlap, so channels are now built **simplex and
on demand** — `rxOpen`/`rxClose` around a recording, `txOpen`/`txClose` around
playback.

### Bonus: the stream is stereo, not mono

160768 bytes in 2.5 s is exactly **twice** what 16 kHz mono should be, and
configuring stereo slots produced the same count — `I2S_SLOT_MODE_MONO` does
not drop a slot on this part. The stream is 16 kHz stereo-interleaved. Writing
it into a mono-headed WAV would have played back at **double speed**. The
config now asks for stereo honestly; `pump()` keeps the left slot to produce
true 16 kHz mono, and `play()` duplicates each sample back into both slots.

---

## 6d. Playback ran into a muted DAC

With capture fixed, playback started but was inaudible. `ES8311 REG32` is the
DAC volume — `0x00` = −95.5 dB, `0xFF` = max, 0.5 dB steps — and the init never
wrote it, so the DAC sat at its power-on default with `REG31`'s mute bits still
set. The codec had been configured for capture and never for output.

Playback volume is now a first-class feature: 10 steps plus a real mute, mapped
onto `AUDIO_REG32_MIN..MAX`, persisted in NVS and restored at boot. During
playback **A** = louder, **B** = quieter, **B held** = stop.

One non-obvious consequence: redrawing the volume bar blocks the loop for the
~0.3 s of an e-paper refresh, and the stock TX DMA holds only 90 ms of audio
(6 × 240 frames), so every key press would have stuttered. TX DMA is now
8 × 1000 frames ≈ 500 ms. 1023 frames is the per-descriptor ceiling for 4-byte
stereo frames, so 1000 is the practical maximum.

---

## 6e. Real transcripts need a real engine

`backend/.env` ships `TRANSCRIBE_ENGINE=mock` / `LLM_ENGINE=mock` so the stack
runs with no API keys. Mock STT **never opens the audio** — it returns a fixed
string regardless of what was recorded. Fixing the mic gets real audio onto the
backend, but the notes stay canned until the engine changes:

```dotenv
TRANSCRIBE_ENGINE=cloud
OPENAI_API_KEY=sk-...
LLM_ENGINE=cloud
CORTECS_API_KEY=ck-...
```

The backend now logs a warning at startup and per transcript while mock is
active, and mock transcripts are stamped with the recording's uid so a card full
of them can't look like dropped data again.

---

## 7. Backend for on-desk testing

```powershell
cd backend
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 0.0.0.0 --port 8080
```

Device-facing URL: `http://<PC-LAN-IP>:8080` — **no trailing slash**.
`netsync.h` concatenates `cfg.backendUrl + path`, so a trailing slash produces
`//ingest` and every request 404s.

**Windows Firewall.** The venv's `python.exe` is a different binary path from any
existing `python.exe` firewall rule, so inbound 8080 is blocked by default and the
device gets connection-refused. In an elevated shell, replace
`192.168.1.0/24` with your own LAN subnet:

```powershell
New-NetFirewallRule -DisplayName "PocketScribe backend 8080" `
  -Direction Inbound -Protocol TCP -LocalPort 8080 `
  -Action Allow -Profile Private -RemoteAddress 192.168.1.0/24
```

If the interface is on the `Public` profile, either add `Public` to `-Profile` or
move the interface to `Private` — note that Private also loosens unrelated rules
(discovery, sharing), so don't leave a laptop that way on untrusted networks.

Credentials live in `backend/.env`. They are still the `.env.example`
placeholders (`dev-pairing-token-change-me` / `dev`) — fine on a home LAN, **must
change before this is reachable from anywhere else**, since the token is the only
thing gating `/ingest`.

---

## 8. Next steps

### Closed on 2026-07-25

1. ~~**Duplicate recording entries.**~~ Not duplicates. The `Recording` table
   held 17 distinct `uid`s, one per recording — but all 17 notes carried the
   same mock title, so the Notes list rendered 17 identical-looking rows. Root
   cause is §6b. (`uid` generation was hardened anyway: it was
   `deviceId + millis()`, and deep sleep resets `millis()`, so uids could repeat
   across wakes and silently overwrite each other on the backend. Now it uses
   wall-clock time, falling back to an RTC-memory boot counter.)
2. ~~**Mic capture unverified.**~~ Confirmed broken, root-caused and **fixed and
   measured working** — 160768 bytes / 2.5 s at RMS 101 with speech. Three
   stacked bugs, see §6c.
3. ~~**Recordings vanishing from the card.**~~ File-handle exhaustion plus a
   dirty FAT at power-cut — §6b. The card still held all 19 recordings.
4. ~~**PSRAM.**~~ There is none on this module; the build config claimed 8 MB.
   Removed — §2.
5. ~~**Idle sleep fights debugging.**~~ `IDLE_SLEEP_MS = 0` now means "never
   sleep" — §5.
6. ~~**No playback volume control.**~~ Added, and it turned out the DAC was
   muted outright — §6d.

### Open

7. **Hear a recording.** Everything below the speaker is verified; the speaker
   itself is not. Record → Menu → Recordings → B. Expect the save confirmation,
   then audible playback with A/B adjusting the level. This is the single
   remaining unknown in the audio chain.
8. **Real transcription.** Still `TRANSCRIBE_ENGINE=mock`, which never opens the
   audio — §6e. Needs an OpenAI key, or `TRANSCRIBE_ENGINE=local` for Whisper
   on this machine; the enrichment provider cannot help here, it has no audio
   endpoint. Enrichment can stay on mock and still yield genuine notes with
   plainer titles.
9. **No way to delete recordings** — needed on both ends: on-device (free SD,
   clear the list) and dashboard. Decide whether deleting on the backend should
   also drop the device's local `/rec/<uid>.{wav,json}` on next sync. The 19
   empty recordings currently on the card are the obvious first customer.
10. **Notes / Meetings screens need work.** Still a flat 12-row list, 32-char
    truncation, no scrolling past row 12, no date, no read/unread state. Home,
    Menu, Recordings and Playing were reworked; these two were not.
11. **Battery ADC** — attach a LiPo, sanity-check the reported %, verify `VBAT_DIVIDER`.
12. **Deep-sleep wake** — confirm Button-B actually wakes it (entry is verified,
    wake is not). The sleep screen makes this obvious: if the panel shows the
    moon and B brings back Home, wake works.
13. **NTP** — recordings are stamped with wall-clock time from NTP, verified
    setting at boot. Confirm the Recordings screen shows real dates and not
    `no date` for newly made recordings.
14. **Cleanup** — set `BTN_DEBUG 0`; confirm RTC + SHTC3 read sane values. The
    on-board PCF85063 RTC could replace NTP for offline timestamps.
