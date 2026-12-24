// pocketscribe.ino — PocketScribe AI note taker firmware (Arduino-ESP32).
//
// Navigation model (two buttons, A = BOOT/GPIO0, B = PWR/GPIO18):
//
//   Home (default screen)
//     B short ............ start Quick Note recording
//     B long ............. ask for consent, then start a Meeting recording
//     A short ............ open the Menu (recordings start ONLY from Home)
//
//   Menu  [Home | Sync | To-dos | Notes | Meetings | Recordings | Config]
//     A short ............ highlight the next item (revolving, wraps)
//     B short ............ open the highlighted item
//     B long ............. back to Home
//
//   Consent (before every Meeting; there is no way to turn it off)
//     A short or long .... consent given, start recording
//     B short or long .... cancel, back to Home
//
//   Recordings (everything on the microSD card, newest first)
//     A short ............ next recording
//     B short ............ play it back (B again stops)
//     B long ............. back to Home
//
//   Anywhere except Home/recording: B long returns to Home.
//   While recording: A short pauses and resumes (one file, however many
//   pauses); B (short or long) stops and saves; A long does nothing.
//
//   Waking from deep sleep: one press of B, of any length. The press is
//   consumed — it wakes to Home and never also starts a recording.
//
// See PRD.md §6 for the full behaviour and docs/ for flashing + Wi-Fi setup.
// Libraries: WiFiManager, GxEPD2, ArduinoJson, ESP32 core (SD_MMC, I2S, Wire).
#include <Arduino.h>
#include <SD_MMC.h>
#include <ArduinoJson.h>
#include <driver/usb_serial_jtag.h>
#include <esp_sleep.h>
#include <time.h>
#include <set>
#include <vector>
#include "board_pins.h"
#include "config.h"
#include "buttons.h"
#include "audio.h"
#include "recordings.h"
#include "netsync.h"
#include "ui.h"

// Bring-up diagnostic: 1 = print raw button pin levels 2x/sec so you can see
// whether GPIO0 (Button A) actually toggles when pressed. Set 0 to silence.
#define BTN_DEBUG 1

enum Screen {
  S_HOME, S_MENU, S_TODOS, S_NOTES, S_MEETINGS, S_RECORDINGS,
  S_DETAIL, S_CONFIG, S_WIFI_FAIL, S_CONSENT, S_RECORDING
};

// Menu entries, in the order Button A cycles through them. Home is first so the
// menu always opens on Home (one A tap to open, one B tap to go straight back),
// and Sync is second because it is the only item you open to make something
// *happen* rather than to read — one A tap away from Home.
//
// ⚠ kMenuNames is index-parallel to the enum and nothing enforces it. Reorder
// both together or the menu will run the wrong item under the right label.
enum MenuItem {
  M_HOME = 0, M_SYNC, M_TODOS, M_NOTES, M_MEETINGS, M_RECORDINGS, M_CONFIG, M_COUNT
};
static const char *const kMenuNames[M_COUNT] = {
  "Home", "Sync", "To-dos", "Notes", "Meetings", "Recordings", "Config"
};

Buttons buttons;
audio::Recorder recorder;
// ⚠ The size passed to DynamicJsonDocument is NOT a capacity. ArduinoJson 7
// deprecated the class and its constructor argument is only remembered so
// capacity() can return it — the document itself grows on the heap as needed.
// So these numbers cap nothing, and no payload is truncated by them; they are
// left in place only because the whole file still uses the deprecated type.
DynamicJsonDocument state(8192);     // last /device/state
DynamicJsonDocument noteDoc(16384);  // one note: fetched, or read back off the card

// Survives deep sleep (which is a chip reset, so millis() and every ordinary
// global are wiped). Used to keep recording uids unique across sleep cycles.
RTC_DATA_ATTR static uint32_t bootCount = 0;

Screen screen = S_HOME;
Screen lastListScreen = S_NOTES;
int menuSel = M_HOME;              // highlighted menu button
int sel = 0;                       // highlighted row in a list
int recSel = 0;                    // highlighted row on the Recordings screen
int detailPage = 0;
String detailUid, detailBody, detailTitle;
String recUid, recMode;
uint32_t recStart = 0, recEpoch = 0, lastActivity = 0;
bool haveState = false;
static uint32_t lastBatteryCheck = 0;
static int displayedBatteryPct = -1;
static bool usbHostWasConnected = false;
// One automatic sync per idle period; cleared by any button press (touch()).
bool autoSyncDone = false;

// ---------------------------------------------------------------- helpers ----
static int battPercent() {
  int mv = analogReadMilliVolts(VBAT_ADC) * VBAT_DIVIDER;
  int pct = (mv - VBAT_EMPTY_MV) * 100 / (VBAT_FULL_MV - VBAT_EMPTY_MV);
  return constrain(pct, 0, 100);
}

static void toast(const char *phase) { ui::syncing(phase); }

static void refreshState() {
  haveState = net::fetchState(state);
  if (!haveState) return;
  // Persist what the server just told us. Home reads the cache, never `state`,
  // so the counts stay right with the radio off and across a deep sleep.
  net::updateCache(state["counts"]["notes"] | 0,
                   state["counts"]["meetings"] | 0,
                   state["counts"]["open_todos"] | 0,
                   String((const char *)(state["last_sync_at"] | "")));
}

static void drawHome(int batteryPct) {
  ui::HomeInfo h;
  // What the backend holds. From the persisted cache rather than `state`: the
  // live document only exists while we are online.
  h.notes = net::cache.notes + net::cache.meetings;
  h.todos = net::cache.todos;
  h.lastSync = net::cache.lastSync;
  // What is still in flight, both answerable offline: on the card and not yet
  // on the server, then on the server with no transcript back yet.
  h.queued = rec::pendingCount();
  h.waiting = rec::awaitingTranscript();
  h.onDevice = rec::count;
  h.storagePct = rec::usedPercent();
  h.recSecondsLeft = rec::recordSecondsLeft();
  h.battPct = batteryPct;
  displayedBatteryPct = batteryPct;
  lastBatteryCheck = millis();
  h.wifi = (WiFi.status() == WL_CONNECTED);
  if (net::clockValid()) {
    time_t t = time(nullptr);
    struct tm tmv;
    localtime_r(&t, &tmv);
    char buf[16];
    strftime(buf, sizeof(buf), "%H:%M", &tmv); h.clock = buf;
    strftime(buf, sizeof(buf), "%d/%m", &tmv); h.date = buf;
    strftime(buf, sizeof(buf), "%a", &tmv);    h.weekday = buf;
  }
  ui::home(h);
}

// Build display lines from a JSON array field of /device/state.
static int buildList(const char *field, String *out, int maxN) {
  int n = 0;
  if (!haveState) return 0;
  for (JsonObject it : state[field].as<JsonArray>()) {
    if (n >= maxN) break;
    if (strcmp(field, "open_todos") == 0) {
      out[n++] = String("- ") + (const char *)(it["text"] | "");
    } else {
      const char *t = it["title"] | "(processing...)";
      const char *c = it["category"] | "";
      out[n++] = String(t) + (strlen(c) ? String("  [") + c + "]" : "");
    }
  }
  return n;
}

static void drawCurrent() {
  static String items[16];
  switch (screen) {
    case S_HOME: drawHome(battPercent()); break;
    case S_MENU: ui::menu(kMenuNames, M_COUNT, menuSel); break;
    case S_TODOS: ui::list("To-dos", items, buildList("open_todos", items, 12), -1, "A=menu  Bhold=home"); break;
    case S_NOTES: { int n = buildList("notes", items, 12); ui::list("Notes", items, n, constrain(sel, 0, max(0, n - 1)), "A=next B=open Bhold=home"); break; }
    case S_MEETINGS: { int n = buildList("meetings", items, 12); ui::list("Meetings", items, n, constrain(sel, 0, max(0, n - 1)), "A=next B=open Bhold=home"); break; }
    case S_RECORDINGS: ui::recordingsList(constrain(recSel, 0, max(0, rec::count - 1))); break;
    case S_DETAIL: {
      int pages = max(1, (int)(detailBody.length() / (32 * 13)) + 1);
      ui::notePage(detailTitle.c_str(), detailBody, detailPage, pages);
      break;
    }
    case S_CONFIG: ui::configScreen(net::cfg.backendUrl, net::cfg.deviceId,
                                    net::cfg.wifi1SSID, net::cfg.wifi2SSID,
                                    WiFi.status() == WL_CONNECTED); break;
    case S_WIFI_FAIL: ui::wifiFailed(); break;
    case S_CONSENT: ui::consent(); break;
    case S_RECORDING: break;  // drawn by startRecording() / togglePause()
  }
}

static void goHome() {
  screen = S_HOME;
  sel = 0;
  drawCurrent();
}

static void openMenu() {
  menuSel = M_HOME;   // always opens on Home, per the navigation model
  screen = S_MENU;
  drawCurrent();
}

// ------------------------------------------------------------- actions -------
// A uid must be unique for the life of the device: the backend upserts on it,
// so a collision silently overwrites an earlier recording's row and note.
// millis() alone is not enough — deep sleep resets the chip, so the counter
// restarts from zero on every wake and the same values come round again. Use
// the wall clock when we have it, and otherwise a boot counter (kept in RTC
// memory, which does survive deep sleep) plus millis().
static String makeUid() {
  // The millis() tail also separates two recordings started inside the same
  // second, which the epoch alone would not.
  String tail = "-" + String(millis() & 0xFFF, HEX);
  if (net::clockValid())
    return net::cfg.deviceId + "-" + String((uint32_t)time(nullptr), HEX) + tail;
  return net::cfg.deviceId + "-b" + String(bootCount, HEX) + tail;
}

static void startRecording(const String &mode) {
  SD_MMC.mkdir("/rec");
  recUid = makeUid();
  recMode = mode;
  recEpoch = net::clockValid() ? (uint32_t)time(nullptr) : 0;
  String path = "/rec/" + recUid + ".wav";

  // Draw BEFORE opening the mic, for the same reason resume does (see
  // togglePause). This screen is a full refresh: ~1.8s of blocked loop with
  // nothing draining the I2S ring, and that ring holds ~90ms. Starting capture
  // first therefore threw away the opening ~1.7s of every recording — press the
  // button, say the first thing on your mind, and it was not on the card.
  //
  // Drawn once per state, not on a timer: a static message, no animation, so a
  // ticking counter cannot make Stop feel laggy. Pausing redraws it, and that
  // is all.
  screen = S_RECORDING;
  ui::recordingScreen(mode.c_str(), /*paused=*/false, /*forceFull=*/true);

  if (!recorder.start(path.c_str())) {
    // The panel said "Recording" for an instant. Say plainly that it is not.
    toast("SD error"); delay(1500); goHome(); return;
  }
  recStart = millis();
}

static void stopRecording() {
  recorder.stop();
  uint32_t captured = recorder.bytes();
  // Prefer the duration implied by the audio we actually captured; fall back to
  // wall time only if nothing came in, so the manifest never claims 40 seconds
  // of audio for a file that holds none.
  uint32_t dur = captured ? recorder.seconds() : (millis() - recStart) / 1000;

  rec::Entry e;
  e.uid = recUid; e.mode = recMode; e.duration = dur;
  e.epoch = recEpoch; e.bytes = captured + 44; e.uploaded = false;
  rec::writeManifest(e);
  rec::addedBytes(e.bytes);          // keep the storage gauge current
  rec::scan();                       // keep the index and Home counters honest

  if (!captured) {
    // The mic returned nothing. Say so now rather than letting a silent
    // recording travel all the way to the backend and come back as a note.
    ui::syncResult(false, "No audio captured");
    delay(2500);
  } else {
    ui::saved(rec::durationText(dur));
    delay(1000);
  }
  goHome();
}

// Recording -> A short: pause, A again to carry on. One WAV and one entry
// however many times you do it — audio::Recorder holds the file open across the
// gap and patches the header only at stop().
//
// The redraw is ordered around the capture deliberately, because a refresh
// blocks the loop ~0.5s and nothing drains the mic meanwhile:
//   pausing  — stop capture FIRST, or half a second of post-press room noise
//              lands in the file the user just decided to exclude;
//   resuming — draw FIRST, because the RX DMA ring only holds ~90ms and
//              opening it before a 0.5s repaint overruns it, so the first
//              audio after the resume would be torn rather than merely late.
//
// Drawing first has one cost, and it is the lesser one: if the reopen then
// fails, the panel has already said "Recording" and goes on saying it until the
// error screen replaces it. Resuming first would swap that brief lie for a
// torn stream on every SUCCESSFUL resume, which is the common case. So the
// failure path's job is only to get the error up promptly.
static void togglePause() {
  if (recorder.paused()) {
    ui::recordingScreen(recMode.c_str(), /*paused=*/false, /*forceFull=*/false);
    if (!recorder.resume()) {
      // The port is gone. Finalize: everything captured before the pause is
      // already safe, and a screen that says "Recording" over a dead mic is the
      // one state worth spending a refresh to get rid of.
      ui::syncResult(false, "Mic restart failed");
      delay(2000);
      stopRecording();
    }
  } else {
    recorder.pause();
    ui::recordingScreen(recMode.c_str(), /*paused=*/true, /*forceFull=*/false,
                        rec::durationText(recorder.seconds()) + " so far");
  }
}

// ---- sync progress ----------------------------------------------------------
// Progress is measured over the WHOLE job in bytes — not per file, and never in
// chunks. "Chunk 47/293" named an internal detail the user cannot act on, and a
// per-file bar reset to zero every time a new recording started. Bytes convert
// exactly to seconds of speech (AUDIO_BYTES_PER_SEC), which is the only unit
// that means anything at arm's length.
struct SyncJob {
  uint32_t totalBytes;    // every pending recording added up
  uint32_t sentBytes;     // confirmed by the server, across the whole job
  uint32_t baseBytes;     // confirmed before the current file started
  int      fileIndex;     // 1-based, drives "Uploading 2/5"
  int      fileCount;
  uint32_t fileSeconds;   // length of the recording going up right now
  String   fileMode;
  int      lastStep;      // last percentage actually painted
};
static SyncJob job;

// Round down to the nearest PROGRESS_STEP_PCT. Everything on screen moves in
// these steps so the panel is repainted ~10 times per job instead of once per
// chunk — see the note in config.h for why that dominates sync time.
static int stepPct(uint32_t done, uint32_t total) {
  if (!total) return 100;
  int pct = (int)((uint64_t)done * 100 / total);
  return constrain(pct / PROGRESS_STEP_PCT * PROGRESS_STEP_PCT, 0, 100);
}

static void drawUploadProgress(bool force) {
  int step = stepPct(job.sentBytes, job.totalBytes);
  if (!force && step == job.lastStep) return;
  job.lastStep = step;

  String l1 = "Uploading " + String(job.fileIndex) + "/" + String(job.fileCount);
  String l2 = (job.fileMode == "meeting" ? String("Meeting  ") : String("Note  ")) +
              rec::durationText(job.fileSeconds);
  uint32_t left = job.totalBytes > job.sentBytes ? job.totalBytes - job.sentBytes : 0;
  String l3 = rec::durationText(rec::secondsForBytes(left)) + " of audio left";
  ui::progress("Sync", l1, l2, step, l3, "please wait");
}

// Called by netsync after the server has ACKed a chunk, never before it.
static void uploadProgressCb(uint32_t sent, uint32_t fileBytes) {
  (void)fileBytes;
  job.sentBytes = job.baseBytes + sent;
  drawUploadProgress(false);
}

// Pull the finished text for anything the backend has transcribed but the card
// does not hold yet, and cache it to /notes so it reads with the radio off.
// Returns how many new transcripts landed.
//
// Candidates come from /device/uids, NOT from /device/state. State only returns
// the newest `device_list_limit` (20) notes and meetings, while the card tracks
// up to REC_MAX (48) recordings — so driving the download from the short list
// left older recordings permanently uncached, and therefore permanently counted
// by awaitingTranscript(). That count is what decides whether an idle sync is
// worth turning the radio on for, so the device would have kept waking up to
// fetch a list that could never include what it was waiting for.
//
// The set is then narrowed to what this device can actually show: recordings on
// its own card, plus whatever state lists as browsable. Without that, an account
// with hundreds of recordings would drag every one of them onto the card.
static int downloadTranscripts() {
  DynamicJsonDocument uidDoc(4096);
  if (!net::fetchUids(uidDoc)) return 0;
  rec::updateServerUids(uidDoc);   // also refreshes what counts as pending

  std::set<String> browsable;
  if (haveState) {
    const char *fields[2] = {"notes", "meetings"};
    for (const char *field : fields)
      for (JsonObject it : state[field].as<JsonArray>())
        browsable.insert(String((const char *)(it["uid"] | "")));
  }

  std::vector<String> want;
  for (JsonObjectConst it : uidDoc["uids"].as<JsonArrayConst>()) {
    String uid = String((const char *)(it["uid"] | ""));
    const char *st = it["status"] | "";
    if (!uid.length()) continue;
    // "done" has text to fetch; "failed" is cached too, as a tombstone, so we
    // stop asking about a recording that is never going to produce one.
    if (strcmp(st, "done") != 0 && strcmp(st, "failed") != 0) continue;
    // Narrow to what this device can actually show BEFORE looking at the card.
    // This test is two comparisons against memory; the rev test below opens a
    // file and reads it, so anything discarded here is a read saved.
    if (!rec::isOnCard(uid) && !browsable.count(uid)) continue;
    // Fetch when we hold nothing, and ALSO when what we hold is a copy of an
    // older revision. The cache used to be keyed on the file merely existing,
    // which made it write-once: re-running the AI or correcting a note in the
    // dashboard never reached a device that had already synced it, and a note
    // deleted and then re-uploaded under the same uid showed "Deleted" forever.
    //
    // hasCachedNote() first: it is a stat, and it short-circuits the file read
    // for every uid we do not hold yet — which on a fresh card is all of them.
    int serverRev = it["rev"] | -1;
    if (rec::hasCachedNote(uid) && rec::cachedNoteRev(uid) == serverRev) continue;
    want.push_back(uid);
  }
  if (want.empty()) return 0;

  int got = 0, lastStep = -1;
  for (size_t i = 0; i < want.size(); i++) {
    int step = stepPct((uint32_t)i, (uint32_t)want.size());
    if (step != lastStep) {
      lastStep = step;
      ui::progress("Sync",
                   "Notes " + String((int)i + 1) + "/" + String((int)want.size()),
                   "downloading transcripts", step, String(), "please wait");
    }
    if (!net::fetchNote(want[i], noteDoc)) continue;
    // Store the rev the server reported WITH the text, not the one from the
    // uid list: they are read at different moments, and a note edited between
    // the two requests would otherwise be filed under a rev it is not.
    int rev = noteDoc["rev"] | -1;
    if (noteDoc["ready"].as<bool>()) {
      rec::writeCachedNote(want[i], (const char *)(noteDoc["title"] | "Note"),
                           (const char *)(noteDoc["category"] | ""),
                           (const char *)(noteDoc["cleaned_text"] | ""), rev);
      got++;
    } else if (strcmp((const char *)(noteDoc["status"] | ""), "failed") == 0) {
      rec::writeCachedNote(want[i], "Not transcribed", "",
                           "The backend could not process this recording.",
                           rev, /*failed=*/true);
    }
  }
  Serial.printf("[sync] %d transcript(s) downloaded of %u checked\n", got, (unsigned)want.size());
  return got;
}

// Menu -> Sync: connect Wi-Fi, upload recordings the server doesn't know about
// yet, pull down whatever it has finished transcribing, then refresh the counts.
// The backend's UID list is the source of truth — any local recording whose UID
// the server already knows is skipped.
//
// `automatic` is the idle-timer path: same work and same progress screens, but
// it never shows an error screen or a result banner, because nobody is looking.
static void doSync(bool automatic = false) {
  if (WiFi.status() != WL_CONNECTED) {
    ui::syncing("Connecting Wi-Fi...");
    if (!net::connectWiFi()) {
      if (automatic) { goHome(); return; }   // quiet failure: just go back to sleep
      screen = S_WIFI_FAIL;
      drawCurrent();
      return;
    }
  }

  // 1. Index the card, then ask the server what it already has. In this order,
  //    so the server's answer can be written back into manifests that exist.
  ui::syncing("Checking server...");
  rec::scan();
  DynamicJsonDocument uidDoc(4096);
  if (net::fetchUids(uidDoc)) rec::updateServerUids(uidDoc);

  // 2. Upload everything the server doesn't have, newest first (rec::scan
  //    sorts that way) so the note you just spoke comes back first.
  std::vector<String> pending;
  for (int i = 0; i < rec::count; i++)
    if (rec::isPending(rec::list[i])) pending.push_back(rec::list[i].uid);
  int alreadyKnown = 0;
  for (int i = 0; i < rec::count; i++)
    if (rec::isKnownToServer(rec::list[i])) alreadyKnown++;

  job.totalBytes = rec::pendingBytes();
  job.sentBytes = 0;
  job.baseBytes = 0;
  job.fileCount = (int)pending.size();
  job.lastStep = -1;
  Serial.printf("[sync] %d to upload (%u B), %d already on server\n",
                job.fileCount, (unsigned)job.totalBytes, alreadyKnown);

  int sent = 0, failed = 0;
  for (size_t i = 0; i < pending.size(); i++) {
    rec::Entry e;
    if (!rec::readManifest(pending[i], e)) {
      Serial.printf("[sync] manifest unreadable: %s\n", pending[i].c_str());
      failed++;
      continue;
    }
    job.fileIndex = (int)i + 1;
    job.fileSeconds = e.duration;
    job.fileMode = e.mode;
    job.baseBytes = job.sentBytes;
    drawUploadProgress(/*force=*/true);   // the "n/m" line changed: repaint once

    bool ok = net::uploadRecording("/rec/" + e.uid + ".wav", e.uid, e.mode, e.duration,
                                   e.epoch, uploadProgressCb);
    if (ok) {
      sent++;
      rec::markUploaded(e.uid);
      job.sentBytes = job.baseBytes + e.bytes;   // snap to exact, past rounding
    } else {
      failed++;   // leave sentBytes at whatever the server actually confirmed
    }
  }

  // 3. Refresh the browsable state, re-index the card, then pull down whatever
  //    the backend has finished. downloadTranscripts() re-fetches /device/uids
  //    itself, which is also what brings the pending set back up to date.
  ui::syncing("Checking for new transcripts");
  refreshState();
  rec::scan();
  int got = downloadTranscripts();
  Serial.printf("[sync] sent=%d failed=%d transcripts=%d state=%d\n",
                sent, failed, got, (int)haveState);

  if (!automatic) {
    bool ok = (failed == 0) && haveState;
    String detail;
    if (!haveState)   detail = "Backend unreachable";
    else if (failed)  detail = String(failed) + " upload(s) failed";
    else if (sent)    detail = String(sent) + " uploaded, " + got + " transcripts in";
    else if (got)     detail = String(got) + " new transcript(s)";
    else              detail = String(alreadyKnown) + " already synced";
    ui::syncResult(ok, detail);
    delay(2500);
    // The sync itself counts as activity: without this a long upload could end
    // past the idle window and the device would sleep the instant it finished.
    lastActivity = millis();
    autoSyncDone = false;
  }
  // WiFi stays connected — anything still transcribing is caught by the
  // pre-sleep check before the device nods off.
  goHome();
}

// Menu -> Config -> B: open the captive-portal hotspot. Blocking (up to 5 min);
// this is the path that changes Wi-Fi, backend URL and pairing token.
static void startHotspot() {
  ui::hotspot(SETUP_AP_SSID, SETUP_AP_PASSWORD);
  bool ok = net::startPortal();
  // After the portal, drop the AP and try to connect so we can refresh state.
  WiFi.softAPdisconnect(true);
  WiFi.mode(WIFI_STA);
  if (WiFi.status() != WL_CONNECTED) {
    for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) delay(250);  // <=10s
  }
  if (WiFi.status() == WL_CONNECTED) {
    net::syncClock();
    refreshState();
  }
  ui::syncResult(ok && WiFi.status() == WL_CONNECTED,
                 ok ? (WiFi.status() == WL_CONNECTED ? "Settings saved" : "Saved, Wi-Fi down")
                    : "Portal cancelled");
  delay(2500);
  // WiFi stays connected — user asked for it
  goHome();
}

static void openDetail() {
  const char *field = (screen == S_MEETINGS) ? "meetings" : "notes";
  JsonArray arr = state[field].as<JsonArray>();
  if (sel < 0 || sel >= (int)arr.size()) return;
  detailUid = (const char *)arr[sel]["uid"];
  lastListScreen = screen;

  // Cached by the last sync, so opening a note needs no Wi-Fi and no wait.
  if (rec::readCachedNote(detailUid, noteDoc)) {
    detailTitle = (const char *)(noteDoc["title"] | "Note");
    detailBody = (const char *)(noteDoc["body"] | "");
    detailPage = 0;
    screen = S_DETAIL;
    drawCurrent();
    return;
  }

  toast("Loading");
  if (net::fetchNote(detailUid, noteDoc)) {
    if (noteDoc["ready"].as<bool>()) {
      detailTitle = (const char *)(noteDoc["title"] | "Note");
      detailBody = (const char *)(noteDoc["cleaned_text"] | "");
      // Opened it once, keep it: the next read is offline and instant. The rev
      // goes in too, so a later sync can tell whether this copy is still
      // current rather than trusting it forever.
      rec::writeCachedNote(detailUid, detailTitle,
                           (const char *)(noteDoc["category"] | ""), detailBody,
                           noteDoc["rev"] | -1);
    } else {
      // Not transcribed yet — still open the detail so the user sees progress
      detailTitle = "Processing...";
      detailBody = "Transcription in progress.\n\nCheck back later.";
    }
    detailPage = 0;
    screen = S_DETAIL;
  } else {
    toast("Network error"); delay(1000); screen = lastListScreen;
  }
  drawCurrent();
}

// Raw pin read, used to swallow a held button after blocking playback.
static bool buttonBDown() {
  return digitalRead(BTN_B_PIN) == (BTN_B_ACTIVE_LOW ? LOW : HIGH);
}

// The recording currently playing, so the control callback can redraw it.
static const rec::Entry *playingEntry = nullptr;

// Polled by audio::play() between buffers. A = louder, B = quieter, B held =
// stop. The callback changes the volume and redraws itself, so the level on
// screen is always the one now in effect.
static audio::PlayAction playControl() {
  switch (buttons.poll()) {
    case BTN_A_SHORT:
    case BTN_A_LONG:
      if (audio::volumeUp() && playingEntry)
        ui::playing(*playingEntry, audio::getVolume(), AUDIO_VOLUME_MAX);
      break;
    case BTN_B_SHORT:
      if (audio::volumeDown() && playingEntry)
        ui::playing(*playingEntry, audio::getVolume(), AUDIO_VOLUME_MAX);
      break;
    case BTN_B_LONG:
      return audio::PLAY_STOP;
    default:
      break;
  }
  return audio::PLAY_CONTINUE;
}

// Recordings -> B short: play the highlighted recording through the speaker.
// Playback ends by running out of audio or by a long B; either way we land
// back on the Recordings list.
static void playSelected() {
  if (rec::count == 0) return;
  const rec::Entry &e = rec::list[constrain(recSel, 0, rec::count - 1)];
  if (!rec::hasAudio(e)) {
    ui::syncResult(false, "Recording has no audio");
    delay(2000);
    drawCurrent();
    return;
  }
  playingEntry = &e;
  ui::playing(e, audio::getVolume(), AUDIO_VOLUME_MAX);
  audio::play(("/rec/" + e.uid + ".wav").c_str(), playControl);
  playingEntry = nullptr;
  audio::saveVolume();       // remember wherever the user left the level
  // If playback was stopped with a long press, B is still held. Wait it out so
  // the release isn't picked up as a fresh press that replays the recording.
  while (buttonBDown()) delay(10);
  lastActivity = millis();
  screen = S_RECORDINGS;
  drawCurrent();
}

// Menu -> B short: open whatever is highlighted.
static void activateMenu() {
  Serial.printf("[nav] activate menu item %d (%s)\n", menuSel, kMenuNames[menuSel]);
  sel = 0;
  switch (menuSel) {
    case M_HOME:     goHome(); break;
    case M_TODOS:    screen = S_TODOS;    drawCurrent(); break;
    case M_NOTES:    screen = S_NOTES;    drawCurrent(); break;
    case M_MEETINGS: screen = S_MEETINGS; drawCurrent(); break;
    case M_RECORDINGS: rec::scan(); recSel = 0; screen = S_RECORDINGS; drawCurrent(); break;
    case M_SYNC:     doSync(); break;
    case M_CONFIG:   screen = S_CONFIG;   drawCurrent(); break;
    default:         goHome(); break;
  }
}

// --------------------------------------------------------------- lifecycle ---
void setup() {
  Serial.begin(115200);
  bootCount++;

  // Deep sleep is a chip reset, so setup() runs on every wake. Knowing which
  // kind of start this is lets the display skip work the panel doesn't need
  // (see ui::begin) — the difference between waking to one refresh and waking
  // to a burst of full-screen flashes.
  const bool afterWake = (esp_sleep_get_wakeup_cause() != ESP_SLEEP_WAKEUP_UNDEFINED);

  // Power the board rails BEFORE touching any peripheral. On this board the EPD
  // and audio power enables are active-LOW and the battery-sense rail is
  // active-HIGH (see board_pins.h / Waveshare board_power_bsp). Getting this
  // wrong leaves the panel/codec unpowered -> blank screen + I2C failures.
  pinMode(VBAT_PWR_EN, OUTPUT);  digitalWrite(VBAT_PWR_EN, VBAT_PWR_ON);
  pinMode(EPD_PWR_EN, OUTPUT);   digitalWrite(EPD_PWR_EN, EPD_PWR_ON);
  pinMode(AUDIO_PWR_EN, OUTPUT); digitalWrite(AUDIO_PWR_EN, AUDIO_PWR_ON);
  delay(100);                    // let the rails settle before init

  ui::begin();
  // Cold boot gets exactly one full-refresh splash, which is also what seeds
  // the panel. A wake gets nothing at all here: the panel is still showing the
  // sleep screen, and the next thing drawn is Home. Every intermediate status
  // below is a partial refresh, so a start is one clean transition rather than
  // the four full-screen flashes this used to do.
  if (!afterWake) ui::splash();

  // maxOpenFiles: the index and the recorder each need a handle, and the
  // default of 5 leaves no headroom — see the file-handle note in recordings.h.
  if (!SD_MMC.setPins(SD_CLK, SD_CMD, SD_D0) ||
      !SD_MMC.begin("/sdcard", /*mode1bit=*/true, /*format_if_mountfail=*/false,
                    BOARD_MAX_SDMMC_FREQ, /*maxOpenFiles=*/10)) {
    Serial.println("[sd] mount FAILED");
    ui::boot("Insert microSD");   // recording needs the card
  } else {
    // The one FAT walk we pay for: sampled here and then kept current
    // arithmetically, because it is far too slow to repeat on a Home redraw.
    rec::sampleCardUsage();
    Serial.printf("[sd] mounted, %llu MB total / %llu MB used (%d%%)\n",
                  rec::cardTotal / (1024ULL * 1024), rec::cardUsed / (1024ULL * 1024),
                  rec::usedPercent());
    rec::scan();
  }
  Serial.printf("[mem] psram=%u bytes free, heap=%u bytes free\n",
                (unsigned)ESP.getFreePsram(), (unsigned)ESP.getFreeHeap());
  audio::begin();

  // Recovery: hold Button B (PWR) during power-on to open Wi-Fi config.
  // NOTE: must NOT use Button A here — A is BOOT/GPIO0, a boot strap;
  // holding it at reset puts the ESP32-S3 in USB download mode and the app
  // never runs. GPIO18 (PWR) is not a strap, so it's safe to sample at boot.
  //
  // ...but ONLY on a cold boot. B is what wakes the device from deep sleep, so
  // after a wake B is held by definition — this check used to fire on every
  // wake and drop the user into the Wi-Fi config screen instead of Home.
  buttons.begin();
  pinMode(BTN_B_PIN, BTN_B_ACTIVE_LOW ? INPUT_PULLUP : INPUT_PULLDOWN);
  bool forceSetup = !afterWake && buttonBDown();

  // Load config from NVS. No Wi-Fi connection attempt — the device is
  // offline-first. Wi-Fi is only brought up on explicit user request
  // (Sync or Config → hotspot).
  net::begin();

  if (forceSetup) {
    screen = S_CONFIG;
    drawCurrent();
  } else {
    screen = S_HOME;
    drawHome(battPercent());
  }

  // The press that got us here — the wake press, or B held for the recovery
  // hook — is spent. Without this the first poll() in loop() sees a fresh press
  // edge and dispatches it: on Home a wake tap started a Quick Note and a wake
  // press held past BTN_LONGPRESS_MS started a Meeting, and on the Config
  // screen the release of the recovery hold opened the setup hotspot.
  //
  // Read last, not right after buttons.begin(): a thumb resting on B through
  // the SD mount and the first draw is the ordinary case on a wake, and this
  // way that hold is consumed too.
  buttons.consumeB();
  lastActivity = millis();
}

void loop() {
  // While recording: only drain audio to SD. The screen is static (drawn once
  // by startRecording()) so the loop stays free to catch the stop press.
  if (screen == S_RECORDING) {
    recorder.pump();                           // self-guards while paused
    // A paused recording is still S_RECORDING, which is exactly what the sleep
    // gate at the bottom of loop() excludes — so a device paused and pocketed
    // would sit awake forever holding a WAV whose header is still unpatched.
    // This is the backstop: finalize and save, exactly as if Stop were pressed.
    if (recorder.pausedMs() >= REC_PAUSE_MAX_MS) {
      Serial.println("[audio] paused too long, finalizing");
      stopRecording();
    }
    else if (battPercent() <= 5) stopRecording();  // FR-P2: low battery
  }

#if BTN_DEBUG
  {
    // Raw levels straight from the pins (no debounce). Both buttons are
    // active-LOW (board_pins.h, verified on hardware), so pressing either one
    // flips its line 1->0.
    static uint32_t dbgT = 0;
    if (millis() - dbgT > 500) {
      dbgT = millis();
      Serial.printf("[raw] A/gpio%d=%d  B/gpio%d=%d\n",
                    BTN_A_PIN, digitalRead(BTN_A_PIN),
                    BTN_B_PIN, digitalRead(BTN_B_PIN));
    }
  }
#endif

  BtnEvent e = buttons.poll();
  if (e != BTN_NONE) {
    // Diagnostic: watch on the serial monitor to confirm A/B events fire.
    // e: 1=A_SHORT 2=A_LONG 3=B_SHORT 4=B_LONG 5=B_DOUBLE ; screen 0=Home.
    Serial.printf("[btn] e=%d screen=%d\n", (int)e, (int)screen);
    lastActivity = millis();
    autoSyncDone = false;   // a new idle period earns a new automatic sync
  }

  switch (e) {
    case BTN_B_SHORT:
      // B is the "act on it" button. Recordings can ONLY be started from Home.
      if (screen == S_RECORDING) stopRecording();
      else if (screen == S_HOME) startRecording("quicknote");
      else if (screen == S_CONSENT) goHome();          // decline: no recording
      else if (screen == S_MENU) activateMenu();
      else if (screen == S_RECORDINGS) playSelected();
      else if (screen == S_NOTES || screen == S_MEETINGS) openDetail();
      else if (screen == S_DETAIL) { String p = "/rec/" + detailUid + ".wav"; if (SD_MMC.exists(p)) audio::play(p.c_str(), playControl); }
      else if (screen == S_CONFIG) startHotspot();
      break;
    case BTN_B_LONG:
      // On Home a long B asks for a meeting; everywhere else it is the
      // universal "back to Home" — which on the consent screen means decline.
      //
      // The consent screen is drawn while B is STILL HELD: buttons.h fires the
      // long at the 1.5s mark rather than on release. That is only safe because
      // the release of a press that already fired long is swallowed
      // (buttons.h). If that ever changes, this release lands on S_CONSENT as a
      // B-short and cancels the meeting the user just asked for, every time.
      if (screen == S_RECORDING) stopRecording();
      else if (screen == S_HOME) { screen = S_CONSENT; drawCurrent(); }
      else goHome();
      break;
    case BTN_A_SHORT:
      // A is the "move the highlight" button: it opens the Menu from anywhere
      // that isn't already a list, and steps the selection inside menus/lists.
      if (screen == S_RECORDING) togglePause();               // pause / resume
      else if (screen == S_CONSENT) startRecording("meeting"); // consent given
      else if (screen == S_MENU) { menuSel = (menuSel + 1) % M_COUNT; drawCurrent(); }
      else if (screen == S_RECORDINGS) {
        recSel = (rec::count > 0) ? (recSel + 1) % rec::count : 0;   // wraps to the top
        drawCurrent();
      }
      else if (screen == S_DETAIL) { detailPage++; drawCurrent(); }
      else if (screen == S_NOTES || screen == S_MEETINGS) {
        int n = min(12, (int)state[screen == S_NOTES ? "notes" : "meetings"].as<JsonArray>().size());
        sel = (n > 0) ? (sel + 1) % n : 0;   // wrap, so A alone reaches every row
        drawCurrent();
      }
      else if (screen == S_WIFI_FAIL) { screen = S_CONFIG; drawCurrent(); }
      else openMenu();                                        // Home, To-dos, Config
      break;
    case BTN_A_LONG:
      // Long A: delete highlighted recording (Recordings), back from
      // detail to list, or open the Menu everywhere else.
      //
      // Recording: inert. Only a SHORT A pauses — a long A fires mid-hold, so
      // making it pause too would hand out pauses nobody asked for.
      // Consent: confirms, same as a short A. A long press never also produces
      // a short one, so without this arm a user who holds A on the prompt would
      // fall through to openMenu() and get the Menu instead of their meeting.
      if (screen == S_RECORDING) break;
      else if (screen == S_CONSENT) startRecording("meeting");
      else if (screen == S_RECORDINGS && rec::count > 0) {
        const rec::Entry &e = rec::list[constrain(recSel, 0, rec::count - 1)];
        if (rec::deleteRecording(e.uid)) {
          recSel = (rec::count > 0) ? min(recSel, rec::count - 1) : 0;
        }
        drawCurrent();
      }
      else if (screen == S_DETAIL) { screen = lastListScreen; drawCurrent(); }
      else openMenu();
      break;
    case BTN_B_DOUBLE:  // no longer used — Sync lives in the Menu
    default: break;
  }

  // Idle -> automatic sync. Runs before the sleep timer so the common case is
  // that everything is already uploaded and every transcript already on the
  // card by the time you next pick the device up. At most once per idle period,
  // and only when there is genuine work and the battery can afford the radio —
  // the device stays offline-first everywhere else.
  if (AUTO_SYNC_IDLE_MS && screen == S_HOME && !autoSyncDone &&
      millis() - lastActivity > AUTO_SYNC_IDLE_MS) {
    autoSyncDone = true;
    bool work = rec::pendingCount() > 0 || rec::awaitingTranscript() > 0;
    bool afford = battPercent() >= AUTO_SYNC_MIN_BATT;
    if (work && afford && net::hasWiFiCredentials()) {
      Serial.println("[sync] automatic sync on idle");
      doSync(/*automatic=*/true);
    } else {
      Serial.printf("[sync] auto-sync skipped (work=%d batt=%d creds=%d)\n",
                    (int)work, battPercent(), (int)net::hasWiFiCredentials());
    }
  }

  // The board has no VBUS sense GPIO. This detects USB host frames,
  // including when no serial terminal is open.
  const bool usbHostConnected = usb_serial_jtag_is_connected();
  if (usbHostConnected != usbHostWasConnected) {
    usbHostWasConnected = usbHostConnected;
    Serial.printf("[power] USB host %s\n", usbHostConnected ? "connected" : "disconnected");
    if (!usbHostConnected) lastActivity = millis();
  }
  if (usbHostConnected && screen == S_HOME && millis() - lastBatteryCheck >= USB_BATTERY_REFRESH_MS) {
    lastBatteryCheck = millis();
    const int batteryPct = battPercent();
#if BTN_DEBUG
    Serial.printf("[power] battery sample: %d%%\n", batteryPct);
#endif
    // An e-paper refresh takes time. Repaint only when the reading changes.
    if (batteryPct != displayedBatteryPct) drawHome(batteryPct);
  }

  // Idle -> deep sleep; Button B wakes. Before sleeping, check whether the
  // backend has finished transcribing any recordings — if WiFi is still connected
  // from a recent sync and new results are ready, download them and stay awake.
  if (!usbHostConnected && IDLE_SLEEP_MS && screen != S_RECORDING &&
      millis() - lastActivity > IDLE_SLEEP_MS) {
    if (WiFi.status() == WL_CONNECTED) {
      if (net::fetchState(state)) {
        haveState = true;
        // Pull them onto the card rather than just noticing the count changed:
        // this is the moment the transcripts actually become readable offline.
        if (downloadTranscripts() > 0) {
          lastActivity = millis();   // stay awake another cycle
          drawCurrent();             // also clears the download progress screen
          delay(5);
          return;                    // skip sleep
        }
      }
    }
    // Nothing new (or no WiFi) — go to sleep
    ui::sleeping();
    ui::hibernate();
    SD_MMC.end();
    esp_sleep_enable_ext1_wakeup(1ULL << BTN_B_PIN,
                                 BTN_B_ACTIVE_LOW ? ESP_EXT1_WAKEUP_ANY_LOW : ESP_EXT1_WAKEUP_ANY_HIGH);
    esp_deep_sleep_start();
  }
  delay(5);
}
