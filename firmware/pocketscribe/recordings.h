// recordings.h — the on-device index of everything in /rec.
//
// One recording is a pair of files on the microSD card:
//   /rec/<uid>.wav    the audio
//   /rec/<uid>.json   a manifest: {uid, mode, duration_s, epoch, uploaded}
//
// Everything that needs to know what is on the card (Home counters, the
// Recordings screen, Sync) goes through the single index built by scan(), so
// the card is walked once per refresh instead of once per caller.
//
// ⚠ FILE HANDLES: every File opened here is closed on every path, including
// the early-exit ones. SD_MMC mounts with a small VFS file-descriptor budget
// (5 by default) and a leaked handle is never reclaimed. Once they run out,
// *every* later SD_MMC.open() fails — which presents as "all my recordings
// disappeared": nothing lists any more and Recorder::start() can no longer
// create a file, so new recordings fail too. Earlier versions of this code
// leaked one handle per manifest on every Home redraw and every sync.
#pragma once
#include <Arduino.h>
#include <SD_MMC.h>
#include <ArduinoJson.h>
#include <set>
#include <time.h>
#include "config.h"

namespace rec {

struct Entry {
  String   uid;
  String   mode;       // "quicknote" | "meeting"
  uint32_t duration;   // seconds, as measured while recording
  uint32_t epoch;      // unix seconds at record start; 0 = clock was unset
  uint32_t bytes;      // size of the .wav on disk
  bool     uploaded;
};

static Entry list[REC_MAX];
static int   count = 0;

// Server-side truth: UIDs the backend already knows. Populated during sync and
// held only in RAM, so deep sleep (a chip reset) wipes it. `serverUidsValid`
// says whether we have actually heard from the server this wake — without it an
// empty set is indistinguishable from "the server has nothing", which is how
// Home used to report every recording on the card as unsynced after every nap.
static std::set<String> serverUids;
static bool serverUidsValid = false;

// A WAV with nothing but its 44-byte header holds no audio. Uploading one is
// pointless: the backend can only transcribe silence from it.
static bool hasAudio(const Entry &e) { return e.bytes > 44; }

static bool writeManifest(const Entry &e);

// "Does the backend already have this one?"
//
// Fresh from /device/uids when we have it — the server is the authority and can
// tell us about recordings this device never made. Otherwise fall back to the
// `uploaded` flag persisted in the manifest when the upload succeeded, which is
// the only answer that survives deep sleep.
static bool isKnownToServer(const Entry &e) {
  return serverUidsValid ? serverUids.count(e.uid) > 0 : e.uploaded;
}

static void updateServerUids(JsonDocument &doc) {
  serverUids.clear();
  for (JsonObjectConst it : doc["uids"].as<JsonArrayConst>())
    serverUids.insert(String((const char *)it["uid"]));
  serverUidsValid = true;
  // Push the server's answer back into the manifests. Persisting it is what
  // lets the next wake give the same answer before any network is available.
  for (int i = 0; i < count; i++) {
    bool known = serverUids.count(list[i].uid) > 0;
    if (list[i].uploaded != known) {
      list[i].uploaded = known;
      writeManifest(list[i]);
    }
  }
}

static bool isPending(const Entry &e) { return !isKnownToServer(e) && hasAudio(e); }

static int pendingCount() {
  int n = 0;
  for (int i = 0; i < count; i++)
    if (isPending(list[i])) n++;
  return n;
}

// Total bytes still to send. This is what the progress bar divides by, so it
// has to be the whole job — a per-file bar would jump backwards on every file.
static uint32_t pendingBytes() {
  uint32_t total = 0;
  for (int i = 0; i < count; i++)
    if (isPending(list[i])) total += list[i].bytes;
  return total;
}

// Bytes are meaningless to a human; seconds of speech are not. Audio is a
// constant AUDIO_BYTES_PER_SEC, so the conversion is exact.
static uint32_t secondsForBytes(uint32_t bytes) {
  return bytes / AUDIO_BYTES_PER_SEC;
}

// ---- card usage -------------------------------------------------------------
// ⚠ SD_MMC.usedBytes() walks the FAT. On a large card over a 1-bit bus that is
// seconds, not milliseconds — far too slow for something Home redraws on every
// wake. So it is sampled ONCE at mount and then kept current arithmetically as
// recordings are written and deleted, which is exact for the only files this
// firmware creates.
static uint64_t cardTotal = 0, cardUsed = 0;

static void sampleCardUsage() {
  cardTotal = SD_MMC.totalBytes();
  cardUsed = SD_MMC.usedBytes();
}

static void addedBytes(uint32_t bytes) { cardUsed += bytes; }
static void removedBytes(uint32_t bytes) {
  cardUsed = (cardUsed > bytes) ? cardUsed - bytes : 0;
}

static int usedPercent() {
  if (!cardTotal) return 0;
  return (int)((cardUsed * 100) / cardTotal);
}

// How much more audio the card can hold. The percentage is the honest measure
// of the card; this is the one a person can act on.
static uint32_t recordSecondsLeft() {
  if (!cardTotal || cardUsed >= cardTotal) return 0;
  return (uint32_t)((cardTotal - cardUsed) / AUDIO_BYTES_PER_SEC);
}

static bool readManifest(const String &uid, Entry &out) {
  File mf = SD_MMC.open("/rec/" + uid + ".json", FILE_READ);
  if (!mf) return false;
  DynamicJsonDocument m(512);
  bool ok = (deserializeJson(m, mf) == DeserializationError::Ok);
  mf.close();
  if (!ok) return false;

  out.uid      = uid;
  out.mode     = (const char *)(m["mode"] | "quicknote");
  out.duration = m["duration_s"] | 0;
  out.epoch    = m["epoch"] | 0UL;
  out.uploaded = m["uploaded"] | false;

  File wf = SD_MMC.open("/rec/" + uid + ".wav", FILE_READ);
  out.bytes = wf ? wf.size() : 0;
  if (wf) wf.close();
  return true;
}

static bool writeManifest(const Entry &e) {
  DynamicJsonDocument m(512);
  m["uid"] = e.uid;
  m["mode"] = e.mode;
  m["duration_s"] = e.duration;
  m["epoch"] = e.epoch;
  m["uploaded"] = e.uploaded;
  File mf = SD_MMC.open("/rec/" + e.uid + ".json", FILE_WRITE);
  if (!mf) { Serial.printf("[rec] cannot write manifest %s\n", e.uid.c_str()); return false; }
  serializeJson(m, mf);
  mf.close();
  return true;
}

static void markUploaded(const String &uid) {
  // Into the live set as well as the manifest. isKnownToServer() prefers the
  // set whenever we have heard from the server this wake, so without this a
  // just-uploaded recording still counts as pending until the *next* successful
  // /device/uids — and if that request fails, the following sync uploads the
  // whole file again from byte zero.
  serverUids.insert(uid);
  for (int i = 0; i < count; i++) {
    if (list[i].uid == uid) { list[i].uploaded = true; writeManifest(list[i]); return; }
  }
}

static bool isOnCard(const String &uid) {
  for (int i = 0; i < count; i++)
    if (list[i].uid == uid) return true;
  return false;
}

// ---- transcript cache -------------------------------------------------------
// Finished notes are stored next to the audio as /notes/<uid>.json so they can
// be read with the radio off, and so the device can answer "do we already have
// this transcript?" without asking the backend.
static String notePath(const String &uid) {
  return String(NOTE_CACHE_DIR) + "/" + uid + ".json";
}

static bool hasCachedNote(const String &uid) {
  return SD_MMC.exists(notePath(uid).c_str());
}

// Which revision of the note we hold, or -1 for "none, or too old to say".
//
// The server bumps a note's rev whenever its content changes — transcribed,
// re-run, edited in the dashboard, deleted — so comparing it against the rev in
// /device/uids is what turns this cache from write-once into something that can
// notice it is out of date. Files written before rev existed have no such key
// and read as -1, so they refresh exactly once and then behave.
// ⚠ This runs for EVERY candidate uid on every sync — up to REC_MAX of them —
// so it must not pull whole notes into RAM. A cached note carries the full
// cleaned text, which the backend caps at 200 KB and a long meeting can push
// into the tens of KB; on a board with ~190 KB of free DIRAM and no PSRAM,
// parsing 48 of those to read one integer is how you turn a sync into an
// out-of-memory reboot. The filter keeps only `rev`, so the document stays a
// few bytes whatever the file holds.
static int cachedNoteRev(const String &uid) {
  File f = SD_MMC.open(notePath(uid), FILE_READ);
  if (!f) return -1;
  // Plain JsonDocument, not the DynamicJsonDocument the rest of this file uses:
  // that type is deprecated in ArduinoJson 7 and its size argument caps nothing
  // anyway, so new code has no reason to add another warning.
  JsonDocument filter;
  filter["rev"] = true;
  JsonDocument d;
  bool ok = (deserializeJson(d, f, DeserializationOption::Filter(filter))
             == DeserializationError::Ok);
  f.close();
  if (!ok) return -1;
  return d["rev"] | -1;
}

static bool readCachedNote(const String &uid, JsonDocument &doc) {
  File f = SD_MMC.open(notePath(uid), FILE_READ);
  if (!f) return false;
  bool ok = (deserializeJson(doc, f) == DeserializationError::Ok);
  f.close();
  return ok;
}

// `failed` marks a recording the backend could not process. It is cached like
// any other result so the device stops re-asking for a transcript that is never
// going to arrive — otherwise one bad recording would wake the radio on every
// idle cycle, forever.
static bool writeCachedNote(const String &uid, const String &title,
                            const String &category, const String &body,
                            int rev = -1, bool failed = false) {
  SD_MMC.mkdir(NOTE_CACHE_DIR);
  DynamicJsonDocument d(8192);
  d["uid"] = uid;
  d["title"] = title;
  d["category"] = category;
  d["body"] = body;
  d["rev"] = rev;          // what this copy is a copy OF
  if (failed) d["failed"] = true;
  File f = SD_MMC.open(notePath(uid), FILE_WRITE);
  if (!f) { Serial.printf("[rec] cannot cache note %s\n", uid.c_str()); return false; }
  serializeJson(d, f);
  f.close();
  return true;
}

// Recordings the backend has but whose result we have not pulled down yet.
// This is the other half of "is there anything worth turning the radio on for?"
static int awaitingTranscript() {
  int n = 0;
  for (int i = 0; i < count; i++)
    if (isKnownToServer(list[i]) && hasAudio(list[i]) && !hasCachedNote(list[i].uid)) n++;
  return n;
}

// Newest first. Entries recorded before the clock was ever set (epoch == 0)
// sort to the bottom — we genuinely don't know when they happened.
static void sortNewestFirst() {
  for (int i = 1; i < count; i++) {
    Entry key = list[i];
    int j = i - 1;
    while (j >= 0 && list[j].epoch < key.epoch) { list[j + 1] = list[j]; j--; }
    list[j + 1] = key;
  }
}

// Rebuild the index from the card. Two passes, because openNextFile() gives us
// a handle we must close before opening the manifest by name.
static void scan() {
  count = 0;
  File dir = SD_MMC.open("/rec");
  if (!dir) { Serial.println("[rec] /rec not present"); return; }

  // Pass 1: collect uids. Close each directory entry immediately — holding
  // them open across the loop is what exhausted the descriptor budget.
  String uids[REC_MAX];
  int n = 0;
  for (File f = dir.openNextFile(); f; f = dir.openNextFile()) {
    String name = String(f.name());
    f.close();
    int slash = name.lastIndexOf('/');
    if (slash >= 0) name = name.substring(slash + 1);
    if (!name.endsWith(".json")) continue;
    if (n < REC_MAX) uids[n++] = name.substring(0, name.length() - 5);
  }
  dir.close();

  // Pass 2: read each manifest.
  for (int i = 0; i < n; i++) {
    if (readManifest(uids[i], list[count])) count++;
  }
  sortNewestFirst();
  Serial.printf("[rec] %d recording(s) on card, %d pending upload\n", count, pendingCount());
}

// Delete one recording from the SD card (WAV + manifest) and rebuild the index.
// The caller is responsible for redrawing the screen afterwards.
static bool deleteRecording(const String &uid) {
  Serial.printf("[rec] deleting %s\n", uid.c_str());
  uint32_t freed = 0;                     // read the size before it is gone
  for (int i = 0; i < count; i++)
    if (list[i].uid == uid) { freed = list[i].bytes; break; }
  bool ok = SD_MMC.remove(("/rec/" + uid + ".wav").c_str())
         && SD_MMC.remove(("/rec/" + uid + ".json").c_str());
  SD_MMC.remove(notePath(uid).c_str());   // the cached transcript goes with it
  if (ok) removedBytes(freed);
  serverUids.erase(uid);
  scan();
  return ok;
}

// ---- display helpers --------------------------------------------------------
static String durationText(uint32_t secs) {
  char buf[12];
  snprintf(buf, sizeof(buf), "%u:%02u", (unsigned)(secs / 60), (unsigned)(secs % 60));
  return String(buf);
}

// "4h 12m" / "38m" — a span of audio, used for how much the card can still hold.
static String spaceText(uint32_t secs) {
  uint32_t h = secs / 3600, m = (secs % 3600) / 60;
  char buf[16];
  if (h) snprintf(buf, sizeof(buf), "%uh %02um", (unsigned)h, (unsigned)m);
  else   snprintf(buf, sizeof(buf), "%um", (unsigned)m);
  return String(buf);
}

// "Jul 24  22:06", or "no date" for recordings made before the clock was set.
static String dateText(uint32_t epoch) {
  if (!epoch) return "no date";
  time_t t = (time_t)epoch;
  struct tm tmv;
  localtime_r(&t, &tmv);
  char buf[24];
  strftime(buf, sizeof(buf), "%b %d  %H:%M", &tmv);
  return String(buf);
}

}  // namespace rec
