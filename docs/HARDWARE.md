# Hardware — what to buy

You only need this to build the **recorder**. The backend and dashboard run
fine on their own; `tools/device_sim.py` stands in for the device over the exact
same HTTP contract, so you can try the whole pipeline before buying anything.

## Shopping list

| Item | Notes |
|---|---|
| **Waveshare ESP32-S3 1.54" e-Paper AIoT board** | The one this firmware targets. Onboard mic (ES8311 codec), 200×200 B/W e-paper, microSD slot, LiPo charging, native USB-C. [Product wiki](https://www.waveshare.com/wiki/ESP32-S3-ePaper-1.54) |
| **microSD card**, 16–32 GB, Class 10 | **Required.** Recordings buffer here until Wi-Fi is available. |
| **LiPo cell**, ~800–1200 mAh | Required for portable use. Needs the connector matching the board's charge circuit. The board ships without a cell. |
| **USB-C cable**, data-capable | For flashing and charging. A charge-only cable will not enumerate — this trips people up. |
| A machine to run the backend | Any always-on box: home server, NAS, mini-PC, Raspberry Pi 5, or a small cloud VM. See below. |

A USB power bank works instead of the LiPo if you don't need it in a pocket.

## What the board actually has

Verified on real hardware — see [`HARDWARE_BRINGUP.md`](HARDWARE_BRINGUP.md) for
the full peripheral status table and how each was tested.

| | |
|---|---|
| Module | ESP32-S3-PICO-1-**N8** — 8 MB flash, **no PSRAM** |
| Display | 1.54" 200×200 B/W e-paper (GDEY0154D67 / SSD1681) |
| Audio | ES8311 codec + onboard mic; 16 kHz mono capture |
| Storage | microSD over SD_MMC, 1-bit |
| Buttons | BOOT (GPIO0) = Navigate, PWR (GPIO18) = Record |
| Touch | **None** |
| Sensors | PCF85063 RTC, SHTC3 temperature/humidity |
| USB | Native USB-CDC — enables browser-based flashing |

> **The "N8R8" listing is wrong for this unit.** Despite what the datasheet
> implies, the module has no PSRAM chip: both `opi` and `qio` PSRAM modes fail
> at boot and `ESP.getFreePsram()` returns 0. `platformio.ini` is configured
> accordingly. Don't re-enable `BOARD_HAS_PSRAM` — `ps_malloc()` returning NULL
> silently broke uploads once already.

**Storage math:** raw 16 kHz mono PCM is about 115 MB/hour. Any modern microSD
handles many hours of it.

## Sizing the backend machine

Transcription is the only demanding part, and it is CPU-only.

- **16 GB RAM, no GPU is plenty.** `large-v3` in int8 needs about 3.1 GB.
- Expect roughly real-time transcription on ~6 cores — a 10-minute meeting takes
  around 10 minutes, in the background.
- Meeting summarisation via a local LLM wants another ~6 GB. If you'd rather not
  run one, set `LLM_ENGINE=cloud` with a Cortecs key, or leave it off — notes
  still work either way, and meetings are stored with their transcript.
- Sizing tables: [`LOCAL_WHISPER.md`](LOCAL_WHISPER.md) and
  [`LOCAL_LLM.md`](LOCAL_LLM.md).

## Next steps

1. [`FIRMWARE_BUILD_ENV.md`](FIRMWARE_BUILD_ENV.md) — what to install to build.
2. [`FLASHING.md`](FLASHING.md) — getting the firmware onto the board.
3. [`WIFI.md`](WIFI.md) — connecting it to your network and backend.
4. [`SETUP_GUIDE.md`](SETUP_GUIDE.md) — standing up the backend, step by step.
