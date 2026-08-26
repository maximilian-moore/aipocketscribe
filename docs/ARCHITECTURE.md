# How AI PocketScribe works — architecture, and what it cannot do yet

A companion to [`GETTING_STARTED.md`](./GETTING_STARTED.md). That guide gets the
system running; this one explains **what is actually happening**, why it was
built that way, and — in [§10](#10-limitations-read-this-before-you-rely-on-it) —
exactly where the current limits are.

It is written to be readable without a background in embedded systems or
machine learning, but it does not simplify to the point of being wrong. Where
something is unverified or known-rough, it says so.

---

## Contents

1. [The three pieces](#1-the-three-pieces)
2. [Four design decisions that explain everything else](#2-four-design-decisions-that-explain-everything-else)
3. [The device](#3-the-device)
4. [The sync protocol](#4-the-sync-protocol)
5. [The backend](#5-the-backend)
6. [Transcription: turning sound into text](#6-transcription-turning-sound-into-text)
7. [Enrichment: turning text into a note](#7-enrichment-turning-text-into-a-note)
8. [The dashboard](#8-the-dashboard)
9. [Status vocabulary](#9-status-vocabulary)
10. [Limitations — read this before you rely on it](#10-limitations-read-this-before-you-rely-on-it)
11. [Where everything lives in the repository](#11-where-everything-lives-in-the-repository)

---

## 1. The three pieces

```mermaid
flowchart TB
    subgraph DEV["1 · Device — a Waveshare ESP32-S3 board"]
      direction TB
      B["2 buttons"] --> FW["Firmware<br/>(Arduino-ESP32, C++)"]
      M["Microphone → ES8311 codec"] --> FW
      FW --> CARD[("microSD<br/>/rec  ·  /notes")]
      FW --> EP["1.54″ e-paper<br/>200 × 200, black & white"]
      BAT["LiPo + voltage sense"] --> FW
    end

    subgraph BE["2 · Backend — FastAPI, in Docker, on your machine"]
      direction TB
      ING["Device API<br/>/ingest, /device/*"] --> PIPE["Pipeline"]
      PIPE --> STT["Speech-to-text<br/>faster-whisper / OpenAI / mock"]
      STT --> ENR["Enrichment<br/>Ollama / Cortecs / heuristic"]
      ENR --> DB[("SQLite + audio files<br/>in DATA_DIR")]
      DB --> WAPI["Dashboard API<br/>/api/*"]
    end

    subgraph UI["3 · Dashboard — one HTML file"]
      WEB["Library · To-dos · Settings"]
    end

    FW -->|"Wi-Fi, chunked HTTP upload"| ING
    DB -->|"finished notes pulled back"| FW
    WAPI --> WEB
```

Each piece can be tested without the others: the simulator
(`tools/device_sim.py`) replaces the device, `mock` engines replace the AI, and
the dashboard is a static file the backend happens to serve.

---

## 2. Four design decisions that explain everything else

Almost every surprising behaviour in this system traces back to one of these
four constraints. Understanding them up front saves a lot of "why does it do
*that*".

### 2.1 The device is offline-first

The radio is off by default. It comes up **only** for an explicit user action
(Sync, or opening the config hotspot) or for a guarded automatic sync after two
idle minutes on Home. Everything else — recording, browsing, reading old notes —
works with no network at all.

**Consequence:** anything the screen shows must be available offline, so
finished notes are copied onto the microSD card and the counters are cached in
the chip's non-volatile memory.

### 2.2 Deep sleep is a chip reset

To make a battery last, the device deep-sleeps after 5 idle minutes. On this
chip, waking from deep sleep re-runs the program from the very beginning —
every variable in RAM is gone.

**Consequence:** anything that must survive a nap lives in **NVS** (a small
key–value store in flash) or on the **microSD card**, never in memory. This is
why the Home screen can show `NOTES 12` immediately after waking without any
network: those were the last numbers the server reported, read back out of NVS,
with `SYNCED <time>` telling you how old they are.

### 2.3 Every e-paper refresh blocks the device

A partial screen refresh takes ~0.5 s; a full one ~1.8 s. During that time
nothing else runs, including reading the buttons.

**Consequence:** there is no live timer while recording, no animation, and the
sync progress bar advances in 10% steps. An earlier version repainted once per
uploaded chunk and spent about 150 seconds repainting during a 5-minute
recording's upload — the progress display was itself most of the reason sync
felt slow.

### 2.4 One column is the security boundary

Every row that belongs to a person carries a `user_id`, and **no query touches
recordings, notes, to-dos or devices without filtering on it**. A device's
recording id (`uid`) is only unique *within* an account, so it is never looked
up without knowing whose account it is.

**Consequence:** multiple people can share one backend and genuinely cannot see
each other's data — the isolation is in the queries, not in what the interface
chooses to display.

---

## 3. The device

### 3.1 What is on the board

| Part | Detail | Why it matters to you |
|---|---|---|
| Processor | ESP32-S3, dual core, 8 MB flash, **no PSRAM** | Enough to record and upload; nowhere near enough to transcribe on-device |
| Screen | 1.54″ e-paper, 200 × 200, black and white only | No greys, no anti-aliasing, no scrolling — hence the blocky high-contrast UI |
| Audio | ES8311 codec, on-board microphone, speaker amplifier | Records 16 kHz mono; playback works in code but is unconfirmed on hardware |
| Storage | microSD, 1-bit SD_MMC mode | Where recordings and cached notes live |
| Buttons | `BOOT` (GPIO0) = **A**, `PWR` (GPIO18) = **B** | Both active-low. GPIO0 is a boot strap, so it can never be used at power-on |
| Sensors | PCF85063 real-time clock, SHTC3 temperature/humidity | Present and responding; not used by the current firmware |
| Touch | **None** | An I²C scan found no touch controller. The interface is two buttons, permanently |
| Power | LiPo charging + a voltage divider on GPIO4 | Battery percentage is derived from this; the divider ratio is still a guess |

> **The "no PSRAM" point is not trivia.** The product listing implies an N8R8
> part (8 MB of extra RAM). This unit is an N8 — it has none. Declaring PSRAM
> that is not there makes memory allocation return nothing, which once silently
> broke every single upload. The upload buffer therefore sizes itself at run
> time: it asks for 64 KB and halves down to 32 KB until the request fits.

### 3.2 The screen state machine

```mermaid
stateDiagram-v2
    [*] --> Splash: cold boot
    Splash --> Home
    [*] --> Home: wake from deep sleep

    Home --> Recording: B short (quick note)
    Home --> Consent: B long (meeting)
    Consent --> Recording: A = start
    Consent --> Home: B = cancel
    Recording --> Home: B = stop and save
    Recording --> Recording: A = pause / resume

    Home --> Menu: A
    Menu --> Menu: A steps through Home, Sync, To-dos, Notes, Meetings, Recordings, Config
    Menu --> Syncing: B on Sync
    Menu --> Lists: B on a list
    Menu --> Config: B on Config
    Lists --> Detail: B opens a note
    Detail --> Detail: A = next page
    Config --> Hotspot: B = start setup AP
    Syncing --> Home
    Hotspot --> Home
    Home --> Sleep: 5 min idle
    Sleep --> Home: press B
```

Two details worth knowing:

- **The wake press is swallowed.** Waking the device from sleep needs one press
  of B, of any length — and that press is deliberately consumed, so waking can
  never also start a recording.
- **Recordings can only be started from Home.** Elsewhere, B means "open the
  highlighted thing".

### 3.3 What happens when you record

```mermaid
flowchart LR
    A["Button B"] --> B["Draw the recording<br/>screen FIRST"]
    B --> C["Power up the codec,<br/>open an I²S input channel"]
    C --> D["Read 16-bit samples<br/>at 16 kHz, mono"]
    D --> E["Append to a WAV file<br/>on /rec, in a tight loop"]
    E --> F["On stop: patch the WAV<br/>header with the real length"]
    F --> G["Index it, update counters,<br/>show ✓ and the duration"]
```

- **Format:** 16 kHz, 16-bit, mono WAV — about **32 KB per second**, or
  **115 MB per hour**. Uncompressed on purpose: the chip has neither the memory
  nor the headroom to compress while recording.
- **The screen is drawn before the microphone opens**, so the device does not
  look frozen during codec initialisation.
- **Pause/resume produces one file**, however many times you pause. A recording
  left paused for 10 minutes finalises itself rather than holding the device
  awake with an unfinished file.
- **A low battery finalises the current recording** rather than losing it.
- **An empty capture is reported as such** — "No audio captured" — so a silent
  recording never claims success.

### 3.4 What is on the microSD card

| Path | Contents |
|---|---|
| `/rec/` | The WAV recordings, plus a small manifest per recording (its id, mode, timestamp, and whether the server has it) |
| `/notes/` | Finished notes pulled back from the server as JSON, so they can be read with the radio off |

The `/notes` cache is not write-once. Each cached note records the server's
revision number for it, and a sync re-fetches anything whose revision has moved
— so re-running the AI, correcting a note in the dashboard, or deleting one
does reach the card. Deliberately, a merely *stale* note does not count as
"work" for the automatic sync: somebody else's edit is not worth waking the
radio for. It arrives on the next sync that happens anyway.

### 3.5 Power model

| Behaviour | Trigger |
|---|---|
| Automatic sync | 2 minutes idle on Home — **and** there is something to upload or fetch, **and** battery > 20% |
| Deep sleep | 5 minutes idle |
| Wake | One press of Button B |
| Config hotspot at boot | Hold Button B while powering on (cold boot only — after a wake, B is held by definition) |

---

## 4. The sync protocol

The device and the backend speak plain HTTP with a `X-Device-Token` header
carrying the pairing token. Five endpoints do all the work:

| Endpoint | Purpose |
|---|---|
| `POST /ingest` | Upload one ordered chunk of one recording |
| `GET /device/uploads/{uid}` | How much of that recording already arrived — lets an interrupted upload resume |
| `GET /device/uids` | Every recording id the server knows for this account |
| `GET /device/state` | Counts, recent notes/meetings, open to-dos |
| `GET /device/notes/{uid}` | The full text of one finished note |

### 4.1 One sync, start to finish

```mermaid
sequenceDiagram
    autonumber
    participant D as Device
    participant B as Backend
    D->>D: Connect Wi-Fi (fails → "Wi-Fi connection not possible")
    D->>D: Index the microSD card
    D->>B: GET /device/uids
    B-->>D: ids the server already holds
    Note over D: Anything on the card whose id is<br/>NOT in that list needs uploading
    loop for each pending recording
        D->>B: GET /device/uploads/{uid}
        B-->>D: "I have N chunks already"
        loop from chunk N onward
            D->>B: POST /ingest (64 KB, seq, final?)
            B-->>D: received
        end
        Note over B: On the final chunk: reassemble,<br/>create the Recording, start processing
    end
    D->>B: GET /device/state
    B-->>D: counts + recent items
    D->>D: Cache the counts in NVS
    loop for each finished note not on the card
        D->>B: GET /device/notes/{uid}
        B-->>D: full note JSON
        D->>D: Write it to /notes on the card
    end
```

### 4.2 Why it is built this way

- **The server's id list is the source of truth**, not a local "uploaded" flag.
  A flag can be wrong after a crash; asking the server cannot be.
- **Uploads resume.** If Wi-Fi drops halfway through a meeting, the next sync
  asks how much arrived and continues from there instead of starting over.
- **Chunk size is a run-time decision**, sized against what memory is actually
  available (64 KB on this board, ~2 seconds of audio per request). The backend
  accepts any size, because reassembly is a plain concatenation in sequence
  order.
- **Deleted notes leave a tombstone.** A note deleted in the dashboard still
  appears in `/device/uids` marked deleted, precisely so the device does not
  conclude the server never had it and upload the audio all over again.
- **Progress is measured in bytes across the whole job**, which converts exactly
  to seconds of speech at 32 KB/s. That is where "4:31 of audio left" comes
  from. A per-file bar reset to zero every time a new recording started, and
  "Chunk 47/293" named an internal detail nobody can act on.

---

## 5. The backend

### 5.1 Request to note

```mermaid
flowchart TB
    U["POST /ingest<br/>chunk, seq, final"] --> S1["Write the chunk to disk<br/>(seq 0 resets the buffer)"]
    S1 --> Q{"final chunk?"}
    Q -->|no| R1["reply 'received'"]
    Q -->|yes| S2["Concatenate all chunks<br/>into one WAV"]
    S2 --> S3["Create/update the Recording row<br/>owned by the token's account"]
    S3 --> S4["Reply immediately,<br/>process in the background"]
    S4 --> P1["status = processing"]
    P1 --> P2["Transcribe"]
    P2 --> P3["Enrich"]
    P3 --> P4["Replace any previous Note + to-dos,<br/>bump note_rev, status = done"]
    P2 -.->|no samples in the file| F1["status = failed<br/>'no audio captured'"]
    P2 -.->|engine error| F1
    P3 -.->|LLM failed or unavailable| P4b["Note saved with the transcript<br/>and an enrich_status explaining why"]
```

Points that matter in practice:

- **The upload reply does not wait for transcription.** The device gets
  "received" in milliseconds and disconnects; processing continues without it.
- **Processing is per recording.** One failure never affects another.
- **Re-processing is safe.** Re-running the AI on a note replaces the old note
  and its to-dos, and carries forward whether you had already read it — so a
  re-run does not resurface as unread.
- **Interrupted work is picked up again.** If the backend restarts mid-job,
  anything left in `received`/`processing` is swept and re-run at start-up.
- **Deleting wins races.** If you delete a recording while it is being
  transcribed, the result is discarded rather than un-deleting it seconds later.

### 5.2 The data model

```mermaid
erDiagram
    USER ||--o{ DEVICE : "pairs"
    USER ||--o{ RECORDING : owns
    USER ||--o{ NOTE : owns
    USER ||--o{ TODO : owns
    RECORDING ||--o| NOTE : "produces"
    NOTE ||--o{ TODO : "contains"

    USER {
        int id
        string email
        string password_hash
        bool is_admin
        int token_version
    }
    DEVICE {
        int id
        int user_id
        string name
        string token_hash
        datetime last_seen_at
    }
    RECORDING {
        int id
        int user_id
        string uid "unique within an account"
        string mode "quicknote or meeting"
        string status "received, processing, done, failed"
        string audio_path
        int note_rev "bumped when the note changes"
        datetime deleted_at
    }
    NOTE {
        int id
        string title
        string category
        string cleaned_text "notes"
        string raw_transcript
        string summary
        string topics_json "meetings"
        string open_json "meetings"
        string tags
        string enrich_status
        datetime read_at
    }
    TODO {
        int id
        string text
        string owner
        string due_date
        bool due_from_transcript
        string status "open or done"
    }
```

It is a single SQLite file plus a folder of audio, both inside `DATA_DIR`.
**That directory is the entire backup surface** — copy it and you have
everything.

### 5.3 Two kinds of authentication

| Who | How | Notes |
|---|---|---|
| A person in a browser | Email + password → a signed, HttpOnly session cookie | Passwords hashed with PBKDF2-SHA256, 600k iterations. Sign-in is rate-limited |
| A device | A pairing token in the `X-Device-Token` header | Stored only as a keyed hash — the plaintext token exists once, on screen, at creation |

Each device belongs to exactly one account, and **whatever it uploads lands in
that account**. The device never says whose recording it is, and would not be
believed if it did. Revoking one device does not touch the others.

Changing `SECRET_KEY` signs everyone out **and invalidates every pairing
token** — worth knowing before you regenerate it.

---

## 6. Transcription: turning sound into text

### 6.1 The three engines

`TRANSCRIBE_ENGINE` in `backend/.env` picks one:

| Engine | Needs | What it does | Trade-off |
|---|---|---|---|
| `local` | nothing | **faster-whisper** on your own CPU | Free and private. Slower than a hosted GPU |
| `cloud` | `OPENAI_API_KEY` | OpenAI's hosted Whisper | Fastest and most accurate. Bills per minute, and **your audio leaves the machine** |
| `mock` | nothing | Returns a fixed sentence. **Never reads the audio** | Only for proving the plumbing |

If `local` is selected but its library is missing, transcription falls back to
`mock` and logs that it did. `GET /health` reports the *configured* engine, so
in that situation the two disagree — the log is the authority.

### 6.2 How local transcription works

```mermaid
flowchart LR
    A["WAV file"] --> B["Voice-activity filter<br/>drops silence"]
    B --> C["faster-whisper<br/>(Whisper via CTranslate2)"]
    C --> D["int8 quantised weights<br/>≈ ¼ the memory of float32"]
    D --> E["Text + detected language"]
```

Two choices make this workable on an ordinary computer:

- **CTranslate2 instead of PyTorch.** Same Whisper model, a much lighter
  runtime, and it skips a ~2 GB dependency that mostly exists for training.
- **int8 quantisation.** Weights stored as 8-bit integers rather than 32-bit
  floats — roughly a quarter of the memory, with a quality loss that is hard to
  hear.

Whisper is not a large language model. Even the biggest checkpoint is 1.5 B
parameters, an order of magnitude below the models people worry about fitting
in RAM. **Your core count sets the speed, not your RAM.**

| Model | RAM (int8) | Speed vs real time | Quality |
|---|---|---|---|
| `Systran/faster-whisper-small` | ~0.6 GB | ~4× | usable |
| `Systran/faster-whisper-medium` | ~1.5 GB | ~1.5× | good |
| `Systran/faster-whisper-large-v3` | ~3.1 GB | ~0.8× | best; the project default |

`LANGUAGES=de,en` means "auto-detect between German and English". Setting a
single language pins it — slightly faster and more accurate, but it will
mistranscribe the other language rather than switch.

> **Pin the full `org/model` name.** Short names go through a lookup table
> inside faster-whisper, and one of its entries was found pointing at an
> abandoned Hugging Face namespace that had been taken over by an unverified
> account. See [`LOCAL_WHISPER.md`](./LOCAL_WHISPER.md) for what was found and
> which repo id the project pins instead.

### 6.3 The one hard failure

If the uploaded file has a valid header but **no samples**, transcription
raises a specific "no audio" error and the recording is marked `failed` with
that reason. This is not an infrastructure failure and it is deliberately not
silent: the alternative is a note confidently written from silence, which
happened before the check existed — 17 empty recordings came back as 17
identical notes.

---

## 7. Enrichment: turning text into a note

This is the stage that produces the title, tags, cleaned-up text, meeting
summary and action items. It is completely separate from transcription and can
be re-run without re-transcribing.

### 7.1 The routing decision

**A quick note and a meeting are handled by different code, different prompts,
different output shapes, and different privacy rules.**

```mermaid
flowchart TD
    START["Transcript + mode"] --> M{"quicknote or meeting?"}

    M -->|quicknote| N1{"Is a LOCAL model<br/>configured?"}
    N1 -->|yes| N2["Local model<br/>title · category · tags ·<br/>cleaned text · to-dos"]
    N1 -->|no| N3["Built-in heuristic<br/>strip fillers, keyword-match to-dos"]
    N2 -.->|call fails| N3
    N2 --> OK["enrich_status = ok"]
    N3 --> OK

    M -->|meeting| E1{"Transcript longer<br/>than 90,000 characters?"}
    E1 -->|no| E2{"Any model at all —<br/>local or remote?"}
    E1 -->|yes| E3{"A REMOTE provider<br/>configured?"}
    E2 -->|yes| E4["Meeting schema v5:<br/>topics · decisions · open items · to-dos"]
    E2 -->|no| E5["enrich_status = no_engine<br/>transcript kept, no summary"]
    E3 -->|yes| E4
    E3 -->|no| E6["enrich_status = too_long<br/>transcript kept, no summary"]
    E4 --> OK
    E4 -.->|call fails| E7["enrich_status = failed<br/>transcript kept, no summary"]
```

Three rules are worth stating plainly, because they are enforced in code rather
than left to configuration:

1. **A quick note is never sent to a third-party API.** Not as a fallback, not
   if a key happens to be configured, not if the local model hiccups. A note is
   a few sentences about your own day; it is not worth shipping anywhere. The
   list of permitted providers is passed *into* the call, so there is no second
   candidate to fall through to.
2. **A meeting is never summarised by the keyword heuristic.** Measured on a
   realistic transcript, the heuristic produced 25 "action items" against 14
   real ones — including things the meeting had explicitly *parked* ("let's not
   decide today", "let's park that" both contain action cues). For an
   auto-populating to-do list, that is worse than returning nothing. So a
   meeting with no model available is stored with its transcript and an honest
   marker instead.
3. **Cortecs is the only remote provider that exists in the codebase.** It is
   EU-hosted with zero data retention. Anthropic and OpenRouter support were
   removed outright rather than left configurable — a provider that does not
   exist cannot be reached by a fallback, a stale config file, or a future edit.

### 7.2 What a quick note produces

One model call returns a JSON object: `title`, `category`, `cleaned_text`,
`tags[]`, `summary`, and `todos[]` where each to-do has `text`, `owner` and
`due_date`. Dates are resolved against **the recording's own timestamp**, not
today's — a note spoken on Monday and synced on Thursday still means the right
Thursday.

A to-do's guessed date is flagged as a guess (`due_from_transcript`), so a date
you set by hand can never be confused with one the model invented.

Without a model, the heuristic still does real work: it strips a list of filler
words in both German and English, and pulls out sentences containing action
cues. It is crude but predictable.

### 7.3 What a meeting produces — schema v5

Meetings deliberately **do not** produce a cleaned-up full transcript. The
deliverable is the structure:

| Field | Contents |
|---|---|
| `title` | Derived from what was discussed — never generic like "Meeting" |
| `topics[]` | One per subject that got real discussion: `headline`, `discussion`, `decisions[]` |
| `open[]` | Raised but not settled — **global**, not per topic |
| `todos[]` | **Plain sentences**, with the owner and any spoken deadline inline |
| `tags[]` | Short labels |

Each of those shapes was chosen from measurement, not taste:

- **`todos[]` are free text with no parsed owner or date.** An earlier version
  demanded a `"<task> — <Name>"` format; the model broke that format on 9 of 17
  items. Removing the format contract took owner capture to 21 of 21, because
  nothing had to be parsed back out.
- **`open[]` is global.** Nested inside each topic it got roughly 24 slots
  instead of one, and the model filled several of them with real action items —
  costing three to-dos, two of them firm commitments.
- **Spoken deadlines are not resolved at all.** Across eleven scored evaluation
  runs, date arithmetic was every model's single largest error source. The
  production answer is to stop asking: the deadline stays as the words that
  were spoken, inside the to-do text, and **you** set the date in the
  dashboard.

### 7.4 Making a small model behave

Local enrichment runs through Ollama's native chat endpoint with a **JSON
Schema attached**, which grammar-constrains decoding: the model *cannot* emit
invalid JSON, omit a required key, or return a category outside the allowed
set. This replaced an earlier path through Ollama's OpenAI-compatibility layer,
which silently dropped that instruction — so output relied on the model
choosing to follow prose formatting rules, with no structural guarantee.

Temperature is pinned at 0.2. Ollama's own default of 0.8 is far too hot for
extraction: at that setting, the evaluation measured local models inventing due
dates and owners, and rounding figures away.

> **This fixes structure, not content.** A grammar guarantees valid JSON. It
> does not guarantee the JSON is *true*. See
> [§10.5](#105-enrichment-and-ai-quality).

### 7.5 Long transcripts

| Path | Behaviour |
|---|---|
| Quick note over ~95,000 characters | Split into overlapping chunks, summarised chunk by chunk, then reduced into one result |
| Meeting under 90,000 characters | One single call. Measured more reliable *and* faster than chunking |
| Meeting over 90,000 characters | The local model is dropped from the candidate list. A remote provider takes over if configured; otherwise the meeting is stored with `too_long` |

**There is no chunking fallback for meetings**, and that is a deliberate gap
rather than an oversight: decisions merge cleanly across chunk boundaries, but
topics do not — a subject spanning a boundary becomes two half-topics. The
alternative to the `too_long` marker is worse: the transcript gets silently
truncated to fit the model's window and the model summarises only the tail,
while reporting complete success.

90,000 characters is roughly a 90-minute meeting.

### 7.6 Which model, and why that one

`gemma4:e4b` is the recommended and only supported local model. It was chosen
on defects in the alternatives rather than on scores:

| Model | Speed | Why it was rejected |
|---|---|---|
| **`gemma4:e4b`** | 21 min per 1-hour meeting (CPU) | **Chosen.** Zero wrong owners, zero fabrications across both test fixtures |
| `gemma4:e2b` | 6.5 min — 3.3× faster | Invented decisions (promoted "consider X" into `decisions[]`); reversed a to-do's owner and direction |
| `qwen2.5:7b` | 15 min | **Fabricated an entire action item with a deadline** that appears nowhere in the transcript |

Speed was never the binding constraint: enrichment is a background job, and even
the slow option runs roughly three times faster than the meeting it is
summarising.

---

## 8. The dashboard

A single HTML file, served by the backend, with two tabs:

- **Library** — every note and meeting, newest first, with search across
  titles, transcripts and action items; filters for unread, tag, and "has open
  to-dos". Opening a note shows the cleaned text or the meeting's topic
  structure, the raw transcript, the to-dos, and an audio player for the
  original recording.
- **To-dos** — open action items across every note, tickable.

Everything the AI produced is editable: title, category, tags, the cleaned
text, the summary, and the transcript itself. Deleting a note takes its action
items and its original audio with it. Re-running the AI on a note is one click,
and the interface warns you first if you have hand-edited it, because a re-run
discards those edits.

Notes are **unread until opened**, and that state survives a re-run of the AI —
re-processing is something you triggered on a note you already know about, not
a new arrival.

---

## 9. Status vocabulary

**A recording's `status` — where it is in the pipeline:**

| Status | Meaning |
|---|---|
| `received` | The audio arrived; processing has not started or was interrupted |
| `processing` | Transcription or enrichment is running now |
| `done` | Finished. A note exists |
| `failed` | Something went wrong. `error` says what. The audio is kept and it can be re-run |

**A note's `enrich_status` — what the AI stage managed to do:**

| Status | Meaning | Is the transcript there? |
|---|---|---|
| `ok` | Fully enriched | yes |
| `no_engine` | A meeting, and no language model is configured at all | yes |
| `too_long` | A meeting longer than the local model can hold, with no remote provider configured | yes |
| `failed` | The model was available but the call failed | yes |

The distinction matters: `too_long` and `no_engine` mean *nothing went wrong and
re-running will not help* — you have to configure a provider. `failed` is worth
retrying.

---

## 10. Limitations: read this before you rely on it

This project runs on real hardware and does real work. It is also a one-person
build with clearly marked rough edges. This section is the honest list.

### 10.1 Hardware

| Limitation | Detail |
|---|---|
| **Speaker playback has never been confirmed** | It is implemented and a bug (an unwritten volume register that left the output muted) is fixed in code, but nobody has yet *heard* the device play a recording back. |
| **Battery percentage is approximate at best** | The voltage divider ratio is still a guessed `2.0`, and the ADC path is untested. Treat the percentage as a rough indication, not a measurement. |
| **Deep-sleep wake is untested** | Sleeping is verified; waking by pressing Button B has not been confirmed on hardware — the board was replugged during every bring-up session. |
| **No PSRAM** | Despite the product listing. Everything is sized for the internal heap (~190 KB free), which is why the upload chunk is 64 KB rather than 128 KB. |
| **Two buttons, no touch** | Confirmed absent. Every interaction has to fit A-steps / B-opens, and it shows in places — for example, there is no way to type on the device. |
| **The clock is not battery-backed in this firmware** | Time comes from NTP when Wi-Fi comes up. Until then the Home screen shows `--:--` rather than a plausible wrong time. The board *has* a real-time clock chip; the firmware does not use it yet. |
| **Recording is uncompressed WAV** | 115 MB per hour. Opus encoding at ~11 MB/hour is in the plan and not built. The device tracks at most 48 recordings on the card at once. |

### 10.2 Capture quality

- **One microphone, no speaker separation.** Everything is one channel of
  audio. There is no diarisation, so a meeting transcript never says who spoke
  — and any "owner" the AI assigns to an action item is inferred from what was
  said, not from who said it.
- **Far-field capture in a meeting is hard.** Microphone gain is set to the top
  of its range (42 dB) precisely because of this, which also means it picks up
  room noise.
- **The consent notice before a meeting cannot be disabled**, by design. Every
  meeting recording shows it, every time.

### 10.3 Sync and connectivity

- **The device only syncs when awake and asked.** Automatic sync happens after
  2 idle minutes on Home, only when there is genuine work, and only above 20%
  battery. A device asleep in a bag syncs nothing.
- **The backend must be reachable and awake.** If it runs on a laptop, a closed
  lid means no sync. Recordings queue on the card safely, but nothing is
  transcribed until the machine is back.
- **2.4 GHz Wi-Fi only**, and the Wi-Fi/backend settings survive a firmware
  update but not a full flash erase.
- **Upload speed is bounded by the e-paper and the chunk size**, not by your
  network. Uploading a long meeting takes real minutes.
- **A dashboard edit does not push to the device.** It is fetched on the next
  sync that happens for another reason, or on a manual sync — deliberately, so
  someone else's typing cannot wake your radio.

### 10.4 Transcription

- **Slower than real time on a CPU with the best model.** `large-v3` runs at
  roughly 0.8× — a one-hour meeting takes over an hour to transcribe. Smaller
  models are faster and less accurate; there is no free option.
- **German and English only, as configured.** Whisper supports more, but the
  language hints and the model choice here are set for `de,en`, and the
  English-only distil models are explicitly not usable as a result.
- **`mock` mode is a trap.** It returns the same canned sentence for every
  recording without ever reading the audio. If every note looks identical, this
  is why. The backend warns loudly at start-up when it is set, and `GET /health`
  shows the configured engine — but note that a `local` setting whose library
  failed to load falls back to `mock` silently as far as `/health` is
  concerned, so check the log too.
- **No timestamps or segments are stored.** The transcript is one block of
  text; you cannot jump from a line to that moment in the audio.

### 10.5 Enrichment and AI quality

This is where expectations most need calibrating.

- **The local model is genuinely small.** It is not a scaled-down frontier
  model. Output is noticeably plainer than a hosted model would produce. The
  feature exists to find out whether "small and private" is good enough for
  your notes.
- **Grammar constraints fix structure, not truth.** Valid JSON is guaranteed.
  Accurate content is not. Due-date hallucination on short notes was *reduced,
  not eliminated*; one specific variant (the model writing the literal string
  `"None"` instead of a JSON null) is defended against by hand, which is a
  patch rather than a general fix.
- **Meetings over ~90 minutes get no summary at all** unless you configure a
  remote provider. The transcript is intact, but there is no chunking path for
  meetings.
- **Spoken deadlines are not turned into dates for meetings.** By design, after
  measurement — but it does mean the to-do list needs manual dating.
- **Nothing is stored about *who* said what**, so ownership in a meeting to-do
  is an inference from context.
- **Enrichment is slow on a CPU.** Roughly 20 minutes per hour of meeting on a
  reasonable laptop, and the deployment target measured slower still. The
  timeout is deliberately generous (up to 60 minutes) so a legitimate long job
  is never killed — which also means a genuinely hung request hangs for a long
  time.

**And the evaluation behind those model choices has known methodology gaps.**
The important ones:

- Scoring is a human or LLM applying a rubric, **not code** — internally
  consistent, but not reproducible and not calibrated against a second judge.
- **Almost every result is a single run.** Run-to-run variance is large enough
  to swamp some of the effects being measured.
- **The prompt author and the judge were the same agent** for one schema
  revision, which is a real overfitting risk.
- Only one of the test fixtures is a **real recorded meeting**; the other is
  synthetic and deliberately denser in traps than reality.

Treat the numbers in this repository as *directional evidence for a design
decision*, not as benchmark results.

### 10.6 Product and operations

- **Two settings are configured but not implemented.** `MAX_MEETING_MINUTES`
  and `KEEP_AUDIO` are read from configuration and never enforced — audio is
  kept regardless, and no retention pruning runs. Your `DATA_DIR` grows
  forever until you prune it.
- **SQLite, single process.** Fine for a household. Not built for many
  simultaneous writers.
- **No HTTPS on a LAN install.** Login credentials travel in the clear on your
  own network unless you set up a tunnel or a certificate. `COOKIE_SECURE`
  exists for exactly this and must be left off until HTTPS actually works, or
  you will sign in and immediately bounce back to the login page.
- **The browser flasher is documented but not usable from a fresh clone** — the
  pre-built binary it needs is excluded from version control, so somebody has
  to build and publish it first.
- **There is no mobile app.** Capture is the device; reading and editing is the
  browser dashboard, which works fine on a phone.
- **The firmware is not built by CI.** Backend tests run automatically;
  firmware changes are verified by compiling and flashing by hand.
- **Some older documents in `docs/` contain stale instructions.** The clearest
  example: several say to hold **Button A** at power-on to open Wi-Fi setup.
  That cannot work — Button A is the boot-strap pin, and holding it at power-on
  puts the chip into USB flashing mode. It is **Button B**.

---

## 11. Where everything lives in the repository

| Path | What it is |
|---|---|
| `firmware/pocketscribe/` | The device firmware. Flat layout — `.ino` plus headers, no `src/` |
| ├ `pocketscribe.ino` | State machine, screens, lifecycle |
| ├ `board_pins.h` | The GPIO map, verified against Waveshare's own board repository |
| ├ `config.h` | Tunable constants: sample rate, timings, thresholds |
| ├ `audio.h` | ES8311 codec + I²S: record to card, play back |
| ├ `recordings.h` | The card index and the `/notes` cache — the one place that walks the card |
| ├ `netsync.h` | Wi-Fi provisioning, NTP, resumable upload, state fetch |
| └ `ui.h` | Every e-paper screen |
| `backend/app/main.py` | Every HTTP route, device and dashboard alike |
| `backend/app/pipeline.py` | Transcribe → enrich → persist, for one recording |
| `backend/app/engines/transcribe.py` | The three speech-to-text engines |
| `backend/app/engines/enrich.py` | Prompts, schemas, routing, the heuristic fallback |
| `backend/app/engines/llm.py` | Provider chain and the local/remote privacy boundary |
| `backend/app/models.py` | The database schema |
| `backend/app/config.py` | Every setting, with the reasoning for each default |
| `dashboard/index.html` | The whole web interface |
| `tools/device_sim.py` | Simulates the device. **The reference for the HTTP contract** |
| `deploy/` | Install script, Caddy config, systemd unit, backup script, model pull |

> `backend/app/config.py` is worth reading even if you never change it. Nearly
> every default carries a comment explaining what was measured to arrive at it.

---

## Related reading

| Document | Covers |
|---|---|
| [`GETTING_STARTED.md`](./GETTING_STARTED.md) | Setting all of this up from scratch |
| [`../backend/README.md`](../backend/README.md) | Backend internals: module map, every route, the `DATA_DIR` layout |
| [`HARDWARE.md`](./HARDWARE.md) | What to buy, and what the board actually has on it |
| [`HARDWARE_BRINGUP.md`](./HARDWARE_BRINGUP.md) | Peripheral-by-peripheral status on the real board, with root causes |
| [`LOCAL_WHISPER.md`](./LOCAL_WHISPER.md) | Model sizing and tuning for transcription |
| [`LOCAL_LLM.md`](./LOCAL_LLM.md) | Running the enrichment model locally |
| [`USERS_AND_AUTH.md`](./USERS_AND_AUTH.md) | Accounts, pairing, and what the isolation guarantees are |
| [`../CONTRIBUTING.md`](../CONTRIBUTING.md) | Running the tests, and the two rules not to refactor away |
