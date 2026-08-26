// buttons.h — debounced two-button input with short / long / double detection.
// Emits high-level events consumed by the state machine in the main sketch.
#pragma once
#include <Arduino.h>
#include "board_pins.h"
#include "config.h"

enum BtnEvent {
  BTN_NONE = 0,
  BTN_A_SHORT, BTN_A_LONG,          // Navigate: next item / open menu
  BTN_B_SHORT, BTN_B_LONG,          // Act: record or open / meeting or back-to-Home
  BTN_B_DOUBLE                      // unused since Sync moved into the Menu
};

class Button {
 public:
  // activeLow: pin reads LOW when pressed (BOOT); false = reads HIGH (PWR).
  // wantsDouble: detect double-press. When false, a short press is emitted
  // immediately on release (no BTN_DOUBLE_GAP_MS latency) so navigation stays
  // snappy on buttons that never produce a double.
  Button(uint8_t pin, bool activeLow, bool wantsDouble)
      : pin_(pin), activeLow_(activeLow), wantsDouble_(wantsDouble) {}

  void begin() { pinMode(pin_, activeLow_ ? INPUT_PULLUP : INPUT_PULLDOWN); }

  // Declare whatever this pin is doing right now already handled, so poll()
  // emits no event for it. Used for the press that woke the device from deep
  // sleep and for a B held through a cold boot: both have already had their
  // effect (waking, opening Config) and must not ALSO reach the state machine.
  //
  // Held: adopt the press with longFired_ pre-set, so the "held" branch stays
  // quiet (it tests !longFired_) and the release is swallowed. An arbitrarily
  // long hold is consumed without blocking.
  // Not held: arm the debounce window so release bounce cannot look like a
  // fresh press.
  void consumeCurrent() {
    pressed_ = (digitalRead(pin_) == (activeLow_ ? LOW : HIGH));
    longFired_ = true;          // cleared by the next genuine press edge
    pendingShort_ = false;
    pressStart_ = lastRelease_ = millis();
  }

  // Returns 0 (none), 1 (short), 2 (long), 3 (double) — poll every loop().
  uint8_t poll() {
    bool down = (digitalRead(pin_) == (activeLow_ ? LOW : HIGH));
    uint32_t nowMs = millis();
    uint8_t out = 0;

    if (down && !pressed_) {                 // edge: press
      if (nowMs - lastRelease_ < BTN_DEBOUNCE_MS) return 0;
      pressed_ = true; pressStart_ = nowMs; longFired_ = false;
    } else if (down && pressed_) {           // held
      if (!longFired_ && nowMs - pressStart_ >= BTN_LONGPRESS_MS) {
        longFired_ = true; out = 2;          // long fires as soon as threshold hit
      }
    } else if (!down && pressed_) {          // edge: release
      pressed_ = false; lastRelease_ = nowMs;
      if (longFired_) { pendingShort_ = false; return 0; }   // long already emitted
      if (!wantsDouble_) return 1;           // no double possible: emit short now
      // short press: defer to detect a possible double
      if (pendingShort_ && nowMs - firstShort_ <= BTN_DOUBLE_GAP_MS) {
        pendingShort_ = false; out = 3;      // double
      } else {
        pendingShort_ = true; firstShort_ = nowMs;
      }
    }

    // resolve a lone short press once the double-press window elapses
    if (pendingShort_ && nowMs - firstShort_ > BTN_DOUBLE_GAP_MS) {
      pendingShort_ = false; out = 1;
    }
    return out;
  }

 private:
  uint8_t pin_;
  bool activeLow_, wantsDouble_;
  bool pressed_ = false, longFired_ = false, pendingShort_ = false;
  uint32_t pressStart_ = 0, lastRelease_ = 0, firstShort_ = 0;
};

class Buttons {
 public:
  // Both buttons emit short presses immediately (wantsDouble=false) — no
  // BTN_DOUBLE_GAP_MS defer — so start/stop/nav feel instant. Sync lives in the
  // Menu rather than on a B double-tap: enabling doubles would force every B
  // short to wait out the double window, adding latency to the most common
  // action (start recording).
  Buttons() : a_(BTN_A_PIN, BTN_ACTIVE_LOW, false),
              b_(BTN_B_PIN, BTN_B_ACTIVE_LOW, false) {}
  void begin() { a_.begin(); b_.begin(); }
  void consumeB() { b_.consumeCurrent(); }

  BtnEvent poll() {
    uint8_t ra = a_.poll();
    if (ra == 1) return BTN_A_SHORT;
    if (ra == 2) return BTN_A_LONG;
    uint8_t rb = b_.poll();
    if (rb == 1) return BTN_B_SHORT;
    if (rb == 2) return BTN_B_LONG;
    if (rb == 3) return BTN_B_DOUBLE;
    return BTN_NONE;
  }

 private:
  Button a_, b_;
};
