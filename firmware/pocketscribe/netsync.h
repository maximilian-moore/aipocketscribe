// netsync.h — Wi-Fi provisioning + sync with the backend.
//
// Wi-Fi onboarding (no hard-coded credentials):
//   On first boot (or when it can't join a known network) the device starts a
//   captive-portal access point "PocketScribe-Setup". You connect your phone to
//   it, a page opens automatically, and you enter your Wi-Fi name + password,
//   the backend URL, and the pairing token. These are saved to NVS (flash) and
//   reused on every later boot — WiFiManager handles the whole flow.
//
// Sync (matches the backend + tools/device_sim.py HTTP contract exactly):
//   - POST /ingest   : ordered byte-range chunks of one recording (multipart)
//   - GET  /device/uploads/{uid} : how much of that recording already arrived,
//                                  so an interrupted upload can resume
//   - GET  /device/uids          : every recording the server knows about
//   - GET  /device/state         : counts + recent notes/meetings/to-dos
//   - GET  /device/notes/{uid}   : full text for on-device reading
//
// A note deleted in the dashboard still appears in /device/uids — with its
// last `status` and an extra `deleted: true` — precisely so this device does
// not conclude the server never had it and upload the audio all over again.
// /device/notes/{uid} then answers with a readable "Deleted" note, which gets
// cached like any other and stops the recording counting as one still waiting
// for its transcript. Nothing here needs to read the `deleted` flag; it is
// there for a future build that wants to say something better on screen.
#pragma once
#include <Arduino.h>
#include <WiFi.h>
#include <HTTPClient.h>
#include <WiFiManager.h>      // https://github.com/tzapu/WiFiManager
#include <Preferences.h>
#include <ArduinoJson.h>      // https://arduinojson.org
#include <SD_MMC.h>
#include "config.h"

namespace net {

struct Config {
  String backendUrl;   // e.g. http://192.168.1.20:8080
  String token;        // device pairing token (matches backend .env)
  String deviceId;     // stable per-device id
  String wifi1SSID;    // primary WiFi
  String wifi1Pass;
  String wifi2SSID;    // secondary WiFi (fallback)
  String wifi2Pass;
};

static Config cfg;
static Preferences prefs;

static void loadConfig() {
  prefs.begin("pocketscribe", true);
  cfg.backendUrl = prefs.getString("url", "");
  cfg.token      = prefs.getString("token", "");
  cfg.deviceId   = prefs.getString("devid", "");
  cfg.wifi1SSID  = prefs.getString("w1ssid", "");
  cfg.wifi1Pass  = prefs.getString("w1pass", "");
  cfg.wifi2SSID  = prefs.getString("w2ssid", "");
  cfg.wifi2Pass  = prefs.getString("w2pass", "");
  prefs.end();
  if (cfg.deviceId.isEmpty()) {
    uint64_t mac = ESP.getEfuseMac();
    cfg.deviceId = "ps-" + String((uint32_t)(mac >> 24), HEX);
  }
}

static void saveConfig() {
  prefs.begin("pocketscribe", false);
  prefs.putString("url", cfg.backendUrl);
  prefs.putString("token", cfg.token);
  prefs.putString("devid", cfg.deviceId);
  prefs.putString("w1ssid", cfg.wifi1SSID);
  prefs.putString("w1pass", cfg.wifi1Pass);
  prefs.putString("w2ssid", cfg.wifi2SSID);
  prefs.putString("w2pass", cfg.wifi2Pass);
  prefs.end();
}

// Run WiFiManager captive portal for Wi-Fi provisioning. Always opens the portal
// (does NOT auto-connect) — this is the only path that can change Wi-Fi creds,
// backend URL, or pairing token. The portal page shows:
//   1. Wi-Fi SSID + Password  (WiFiManager built-in → primary Wi-Fi)
//   2. Wi-Fi 2 SSID + Password (custom params → secondary, optional)
//   3. Backend URL + Pairing token (existing custom params)
//
// `portalCb` lets the UI show "join PocketScribe-Setup". Blocking: the portal
// owns the CPU until the user saves or the 5 min timeout expires.
static bool provision(void (*portalCb)(const char *apSsid) = nullptr) {
  loadConfig();
  WiFiManager wm;
  WiFiManagerParameter pUrl("url", "Backend URL (http://ip:8080)", cfg.backendUrl.c_str(), 96);
  WiFiManagerParameter pTok("token", "Pairing token", cfg.token.c_str(), 96);
  WiFiManagerParameter pW2ssid("w2ssid", "WiFi 2 SSID (optional)", cfg.wifi2SSID.c_str(), 32);
  WiFiManagerParameter pW2pass("w2pass", "WiFi 2 Password", cfg.wifi2Pass.c_str(), 64);
  wm.addParameter(&pUrl);
  wm.addParameter(&pTok);
  wm.addParameter(&pW2ssid);
  wm.addParameter(&pW2pass);
  wm.setConfigPortalTimeout(300);  // 5 min
  wm.setBreakAfterConfig(true);
  if (portalCb) wm.setAPCallback([portalCb](WiFiManager *m){ portalCb(SETUP_AP_SSID); });

  bool ok = wm.startConfigPortal(SETUP_AP_SSID, SETUP_AP_PASSWORD);

  // Persist primary Wi-Fi (WiFiManager's built-in fields — read from the
  // connection it just made) and secondary Wi-Fi (our custom params).
  if (ok && WiFi.status() == WL_CONNECTED) {
    cfg.wifi1SSID = WiFi.SSID();
    cfg.wifi1Pass = WiFi.psk();
  }
  if (strlen(pW2ssid.getValue())) cfg.wifi2SSID = pW2ssid.getValue();
  if (strlen(pW2pass.getValue())) cfg.wifi2Pass = pW2pass.getValue();

  // Save backend params whenever the portal returned them.
  if (strlen(pUrl.getValue())) cfg.backendUrl = pUrl.getValue();
  if (strlen(pTok.getValue())) cfg.token = pTok.getValue();
  saveConfig();
  return ok;
}

// ---- Wall-clock time ----
// The ESP32 has no battery-backed clock we use, so time comes from NTP. Until
// it lands, time(nullptr) sits near the epoch; anything below this threshold
// means "we do not actually know what time it is" (2021-01-01).
static const time_t kClockSane = 1609459200;

static bool clockValid() { return time(nullptr) > kClockSane; }

// Blocking, but bounded by NTP_WAIT_MS. Called once after the Wi-Fi join, and
// again after any later reconnect, so recordings get a real timestamp.
static bool syncClock() {
  if (WiFi.status() != WL_CONNECTED) return false;
  if (clockValid()) return true;
  configTzTime(NTP_TZ, NTP_SERVER_1, NTP_SERVER_2);
  uint32_t start = millis();
  while (!clockValid() && millis() - start < NTP_WAIT_MS) delay(100);
  if (clockValid()) {
    time_t t = time(nullptr);
    Serial.printf("[ntp] clock set: %s", ctime(&t));
    return true;
  }
  Serial.println("[ntp] no time sync; recordings will be stamped epoch=0");
  return false;
}

// UTC ISO-8601, which is what the backend's datetime.fromisoformat() expects.
static String isoUtc(uint32_t epoch) {
  if (!epoch) return String();
  time_t t = (time_t)epoch;
  struct tm tmv;
  gmtime_r(&t, &tmv);
  char buf[32];
  strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%S+00:00", &tmv);
  return String(buf);
}

// ---- Offline-first WiFi connection ----
// Tries primary Wi-Fi first, then secondary. Returns true if either succeeds.
// Each attempt polls for up to `timeoutMs`. Disconnects and turns the radio off
// if both fail, so the device stays in low-power offline mode.
static bool connectWiFi(int timeoutMs = WIFI_CONNECT_TIMEOUT_MS) {
  if (WiFi.status() == WL_CONNECTED) return true;

  // Primary
  if (cfg.wifi1SSID.length() > 0) {
    WiFi.mode(WIFI_STA);
    WiFi.begin(cfg.wifi1SSID.c_str(), cfg.wifi1Pass.c_str());
    uint32_t start = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - start < (uint32_t)timeoutMs)
      delay(200);
    if (WiFi.status() == WL_CONNECTED) {
      Serial.printf("[net] connected to wifi1: %s\n", cfg.wifi1SSID.c_str());
      syncClock();
      return true;
    }
    Serial.printf("[net] wifi1 (%s) failed\n", cfg.wifi1SSID.c_str());
  }

  // Secondary (fallback)
  if (cfg.wifi2SSID.length() > 0) {
    WiFi.disconnect();
    delay(500);
    WiFi.begin(cfg.wifi2SSID.c_str(), cfg.wifi2Pass.c_str());
    uint32_t start = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - start < (uint32_t)timeoutMs)
      delay(200);
    if (WiFi.status() == WL_CONNECTED) {
      Serial.printf("[net] connected to wifi2: %s\n", cfg.wifi2SSID.c_str());
      syncClock();
      return true;
    }
    Serial.printf("[net] wifi2 (%s) failed\n", cfg.wifi2SSID.c_str());
  }

  // Neither worked — power down the radio
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
  return false;
}

static void disconnectWiFi() {
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
}

static bool hasWiFiCredentials() {
  return cfg.wifi1SSID.length() > 0 || cfg.wifi2SSID.length() > 0;
}

// ---- Last-known backend counts ----
// Home has to be truthful with the radio off, and /device/state only answers
// when we are online. Deep sleep is a chip reset, so every wake used to redraw
// Home with zeros for notes, meetings and to-dos until the next successful
// sync — which reads as "the backend lost my transcripts" when in fact nothing
// had been asked. These are written to NVS whenever a state fetch succeeds and
// reloaded at boot, so the counts on screen are the last ones the server
// actually reported and the "SYNCED <time>" line says how old they are.
struct Cached {
  int notes = 0, meetings = 0, todos = 0;
  String lastSync;
};
static Cached cache;

static void loadCache() {
  prefs.begin("pocketscribe", true);
  cache.notes = prefs.getInt("cnotes", 0);
  cache.meetings = prefs.getInt("cmeet", 0);
  cache.todos = prefs.getInt("ctodo", 0);
  cache.lastSync = prefs.getString("csync", "");
  prefs.end();
}

// Only touches NVS when something actually moved — flash has a finite number of
// write cycles and a sync that changed nothing should cost none of them.
static void updateCache(int notes, int meetings, int todos, const String &lastSync) {
  if (notes == cache.notes && meetings == cache.meetings &&
      todos == cache.todos && lastSync == cache.lastSync)
    return;
  cache.notes = notes;
  cache.meetings = meetings;
  cache.todos = todos;
  cache.lastSync = lastSync;
  prefs.begin("pocketscribe", false);
  prefs.putInt("cnotes", cache.notes);
  prefs.putInt("cmeet", cache.meetings);
  prefs.putInt("ctodo", cache.todos);
  prefs.putString("csync", cache.lastSync);
  prefs.end();
}

// Load config from NVS. No Wi-Fi connection attempt — the device is offline-first.
// Wi-Fi is only brought up on explicit user request (Sync or Config → hotspot).
static void begin() {
  loadConfig();
  loadCache();
}

// Open the captive portal for on-demand Wi-Fi setup (always starts the portal,
// never auto-connects). Returns true if the user saved successfully.
static bool startPortal(void (*portalCb)(const char *apSsid) = nullptr) {
  return provision(portalCb);
}

// ---- HTTP helpers ----
static bool getJson(const String &path, JsonDocument &doc) {
  if (WiFi.status() != WL_CONNECTED) return false;
  HTTPClient http;
  http.begin(cfg.backendUrl + path);
  http.addHeader("X-Device-Token", cfg.token);
  http.setTimeout(HTTP_TIMEOUT_MS);
  int code = http.GET();
  bool ok = false;
  if (code == 200) ok = (deserializeJson(doc, http.getStream()) == DeserializationError::Ok);
  http.end();
  return ok;
}

static bool fetchState(JsonDocument &doc)          { return getJson("/device/state", doc); }
static bool fetchUids(JsonDocument &doc)           { return getJson("/device/uids", doc); }
static bool fetchNote(const String &uid, JsonDocument &doc) { return getJson("/device/notes/" + uid, doc); }

// ---- Upload one recording as ordered byte-range multipart chunks ----
//
// One recording = one WAV on the card, sent as N ordered pieces. The backend
// buffers each piece and only assembles + queues the recording when it sees
// final=true, so an interrupted upload leaves the finished pieces on the server
// and the next attempt picks up where it stopped (see resumeSeq).
//
// Memory: ONE buffer for the whole recording, laid out as
//
//   [ ..... head room ..... ][ ....... audio ....... ][ tail ]
//   ^ buf                    ^ buf + headRoom
//
// The multipart preamble is right-aligned into the head room (its length varies
// with the seq number) and the WAV is read straight into the payload slot, so
// the audio is copied exactly once and the buffer is allocated once. The old
// code kept a static 32 KB buffer and then malloc'd a second copy of
// head+audio+tail for every single chunk.

// Where to START looking for a chunk size. This board has no PSRAM chip, so in
// practice it is always the smaller figure — but the check costs nothing and a
// board that does have SPIRAM should use it.
static size_t preferredChunkBytes() {
  return ESP.getFreePsram() >= (size_t)(UPLOAD_CHUNK_BYTES + 64 * 1024)
       ? (size_t)UPLOAD_CHUNK_BYTES
       : (size_t)UPLOAD_CHUNK_BYTES_NOPSRAM;
}

// PSRAM first, internal heap second. ps_malloc() returns NULL when SPIRAM did
// not initialise, and a failed allocation used to abort the whole sync *before*
// any HTTP request was made — a failure that looked like a network error but
// never touched the network (docs/HARDWARE_BRINGUP.md §6).
static uint8_t *allocUploadBuffer(size_t headRoom, size_t chunk, size_t tailLen) {
  size_t want = headRoom + chunk + tailLen;
  uint8_t *p = (uint8_t *)ps_malloc(want);
  if (!p) p = (uint8_t *)malloc(want);
  return p;
}

// Settle on the largest chunk we can actually hold, halving on failure. A
// buffer that does not fit is a reason to send smaller chunks, never a reason
// to skip the recording. Returns NULL only if even the minimum will not fit.
static uint8_t *allocLargestChunk(size_t headRoom, size_t tailLen, size_t &chunk) {
  chunk = preferredChunkBytes();
  while (true) {
    uint8_t *p = allocUploadBuffer(headRoom, chunk, tailLen);
    if (p) return p;
    if (chunk <= (size_t)UPLOAD_CHUNK_BYTES_MIN) return nullptr;
    chunk = max((size_t)UPLOAD_CHUNK_BYTES_MIN, chunk / 2);
    Serial.printf("[net] upload buffer did not fit, trying %u B chunks\n", (unsigned)chunk);
  }
}

// The multipart preamble for one chunk. Split out so the buffer layout can be
// sized from a REAL preamble instead of a guessed constant — see the worst-case
// build in uploadRecording().
static String multipartHead(const String &boundary, const String &uid, const String &mode,
                            int seq, bool final, uint32_t durationS, const String &startedAt) {
  String head;
  auto field = [&](const String &name, const String &val) {
    head += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + name + "\"\r\n\r\n" + val + "\r\n";
  };
  field("device_id", cfg.deviceId);
  field("recording_uid", uid);
  field("mode", mode);
  field("seq", String(seq));
  field("final", final ? "true" : "false");
  field("audio_ext", "wav");
  field("duration_s", String(durationS));
  // When the note was SPOKEN. Without it the backend falls back to now(), which
  // stamps a week of recordings with the one moment they happened to be synced
  // and destroys the ordering on both the device and the dashboard.
  if (startedAt.length()) field("started_at", startedAt);
  head += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"chunk\"; "
          "filename=\"" + uid + "." + seq + ".wav\"\r\nContent-Type: audio/wav\r\n\r\n";
  return head;
}

// How much of this recording the backend already holds, so a sync interrupted
// by a dead Wi-Fi does not start a 12-minute meeting again from zero.
//
// `bytes` is the size of the contiguous run of chunks from seq 0. It has to
// line up with our chunk size: if it does not, those parts were written by a
// different firmware (or a different chunk size) and resuming on top of them
// would splice the WAV back together wrong. In that case we start over, and the
// backend drops the stale parts when it sees seq 0 again.
static int resumeSeq(const String &uid, size_t chunk) {
  DynamicJsonDocument doc(256);
  if (!getJson("/device/uploads/" + uid, doc)) return 0;   // old backend, or offline
  int nextSeq = doc["next_seq"] | 0;
  uint32_t bytes = doc["bytes"] | 0UL;
  if (nextSeq <= 0) return 0;
  if ((uint64_t)nextSeq * (uint64_t)chunk != (uint64_t)bytes) {
    Serial.printf("[net] %s: server holds %u B in %d chunk(s), not our %u B chunks — restarting\n",
                  uid.c_str(), (unsigned)bytes, nextSeq, (unsigned)chunk);
    return 0;
  }
  return nextSeq;
}

// Reports bytes of THIS recording the server has confirmed, and the file total.
// The caller turns that into whole-job progress — a per-file percentage would
// jump backwards every time a new file started.
typedef void (*UploadProgressCb)(uint32_t sentBytes, uint32_t fileBytes);

static bool uploadRecording(const String &path, const String &uid, const String &mode,
                            uint32_t durationS, uint32_t epoch,
                            UploadProgressCb progressCb = nullptr) {
  File f = SD_MMC.open(path, FILE_READ);
  if (!f) { Serial.printf("[net] cannot open %s on SD\n", path.c_str()); return false; }
  size_t size = f.size();
  Serial.printf("[net] upload %s (%u bytes) uid=%s\n", path.c_str(), (unsigned)size, uid.c_str());
  // 44 bytes is a bare WAV header with no samples behind it. Sending one gets a
  // note transcribed from silence, so treat it as a failure worth reporting
  // rather than quietly shipping an empty recording.
  if (size <= 44) {
    Serial.println("[net] wav holds no audio, refusing to upload");
    f.close();
    return false;
  }

  const String boundary = "----pocketscribe";
  const String tail = "\r\n--" + boundary + "--\r\n";
  const String startedAt = isoUtc(epoch);

  // Reserve room for the preamble by BUILDING one, at the worst case rather
  // than guessing a constant — guessing is how it went wrong before. Worst case
  // is the most chunks this recording could be split into (the longest seq
  // number), and final=false, because "false" is a byte longer than "true".
  int worstSeq = (int)((size + UPLOAD_CHUNK_BYTES_MIN - 1) / UPLOAD_CHUNK_BYTES_MIN);
  const size_t headRoom =
      multipartHead(boundary, uid, mode, worstSeq, false, durationS, startedAt).length()
      + UPLOAD_HEAD_SLACK;

  // Settle the chunk size against what we can actually allocate, before
  // anything else depends on it — the chunk count, the resume offset and the
  // seek are all derived from it.
  size_t chunk = 0;
  uint8_t *buf = allocLargestChunk(headRoom, tail.length(), chunk);
  if (!buf) {
    Serial.printf("[net] alloc FAILED (psram free=%u heap free=%u)\n",
                  (unsigned)ESP.getFreePsram(), (unsigned)ESP.getFreeHeap());
    f.close();
    return false;
  }
  Serial.printf("[net] %u B chunks (heap free=%u)\n",
                (unsigned)chunk, (unsigned)ESP.getFreeHeap());

  int count = (int)((size + chunk - 1) / chunk);
  if (count == 0) count = 1;

  int startSeq = resumeSeq(uid, chunk);
  if (startSeq >= count) startSeq = 0;   // server claims more than we have: distrust it

  if (startSeq > 0) {
    f.seek((size_t)startSeq * chunk);
    Serial.printf("[net] resuming %s at chunk %d/%d\n", uid.c_str(), startSeq, count);
  }
  uint32_t sent = (uint32_t)startSeq * (uint32_t)chunk;
  if (progressCb) progressCb(sent, size);

  // One connection for the whole recording. Every chunk used to open and tear
  // down its own TCP session, which on a 12-minute meeting was 720 handshakes.
  HTTPClient http;
  http.setReuse(true);
  bool open = false;
  bool ok = true;

  for (int seq = startSeq; seq < count && ok; seq++) {
    // Read until the chunk is full. A short read is not an error from the SD
    // layer, but shipping one would splice a gap into the reassembled audio —
    // and it would knock every later chunk off the seq*chunk boundary that
    // resuming depends on. Only the final chunk is allowed to come up short.
    size_t got = 0;
    while (got < chunk) {
      size_t n = f.read(buf + headRoom + got, chunk - got);
      if (!n) break;
      got += n;
    }
    bool final = (seq == count - 1);
    if (got < chunk && !final) {
      Serial.printf("[net] short read at seq=%d (%u of %u B) — aborting %s\n",
                    seq, (unsigned)got, (unsigned)chunk, uid.c_str());
      ok = false;
      break;
    }

    String head = multipartHead(boundary, uid, mode, seq, final, durationS, startedAt);
    size_t headLen = head.length();
    // headRoom was measured from the worst-case preamble, so this cannot fire
    // unless a field grows at run time in a way the worst case did not model.
    if (headLen > headRoom) {
      Serial.printf("[net] preamble %u B exceeds the %u B reserved\n",
                    (unsigned)headLen, (unsigned)headRoom);
      ok = false;
      break;
    }
    // Right-align the preamble against the audio, which sits at a fixed offset.
    uint8_t *body = buf + headRoom - headLen;
    memcpy(body, head.c_str(), headLen);
    memcpy(buf + headRoom + got, tail.c_str(), tail.length());
    size_t total = headLen + got + tail.length();

    ok = false;
    for (int attempt = 0; attempt < UPLOAD_MAX_RETRIES && !ok; attempt++) {
      if (attempt) {                 // a failure may have killed the connection
        http.end();
        open = false;
        delay(2000 << attempt);      // 4s, 8s, 16s backoff
      }
      if (!open) {
        http.begin(cfg.backendUrl + "/ingest");
        http.addHeader("X-Device-Token", cfg.token);
        http.addHeader("Content-Type", "multipart/form-data; boundary=" + boundary);
        http.setTimeout(HTTP_TIMEOUT_MS);
        open = true;
      }
      int code = http.POST(body, total);
      ok = (code == 200);
      // Drain the response body even when we don't care about it. Leaving it in
      // the socket is fine when every request gets a fresh connection; on a
      // reused one the next response would be parsed starting from these bytes.
      if (code > 0) http.getString();
      if (!ok)
        Serial.printf("[net] POST /ingest seq=%d try=%d -> %d (%s)\n", seq, attempt, code,
                      http.errorToString(code).c_str());
      // The server is entitled to close a keep-alive connection whenever it
      // likes. Notice it here rather than discovering it as a failed POST that
      // burns one of the retries.
      if (!http.connected()) {
        http.end();
        open = false;
      }
    }

    if (ok) {
      sent += got;
      // Reported only AFTER the server confirmed the chunk, so the bar can
      // never be ahead of what actually arrived.
      if (progressCb) progressCb(sent, size);
    }
  }

  if (open) http.end();
  free(buf);
  f.close();
  return ok;
}

}  // namespace net
