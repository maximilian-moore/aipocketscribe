# Firmware work for AI agents

How to change PocketScribe firmware when you cannot see the device — what you
can verify yourself, what only a human with the board can do, and the specific
traps in this repo and in the sandbox agents usually run in.

Read this **before** touching anything under `firmware/`. Human-facing flashing
instructions live in [`FLASHING.md`](./FLASHING.md); this file is about the loop
you run first so that what the human flashes is worth their time.

---

## 1. The one thing to be clear about

**You cannot flash the device.** Flashing needs a USB cable to a physical board.
Every path (`pio run -t upload`, the browser flasher, Arduino IDE) ends at
hardware that is not attached to your sandbox.

What you *can* do is make the firmware provably correct up to the point of
flashing, and hand the human a build they can trust. Do that work — do not skip
it because "the human will find out". A firmware defect costs them a
build-flash-observe cycle measured in minutes, and some defects are invisible
until a specific button is pressed.

> A real example, from the commit that added resumable uploads: the multipart
> preamble reserve was set to 640 bytes by hand against a preamble that actually
> measures ~805. Every chunk would have been refused **before any HTTP request
> was made** — no uploads at all, nothing in any server log, looking exactly
> like the backend was down. It was caught by review and arithmetic, not by the
> compiler. Firmware bugs here are usually this shape.

---

## 2. The verification loop that does work

Three steps, in order. All of them run without a board.

### 2a. Compile for the real target

CI does **not** build the firmware — `.github/workflows/` only runs the backend
suite. So a firmware change is unbuilt unless you build it.

`pio run` will not complete in most agent sandboxes (see §3), but you do not
need SCons to typecheck. Once the PlatformIO packages are installed, invoke the
xtensa compiler directly with the framework's own flag files:

```bash
FW=/root/.platformio/packages/framework-arduinoespressif32
LP=/root/.platformio/packages/framework-arduinoespressif32-libs/esp32s3
GXX=/root/.platformio/tools/toolchain-xtensa-esp-elf/bin/xtensa-esp32s3-elf-g++

echo '#include "pocketscribe.ino"' > /tmp/tu.cpp

# Build a response file — the flag files contain quoted -D values that a bare
# shell expansion mangles.
{
  cat $LP/flags/cpp_flags; echo
  cat $LP/flags/defines;   echo
  echo '-DARDUINO=10812 -DARDUINO_ARCH_ESP32 -DESP32 -DARDUINO_USB_CDC_ON_BOOT=1 -DF_CPU=240000000L'
  echo "-I$LP/qio_qspi/include"      # qio_qspi = the no-PSRAM variant, see §4
  echo "-iprefix $LP/include/"
  cat $LP/flags/includes;  echo
  echo "-I$FW/cores/esp32 -I$FW/variants/esp32s3"
  for d in $FW/libraries/*/src; do echo "-I$d"; done
  echo "-I<ArduinoJson>/src -I<GxEPD2>/src -I<WiFiManager> -I<Adafruit-GFX> -I<Adafruit_BusIO>"
  echo "-I$(git rev-parse --show-toplevel)/firmware/pocketscribe"
} > /tmp/flags.rsp

$GXX -fsyntax-only -std=gnu++2b -Wall -Wextra @/tmp/flags.rsp /tmp/tu.cpp
```

Expect **zero** warnings from files under `firmware/`. The only noise should be
`DynamicJsonDocument is deprecated` from ArduinoJson 7, which is pre-existing
and repo-wide.

The four libraries can be cloned straight from GitHub at the versions
`platformio.ini` pins — GitHub is reachable even when the PlatformIO registry is
not. GxEPD2 needs Adafruit-GFX-Library, which needs Adafruit_BusIO.

### 2b. Render the screens

The panel is 200x200 with no greys. Layout bugs — a value colliding with a
label, text running past the frame, a three-digit counter overflowing its cell —
are invisible to the compiler and obvious in a picture.

Compile `ui.h` **on the host** against the real Adafruit-GFX, so font metrics and
rounded rects are identical to the panel, and dump each screen as a PGM. You
need small stubs for `Arduino.h` (a `String` over `std::string`, `Print`,
`pgm_read_byte`, `constrain`), `GxEPD2_BW.h` (a class over `Adafruit_GFX` whose
`drawPixel` writes to a buffer), `SD_MMC.h` and `SPI.h`. Use the **real**
`recordings.h` rather than stubbing it — it is more faithful and it compiles
fine against a stubbed `SD_MMC`.

Two things to assert, not eyeball:

- **Off-panel drawing.** Have the stub `drawPixel` set a flag when x or y falls
  outside 0..199. Nothing should ever set it.
- **The worst case**, not just the happy one: three-digit counters, a full card,
  no clock (`--:--`), never synced. That is where text overflows.

Then look at the images. Send them to the user too — a screen redesign they
cannot see is a screen redesign they cannot approve.

### 2c. Exercise the HTTP contract against a real backend

Anything touching sync has a second implementation you *can* run:
`tools/device_sim.py` speaks the same endpoints as the firmware and is the
reference for the contract. Start the backend, then drive it:

```bash
DATA_DIR=/tmp/simdata ADMIN_EMAIL=a@b.c ADMIN_PASSWORD=test-pass-1234 \
  DEVICE_PAIRING_TOKEN=simtoken TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock \
  python -m uvicorn app.main:app --port 8098    # from backend/

python tools/device_sim.py --url http://localhost:8098 --token simtoken \
  record --gen 40 --uid demo --stop-after 1     # interrupt mid-upload
python tools/device_sim.py --url http://localhost:8098 --token simtoken \
  record --gen 40 --uid demo                    # resumes
```

**If you change the firmware's HTTP behaviour, change `device_sim.py` to match
in the same commit,** and add a backend test. The simulator drifting from the
firmware is worse than having no simulator: it makes a broken contract look
verified.

---

## 3. Sandbox traps (cost hours if you do not know them)

### The PlatformIO registry is usually blocked

`api.registry.platformio.org` is commonly denied by egress policy, which fails
`pio run` at `tool-scons` — *after* it has successfully downloaded the ESP32
toolchain from GitHub. So you get a working compiler and no build system. That
is fine: §2a does not need SCons.

Do not try to route around an egress denial. Check what actually happened with:

```bash
curl -sS "$HTTPS_PROXY/__agentproxy/status"
```

which lists recent failures and whether they were policy denials (403/407) or
TLS problems.

### pioarduino overwrites your CA bundle

If downloads fail with `certificate verify failed: self-signed certificate in
certificate chain`, note that setting `REQUESTS_CA_BUNDLE` **will not help**.
`platforms/espressif32/builder/penv_setup.py` overwrites `REQUESTS_CA_BUNDLE`,
`SSL_CERT_FILE` and `CURL_CA_BUNDLE` with its own certifi path, clobbering
whatever the proxy set.

The fix is to add the proxy CA to the trust stores it points at — augmenting
trust, never disabling verification:

```bash
python - <<'EOF'
import glob, os
ca = open('/root/.ccr/agent-proxy-ca.crt').read()
for t in (glob.glob('/root/.platformio/**/certifi/cacert.pem', recursive=True)
          + glob.glob('/root/.cache/uv/**/certifi/cacert.pem', recursive=True)):
    if ca.strip() not in open(t).read():
        open(t, 'a').write('\n# agent proxy CA\n' + ca)
EOF
```

### Clean up before committing

`pio run` leaves `firmware/pocketscribe/.pio/`. It is gitignored, but `git add
-A` in a dirty tree is still worth checking — `git status --porcelain` before
every commit.

---

## 4. Board facts that change what you write

| Fact | Consequence |
|---|---|
| **No PSRAM chip**, despite the N8R8 part number | `ps_malloc()` returns NULL. Always fall back to the internal heap; never let an allocation failure abort a whole operation. `platformio.ini` deliberately omits `BOARD_HAS_PSRAM`, and Arduino IDE builds must set **PSRAM: Disabled**. Use the `qio_qspi` include variant when compiling. |
| ~190 KB free DIRAM during a sync | A buffer over ~64 KB is not safe to assume. Size down on allocation failure rather than giving up. |
| Every e-paper refresh blocks the loop ~0.5 s | Never redraw in a tight loop. Redraw on a state change worth showing. This is why the progress bar moves in 10% steps. |
| Full refresh ~1.8 s and flashes | Partial refresh for everything except boot and screens that must be crisp. |
| Deep sleep is a **chip reset** | Every global is wiped and `millis()` restarts. Anything that must survive belongs in NVS (`Preferences`) or `RTC_DATA_ATTR`. This has caused real bugs twice: duplicate recording UIDs, and Home showing zero notes after every nap. |
| The RTC clock **does** survive deep sleep | Once NTP has landed, wall-clock time persists across sleeps. |
| SD_MMC has a small file-descriptor budget | Close every `File` on every path including early returns. A leak presents as "all my recordings disappeared". |
| `SD_MMC.usedBytes()` walks the FAT | Seconds on a large card. Sample once at mount; maintain it arithmetically after. |
| Button A is GPIO0 (BOOT strap) | Never sample it during boot — holding it at reset puts the chip in USB download mode and your app never runs. Use Button B for boot-time recovery. |

---

## 5. Handing the build to a human

You have verified; they flash. Give them exactly this, and be explicit about
what you did *not* check:

```bash
cd firmware/pocketscribe
pio run -t upload      # build + flash over USB
pio device monitor     # serial @ 115200
```

If the port does not appear: hold **BOOT**, tap **RESET**, release **BOOT** to
force download mode, then retry.

Tell them which serial lines confirm your change. The firmware logs plenty and
it is the only channel you get back:

| Line | Confirms |
|---|---|
| `[sd] mounted, N MB total / N MB used (N%)` | card mounted, storage gauge seeded |
| `[mem] psram=0 heap=N` | PSRAM genuinely absent (expected on this board) |
| `[net] N B chunks (heap free=N)` | which chunk size the upload settled on |
| `[net] resuming <uid> at chunk N/M` | resume actually engaged |
| `[sync] N to upload (N B), N already on server` | what a sync decided to do |
| `[sync] N transcript(s) downloaded of N checked` | transcripts came back |
| `[btn] e=N screen=N` | button events reaching the state machine |

Then **state the gap plainly**: "compiles clean, screens render correctly,
HTTP contract verified against a running backend — not run on hardware."
Do not imply more.

### Producing a `.bin` for the browser flasher

The browser flasher (`firmware/webflash/`) installs a merged binary that must be
built by someone who can run a full `pio run`:

```bash
pio run -t mergebin
cp .pio/build/pocketscribe/firmware-merged.bin ../webflash/pocketscribe.bin
```

An agent in a sandbox with the registry blocked **cannot** produce this. Say so
rather than leaving the human to discover the binary is stale — `manifest.json`
pins a version string that also needs bumping.

If firmware builds become a recurring need, the durable fix is a GitHub Actions
job that runs `pio run` and uploads the merged binary as an artifact. CI has
unrestricted network access, so the registry problem disappears there.
