// config.h — user-tunable firmware constants (NOT pins; see board_pins.h).
// Runtime secrets (Wi-Fi creds, backend URL, pairing token) are entered during
// on-device provisioning and stored in NVS — never hard-coded here.
#pragma once

// ---- Identity / provisioning ----
#define FW_VERSION        "0.1.0"
#define SETUP_AP_SSID     "PocketScribe-Setup"   // captive-portal AP on first boot
#define SETUP_AP_PASSWORD "pocket1234"           // 8+ chars; shown in the quick-start

// ---- Audio capture ----
#define AUDIO_SAMPLE_RATE   16000   // 16 kHz mono
#define AUDIO_BITS          16
#define AUDIO_CHANNELS      1

// ES8311 REG16 mic gain. It is a 0..7 enum for 0..42 dB in 6 dB steps, NOT a
// raw register value. Waveshare's own demo asks for 45 dB, which their driver
// maps to 7. A far-field voice note needs the top of the range.
#define ES8311_MIC_GAIN     7       // 7 = 42 dB

// ---- Playback volume ----
// ES8311 REG32 is the DAC volume: 0x00 = -95.5 dB (silence), 0xFF = max, in
// 0.5 dB steps, so 0xBF is 0 dB. Leaving it unwritten is why playback used to
// be inaudible. Levels 1..AUDIO_VOLUME_MAX map linearly onto REG32_MIN..MAX;
// level 0 is a real mute. The top of the range is above 0 dB deliberately —
// the on-board speaker is tiny.
#define AUDIO_VOLUME_MAX    10      // number of steps above mute
#define AUDIO_VOLUME_DEFAULT 7
#define AUDIO_REG32_MIN     0x70    // level 1, quiet but audible
#define AUDIO_REG32_MAX     0xE0    // level AUDIO_VOLUME_MAX, above 0 dB

// ---- Upload ----
// One chunk is one HTTP request, so chunk size sets how many round-trips a
// recording costs. Audio is AUDIO_BYTES_PER_SEC (32 KB/s), which used to make a
// chunk exactly one second of speech: a 12-minute meeting was 720 sequential
// POSTs, each opening its own TCP connection.
//
// The size is settled at run time against what can actually be allocated,
// starting at UPLOAD_CHUNK_BYTES (or ..._NOPSRAM when there is no SPIRAM) and
// halving until it fits, never below ..._MIN. THIS board has no PSRAM chip at
// all — see docs/HARDWARE_BRINGUP.md §6 — so 64 KB off the ~190 KB of free
// DIRAM is the real path, and it halves the request count.
//
// The bigger chunk does not cost more RAM than the old 32 KB one: the buffer is
// allocated once per recording and the WAV is read straight into it behind the
// multipart header, where the old code kept a static 32 KB buffer AND malloc'd
// a whole second copy of head+audio+tail for every single chunk.
#define UPLOAD_CHUNK_BYTES          (128 * 1024)  // when PSRAM is available
#define UPLOAD_CHUNK_BYTES_NOPSRAM  (64 * 1024)   // internal heap (this board)
#define UPLOAD_CHUNK_BYTES_MIN      (32 * 1024)   // last resort; the old size
// Slack on top of the measured multipart preamble. The room reserved in the
// upload buffer is NOT a constant: uploadRecording() builds the worst-case
// preamble (the longest seq number) and reserves exactly that plus this much.
// A fixed guess was wrong once already — 640 against a real ~805 bytes — and
// the failure is silent and total: every chunk refused before any HTTP request
// is made, which from the outside looks exactly like the backend being down.
#define UPLOAD_HEAD_SLACK   32
#define HTTP_TIMEOUT_MS     30000         // a 64 KB POST needs longer than 32 KB did
#define UPLOAD_MAX_RETRIES  4             // exponential backoff between retries

// Bytes of audio per second of wall time. Lets the sync screen turn "bytes
// left" into "minutes of speech left", which is the only unit a user can
// actually feel.
#define AUDIO_BYTES_PER_SEC (AUDIO_SAMPLE_RATE * (AUDIO_BITS / 8) * AUDIO_CHANNELS)

// ---- Progress display ----
// The progress bar advances in steps of this many percent and the panel is
// redrawn ONLY when the step changes. Every e-paper refresh blocks the loop for
// ~0.5s, so the old redraw-per-chunk cost a 5-minute recording ~150s of
// repainting on top of the transfer — the progress display was itself a large
// part of why sync felt slow. Ten repaints per job instead of hundreds.
#define PROGRESS_STEP_PCT   10

// ---- On-device transcript cache ----
// Finished notes are pulled to the card during sync so they can be read with
// the radio off, and so "have we got this one yet?" is answerable offline.
#define NOTE_CACHE_DIR      "/notes"

// ---- WiFi ----
#define WIFI_CONNECT_TIMEOUT_MS  12000  // per-network connection attempt timeout

// ---- Clock ----
// Real wall-clock time comes from NTP once Wi-Fi is up. It stamps each
// recording so the Recordings screen can sort newest-first and show a date,
// and so the backend records when a note was *spoken* rather than when it was
// uploaded (they can be days apart).
#define NTP_SERVER_1      "pool.ntp.org"
#define NTP_SERVER_2      "time.nist.gov"
#define NTP_TZ            "CET-1CEST,M3.5.0,M10.5.0/3"   // Europe/Berlin
#define NTP_WAIT_MS       6000    // give up on the first sync after this

// ---- On-device recording index ----
#define REC_MAX             48    // most recordings tracked/listed at once

// ---- Buttons ----
#define BTN_DEBOUNCE_MS     30
#define BTN_LONGPRESS_MS    1500   // >= this = Meeting (Button B) / next section (Button A)
#define BTN_DOUBLE_GAP_MS   350    // two presses within this window = double-press (Sync now)

// ---- Recording: pause ----
// A paused recording still counts as "recording", which is precisely what the
// idle-sleep gate excludes — so without a backstop a device paused and pocketed
// sits awake with an open file handle and a WAV whose header is still the
// zero-length placeholder until the battery dies. At this timeout the recording
// is finalized and saved exactly as if Stop had been pressed: one file, one
// entry, nothing captured so far is lost.
#define REC_PAUSE_MAX_MS    600000  // 10 min paused -> finalize and save

// ---- Power ----
#define VBAT_DIVIDER        2.0     // on-board resistor divider ratio — VERIFY
#define VBAT_FULL_MV        4200
#define VBAT_EMPTY_MV       3300
#define VBAT_LOW_WARN_MV    3450    // warn + finalize current recording below this
#define IDLE_SLEEP_MS       300000  // deep-sleep after this much inactivity (5 min)
#define USB_BATTERY_REFRESH_MS 30000 // sample on Home while a USB host is connected

// ---- Automatic sync ----
// After this much inactivity on Home the device quietly syncs by itself, so the
// common case is that there is nothing left to wait for when you next pick it
// up. It runs at most once per idle period and only when there is real work to
// do (something to upload, or a transcript we have not fetched yet) and the
// battery can afford the radio. Everything else stays offline-first.
#define AUTO_SYNC_IDLE_MS   120000  // 2 min — must be < IDLE_SLEEP_MS
#define AUTO_SYNC_MIN_BATT  20      // percent; below this the radio stays off

// ---- Display ----
#define EPD_PARTIAL_MAX     20      // full refresh after N partial refreshes (de-ghost)
#define MENU_WINDOW         5       // menu entries visible at once (revolving)
#define REC_WINDOW          4       // recording rows visible at once (revolving)
