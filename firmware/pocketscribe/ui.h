// ui.h — e-paper rendering (GxEPD2) for the PocketScribe screens.
//
// Panel: Waveshare 1.54" 200x200 B/W (SSD1681) -> GxEPD2_154_D67.
// Uses full refresh on screen changes and partial refresh for lists/menus to
// avoid full-screen flashing (PRD FR-D7).
#pragma once
#include <Arduino.h>
#include <SPI.h>
#include <WiFi.h>            // configScreen() shows the joined SSID
#include <GxEPD2_BW.h>       // https://github.com/ZinggJM/GxEPD2
#include "board_pins.h"
#include "config.h"
#include "recordings.h"

namespace ui {

GxEPD2_BW<GxEPD2_154_D67, GxEPD2_154_D67::HEIGHT>
    display(GxEPD2_154_D67(EPD_CS, EPD_DC, EPD_RST, EPD_BUSY));

// Start high so the very first draw is a full refresh that seeds the panel.
static int partialCount = EPD_PARTIAL_MAX;

// Choose partial vs full window before a page loop. Full refresh is slow (~2s)
// and flashes; use it only to seed the first frame and periodically (every
// EPD_PARTIAL_MAX draws) to clear ghosting. Everything else is a partial
// refresh — fast, no flash — so screen changes feel responsive.
static void beginWindow(bool forceFull) {
  if (forceFull || partialCount >= EPD_PARTIAL_MAX) {
    display.setFullWindow();
    partialCount = 0;
  } else {
    display.setPartialWindow(0, 0, 200, 200);
    partialCount++;
  }
}

static void begin() {
  // Panel power is enabled in setup() (EPD rail is active-LOW on this board).
  // Here we only wire SPI + the display driver.
  //
  // Drive CS as a plain GPIO owned by GxEPD2. Passing EPD_CS as the SPI SS pin
  // makes the Arduino-ESP32 3.x SPI peripheral claim it, after which GxEPD2's
  // manual digitalWrite(CS) is rejected ("IO xx is not set as GPIO") and the
  // panel never latches data -> blank screen. So begin SPI with SS = -1.
  // Claim RST and DC as GPIOs too. GxEPD2 digitalWrite()s them inside init()
  // before anything has configured them, which the Arduino-ESP32 3.x HAL
  // rejects with "IO 9 / IO 10 is not set as GPIO" on every boot.
  pinMode(EPD_CS, OUTPUT);
  digitalWrite(EPD_CS, HIGH);
  pinMode(EPD_RST, OUTPUT);
  digitalWrite(EPD_RST, HIGH);
  pinMode(EPD_DC, OUTPUT);
  digitalWrite(EPD_DC, HIGH);
  SPI.begin(EPD_SCK, -1, EPD_MOSI, -1);
  // initial=false on BOTH paths. With initial=true GxEPD2 blanks the panel
  // inside init() — a full refresh (~1.8s of flashing) whose only content is
  // white, immediately overdrawn by the splash's own full refresh. Cold boot
  // is seeded by splash() instead, which is a full refresh with something on
  // it; a wake keeps the sleep image until Home replaces it. One flash each.
  display.init(115200, /*initial=*/false);
  display.setRotation(0);
  display.setTextColor(GxEPD_BLACK);
}

// Park the panel in its low-power state. Doing this before deep sleep leaves a
// clean controller state, so the next wake doesn't need a de-ghosting full
// refresh to look right.
static void hibernate() { display.hibernate(); }

// --- text helpers ------------------------------------------------------------
static int textWidth(const String &s, int size) { return s.length() * 6 * size; }

static void centerText(const String &s, int y, int size) {
  display.setTextSize(size);
  display.setCursor(max(0, (200 - textWidth(s, size)) / 2), y);
  display.print(s);
}

static void rightText(const String &s, int rightX, int y, int size) {
  display.setTextSize(size);
  display.setCursor(max(0, rightX - textWidth(s, size)), y);
  display.print(s);
}

// Pick the window of `window` entries to show for a revolving list, keeping the
// selection in the middle so items scroll into view as you step through and the
// list wraps around at the end. Returns the index of the first visible row.
static int revolveFirst(int n, int sel, int window) {
  if (n <= window) return 0;                     // everything fits: no revolving
  return ((sel - window / 2) % n + n) % n;
}

// --- low-level helpers -------------------------------------------------------
static void header(const char *title) {
  display.setTextSize(2);
  display.setCursor(4, 4);
  display.print(title);
  display.drawFastHLine(0, 24, 200, GxEPD_BLACK);
}

// Draw a titled screen with up to `n` body lines (small font).
// forceFull defaults FALSE: section/list changes use a fast partial refresh
// (~0.5s) so the loop isn't blocked ~1.8s per nav (a full refresh starves
// button polling — taps during it are lost). beginWindow() still forces a full
// refresh on the first draw and every EPD_PARTIAL_MAX draws to clear ghosting.
// Pass forceFull=true only for screens that must render crisply every time
// (boot, recording, hotspot).
static void screen(const char *title, const String *lines, int n,
                   const char *footer = nullptr, bool forceFull = false) {
  beginWindow(forceFull);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    header(title);
    display.setTextSize(1);
    int y = 32;
    for (int i = 0; i < n && y < 184; i++) {
      display.setCursor(4, y);
      display.print(lines[i].substring(0, 32));  // ~32 chars fit at size 1
      y += 12;
    }
    if (footer) {
      display.drawFastHLine(0, 186, 200, GxEPD_BLACK);
      display.setCursor(4, 190);
      display.print(footer);
    }
  } while (display.nextPage());
}

// Circular "sync" glyph: a broken ring with two arrow heads.
// Two half-circle arcs chasing each other, each ending in an arrowhead — the
// usual "refresh" mark. Built from half-circles rather than a broken full ring
// because the ends then land exactly on the horizontal, which is where the
// arrowheads can sit square instead of guessing at a tangent.
static void syncGlyph(int cx, int cy, int r) {
  for (int t = 0; t < 3; t++) {
    display.drawCircleHelper(cx, cy, r - t, 1 | 2, GxEPD_BLACK);   // top arc
    display.drawCircleHelper(cx, cy, r - t, 4 | 8, GxEPD_BLACK);   // bottom arc
  }
  // Clip the arcs back from the horizontal FIRST, so the heads drawn next read
  // as the ends of the strokes rather than lumps stuck onto a closed ring.
  display.fillRect(cx + r - 8, cy - 3, 12, 7, GxEPD_WHITE);
  display.fillRect(cx - r - 4, cy - 3, 12, 7, GxEPD_WHITE);
  // Head on the right end of the top arc, pointing down into the turn...
  display.fillTriangle(cx + r - 6, cy - 4, cx + r + 4, cy - 4, cx + r - 1, cy + 8, GxEPD_BLACK);
  // ...and on the left end of the bottom arc, pointing back up.
  display.fillTriangle(cx - r - 4, cy + 4, cx - r + 6, cy + 4, cx - r + 1, cy - 8, GxEPD_BLACK);
}

// --- icons -------------------------------------------------------------------
// Battery outline with a proportional fill and a contact nub. 29x14 including
// the nub, so it sits next to size-2 text without crowding it.
static void batteryIcon(int x, int y, int pct, uint16_t fg = GxEPD_BLACK) {
  display.drawRect(x, y, 26, 14, fg);
  display.fillRect(x + 26, y + 4, 3, 6, fg);
  int w = constrain(pct, 0, 100) * 22 / 100;
  if (w > 0) display.fillRect(x + 2, y + 2, w, 10, fg);
}

// Three rising signal bars: filled when associated, hollow + struck through
// when not, so "no Wi-Fi" reads at a glance without any text. 16x14.
static void wifiIcon(int x, int y, bool on, uint16_t fg = GxEPD_BLACK) {
  for (int i = 0; i < 3; i++) {
    int h = 5 + i * 4;
    if (on) display.fillRect(x + i * 6, y + 14 - h, 4, h, fg);
    else    display.drawRect(x + i * 6, y + 14 - h, 4, h, fg);
  }
  if (!on) display.drawLine(x - 2, y + 15, x + 18, y - 1, fg);
}

// Crescent moon: a disc with a second, offset disc punched out of it.
static void moonIcon(int cx, int cy, int r) {
  display.fillCircle(cx, cy, r, GxEPD_BLACK);
  display.fillCircle(cx + r / 2, cy - r / 3, r, GxEPD_WHITE);
}

// Speaker cone plus two sound waves. drawCircleHelper's corner mask 1|8 is the
// right-hand half of a circle, which is exactly a wave radiating rightwards.
static void speakerIcon(int x, int y) {
  display.fillRect(x, y + 8, 6, 10, GxEPD_BLACK);
  display.fillTriangle(x + 6, y + 13, x + 16, y, x + 16, y + 26, GxEPD_BLACK);
  for (int r = 8; r <= 16; r += 8)
    display.drawCircleHelper(x + 16, y + 13, r, 1 | 8, GxEPD_BLACK);
}

// --- boxed-panel primitives --------------------------------------------------
// The house style is high contrast and fenced: labels are filled "chips" with
// the text knocked out white, values are large and undecorated, and zones are
// separated by rules rather than whitespace. On a 1-bit panel with no greys and
// no anti-aliasing that is what stays readable at arm's length.
static int chipWidth(const char *label) { return textWidth(label, 1) + 8; }

// Returns its width so the caller can place the value straight after it.
static int chip(int x, int y, const char *label) {
  int w = chipWidth(label);
  display.fillRoundRect(x, y, w, 12, 3, GxEPD_BLACK);
  display.setTextColor(GxEPD_WHITE);
  display.setTextSize(1);
  display.setCursor(x + 4, y + 3);
  display.print(label);
  display.setTextColor(GxEPD_BLACK);
  return w;
}

// Outlined bar with a proportional fill, inset by 2px so the fill never touches
// the outline and a low percentage still reads as "started".
static void gauge(int x, int y, int w, int h, int pct) {
  display.drawRect(x, y, w, h, GxEPD_BLACK);
  int fill = (w - 4) * constrain(pct, 0, 100) / 100;
  if (fill > 0) display.fillRect(x + 2, y + 2, fill, h - 4, GxEPD_BLACK);
}

// The double rule that fences one zone off from the next.
static void zoneRule(int y) { display.drawFastHLine(4, y, 192, GxEPD_BLACK); }

// The brand mark: a microphone knocked out of a filled badge. Drawn from
// primitives rather than stored as a bitmap, so it scales to whatever size the
// screen has room for and costs no flash.
static void logo(int cx, int cy, int s) {
  display.fillRoundRect(cx - s, cy - s, 2 * s, 2 * s, s / 3, GxEPD_BLACK);
  const int cw = s / 2;            // capsule width
  const int ch = s;                // capsule height
  display.fillRoundRect(cx - cw / 2, cy - ch * 3 / 4, cw, ch, cw / 2, GxEPD_WHITE);
  // cradle: the bottom half of a couple of circles, drawn under the capsule
  for (int t = 0; t < 3; t++)
    display.drawCircleHelper(cx, cy - ch / 4, cw / 2 + 5 + t, 4 | 8, GxEPD_WHITE);
  display.fillRect(cx - 1, cy + ch / 4, 3, s / 3, GxEPD_WHITE);                 // stem
  display.fillRect(cx - cw / 2, cy + ch / 4 + s / 3, cw, 3, GxEPD_WHITE);       // base
}

// A key badge, e.g. [B], used by the Home navigation legend. 16x14.
static void keyBadge(int x, int y, const char *label) {
  display.fillRoundRect(x, y, 16, 14, 3, GxEPD_BLACK);
  display.setTextColor(GxEPD_WHITE);
  display.setTextSize(1);
  display.setCursor(x + 6 - (int)(strlen(label) - 1) * 3, y + 4);
  display.print(label);
  display.setTextColor(GxEPD_BLACK);
}

// --- screens -----------------------------------------------------------------
// Boot / transient status. Deliberately a PARTIAL refresh: setup() shows several
// of these in a row ("Starting", "Connecting Wi-Fi", ...) and a full refresh per
// message is what made every power-on and every wake flash repeatedly. The
// first draw after init is still a full refresh (see beginWindow), so the panel
// is seeded once and the rest just update in place.
static void boot(const char *msg) {
  String l[1] = {String(msg)};
  screen("AI PocketScribe", l, 1, FW_VERSION, /*forceFull=*/false);
}

// The one full-refresh screen at cold boot: seeds the panel cleanly, and is the
// only place the brand mark gets a whole screen to itself.
static void splash() {
  beginWindow(/*forceFull=*/true);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    display.drawRoundRect(0, 0, 200, 200, 8, GxEPD_BLACK);
    display.drawRoundRect(1, 1, 198, 198, 7, GxEPD_BLACK);
    logo(100, 72, 34);
    centerText("AI SCRIBE", 126, 3);
    display.drawFastHLine(30, 158, 140, GxEPD_BLACK);
    centerText(String("POCKETSCRIBE ") + FW_VERSION, 168, 1);
  } while (display.nextPage());
}

// Shown for a moment before deep sleep so the panel's persistent image says
// "asleep, press B" rather than leaving whatever screen happened to be up.
static void sleeping() {
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    moonIcon(104, 74, 30);
    display.setTextSize(1);
    display.setCursor(140, 44); display.print("z");
    display.setTextSize(2);
    display.setCursor(148, 24); display.print("z");
    display.setTextSize(3);
    display.setCursor(120, 34); display.print("Z");
    centerText("Sleeping", 132, 2);
    display.drawFastHLine(30, 156, 140, GxEPD_BLACK);
    centerText("press B to wake", 166, 1);
  } while (display.nextPage());
}

static void setup(const char *apSsid, const char *apPass) {
  String l[5] = {
    "Wi-Fi setup needed.",
    "1. Join Wi-Fi:",
    String("   ") + apSsid,
    String("   pass ") + apPass,
    "2. Open the page,",
  };
  screen("Setup", l, 5, "then enter your Wi-Fi");
}

// Home/status (FR-D1). Boxed panels on the 200x200 panel, top to bottom:
//
//   1. title band ......... brand + battery
//   2. clock .............. time, date, weekday — the screen you glance at
//   3. library ............ NOTES / TODO, what the backend holds for you
//   4. pipeline ........... QUEUE / WAIT, what is still in flight
//   5. storage ............ card used, and how much more you can record
//   6. status ............. Wi-Fi + when the backend was last heard from
//   7. control band ....... the two buttons, always on screen
//
// The four counters are deliberately the four states a recording can be in, so
// QUEUE + WAIT is exactly "how much is still on its way" — the question the
// old "TO PROCESS" number was trying and failing to answer.
struct HomeInfo {
  int notes = 0;              // notes + meetings the backend holds
  int todos = 0;              // open to-dos
  int queued = 0;             // on the card, not yet uploaded
  int waiting = 0;            // uploaded, transcript not back yet
  int onDevice = 0;           // recordings on the card, synced or not
  int storagePct = 0;
  uint32_t recSecondsLeft = 0;
  String clock;               // empty = the clock has never been set
  String date, weekday;
  String lastSync;
  int battPct = 0;
  bool wifi = false;
};

static void home(const HomeInfo &h) {
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    display.drawRoundRect(0, 0, 200, 200, 8, GxEPD_BLACK);
    display.drawRoundRect(1, 1, 198, 198, 7, GxEPD_BLACK);

    // --- 1. title band ----------------------------------------------------
    display.fillRoundRect(4, 4, 192, 20, 4, GxEPD_BLACK);
    display.setTextColor(GxEPD_WHITE);
    display.setTextSize(2);
    display.setCursor(10, 7);
    display.print("AI SCRIBE");
    display.setTextSize(1);
    rightText(String(h.battPct) + "%", 158, 11, 1);
    batteryIcon(162, 7, h.battPct, GxEPD_WHITE);
    display.setTextColor(GxEPD_BLACK);

    // --- 2. clock ---------------------------------------------------------
    // Big enough to read across a desk. "--:--" rather than a plausible-looking
    // wrong time when NTP has never landed: the device genuinely does not know.
    display.setTextSize(3);
    display.setCursor(8, 32);
    display.print(h.clock.length() ? h.clock : String("--:--"));

    chip(106, 30, "DATE");
    display.setTextSize(1);
    display.setCursor(142, 33);
    display.print(h.date.length() ? h.date : String("--/--"));

    // Second row of the right column: weekday chip, then how many recordings
    // are on the card. A placeholder chip keeps the column aligned when the
    // clock has never been set, rather than leaving the value floating.
    chip(106, 48, h.weekday.length() ? h.weekday.c_str() : "---");
    display.setTextSize(1);
    display.setCursor(138, 51);
    display.print(String(h.onDevice) + " REC");
    zoneRule(70);

    // --- 3. library / 4. pipeline ----------------------------------------
    struct { int x, y; const char *label; int value; } cells[4] = {
      {  8, 74, "NOTES", h.notes   },
      {106, 74, "TODO",  h.todos   },
      {  8, 94, "QUEUE", h.queued  },
      {106, 94, "WAIT",  h.waiting },
    };
    for (const auto &c : cells) {
      chip(c.x, c.y + 2, c.label);
      display.setTextSize(2);
      display.setCursor(c.x + chipWidth(c.label) + 6, c.y);
      display.print(c.value);
    }
    display.drawFastVLine(100, 74, 36, GxEPD_BLACK);
    zoneRule(114);

    // --- 5. storage -------------------------------------------------------
    // The percentage is the honest measure of the card; the time is the one you
    // can act on, because it says how much more you are able to record.
    chip(8, 119, "SD");
    gauge(34, 118, 108, 14, h.storagePct);
    display.setTextSize(1);
    display.setCursor(148, 122);
    display.printf("%d%%", h.storagePct);
    display.setCursor(8, 138);
    display.print(h.recSecondsLeft ? rec::spaceText(h.recSecondsLeft) + " of recording left"
                                   : String("card full"));
    zoneRule(150);

    // --- 6. status --------------------------------------------------------
    wifiIcon(8, 156, h.wifi);
    display.setTextSize(1);
    display.setCursor(32, 160);
    if (h.lastSync.length()) {
      // "2026-08-03T22:06" -> "SYNCED 08-03 22:06"
      String ls = h.lastSync.substring(0, 16);
      ls.replace('T', ' ');
      display.print("SYNCED " + ls.substring(5));
    } else {
      display.print("NEVER SYNCED");
    }

    // --- 7. control band --------------------------------------------------
    display.fillRoundRect(4, 176, 192, 18, 4, GxEPD_BLACK);
    display.setTextColor(GxEPD_WHITE);
    centerText("B note  Bhold meet  A menu", 182, 1);
    display.setTextColor(GxEPD_BLACK);
  } while (display.nextPage());
}

// Navigation menu: a revolving list of destination buttons at double the old
// text size, centred. Only MENU_WINDOW entries are on screen at once and the
// selection is held in the middle row, so items scroll into view as Button A
// steps through and the list wraps from the last entry back to the first.
static void menu(const char *const *items, int n, int sel) {
  const int rowH = 29, rowGap = 3, top = 30;
  int visible = min(n, (int)MENU_WINDOW);
  int first = revolveFirst(n, sel, MENU_WINDOW);

  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    centerText("MENU", 2, 3);
    display.drawFastHLine(0, 28, 200, GxEPD_BLACK);

    for (int k = 0; k < visible; k++) {
      int idx = (first + k) % n;
      int y = top + k * (rowH + rowGap);
      bool on = (idx == sel);
      if (on) {
        display.fillRoundRect(2, y, 196, rowH, 6, GxEPD_BLACK);
        display.setTextColor(GxEPD_WHITE);
      } else {
        display.drawRoundRect(2, y, 196, rowH, 6, GxEPD_BLACK);
      }
      // size 2 == 12x16 px per char; centre it in the button both ways
      centerText(items[idx], y + (rowH - 16) / 2 + 1, 2);
      if (on) display.setTextColor(GxEPD_BLACK);
    }

    display.drawFastHLine(0, 186, 200, GxEPD_BLACK);
    display.setTextSize(1);
    display.setCursor(2, 190);
    display.print("A=next B=open Bhold=home");
    if (n > visible) rightText(String(sel + 1) + "/" + n, 198, 190, 1);
  } while (display.nextPage());
}

// Recordings stored on the microSD card, newest first. Revolving window like
// the menu. Each row is two lines: duration + mode big, then date and whether
// the backend already has it.
static void recordingsList(int sel) {
  const int rowH = 36, top = 26;
  int n = rec::count;
  int visible = min(n, (int)REC_WINDOW);
  int first = revolveFirst(n, sel, REC_WINDOW);

  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    centerText("RECORDINGS", 4, 2);
    display.drawFastHLine(0, 22, 200, GxEPD_BLACK);

    if (n == 0) {
      centerText("Nothing recorded", 90, 1);
      centerText("yet", 104, 1);
    }
    for (int k = 0; k < visible; k++) {
      int idx = (first + k) % n;
      const rec::Entry &e = rec::list[idx];
      int y = top + k * rowH;
      bool on = (idx == sel);
      if (on) {
        display.fillRect(0, y, 200, rowH - 2, GxEPD_BLACK);
        display.setTextColor(GxEPD_WHITE);
      }
      display.setTextSize(2);
      display.setCursor(4, y + 2);
      display.print(rec::durationText(e.duration));
      rightText(e.mode == "meeting" ? "MEET" : "NOTE", 196, y + 4, 1);

      display.setTextSize(1);
      display.setCursor(4, y + 21);
      display.print(rec::dateText(e.epoch));
      // Status is the honest one: an empty WAV can never become a note.
      rightText(!rec::hasAudio(e) ? "no audio" : (e.uploaded ? "synced" : "to sync"),
                196, y + 21, 1);
      if (on) display.setTextColor(GxEPD_BLACK);
      if (!on) display.drawFastHLine(0, y + rowH - 2, 200, GxEPD_BLACK);
    }

    display.drawFastHLine(0, 172, 200, GxEPD_BLACK);
    display.setTextSize(1);
    display.setCursor(2, 178);
    display.print("A=next  B=play");
    display.setCursor(2, 189);
    display.print("A hold=delete  B hold=home");
    if (n) rightText(String(sel + 1) + "/" + n, 198, 183, 1);
  } while (display.nextPage());
}

// Shown while a recording plays back, and redrawn on every volume change. The
// DMA buffer is sized to cover this refresh so the audio doesn't gap.
static void playing(const rec::Entry &e, int vol, int volMax) {
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    centerText("PLAYING", 4, 2);
    display.drawFastHLine(0, 22, 200, GxEPD_BLACK);
    speakerIcon(84, 34);   // cone + waves span 84..116, centred on the panel
    centerText(rec::durationText(e.duration), 78, 3);
    centerText(rec::dateText(e.epoch), 108, 1);

    // Volume as a segmented bar: 10 blocks, filled to the current level, so
    // the step you just took is visible at a glance.
    const int segW = 16, gap = 2, n = volMax;
    int totalW = n * segW + (n - 1) * gap;
    int x0 = (200 - totalW) / 2;
    for (int i = 0; i < n; i++) {
      int x = x0 + i * (segW + gap);
      if (i < vol) display.fillRect(x, 124, segW, 16, GxEPD_BLACK);
      else         display.drawRect(x, 124, segW, 16, GxEPD_BLACK);
    }
    centerText(vol == 0 ? String("MUTED") : String("Volume ") + vol + "/" + volMax, 146, 1);

    display.drawFastHLine(0, 162, 200, GxEPD_BLACK);
    display.setTextSize(1);
    keyBadge(6, 168, "A");
    display.setCursor(28, 172);
    display.print("louder");
    keyBadge(6, 184, "B");
    display.setCursor(28, 188);
    display.print("quieter   B hold = stop");
  } while (display.nextPage());
}

// Confirmation after a recording is written to the card. Held briefly by the
// caller so there is a visible acknowledgement that the note was saved.
static void saved(const String &duration) {
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    // Checkmark inside a ring: two thick strokes, drawn as offset lines so the
    // tick reads at this size without a font.
    const int cx = 100, cy = 74, r = 34;
    display.drawCircle(cx, cy, r, GxEPD_BLACK);
    display.drawCircle(cx, cy, r - 1, GxEPD_BLACK);
    for (int o = 0; o < 4; o++) {
      display.drawLine(cx - 17, cy + o, cx - 5, cy + 12 + o, GxEPD_BLACK);
      display.drawLine(cx - 5, cy + 12 + o, cx + 17, cy - 14 + o, GxEPD_BLACK);
    }
    centerText("Recording saved", 126, 2);
    display.drawFastHLine(30, 150, 140, GxEPD_BLACK);
    centerText(duration + " captured", 162, 1);
  } while (display.nextPage());
}

// The one screen that is up while audio is being captured, in both of its
// states: mode as the title, a record disc or a pause glyph in a ring, and a
// footer naming both buttons.
//
// Deliberately static — no timer, no animation. Every e-paper refresh blocks
// the loop and button polling with it, so a ticking counter made Stop feel
// laggy. It is redrawn for exactly one thing: pausing.
//
// `forceFull` is true only for the first draw (from startRecording);
// a pause/resume toggle passes false, because a full refresh costs ~1.8s of
// blocked loop against ~0.5s for a partial — and while recording that time is
// audio nobody is draining to the card.
static void recordingScreen(const char *mode, bool paused = false,
                            bool forceFull = true,
                            const String &captured = String()) {
  // Just the mode, not "<mode> Recording": at size 2 a character is 12px wide,
  // so "Meeting Recording" measured 204px on a 200px panel and wrapped its last
  // letter onto the rule below. The caption under the symbol already says
  // whether we are recording or paused, so the title never needed to.
  const char *title = (strcmp(mode, "meeting") == 0) ? "Meeting" : "Quick Note";
  beginWindow(forceFull);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    // title
    display.setTextSize(2);
    display.setCursor(max(0, (200 - textWidth(title, 2)) / 2), 4);
    display.print(title);
    display.drawFastHLine(0, 24, 200, GxEPD_BLACK);

    const int cx = 100, cy = 94;
    const int outerR = 22, innerR = 12;
    display.drawCircle(cx, cy, outerR, GxEPD_BLACK);
    display.drawCircle(cx, cy, outerR - 1, GxEPD_BLACK);
    if (paused) {
      // two filled bars inside the ring — the usual pause glyph
      const int barW = 6, barH = 22, gap = 6;
      display.fillRect(cx - gap / 2 - barW, cy - barH / 2, barW, barH, GxEPD_BLACK);
      display.fillRect(cx + gap / 2, cy - barH / 2, barW, barH, GxEPD_BLACK);
    } else {
      display.fillCircle(cx, cy, innerR, GxEPD_BLACK);
    }

    display.setTextSize(1);
    centerText(paused ? "Paused" : "Recording...", cy + outerR + 10, 1);
    if (paused) {
      // Say how much is banked, so a pause never feels like a loss, and warn
      // about the backstop rather than letting it surprise anyone.
      if (captured.length()) centerText(captured, cy + outerR + 24, 1);
      // Derived, not typed: this is the only place the backstop is stated to
      // the user, so retuning REC_PAUSE_MAX_MS must not leave it lying.
      centerText(String("auto-saves in ") + (REC_PAUSE_MAX_MS / 60000) + " min",
                 cy + outerR + 38, 1);
    }

    // footer
    display.drawFastHLine(0, 186, 200, GxEPD_BLACK);
    display.setCursor(4, 190);
    display.print(paused ? "A = resume   B = stop" : "A = pause    B = stop");
  } while (display.nextPage());
}

// Shown before every meeting recording, and it cannot be turned off. Recording
// people without telling them is the kind of thing that is only a mistake once,
// so the confirmation is the recording's start button rather than a notice.
static void consent(void) {
  String l[6] = {
    "Before you start:",
    "",
    "Tell everyone present",
    "that this meeting will",
    "be recorded.",
    "",
  };
  screen("Recording notice", l, 6, "A = start   B = cancel", /*forceFull=*/true);
}

// Indeterminate phase of a sync — "Connecting Wi-Fi", "Checking for new
// transcripts". Anything with a countable amount of work uses progress()
// instead; this screen deliberately shows no numbers rather than showing a
// number the user cannot act on (which is what "Chunk 47/293" was).
// Shared chrome for the sync screens, so they read as the same object as Home:
// rounded frame, inverted title band at the top, inverted band at the bottom.
static void syncChrome(const char *title, const char *footer) {
  display.drawRoundRect(0, 0, 200, 200, 8, GxEPD_BLACK);
  display.drawRoundRect(1, 1, 198, 198, 7, GxEPD_BLACK);
  display.fillRoundRect(4, 4, 192, 20, 4, GxEPD_BLACK);
  display.setTextColor(GxEPD_WHITE);
  display.setTextSize(2);
  display.setCursor(10, 7);
  display.print(title);
  display.fillRoundRect(4, 176, 192, 18, 4, GxEPD_BLACK);
  centerText(footer, 182, 1);
  display.setTextColor(GxEPD_BLACK);
}

static void syncing(const char *phase, const String &detail = String()) {
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    syncChrome("SYNC", "please wait");
    syncGlyph(100, 86, 34);
    centerText(String(phase).substring(0, 32), 138, 1);
    if (detail.length()) centerText(detail.substring(0, 32), 154, 1);
  } while (display.nextPage());
}

// Progress screen for any long job — uploads and transcript downloads share it.
//
//        Sync
//   ------------------
//        (o->)          the two-arrow sync symbol, centred
//    Uploading 2/5      which item of how many
//    Meeting  3:24      how long the current recording is
//   [########------]
//        60%
//   4:31 of audio left
//   ------------------
//    B hold = cancel
//
// `pct` is expected to arrive already rounded to PROGRESS_STEP_PCT, and the
// caller is expected to skip the call entirely when the step has not changed —
// see the note on PROGRESS_STEP_PCT in config.h for why that matters so much.
static void progress(const char *title, const String &l1, const String &l2,
                     int pct, const String &l3, const char *footer) {
  pct = constrain(pct, 0, 100);
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    syncChrome(title, footer);
    syncGlyph(100, 54, 24);

    centerText(l1.substring(0, 16), 84, 2);
    centerText(l2.substring(0, 32), 102, 1);

    gauge(8, 114, 184, 18, pct);   // same bar Home uses for the card

    // The number goes UNDER the bar, never inside it: at this size white text
    // on the black fill is unreadable and it would vanish entirely at 0%.
    centerText(String(pct) + "%", 138, 2);
    if (l3.length()) centerText(l3.substring(0, 32), 158, 1);
  } while (display.nextPage());
}

// Outcome banner for sync / config actions.
static void syncResult(bool ok, const String &detail) {
  beginWindow(/*forceFull=*/true);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    header(ok ? "Sync OK" : "Sync failed");
    syncGlyph(100, 92, 28);
    if (!ok) {  // strike the glyph through so failure reads at a glance
      display.drawLine(70, 62, 130, 122, GxEPD_BLACK);
      display.drawLine(71, 62, 131, 122, GxEPD_BLACK);
    }
    display.setTextSize(1);
    display.setCursor(4, 150);
    display.print(detail.substring(0, 32));
    display.drawFastHLine(0, 186, 200, GxEPD_BLACK);
    display.setCursor(4, 190);
    display.print("back to Home...");
  } while (display.nextPage());
}

// Config screen: shows what the device is currently pointed at and offers the
// setup hotspot (which is the only way to change Wi-Fi / backend URL / token).
static void configScreen(const String &url, const String &deviceId,
                          const String &wifi1, const String &wifi2, bool wifi) {
  String w1 = wifi1.length() ? wifi1 : "(none)";
  String w2 = wifi2.length() ? wifi2 : "(none)";
  String l[8] = {
    String("Device: ") + deviceId,
    String("WiFi1: ") + w1.substring(0, 26),
    String("WiFi2: ") + w2.substring(0, 26),
    "Backend:",
    String(" ") + (url.length() ? url : String("(not set)")).substring(0, 31),
    "",
    "B = start setup hotspot",
    "  (change Wi-Fi/backend)",
  };
  screen("Config", l, 8, "B hold = home");
}

// Shown when Sync fails to connect to any Wi-Fi network.
static void wifiFailed() {
  String l[4] = {
    "Wi-Fi connection",
    "not possible.",
    "",
    "A = configure Wi-Fi",
  };
  screen("Sync", l, 4, "B hold = home", /*forceFull=*/true);
}

// Shown while the captive portal AP is up (blocking).
static void hotspot(const char *ssid, const char *pass) {
  String l[8] = {
    "Hotspot is ON.",
    "1. Join Wi-Fi:",
    String("   ") + ssid,
    String("   pass: ") + pass,
    "2. Open 192.168.4.1",
    "3. Set Wi-Fi + Backend",
    "   URL + token, Save.",
    "Times out after 5 min.",
  };
  screen("Hotspot", l, 8, "waiting for setup", /*forceFull=*/true);
}

// A browsable list screen (Notes / Meetings / To-dos). `sel` highlights a row.
static void list(const char *title, const String *items, int n, int sel, const char *footer) {
  beginWindow(/*forceFull=*/false);
  display.firstPage();
  do {
    display.fillScreen(GxEPD_WHITE);
    header(title);
    display.setTextSize(1);
    int y = 32;
    if (n == 0) { display.setCursor(4, y); display.print("(nothing here yet)"); }
    for (int i = 0; i < n && y < 184; i++) {
      if (i == sel) { display.fillRect(0, y - 2, 200, 12, GxEPD_BLACK); display.setTextColor(GxEPD_WHITE); }
      display.setCursor(4, y);
      display.print(items[i].substring(0, 32));
      if (i == sel) display.setTextColor(GxEPD_BLACK);
      y += 12;
    }
    if (footer) { display.drawFastHLine(0, 186, 200, GxEPD_BLACK); display.setCursor(4, 190); display.print(footer); }
  } while (display.nextPage());
}

// A page of note text for on-device reading (FR-D9).
static void notePage(const char *title, const String &body, int page, int pages) {
  String lines[13];
  int n = 0;
  // naive wrap at ~32 chars, paginate 13 lines/page
  String w = body;
  int start = page * 13;
  int idx = 0;
  for (int i = 0; i < w.length() && n < 13; ) {
    String line = w.substring(i, i + 32);
    if (idx++ >= start) lines[n++] = line;
    i += 32;
  }
  String foot = String("Pg ") + (page + 1) + "/" + max(1, pages) + " A=page Bhold=home";
  screen(title, lines, n, foot.c_str());
}

}  // namespace ui
