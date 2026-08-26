# Getting started — AI PocketScribe from an empty desk to your first note

This guide takes you from **nothing installed** to **speaking into the device,
having your words transcribed on your own computer, and reading the result back
on the device's screen.**

It assumes you have never used a terminal, never run Docker, and never flashed a
microcontroller. Everything is written out in full, and after each step there is
a **"You should see"** box so you can tell whether it worked before you move on.

> **Nothing in this guide can permanently break your computer or the board.**
> The worst outcome is that you have to delete a folder and start again, and
> [§12](#12-when-something-goes-wrong) tells you how.

---

## Contents

| Stage | What you get at the end of it | Time |
|---|---|---|
| [1. Before you start](#1-before-you-start) | A shopping list and a plan | 10 min reading |
| [2. Get the code](#2-get-the-code) | The project on your machine | 5 min |
| [3. Start the backend](#3-start-the-backend) | A dashboard you can log into | 15 min |
| [4. Prove it works without hardware](#4-prove-it-works-without-hardware) | A fake note, end to end | 5 min |
| [5. Turn on real transcription](#5-turn-on-real-transcription) | Your actual voice, transcribed | 20 min (mostly downloading) |
| [6. Let the device reach your machine](#6-let-the-device-reach-your-machine) | Your dashboard open on your phone | 10 min |
| [7. Flash the firmware](#7-flash-the-firmware) | Software running on the board | 30 min (mostly downloading) |
| [8. Set up the device](#8-set-up-the-device) | The board on your Wi-Fi, paired to your account | 15 min |
| [9. The finish line](#9-the-finish-line-your-first-real-note) | **Speak → sync → read it back on the device** | 10 min |
| [10. Everyday cheat sheet](#10-everyday-cheat-sheet) | — | — |
| [11. Optional extras](#11-optional-extras) | Meeting summaries, HTTPS, backups | — |
| [12. When something goes wrong](#12-when-something-goes-wrong) | — | — |

**Total: about 2 hours**, and roughly half of that is progress bars you can walk
away from.

---

## What you are building

```mermaid
flowchart LR
    subgraph D["The device (ESP32-S3 board)"]
      MIC["🎙 microphone"] --> SD[("microSD card<br/>WAV files")]
      EPD["🖵 e-paper screen"]
    end

    subgraph PC["Your computer (the 'backend')"]
      API["Web service<br/>on port 8080"] --> STT["Speech-to-text<br/>(Whisper)"]
      STT --> AI["AI clean-up<br/>title, tags, to-dos"]
      AI --> DB[("Database +<br/>audio files")]
      DB --> DASH["Dashboard<br/>in your browser"]
    end

    SD -->|"Wi-Fi: upload audio"| API
    DB -->|"Wi-Fi: send the finished note back"| EPD
    DASH --- YOU["📱 You, in any browser<br/>on the same Wi-Fi"]
```

Three separate things, and they are set up in that order: **your computer
first, the device last.** That order matters — if you flash the board before
the backend works, you cannot tell which of the two is broken.

> **Remark — what "backend" means.** It is just a program running on your
> computer that listens for the device and does the heavy work (transcribing,
> summarising). It is not a website hosted by anyone else, and nothing is sent
> to a company unless you deliberately turn that on in [§11](#11-optional-extras).
> Your computer has to be **switched on and awake** for the device to sync to
> it.

---

## 1. Before you start

### 1.1 Hardware you need

| Item | Notes |
|---|---|
| **Waveshare ESP32-S3-ePaper-1.54 board** | The one this project is written for. Other ESP32 boards will *not* work — the pin map, screen and audio chip are all specific to this one. |
| **microSD card**, 8–32 GB, formatted **FAT32** | **Required.** The device records onto it. Without a card, the screen says `Insert microSD` and recording is impossible. |
| **USB-C cable that carries data** | Not every USB-C cable does. The cheap ones bundled with phone chargers are often **charge-only**, and a charge-only cable is the single most common reason "my computer doesn't see the board". If in doubt, use one that came with a phone/laptop for data sync. |
| **A computer that stays awake** | Windows, macOS or Linux. 8 GB RAM is workable, 16 GB is comfortable. No graphics card needed. |
| *(Optional)* LiPo battery ~800–1200 mAh | Only needed to use the device away from a USB cable. Everything in this guide works with the board powered over USB. |

> **Remark — formatting the card.** Most cards up to 32 GB arrive as FAT32 and
> work straight away. If yours is 64 GB or larger it is probably exFAT, which
> this board does not read — reformat it as FAT32 (Windows: right-click the
> drive → Format → FAT32; macOS: Disk Utility → Erase → MS-DOS (FAT)).

### 1.2 Software you need

You will install these as you go; nothing has to be installed right now.

| Software | What it is for | Stage |
|---|---|---|
| **Git** | Downloads the project code | [§2](#2-get-the-code) |
| **Docker Desktop** (or Docker Engine on Linux) | Runs the backend without you installing Python, databases, etc. | [§3](#3-start-the-backend) |
| **Python 3.9+** | Needed for the device simulator and for PlatformIO | [§4](#4-prove-it-works-without-hardware) |
| **PlatformIO** | Builds and flashes the firmware | [§7](#7-flash-the-firmware) |

### 1.3 How to read this guide

Commands appear in boxes. **Type or paste everything after the `$`, not the
`$` itself.** The `$` is only there to mark "this is a command".

```bash
$ echo hello
hello
```

Here you type `echo hello`, press Enter, and `hello` is what the computer
printed back.

`<LIKE THIS>` means "replace this with something only you know", **including the
angle brackets**. `<YOUR-IP>` becomes `192.168.1.50`, not `<192.168.1.50>`.

**Opening a terminal:**

- **Windows** — press Start, type `PowerShell`, press Enter.
- **macOS** — press `Cmd + Space`, type `Terminal`, press Enter.
- **Linux** — press `Ctrl + Alt + T`.

> **Remark — passwords look like nothing is happening.** When a terminal asks
> for a password, **the screen does not move as you type** — no dots, no stars.
> That is deliberate, not a frozen program. Type it and press Enter.

> **Remark — a wall of text is usually fine.** Installers print hundreds of
> lines. You only care about the *last* few lines and about anything that says
> `error` or `failed`. Everything else is noise.

---

## 2. Get the code

### 2.1 Install Git

- **Windows** — download from <https://git-scm.com/download/win> and click
  through the installer, accepting every default.
- **macOS** — in Terminal, run `git --version`. If Git is missing, macOS pops
  up a dialog offering to install the developer tools. Accept it.
- **Linux (Ubuntu/Debian)** — `sudo apt update && sudo apt install -y git`

### 2.2 Download the project

```bash
$ git clone https://github.com/maximilian-moore/aipocketscribe.git
$ cd aipocketscribe
```

> **You should see** the second command change your prompt so it ends in
> `aipocketscribe`. Check with:
>
> ```bash
> $ ls
> LICENSE  README.md  backend  dashboard  deploy  docs  firmware  tools
> ```
>
> (On Windows PowerShell, `ls` prints a table instead of one line — that is the
> same thing.)

> **Remark — where this folder ends up.** `git clone` creates the folder
> *inside whatever folder your terminal was already in*, usually your home
> folder (`C:\Users\<you>` or `/home/<you>`). **Every command in the rest of
> this guide assumes your terminal is inside the `aipocketscribe` folder.** If you
> close the terminal and open a new one, run `cd aipocketscribe` again first.

---

## 3. Start the backend

### 3.1 Install Docker

Docker runs the backend in a self-contained box, so you never have to install
Python, a database, or the speech-recognition libraries by hand.

- **Windows / macOS** — download **Docker Desktop** from
  <https://www.docker.com/products/docker-desktop/>, install it, and **launch
  it**. Wait until the whale icon in your menu bar / system tray stops
  animating.
- **Linux (Ubuntu/Debian)** — the project has a script that installs Docker and
  everything else in one go:

  ```bash
  $ ./deploy/install.sh
  ```

  If it installs Docker, it will stop and tell you to log out and back in.
  Do that, then run it again. It then asks two questions and does the rest of
  §3 for you — skip ahead to [§3.5](#35-open-the-dashboard) when it finishes.

Check Docker is alive:

```bash
$ docker --version
Docker version 27.3.1, build ce12230
$ docker compose version
Docker Compose version v2.29.7
```

> **Remark — `docker compose`, with a space.** Older tutorials use
> `docker-compose` with a hyphen. This project needs the newer one with a
> space. If the space version errors and the hyphen version works, your Docker
> is too old — update Docker Desktop.

> **Remark — Docker Desktop memory.** On Windows and macOS, Docker gets a slice
> of your RAM, and older installations default to a small one. Open Docker
> Desktop → **Settings → Resources** and make sure **Memory** is at least
> **6 GB**. Transcription needs room, and the symptom of too little is a
> container that dies silently mid-job.

### 3.2 Create your configuration file

The backend reads its settings from a file called `backend/.env`. There is a
fully commented template next to it.

```bash
$ cp backend/.env.example backend/.env
```

(Windows PowerShell: `copy backend\.env.example backend\.env`)

Now open `backend/.env` in a normal text editor — Notepad, TextEdit, VS Code,
anything. **Do not use a word processor** like Word; it adds invisible
formatting that breaks the file.

Change exactly **two** lines:

```ini
ADMIN_EMAIL=you@example.com      ← put your own email here
TRANSCRIBE_ENGINE=mock           ← was "local"; we start with mock on purpose
```

Save the file.

> **Remark — the email is just a username.** No email is ever sent. It is what
> you type into the dashboard's login box.

> **Why `mock` first?** `mock` means "pretend to transcribe": every recording
> comes back with the same canned sentence. That sounds useless, but it lets you
> prove that *everything else* works — uploads, the database, the dashboard —
> in seconds, instead of waiting 20 minutes for a speech model to download and
> then not knowing which part failed. You switch it to real transcription in
> [§5](#5-turn-on-real-transcription).

> **Remark — leave `ADMIN_PASSWORD` empty.** The backend then generates a strong
> password for you on first start and prints it. You will collect it in §3.4.

### 3.3 Start it

```bash
$ docker compose up -d --build
```

**The first run takes 5–15 minutes** and prints a great deal of text — it is
downloading and assembling everything the backend needs. Leave the window
alone; do not press `Ctrl+C`.

> **You should see**, at the end:
>
> ```
> [+] Running 3/3
>  ✔ Network ai-scribe_default        Created
>  ✔ Volume "ai-scribe_pocketscribe-data"  Created
>  ✔ Container ai-scribe-backend-1    Started
> ```

Check it is alive:

```bash
$ curl http://localhost:8080/health
{"ok":true,"transcribe_engine":"mock","llm_engine":"mock", ...}
```

> **You should see** `"ok":true`. If `curl` is missing on your machine, just
> open <http://localhost:8080/health> in a browser instead — same thing.

### 3.4 Get your password

```bash
$ docker compose logs backend | grep -A4 "FIRST RUN"
```

(Windows PowerShell: `docker compose logs backend | Select-String -Context 0,4 "FIRST RUN"`)

> **You should see:**
>
> ```
>   ==========================================================
>    FIRST RUN — an admin account was created for you:
>      email:    you@example.com
>      password: Xk4mQp8vRn2wLt6y
>    Also saved to /data/initial-admin-password.txt. Sign in, change it, delete that file.
>   ==========================================================
> ```

**Copy that password into your password manager now.** It is printed once at
first start; if you lose it, [§12](#12-when-something-goes-wrong) shows how to
set a new one, so it is not a disaster — just annoying.

### 3.5 Open the dashboard

Open <http://localhost:8080> in a browser and sign in with that email and
password.

**Change the password immediately**: click your avatar (top right) → **Device &
account** → change it there. It needs at least 10 characters.

> ### ✅ Checkpoint 1
> You can log into a dashboard at `http://localhost:8080`. It is empty — no
> notes yet. That is correct.

---

## 4. Prove it works without hardware

Before you touch the board, prove the whole chain with a **simulator**. It is a
small script that pretends to be the device and speaks the *exact same
language* over the network as the real firmware does — so anything that works
here will work with hardware.

### 4.1 Create a pairing token

Recordings belong to an account. The device proves which account it belongs to
with a **pairing token** — a long random password.

```bash
$ docker compose exec backend python -m app.manage pair-device you@example.com
```

> **You should see:**
>
> ```
> device #1 'AI PocketScribe' paired to <you@example.com>
>
>   pairing token: kJ8s...very long...9fQ
>
> Enter it in the device's captive portal. It is not stored in plaintext, so
> this is the only time it is shown.
> ```

**Copy the token somewhere safe.** You will need it again in
[§8](#8-set-up-the-device). It is genuinely shown only once — the server keeps
only a scrambled copy — but you can always mint another one, and having two is
harmless.

> **Remark — you can do this in the dashboard instead**, under your avatar →
> **Device & account** → **Pair a new device**. Same token, same result.

### 4.2 Record a fake note

```bash
$ python tools/device_sim.py --url http://localhost:8080 --token <YOUR-TOKEN> \
    record --mode meeting --gen 3 \
    --text "Um, we agreed to ship on Friday. I need to email the deck to the team."
```

(Windows: use `python`; macOS/Linux: you may need `python3`.)

> **You should see** the simulator upload chunks, then print the device screen
> preview with the note title, the to-do it extracted, and the counts.

### 4.3 Look at it in the dashboard

Refresh <http://localhost:8080>. There is now one entry in your **Library**.
Click it.

> **Remark — the transcript will say something about a quarterly report and
> Sarah, not what you typed.** That is `mock` mode doing exactly what it
> promises: it never listens to the audio. The point of this step is that the
> *plumbing* works. §5 fixes the words.

> ### ✅ Checkpoint 2
> A note travelled from a "device" through your backend into your dashboard.
> **If anything is broken, it is broken here — fix it before adding hardware.**

---

## 5. Turn on real transcription

Now swap the pretend transcriber for a real one that runs **on your own
computer**. No API key, no bill, and no audio leaves your machine.

### 5.1 Pick a model size

Bigger models are more accurate and slower. "Speed" below is **× real time** —
`4×` means a 10-minute recording takes about 2½ minutes to transcribe.

| Setting for `WHISPER_MODEL` | Disk/RAM | Speed | Quality | Who it's for |
|---|---|---|---|---|
| `Systran/faster-whisper-small` | ~0.6 GB | ~4× | Usable, occasional mistakes | **Start here on a laptop** |
| `Systran/faster-whisper-medium` | ~1.5 GB | ~1.5× | Good | A desktop with 6+ cores |
| `Systran/faster-whisper-large-v3` | ~3.1 GB | ~0.8× | Best | A machine you leave on; the project default |

> **Remark — always write the full `org/model` name.** Short names like
> `large-v3-turbo` are resolved by a lookup table inside the transcription
> library, and one of those entries was found pointing at an abandoned,
> re-claimed account (the full story is in
> [`LOCAL_WHISPER.md`](./LOCAL_WHISPER.md)). Writing
> `Systran/faster-whisper-...` in full skips that table entirely.

> **Remark — slower than real time is fine.** Transcription is a background
> job. You speak, the device syncs, and the note appears a few minutes later.
> Nobody is sitting and waiting for it.

### 5.2 Change two lines and restart

Open `backend/.env` again and set:

```ini
TRANSCRIBE_ENGINE=local
WHISPER_MODEL=Systran/faster-whisper-small
```

Then:

```bash
$ docker compose up -d
```

### 5.3 Wait for the model to download

The **first start after this change downloads the model** — a few hundred MB to
a few GB depending on your choice. Until it finishes, notes sit at
**Processing**.

Watch it:

```bash
$ docker compose logs -f backend
```

> **You should see**, eventually, a line containing
> `whisper model '...' ready`.
>
> Press `Ctrl+C` to stop watching. **That stops the watching, not the server.**

> **Remark — the model is kept.** It is stored in a Docker volume, so restarts
> and rebuilds do not re-download it.

### 5.4 Test it with your real voice

Record about 10 seconds of yourself on your phone or computer, save it, and
convert it to the format the device uses (16 kHz mono WAV). The simplest way,
if you have [ffmpeg](https://ffmpeg.org/download.html):

```bash
$ ffmpeg -i my-voice.m4a -ar 16000 -ac 1 my-voice.wav
```

Then upload it as if the device had recorded it:

```bash
$ python tools/device_sim.py --url http://localhost:8080 --token <YOUR-TOKEN> \
    record --wav my-voice.wav
```

Refresh the dashboard.

> ### ✅ Checkpoint 3
> The note now contains **your actual words**. Real speech-to-text is running
> on your own machine.

> **Remark — no ffmpeg?** Skip this test. It is a nice confirmation, not a
> requirement; the real device produces the right format by itself.

---

## 6. Let the device reach your machine

Right now the backend answers at `localhost`, which means **"this computer, to
itself"**. The board is a different computer. It needs your machine's address
on your home network.

```mermaid
flowchart LR
    B["📟 Device<br/>on your Wi-Fi"] -->|"http://192.168.1.50:8080 ✅"| C["💻 Your computer"]
    B -.->|"http://localhost:8080 ❌<br/>(means the device itself)"| X["nothing"]
```

### 6.1 Find your computer's address

- **Windows** — `ipconfig` → look for **IPv4 Address** under your Wi-Fi adapter.
- **macOS** — `ipconfig getifaddr en0` (try `en1` if that is blank).
- **Linux** — `hostname -I` and take the first number.

It looks like `192.168.1.50` or `10.0.0.42`.

> **Remark — this address can change.** Home routers hand out addresses on a
> lease. If your device suddenly cannot sync weeks later, check this first. The
> permanent fix is to reserve a fixed address for your computer in your
> router's settings (look for "DHCP reservation" or "static lease").

### 6.2 Allow other devices through your firewall

- **Windows** — the first time Docker publishes a port, Windows shows a
  "Windows Defender Firewall has blocked some features" dialog. Tick **Private
  networks** and click **Allow access**. If you already dismissed it: Control
  Panel → Windows Defender Firewall → Allow an app → find Docker → tick
  Private.
- **macOS** — System Settings → Network → Firewall. If it is on, allow
  incoming connections for Docker.
- **Linux with ufw** — `sudo ufw allow 8080/tcp`

### 6.3 Test it from your phone

Put your phone on the **same Wi-Fi**, and open:

```
http://<YOUR-COMPUTER-IP>:8080
```

> ### ✅ Checkpoint 4
> The login page loads on your phone. **If it does not, the device will not be
> able to sync either** — the board has exactly the same view of your network
> as your phone does. Fix it now: firewall first, then check that both are on
> the same Wi-Fi (not one on a "Guest" network).

> **Remark — your computer must stay awake.** A sleeping laptop does not answer
> the network. Set it to never sleep while plugged in, or accept that syncing
> only works when you are at your desk. (The device is perfectly happy either
> way — it keeps recording offline and syncs when it can.)

---

## 7. Flash the firmware

"Flashing" means copying the program onto the board's memory. You do this once
over USB; after that the device runs on its own.

### 7.1 Which method?

```mermaid
flowchart TD
    A["Do you have a ready-made<br/>pocketscribe.bin file?"] -->|"No — the normal case"| B["Build it yourself<br/>with PlatformIO (§7.2)"]
    A -->|"Yes, someone sent you one"| C["Browser flasher:<br/>open firmware/webflash/index.html<br/>in Chrome or Edge"]
```

> **Remark — the browser flasher will not work out of the box, and this trips
> people up.** [`FLASHING.md`](./FLASHING.md) describes a one-click
> browser installer, and it is genuinely the easiest route — *but it needs a
> pre-built `firmware/webflash/pocketscribe.bin`, and that file is deliberately
> not stored in this repository* (binary build outputs are excluded from Git).
> So unless somebody hands you that file, **§7.2 below is the path.** Once you
> have built once, [`FIRMWARE_BUILD_ENV.md §4`](./FIRMWARE_BUILD_ENV.md)
> shows how to produce that `.bin` so the next person can use the easy route.

### 7.2 Install PlatformIO

PlatformIO is the tool that compiles the firmware and pushes it onto the board.
It runs on Python.

```bash
$ python --version          # need 3.9 or newer; try python3 if this fails
$ python -m pip install --user platformio
$ pio --version
PlatformIO Core, version 6.1.16
```

> **Remark — `pio: command not found` after a successful install** means the
> install location is not on your `PATH`. Two ways round it:
> - Use `python -m platformio` everywhere this guide says `pio`.
> - Or, on Windows, the full path is
>   `%USERPROFILE%\.platformio\penv\Scripts\pio.exe`.

**Linux only — allow yourself to talk to USB serial ports:**

```bash
$ sudo usermod -a -G dialout $USER
```

Then **log out and back in** (this does not take effect until you do). On Arch
or Fedora the group is `uucp` instead of `dialout`.

**Windows only — set two environment variables before flashing:**

```powershell
$env:PYTHONIOENCODING="utf-8"
$env:PYTHONUTF8="1"
```

> **Remark — why.** Without these, the flashing tool can crash part-way through
> while printing its progress bar, because the Windows console cannot display
> the block character it uses. It then appears to hang for several minutes
> before failing, and it looks exactly like a broken board. It is not.

### 7.3 Build the firmware

```bash
$ pio run -d firmware/pocketscribe
```

**The first build downloads several hundred MB** of compiler and libraries, and
takes a few minutes. Later builds take seconds.

> **You should see**, at the end:
>
> ```
> RAM:   [==        ]  15.6% (used 51000 bytes from 327680 bytes)
> Flash: [=====     ]  54.2% (used 1770000 bytes from 3342336 bytes)
> ================== [SUCCESS] Took 62.31 seconds ==================
> ```

If it fails here, it is a toolchain problem, not a hardware problem — the board
is not even plugged in yet.

### 7.4 Plug the board in and find its port

Connect the board to your computer with the **data-capable USB-C cable**.

```bash
$ pio device list
```

> **You should see** an entry naming a port — `COM5` on Windows,
> `/dev/ttyACM0` on Linux, `/dev/cu.usbmodem...` on macOS — with a description
> mentioning `USB JTAG/serial debug unit` or Espressif.

> **Remark — no driver needed, normally.** This board talks USB natively, so
> macOS and Linux need nothing, and Windows 10/11 normally recognises it by
> itself.

**If nothing appears:**

1. Try a different USB cable. (Really — this is the most common cause.)
2. Force the board into flashing mode by hand:
   **hold `BOOT` → tap `RESET` → release `BOOT`**, then run `pio device list`
   again.

### 7.5 Upload

```bash
$ pio run -d firmware/pocketscribe -t upload
```

If it cannot pick the port automatically, name it:

```bash
$ pio run -d firmware/pocketscribe -t upload --upload-port COM5
```

> **You should see:**
>
> ```
> Writing at 0x00010000... (100 %)
> Wrote 1770000 bytes ... 
> Hash of data verified.
> Leaving...
> Hard resetting via RTS pin...
> ================== [SUCCESS] ==================
> ```

### 7.6 Watch the boot log

```bash
$ pio device monitor -d firmware/pocketscribe
```

Press the board's `RESET` button and watch it start.

> **You should see** lines like:
>
> ```
> [sd] mounted, 3802 MB total / 12 MB used (0%)
> [mem] psram=0 bytes free, heap=196000 bytes free
> ```
>
> `psram=0` is **correct and expected** for this board — it genuinely has no
> PSRAM chip despite what some product listings say.

Press `Ctrl+C` to stop the monitor.

> **Remark — the serial port disappearing after a couple of minutes is normal.**
> The device deep-sleeps after 5 minutes of no button presses, and deep sleep
> switches off the USB hardware, so the port vanishes from your computer. Press
> **Button B** to wake it, or unplug and replug.

> **Remark — chatty log output.** The firmware currently ships with a debug flag
> on (`BTN_DEBUG 1` in `firmware/pocketscribe/pocketscribe.ino`), which prints
> raw button pin levels twice a second. It is harmless, just noisy. Set it to
> `0` and re-flash if it bothers you.

> ### ✅ Checkpoint 5
> The board boots, mounts the microSD card, and shows a screen.

---

## 8. Set up the device

### 8.1 Know your two buttons

The board has three physical buttons, and only two are for you:

| Button | Silkscreen label | This guide calls it | What it does |
|---|---|---|---|
| Navigate | `BOOT` | **Button A** | Moves the highlight, opens the menu |
| Record | `PWR` | **Button B** | Records, confirms, opens things |
| Reset | `RESET` | — | Restarts the board. Not part of the interface. |

**Short press** = tap. **Long press** = hold for about 1.5 seconds.

### 8.2 What you are looking at

After flashing you land on the **Home** screen. It looks like this:

```
 ┌────────────────────────────────────┐
 │▐ AI SCRIBE                  87% ▮ ▌│  ← battery
 ├────────────────────────────────────┤
 │  14:32          [DATE]  08/24      │  ← clock (or --:-- if never synced)
 │                 [SUN]   3 REC      │  ← recordings sitting on the card
 ├────────────────────────────────────┤
 │ [NOTES] 12   │  [TODO]  4          │  ← what the server holds for you
 │ [QUEUE]  3   │  [WAIT]  1          │  ← still on its way
 ├────────────────────────────────────┤
 │ [SD] ▓▓▓▓▓░░░░░░░  38%             │
 │ 4h 12m of recording left           │
 ├────────────────────────────────────┤
 │ ((•)) SYNCED 08-24 14:20           │  ← or NEVER SYNCED
 ├────────────────────────────────────┤
 │▐  B note   Bhold meet   A menu    ▌│  ← the button legend, always visible
 └────────────────────────────────────┘
```

The four counters are the four states a recording can be in:

- **NOTES** — finished notes the server holds
- **TODO** — open action items
- **QUEUE** — recorded, still on the card, not uploaded yet
- **WAIT** — uploaded, transcript not back on the device yet

So `QUEUE + WAIT` is exactly "how much is still on its way". A brand-new device
shows zeros and `NEVER SYNCED` — that is correct.

> **Remark — the screen keeps its image with the power off.** E-paper does not
> need power to hold a picture. A device that is asleep still shows something.
> That is not a frozen screen.

> **Remark — the screen is deliberately slow.** Each repaint takes about half a
> second and blocks everything else, which is why there is no ticking timer
> while recording and why the sync progress bar jumps in 10% steps. It is not
> lagging; it is a design decision.

### 8.3 Open the setup hotspot

The device needs three things from you: your Wi-Fi, your backend address, and
your pairing token. You give it all three through a temporary Wi-Fi network the
board creates.

Two ways to get there — **either works**:

| Route | How |
|---|---|
| **From the menu** (easiest once it is running) | **Button A** → step to `Config` with A → **Button B** |
| **At power-on** (use this if the screen is stuck) | **Hold Button B while switching the board on**, keep holding until the Config screen appears |

> **⚠️ Remark — it is Button B, not Button A.** Some of the older documents in
> this repo say "hold Button A while powering on". That is wrong and it cannot
> work: Button A is the `BOOT` pin, and holding it during power-on puts the
> chip into USB flashing mode instead of starting the program. **Always
> Button B.**

> **Remark — a freshly flashed device does not open the hotspot by itself.** It
> boots to Home with `NEVER SYNCED`. Nothing is broken; you simply have to ask
> for the setup screen using one of the two routes above.

On the Config screen the device shows its current settings and the line
`B = start setup hotspot`. Press **Button B**.

The screen then shows:

```
 Hotspot is ON.
 1. Join Wi-Fi:
    PocketScribe-Setup
    pass: pocket1234
 2. Open 192.168.4.1
 3. Set Wi-Fi + Backend
    URL + token, Save.
 Times out after 5 min.
```

### 8.4 Fill in the setup page

```mermaid
sequenceDiagram
    participant P as 📱 Your phone
    participant D as 📟 Device
    participant S as 💻 Your computer
    D->>D: Button B → hotspot "PocketScribe-Setup" starts
    P->>D: Join that Wi-Fi (password: pocket1234)
    D-->>P: Setup page opens (or browse to 192.168.4.1)
    P->>D: Home Wi-Fi + password<br/>Backend URL + pairing token
    D->>D: Save to flash memory, restart
    D->>S: Joins your Wi-Fi, reaches the backend
```

1. On your **phone**, open Wi-Fi settings and join **`PocketScribe-Setup`**,
   password **`pocket1234`**.
2. A configuration page usually opens by itself. If it does not, open a browser
   and go to **`http://192.168.4.1`**.
3. Tap **Configure WiFi**, choose your home network, and type its password.
4. Fill in the two extra boxes further down the same page:

   | Field | What to type | Example |
   |---|---|---|
   | **Backend URL** | `http://` + your computer's address + `:8080` | `http://192.168.1.50:8080` |
   | **Pairing token** | The long token from [§4.1](#41-create-a-pairing-token) | `kJ8s...9fQ` |

5. Tap **Save**.

> **Remark — the Backend URL trips everybody up at least once.** It must:
> - start with `http://` (not `https://`, unless you have set up HTTPS later on),
> - use the **numeric address**, not `localhost` and not your computer's name,
> - include **`:8080`**,
> - have **no trailing slash**.
>
> `http://192.168.1.50:8080` ✅ &nbsp;&nbsp; `192.168.1.50` ❌ &nbsp;&nbsp;
> `http://localhost:8080` ❌ &nbsp;&nbsp; `http://192.168.1.50:8080/` ❌

> **Remark — your phone will complain about "no internet".** While you are
> joined to `PocketScribe-Setup`, that network genuinely has no internet
> connection. Some phones helpfully switch back to mobile data and drop you.
> If the setup page vanishes, turn mobile data off for a minute.

> **Remark — 2.4 GHz Wi-Fi only.** The ESP32 cannot see 5 GHz networks. If your
> router publishes one name for both bands this is usually fine; if you have a
> separate `...-5G` network, pick the other one.

These settings are stored in the board's flash memory and reused on every boot.
You never have to re-flash the firmware to change them — just re-open the
hotspot.

> ### ✅ Checkpoint 6
> The Home screen shows the Wi-Fi symbol filled in, and the device has restarted
> on your own network.

---

## 9. The finish line: your first real note

### 9.1 Record

1. Get to the **Home** screen. From any *other* screen, a long **Button B**
   press takes you there.
2. Press **Button B** briefly. The screen switches to the recording screen.
3. Speak for 15–20 seconds. Say something with an obvious action in it, e.g.
   *"Note to self — I need to email the quarterly numbers to Anna before
   Friday, and book the meeting room for Tuesday."*
4. Press **Button B** again to stop.

> **You should see** a checkmark and the captured duration for about a second,
> then Home, with **QUEUE** increased by one.

> **Remark — recording only starts from Home.** If you are somewhere in the
> menu, Button B opens whatever is highlighted instead. Long-press B to get
> Home first.

> **Remark — "No audio captured" means exactly that.** The recording was empty.
> Check the microSD card is inserted properly, and speak closer to the board.

> **Remark — long-press B is for meetings, and asks first.** A long press shows
> a consent notice reminding you to tell everyone present that you are
> recording. **A** starts, **B** cancels. It appears before every meeting and
> cannot be turned off.

### 9.2 Sync

**Button A** → step with A to `Sync` → **Button B**.

```mermaid
sequenceDiagram
    participant D as 📟 Device
    participant S as 💻 Backend
    D->>S: What recordings do you already have?
    S-->>D: (list of ids)
    D->>S: Upload the ones you don't, in 64 KB pieces
    Note over S: Transcribe → clean up → extract to-dos
    D->>S: Which finished notes can I have?
    S-->>D: Full note text
    Note over D: Saves them to the microSD card<br/>so you can read them offline
```

> **You should see** the screens move through `Connecting Wi-Fi...` →
> `Checking server...` → `Uploading 1/1` with a percentage bar → then transcript
> downloads → then Home again, with **QUEUE** back at 0 and **WAIT** at 1.

> **Remark — WAIT going to 1 is success, not failure.** It means "the server has
> your audio and is working on it". Transcription takes a few minutes on a
> laptop.

> **Remark — you usually don't do this by hand.** After 2 minutes sitting on the
> Home screen the device syncs by itself — but only when there is actually
> something to send or fetch, and only above 20% battery. Manual Sync exists for
> when you don't want to wait.

### 9.3 See it in the dashboard

Open <http://localhost:8080> (or your computer's address from your phone).

Within a few minutes the note appears, containing:

- a **title** the AI derived from what you said,
- your **transcript**,
- a **cleaned-up version** with the "um"s and false starts removed,
- any **to-dos** it found, on the To-dos tab.

> **Remark — if it says "Processing" for a long time**, that is transcription
> running. Watch it with `docker compose logs -f backend`. On a laptop with the
> `small` model, a 20-second note takes well under a minute; with `large-v3` it
> takes a few minutes.

### 9.4 Read it back on the device — the actual finish line

Sync a **second** time: **Button A** → `Sync` → **Button B**.

This time the device *downloads* the finished note onto its microSD card.

Then read it: **Button A** → step to `Notes` → **Button B** → step to your note
with **A** → **Button B** to open it. **Button A** turns the page.

> ### 🎉 Checkpoint 7 — you are done
> You spoke into the device, your own computer turned it into text, and the
> finished note is readable on the device's screen with the radio switched off.
> **That is the complete loop.**

---

## 10. Everyday cheat sheet

### On the device

| I want to… | Do this |
|---|---|
| Record a quick note | **B** (from Home), **B** again to stop |
| Record a meeting | **hold B**, then **A** to confirm consent; **B** to stop |
| Pause / resume a recording | **A** while recording |
| Open the menu | **A** |
| Go back to Home | **hold B** — from any screen except Home itself, where holding B starts a meeting |
| Sync now | **A** → `Sync` → **B** |
| Read notes offline | **A** → `Notes` → **B** |
| Play a recording back | **A** → `Recordings` → **B** (A = louder, B = quieter, hold B = stop) |
| Delete a recording from the card | **A** → `Recordings`, highlight it, **hold A** |
| Change Wi-Fi / backend / token | **A** → `Config` → **B** |
| Wake it up | one press of **B** (any length — that press is swallowed, it won't start a recording) |

Menu order, stepping with **A**: `Home → Sync → To-dos → Notes → Meetings →
Recordings → Config`, then it wraps around.

### On your computer

All of these are run from inside the `aipocketscribe` folder.

| I want to… | Command |
|---|---|
| Is it running? | `docker compose ps` |
| What is it doing? | `docker compose logs -f backend` (`Ctrl+C` stops watching) |
| Restart it | `docker compose restart backend` |
| Stop it | `docker compose down` |
| Start it again | `docker compose up -d` |
| Check its configuration | `curl localhost:8080/health` |
| Update to a newer version | `git pull && docker compose up -d --build` |
| Reset a forgotten password | `docker compose exec backend python -m app.manage reset-password you@example.com` |
| Mint another pairing token | `docker compose exec backend python -m app.manage pair-device you@example.com` |
| Add another person | `docker compose exec backend python -m app.manage create-user them@example.com` |

---

## 11. Optional extras

None of these are needed for the loop you just completed.

### 11.1 Real meeting summaries

Quick notes are cleaned up by simple built-in rules with no AI model at all,
which is good enough for a couple of sentences. **Meetings need a real language
model**, and without one a meeting is stored with its full transcript and an
explicit "no summary available" marker — deliberately, rather than a bad
summary made by keyword matching.

To get meeting summaries entirely on your own machine:

```bash
$ docker compose --profile ollama up -d
$ ./deploy/pull-model.sh          # a ~9.6 GB download, once
```

then in `backend/.env`:

```ini
LLM_ENGINE=local
OLLAMA_URL=http://ollama:11434
OLLAMA_MODEL=gemma4:e4b
```

and `docker compose up -d`.

> **Remark — this is heavy.** Expect roughly **20 minutes of CPU work per hour
> of meeting** on a reasonable laptop, and give Docker at least 8 GB of memory.
> Full details, and why this specific model was chosen over faster ones, are in
> [`LOCAL_LLM.md`](./LOCAL_LLM.md).

### 11.2 Reaching the dashboard from outside your home

Everything above works on your home Wi-Fi only. To reach it from anywhere,
[`SETUP_GUIDE.md §4`](./SETUP_GUIDE.md) walks through two options — a
Cloudflare Tunnel (no router changes) or your own domain with HTTPS.

### 11.3 Backups

Your notes live only on this machine, inside a Docker volume. `deploy/backup.sh`
makes a backup; [`SETUP_GUIDE.md §7a`](./SETUP_GUIDE.md) shows how to schedule
it nightly.

### 11.4 Running the backend on a server instead of a laptop

That is what [`SETUP_GUIDE.md`](./SETUP_GUIDE.md) and
[`DEPLOY_HOME_SERVER.md`](./DEPLOY_HOME_SERVER.md) are for. Everything you
learned here transfers; only the machine changes.

---

## 12. When something goes wrong

### Backend / dashboard

| Symptom | What it usually is |
|---|---|
| `docker: command not found` | Docker Desktop is installed but not **running**. Launch it and wait for the whale to settle. |
| `port is already allocated` on start | Something else on your machine uses port 8080. Stop it, or add `BIND_ADDR=0.0.0.0` and change the published port in `docker-compose.yml`. |
| Dashboard loads but login fails | Wrong password. Reset it: `docker compose exec backend python -m app.manage reset-password you@example.com` |
| Signed in, then bounced straight back to login | `COOKIE_SECURE=true` in `backend/.env` while you are visiting an `http://` address. Set it to `false` for local use and `docker compose up -d`. |
| Every note says the same thing about a quarterly report and Sarah | You are still in `mock` mode. `curl localhost:8080/health` will confirm. See [§5](#5-turn-on-real-transcription). |
| A note is stuck on **Processing** forever | `docker compose logs --tail 50 backend`. On a first run it is downloading the model. Otherwise the log names the error. |
| Container keeps dying | Not enough memory for Docker. Docker Desktop → Settings → Resources → raise it. |

### Flashing

| Symptom | What it usually is |
|---|---|
| No port in `pio device list` | Charge-only USB cable (most likely), or the board is asleep. Try another cable; force download mode with **hold BOOT → tap RESET → release BOOT**. |
| Upload starts then hangs (Windows) | The console encoding problem. Set `PYTHONIOENCODING=utf-8` and `PYTHONUTF8=1` and retry — see [§7.2](#72-install-platformio). |
| `Permission denied: /dev/ttyACM0` (Linux) | You are not in the `dialout` group yet, or you have not logged out and back in since adding yourself. |
| Port disappears mid-session | Deep sleep after 5 idle minutes powers down USB. Press **Button B** to wake, or replug. |
| Build fails on the very first `pio run` | Almost always a network problem during the platform download. Run it again. |

### The device

| Symptom | What it usually is |
|---|---|
| Screen says `Insert microSD` | No card, not seated, or not FAT32. |
| `NEVER SYNCED` and nothing happens | It has not been configured yet, or the sync failed. Do a manual sync (**A** → `Sync` → **B**) so it shows you the error. |
| `Wi-Fi connection not possible.` | Wrong Wi-Fi password, or a 5 GHz-only network. Press **A** to jump to Config and re-run the hotspot setup. |
| Sync connects but fails | Backend URL wrong (see the format remark in [§8.4](#84-fill-in-the-setup-page)), your computer asleep, or a firewall blocking port 8080. Test the same URL in your phone's browser first. |
| Sync fails with **401** | The pairing token is wrong or was revoked. Mint a new one and re-enter it via Config → hotspot. |
| Notes appear on the dashboard but not on the device | Sync again — the device fetches finished notes on the *next* sync after the backend has finished processing. |
| Buttons feel unresponsive | The screen is mid-refresh (~0.5 s, blocking). Give it a moment. |
| No sound on playback | Known: **speaker playback is fixed in code but has never been confirmed working on real hardware.** See [`HARDWARE_BRINGUP.md`](./HARDWARE_BRINGUP.md). |

### Starting completely over

This **deletes every note and recording** on your machine.

```bash
$ docker compose down -v
$ rm backend/.env
```

Then start again from [§3.2](#32-create-your-configuration-file). The firmware
on the board is unaffected.

---

## Where to go next

Now that it works, [`ARCHITECTURE.md`](./ARCHITECTURE.md) explains **how** it
works — what happens between pressing the button and the note appearing, how
transcription and meeting summaries are produced, and exactly which parts are
still rough. Read it before you get surprised by something.

| Guide | What it covers |
|---|---|
| [`ARCHITECTURE.md`](./ARCHITECTURE.md) | How everything works, and what its limits are |
| [`SETUP_GUIDE.md`](./SETUP_GUIDE.md) | The same setup, on a permanent home server, with HTTPS |
| [`LOCAL_WHISPER.md`](./LOCAL_WHISPER.md) | Choosing and tuning the speech model |
| [`LOCAL_LLM.md`](./LOCAL_LLM.md) | Running the summarisation model locally |
| [`USERS_AND_AUTH.md`](./USERS_AND_AUTH.md) | Accounts, device pairing, what is isolated from whom |
| [`HARDWARE_BRINGUP.md`](./HARDWARE_BRINGUP.md) | What is confirmed working on the real board, and what is not |
| [`FLASHING.md`](./FLASHING.md) / [`FIRMWARE_BUILD_ENV.md`](./FIRMWARE_BUILD_ENV.md) | The firmware toolchain in more depth |
