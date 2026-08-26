# PocketScribe firmware (Arduino-ESP32)

Firmware for the Waveshare **ESP32-S3-ePaper-1.54** board.

> **You do not need this board to try PocketScribe.** The backend and
> dashboard run on their own, and `tools/device_sim.py` speaks the same HTTP
> contract this firmware does — see the root [README](../../README.md). What
> to buy, if you do want one: [`docs/HARDWARE.md`](../../docs/HARDWARE.md).

## What it does
- **Record** from the **Home** screen with **Button B** (short = Quick Note, long = Meeting) → 16 kHz mono WAV on microSD, works offline. Recordings can only be started from Home. A **long B asks for consent first** — see below. **Button A pauses and resumes**; however many times you pause, it stays one file and one entry.
- **Navigate** with **Button A** → opens the Menu; A steps the highlight, B opens the highlighted item, a long B always returns to Home.
- **Recordings** is a Menu entry listing everything on the card, newest first, with date, duration and sync state; **B** plays one back through the speaker.
- **Read notes offline** — each sync pulls finished transcripts down to `/notes/<uid>.json` on the card, so opening a note needs no Wi-Fi and no wait. A recording the backend could not process is cached as a tombstone, so the device stops asking for a transcript that will never arrive. Each cached copy records the note's `rev`, and a sync re-fetches any note whose rev has moved on the server, so re-running the AI, correcting a note in the dashboard or deleting one does reach the card — it is no longer a write-once cache. Note *when*: a stale-but-present note deliberately does not count as "work" for `awaitingTranscript()`, so it cannot by itself wake the radio for an idle sync. A correction lands on the next sync that happens anyway, or on the next manual Menu → Sync. Somebody else's typing is not worth a wake-up.
- **Sync** and **Config** are Menu entries; Config starts the setup hotspot to change Wi-Fi, backend URL and pairing token.
- **Automatic sync** after 2 minutes on Home (`AUTO_SYNC_IDLE_MS`), so the usual case is that there is nothing left to wait for. Only runs when there is real work — something to upload, or a transcript not yet on the card — and the battery is above `AUTO_SYNC_MIN_BATT`. Everything else stays offline-first: the radio is never brought up on its own otherwise.
- **Wi-Fi onboarding** with no hard-coded credentials via a captive-portal setup AP.
- **Power**: LiPo gauge, low-battery auto-finalize, deep-sleep after 5 minutes idle. **One press of B wakes it**, of any length; that press is consumed, so waking never also starts a recording. A recording left paused finalizes itself after `REC_PAUSE_MAX_MS` (10 min) rather than holding the device awake.

## Button map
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

Menu items, in A-cycle order: **Home → Sync → To-dos → Notes → Meetings → Recordings → Config**. The Menu always opens on *Home*, and Sync sits directly under it — it is the only entry you open to make something *happen* rather than to read, so it is one A tap away.

The Menu is a **revolving** list: `MENU_WINDOW` (5) entries are on screen at a
time and the selection is held in the middle row, so entries scroll into view as
A steps through and the list wraps from the last back to the first. Recordings
works the same way with `REC_WINDOW` (4) rows.

While recording the screen is static — no timer, no animation. Each e-paper refresh blocks the loop (and button polling) for ~0.5 s, so a ticking counter only made Stop feel laggy. It repaints for one thing only: pausing, which swaps the record disc for a pause glyph and shows how much has been captured so far.

**Consent before a meeting.** A long B on Home does not start recording — it shows a notice telling you to tell everyone present that the meeting is being recorded. A starts, B cancels. It is shown before every meeting and there is deliberately no way to turn it off.

## Screens

The house style is high contrast and fenced: an inverted title band top and
bottom, labels as filled "chips" with the text knocked out white, values large
and undecorated, zones separated by rules rather than whitespace. On a 1-bit
panel with no greys and no anti-aliasing that is what stays readable at arm's
length. `chip()`, `gauge()`, `zoneRule()` and `syncChrome()` in `ui.h` are the
shared pieces, so Home and the sync screens cannot drift apart.

**Splash** — the brand mark (a microphone knocked out of a filled badge, drawn
from primitives rather than stored as a bitmap) over the wordmark and firmware
version. It is the one full-refresh screen at cold boot, which is also what
seeds the panel.

**Home**, top to bottom:

| Zone | Shows | Why |
|---|---|---|
| Title band | brand, battery % + gauge | always-visible power state |
| Clock | time, date, weekday, recordings on card | the glanceable screen |
| Library | `NOTES` `TODO` | what the backend holds for you |
| Pipeline | `QUEUE` `WAIT` | what is still on its way |
| Storage | card used %, and how much more you can record | acting on a filling card |
| Status | Wi-Fi + when the backend was last heard from | how old the numbers are |
| Control band | the two buttons | a 2-button device needs the legend |

The four counters are deliberately **the four states a recording can be in**, so
`QUEUE + WAIT` is exactly "how much is still on its way":

- `NOTES` — notes + meetings the backend holds
- `TODO` — open to-dos
- `QUEUE` — on the card, not yet uploaded
- `WAIT` — uploaded, transcript not back on the card yet

`NOTES` and `TODO` come from a **cache in NVS**, not from the live
`/device/state` document. That endpoint only answers when the radio is up, and
deep sleep is a chip reset, so every wake used to redraw Home with zeros until
the next successful sync — which reads as "the backend lost my transcripts"
when in fact nothing had been asked. The counts on screen are now the last ones
the server actually reported, and `SYNCED <time>` says how old they are.
`QUEUE` and `WAIT` are computed from the card and are always current.

The storage figure is a percentage **and** a span of recording time, because the
percentage is the honest measure of the card but the time is the thing you can
act on. `SD_MMC.usedBytes()` walks the FAT — seconds, not milliseconds, on a
large card — so it is sampled once at mount and then kept current arithmetically
as recordings are written and deleted.

**Playing** — speaker glyph, the recording's length and date, and a 10-segment
volume bar. **A** louder, **B** quieter, **B held** stops. Playback ending —
finished or stopped — returns to the Recordings list. The level persists in NVS.

**Recording saved** — a checkmark and the captured duration, held for 1 s after
you stop a recording. An empty capture shows "No audio captured" instead, so a
silent recording never claims success.

**Sync** — the same frame and bands as Home, the two-arrow refresh symbol, then which item of how many is moving
(`Uploading 2/5`), how long that recording is, a percentage bar, and how much
audio is still to go. The bar measures the **whole job in bytes**, not the
current file and never chunk indices: a per-file bar reset to zero every time a
new recording started, and "Chunk 47/293" named an internal detail nobody can
act on. Bytes convert exactly to seconds of speech at 32 KB/s, which is where
"4:31 of audio left" comes from. Transcript downloads use the same screen.

**Sleeping** — before deep sleep the panel is left showing a crescent moon and
"press B to wake". E-paper is persistent, so that image is what you see while
the device is off.

### Refresh behaviour

**Every refresh blocks the loop**, which is why the progress bar moves in
`PROGRESS_STEP_PCT` (10%) steps and is repainted only when that step actually
changes. Redrawing once per chunk — what the old "Chunk n/m" screen did — cost a
5-minute recording roughly 150 s of repainting on top of the transfer, so the
progress display was itself a large part of why sync felt slow.

Full refresh (~1.8 s) flashes the whole panel; partial (~0.5 s) doesn't. Cold
boot draws exactly one full-refresh splash to seed the panel, and every status
message after it is partial. A deep-sleep wake calls `display.init(..., initial=false)`
so GxEPD2 skips its power-on blank — the panel keeps the sleep image until the
first real draw replaces it. `ui::hibernate()` runs before sleeping so the
controller is parked cleanly.

## Source layout
| File | Responsibility |
|---|---|
| `pocketscribe.ino` | State machine, screens, lifecycle |
| `board_pins.h` | GPIO map (e-paper confirmed; audio/SD/buttons marked **VERIFY**) |
| `config.h` | Tunable constants (sample rate, timings, thresholds) |
| `buttons.h` | Debounced 2-button input (short / long / double) |
| `audio.h` | ES8311 + I2S: record WAV to SD, play back |
| `recordings.h` | Index of `/rec` on the SD card plus the `/notes` transcript cache — the one place that walks the card (see the file-handle warning in it) |
| `netsync.h` | WiFiManager provisioning + NTP + resumable chunked upload + state fetch |
| `ui.h` | e-paper rendering (GxEPD2) |

## Build & flash — two paths
**Changing this firmware with an AI agent?** Start at
[`../../docs/FIRMWARE_FOR_AGENTS.md`](../../docs/FIRMWARE_FOR_AGENTS.md) — CI does
not build the firmware and an agent cannot flash the board, so that file is the
verification loop that replaces both.

**First time building?** See [`../../docs/FIRMWARE_BUILD_ENV.md`](../../docs/FIRMWARE_BUILD_ENV.md) for exactly what to install (PlatformIO or Arduino IDE, USB drivers, libraries).

**Easiest (no toolchain): browser flasher.** Once a `.bin` is built, open the install page and click Install. See [`../../docs/FLASHING.md`](../../docs/FLASHING.md).

**PlatformIO** (recommended for building): `pio run -t upload` using `platformio.ini` (pins the exact library versions).

**Arduino IDE**: install ESP32 board support, the libraries in `platformio.ini` `lib_deps`, select an ESP32-S3 board with **PSRAM disabled** + 8 MB flash, open `pocketscribe.ino`, Upload.

## Hardware status

This firmware now runs on the real board. Verified on hardware: e-paper,
microSD, both buttons, I2C, Wi-Fi provisioning, NTP, backend sync, deep-sleep
entry, and **microphone capture** (measured 160768 bytes / 2.5 s at RMS 101).

Not yet verified: **speaker playback** (fixed in code, not yet heard),
deep-sleep wake, and the battery ADC — `VBAT_DIVIDER = 2.0` is still a guess.

Full detail, including three stacked root causes behind the silent microphone,
is in [`../../docs/HARDWARE_BRINGUP.md`](../../docs/HARDWARE_BRINGUP.md).

### Two things that will bite you

**The board has no PSRAM.** Despite the N8R8 part number in the product
listing, both `opi` and `qio` PSRAM modes fail and `ESP.getFreePsram()` returns
0. `platformio.ini` therefore does **not** define `BOARD_HAS_PSRAM`. Anything
using `ps_malloc()` must fall back to the internal heap — that mistake once
silently broke every upload.

**Do not create I2S TX and RX together.** A single `i2s_new_channel()` call
with both handles puts the port into full duplex, where the channels share a
clock that does not run for RX alone: `i2s_channel_read()` then times out
forever returning zero bytes, with no error. `audio.h` builds each channel
simplex and on demand. This cost a full debugging session — see §6c of the
bring-up doc.
