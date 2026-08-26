// audio.h — ES8311 codec + I2S: record microphone to a WAV on SD, play WAV back.
//
// ⚠ BENCH-VERIFY: the ES8311 register sequence and the I2S/I2C pins are the
// highest-risk part of this firmware. Values here follow common ES8311 mic
// configs; confirm against Espressif's `es8311` component and the Waveshare
// schematic. A wrong sequence yields silence/noise, not damage.
//
// Uses the ESP-IDF I2S "standard" driver (arduino-esp32 core 3.x / ESP-IDF v5).
#pragma once
#include <Arduino.h>
#include <Wire.h>
#include <SD_MMC.h>
#include <Preferences.h>
#include <driver/i2s_std.h>
#include "board_pins.h"
#include "config.h"

namespace audio {

static i2s_chan_handle_t rx_handle = nullptr;
static i2s_chan_handle_t tx_handle = nullptr;

// What the control callback can ask for while a recording plays back. Volume
// is NOT in here on purpose: the callback calls volumeUp()/volumeDown() itself
// and redraws, so the level it draws is the one now in effect. Routing it
// through a return value would redraw the pre-change level.
enum PlayAction { PLAY_CONTINUE = 0, PLAY_STOP };

static uint8_t volume = AUDIO_VOLUME_DEFAULT;   // 0 = mute, 1..AUDIO_VOLUME_MAX

// ---- ES8311 register helpers ----
static bool es8311Write(uint8_t reg, uint8_t val) {
  Wire.beginTransmission(ES8311_I2C_ADDR);
  Wire.write(reg); Wire.write(val);
  return Wire.endTransmission() == 0;
}

static int es8311Read(uint8_t reg) {
  Wire.beginTransmission(ES8311_I2C_ADDR);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return -1;
  if (Wire.requestFrom((int)ES8311_I2C_ADDR, 1) != 1) return -1;
  return Wire.read();
}

// ES8311 init for 16 kHz mono capture (mic) + playback, MCLK-driven.
//
// Ported from the driver Waveshare actually ships for THIS board:
// waveshareteam/ESP32-S3-ePaper-1.54 -> 02_Example/Arduino/08_Audio_Test ->
// src/esp_codec_dev/device/es8311/es8311.c (es8311_open + the enable path).
// The pin map is confirmed against the same repo's codec_board profile
// "S3_ePaper_1_54" — see board_pins.h.
//
// The previous hand-rolled sequence produced a permanently silent ADC. What it
// got wrong, in rough order of severity:
//
//   REG01 = 0x30   left the ADC clocks disabled. The correct value enables all
//                  internal clocks (0x3F), with bit7 cleared to take the clock
//                  from the MCLK pin. On its own this yields silence forever.
//   REG00 bit6     was never cleared, so the codec could stay in MASTER mode
//                  while the ESP32 also drives BCLK/LRCK — two masters on one
//                  bus.
//   REG44          was never written. 0x58 routes the internal reference
//                  (ADCL + DACR); without it the ADC input isn't connected.
//   REG16          was set to 0x24, which is not a valid mic-gain value — the
//                  field is a 0..7 enum for 0..42 dB.
//   REG44 twice    the chip is documented to drop the very first I2C write
//                  after power-up, so the first register is written twice.
//   REG15 / REG1B  never written.
static void es8311Init() {
  // --- open() ---------------------------------------------------------------
  es8311Write(0x44, 0x08);          // written twice on purpose (see above)
  es8311Write(0x44, 0x08);
  es8311Write(0x01, 0x30);
  es8311Write(0x02, 0x00);
  es8311Write(0x03, 0x10);
  es8311Write(0x16, 0x24);
  es8311Write(0x04, 0x10);
  es8311Write(0x05, 0x00);
  es8311Write(0x0B, 0x00);
  es8311Write(0x0C, 0x00);
  es8311Write(0x10, 0x1F);
  es8311Write(0x11, 0x7F);
  es8311Write(0x00, 0x80);          // reset

  // The ESP32 is the I2S master, so the codec must be a SLAVE: clear REG00 b6.
  int r00 = es8311Read(0x00);
  if (r00 >= 0) es8311Write(0x00, (uint8_t)(r00 & 0xBF));

  // Internal clock from the MCLK pin (bit7 clear), every internal clock on.
  es8311Write(0x01, 0x3F & 0x7F);

  int r06 = es8311Read(0x06);
  if (r06 >= 0) es8311Write(0x06, (uint8_t)(r06 & ~0x20));   // SCLK not inverted

  es8311Write(0x13, 0x10);
  es8311Write(0x1B, 0x0A);
  es8311Write(0x1C, 0x6A);
  es8311Write(0x44, 0x58);          // internal reference: ADCL + DACR

  // --- enable / start -------------------------------------------------------
  int adcIface = es8311Read(0x0A);
  if (adcIface >= 0) es8311Write(0x0A, (uint8_t)(adcIface & 0xBF));  // un-mute ADC port
  int dacIface = es8311Read(0x09);
  if (dacIface >= 0) es8311Write(0x09, (uint8_t)(dacIface & 0xBF));

  es8311Write(0x17, 0xBF);          // ADC volume
  es8311Write(0x0E, 0x02);          // power up analog PGA + ADC modulator
  es8311Write(0x12, 0x00);
  es8311Write(0x14, 0x1A);          // analog mic, single-ended
  int r14 = es8311Read(0x14);
  if (r14 >= 0) es8311Write(0x14, (uint8_t)(r14 & ~0x40));   // not a PDM digital mic
  es8311Write(0x0D, 0x01);          // power up
  es8311Write(0x15, 0x40);
  es8311Write(0x37, 0x08);
  es8311Write(0x45, 0x00);
  es8311Write(0x16, ES8311_MIC_GAIN);

  Serial.printf("[audio] ES8311 id=%02X%02X reg01=%02X reg00=%02X reg16=%02X\n",
                es8311Read(0xFD), es8311Read(0xFE), es8311Read(0x01),
                es8311Read(0x00), es8311Read(0x16));
}

// ---- I2S standard mode -------------------------------------------------------
//
// ⚠ Channels are created SIMPLEX and on demand — never TX and RX together.
//
// Measured on hardware 2026-07-25: creating both channels on I2S_NUM_0 (which
// puts the port in full-duplex) and then enabling only RX yields ZERO bytes
// from i2s_channel_read() — every call times out, no error, forever. In duplex
// the two channels share the clock, and it does not run for RX alone. The same
// config with an RX-only channel returns audio immediately:
//
//   rx-only, no TX created ..... 160768 bytes / 2.5s, rms 101   AUDIO
//   duplex, TX and RX enabled .. 160768 bytes / 2.5s, rms  69   AUDIO
//   duplex, RX enabled only ....      0 bytes                   NOTHING
//
// Recording and playback never overlap here, so each one builds the single
// channel it needs and tears it down afterwards.
//
// SLOTS: the codec delivers two slots per frame. I2S_SLOT_MODE_MONO does NOT
// halve that — mono and stereo slot configs produce byte-for-byte the same
// rate — so the stream really is 16 kHz stereo-interleaved. Asking for stereo
// is therefore the honest configuration, and pump() keeps the left slot to
// produce the 16 kHz mono the WAV header describes. Recording it as-is would
// play back at double speed.
static i2s_std_config_t stdConfig() {
  i2s_std_config_t cfg = {
    .clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(AUDIO_SAMPLE_RATE),
    .slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_16BIT,
                                                    I2S_SLOT_MODE_STEREO),
    .gpio_cfg = {
      .mclk = (gpio_num_t)I2S_MCLK,
      .bclk = (gpio_num_t)I2S_BCLK,
      .ws   = (gpio_num_t)I2S_LRCK,
      .dout = (gpio_num_t)I2S_DOUT,
      .din  = (gpio_num_t)I2S_DIN,
      .invert_flags = {false, false, false},
    },
  };
  return cfg;
}

// RX-only channel for capture. Returns false if the driver refused.
static bool rxOpen() {
  if (rx_handle) return true;
  i2s_chan_config_t cc = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
  if (i2s_new_channel(&cc, nullptr, &rx_handle) != ESP_OK) return false;
  i2s_std_config_t cfg = stdConfig();
  cfg.gpio_cfg.dout = I2S_GPIO_UNUSED;          // receive only
  if (i2s_channel_init_std_mode(rx_handle, &cfg) != ESP_OK ||
      i2s_channel_enable(rx_handle) != ESP_OK) {
    i2s_del_channel(rx_handle);
    rx_handle = nullptr;
    return false;
  }
  return true;
}

static void rxClose() {
  if (!rx_handle) return;
  i2s_channel_disable(rx_handle);
  i2s_del_channel(rx_handle);
  rx_handle = nullptr;
}

// TX-only channel for playback.
//
// DMA is deliberately over-provisioned. Changing the volume redraws the screen,
// and every e-paper refresh blocks the loop for ~0.3 s; with the stock 6 x 240
// frame buffers (90 ms at 16 kHz) the DAC would run dry and the playback would
// audibly stutter on each key press. 8 x 1000 frames buffers 500 ms, which
// covers a partial refresh. 1023 frames is the per-descriptor ceiling for
// 4-byte stereo frames, so 1000 is the practical maximum.
static bool txOpen() {
  if (tx_handle) return true;
  i2s_chan_config_t cc = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
  cc.dma_desc_num = 8;
  cc.dma_frame_num = 1000;
  if (i2s_new_channel(&cc, &tx_handle, nullptr) != ESP_OK) return false;
  i2s_std_config_t cfg = stdConfig();
  cfg.gpio_cfg.din = I2S_GPIO_UNUSED;           // transmit only
  if (i2s_channel_init_std_mode(tx_handle, &cfg) != ESP_OK ||
      i2s_channel_enable(tx_handle) != ESP_OK) {
    i2s_del_channel(tx_handle);
    tx_handle = nullptr;
    return false;
  }
  return true;
}

static void txClose() {
  if (!tx_handle) return;
  i2s_channel_disable(tx_handle);
  i2s_del_channel(tx_handle);
  tx_handle = nullptr;
}

// ---- playback volume ---------------------------------------------------------
// REG32 is the DAC volume and defaults to silence, which is why playback used
// to produce nothing audible however loud you spoke. REG31 additionally holds
// two mute bits that have to be cleared.
static void applyVolume() {
  uint8_t reg;
  if (volume == 0) {
    reg = 0x00;                                    // real mute
  } else {
    reg = AUDIO_REG32_MIN + (uint16_t)(volume - 1) *
          (AUDIO_REG32_MAX - AUDIO_REG32_MIN) / (AUDIO_VOLUME_MAX - 1);
  }
  int r31 = es8311Read(0x31);
  if (r31 >= 0) es8311Write(0x31, (uint8_t)(r31 & ~0x60));   // un-mute the DAC
  es8311Write(0x32, reg);
}

static void loadVolume() {
  Preferences p;
  p.begin("pocketscribe", true);
  volume = p.getUChar("vol", AUDIO_VOLUME_DEFAULT);
  p.end();
  if (volume > AUDIO_VOLUME_MAX) volume = AUDIO_VOLUME_DEFAULT;
}

static void saveVolume() {
  Preferences p;
  p.begin("pocketscribe", false);
  p.putUChar("vol", volume);
  p.end();
}

static uint8_t getVolume() { return volume; }

// Returns true if the level actually moved (false at either end of the range).
static bool volumeUp() {
  if (volume >= AUDIO_VOLUME_MAX) return false;
  volume++;
  applyVolume();
  return true;
}

static bool volumeDown() {
  if (volume == 0) return false;
  volume--;
  applyVolume();
  return true;
}

static void begin() {
  Wire.begin(I2C_SDA, I2C_SCL);
  es8311Init();
  loadVolume();
  applyVolume();
#ifdef PA_ENABLE
  pinMode(PA_ENABLE, OUTPUT);
  digitalWrite(PA_ENABLE, LOW);  // amp off until playback
#endif
}

// ---- WAV header (44 bytes, streaming: patched with real sizes on stop) ----
static void writeWavHeader(File &f, uint32_t dataBytes) {
  uint32_t rate = AUDIO_SAMPLE_RATE, byteRate = rate * AUDIO_CHANNELS * (AUDIO_BITS / 8);
  uint16_t blockAlign = AUDIO_CHANNELS * (AUDIO_BITS / 8);
  uint32_t chunkSize = 36 + dataBytes;
  auto w32 = [&](uint32_t v){ f.write((uint8_t*)&v, 4); };
  auto w16 = [&](uint16_t v){ f.write((uint8_t*)&v, 2); };
  f.write((const uint8_t*)"RIFF", 4); w32(chunkSize); f.write((const uint8_t*)"WAVE", 4);
  f.write((const uint8_t*)"fmt ", 4); w32(16); w16(1); w16(AUDIO_CHANNELS);
  w32(rate); w32(byteRate); w16(blockAlign); w16(AUDIO_BITS);
  f.write((const uint8_t*)"data", 4); w32(dataBytes);
}

// ---- Recorder: call begin/loop/end from the state machine ----
class Recorder {
 public:
  bool start(const char *path) {
    file_ = SD_MMC.open(path, FILE_WRITE);
    if (!file_) return false;
    if (!rxOpen()) { file_.close(); Serial.println("[audio] rx open failed"); return false; }
    dataBytes_ = 0;
    readErr_ = 0;
    paused_ = false;                     // this Recorder is a long-lived global
    pausedAt_ = 0;
    writeWavHeader(file_, 0);            // placeholder, patched in stop()
    recording_ = true;
    return true;
  }

  // Call frequently while recording; drains the I2S RX buffer to SD.
  //
  // i2s_channel_read() only returns ESP_OK when it filled the WHOLE buffer
  // within the timeout; a short read returns ESP_ERR_TIMEOUT and still reports
  // the bytes it did get in `got`. 2048 bytes at 16 kHz mono 16-bit is 64 ms of
  // audio, so with a 20 ms timeout it could NEVER return ESP_OK — the old
  // `== ESP_OK && got` guard threw away every sample and produced 44-byte
  // (header-only) WAVs. Keep whatever came back, whichever status we got.
  void pump() {
    // `paused_` matters as much as `recording_` here: pause() closes the RX
    // channel, so pumping while paused would read through a null rx_handle.
    if (!recording_ || paused_) return;
    static int16_t buf[1024];            // 2048 bytes = 512 stereo frames
    static int16_t mono[512];
    size_t got = 0;
    esp_err_t err = i2s_channel_read(rx_handle, buf, sizeof(buf), &got, 20);
    if (got && (err == ESP_OK || err == ESP_ERR_TIMEOUT)) {
      // Keep the left slot of each stereo frame — see the SLOTS note above.
      size_t frames = got / (2 * sizeof(int16_t));
      for (size_t i = 0; i < frames; i++) mono[i] = buf[i * 2];
      size_t bytes = frames * sizeof(int16_t);
      file_.write((uint8_t *)mono, bytes);
      dataBytes_ += bytes;
    } else if (err != ESP_OK && err != ESP_ERR_TIMEOUT) {
      if (!readErr_) Serial.printf("[audio] i2s read error %d\n", (int)err);
      readErr_++;
    }
  }

  uint32_t seconds() const {
    return dataBytes_ / (AUDIO_SAMPLE_RATE * AUDIO_CHANNELS * (AUDIO_BITS / 8));
  }

  // PCM bytes actually captured. 0 means the mic produced nothing — the
  // recording is a header-only WAV and there is no point uploading it.
  uint32_t bytes() const { return dataBytes_; }

  // ---- pause / resume ------------------------------------------------------
  // One recording, one file. Pausing leaves `file_` open at its write position
  // and does NOT touch the header — that is the whole trick: resume simply
  // appends, and stop() patches the header once at the end, so a recording
  // paused five times is still a single WAV of a single duration.
  //
  // The RX channel is closed rather than merely ignored. I2S DMA keeps filling
  // its ring whether or not anyone reads it, so a pause that only stopped
  // pumping would hand the first reads after resume a bufferful of audio
  // recorded *during* the pause — the one thing a pause must not do.
  void pause() {
    if (!recording_ || paused_) return;
    pump();            // keep the words spoken right up to the press
    paused_ = true;
    pausedAt_ = millis();
    rxClose();
    file_.flush();     // the audio survives a flat battery; the header does not
    Serial.printf("[audio] paused at %u PCM bytes (%us)\n",
                  (unsigned)dataBytes_, (unsigned)seconds());
  }

  // Returns false if the driver refused to reopen. The caller must finalize
  // rather than leave a screen saying "Recording" over a dead port.
  bool resume() {
    if (!recording_ || !paused_) return true;
    if (!rxOpen()) { Serial.println("[audio] rx reopen failed"); return false; }
    paused_ = false;
    pausedAt_ = 0;
    Serial.println("[audio] resumed");
    return true;
  }

  bool paused() const { return paused_; }

  // 0 while running, so a caller's timeout check needs no paused() guard and
  // nothing outside this class can disagree about how long we have been paused.
  uint32_t pausedMs() const { return paused_ ? (millis() - pausedAt_) : 0; }

  void stop() {
    if (!recording_) return;
    rxClose();                           // free the port for playback
    file_.seek(0);
    writeWavHeader(file_, dataBytes_);   // patch real sizes
    file_.close();
    recording_ = false;
    paused_ = false;
    pausedAt_ = 0;
    Serial.printf("[audio] stopped: %u PCM bytes (%us), %u read errors\n",
                  (unsigned)dataBytes_, (unsigned)seconds(), (unsigned)readErr_);
  }

  bool active() const { return recording_; }

 private:
  File file_;
  uint32_t dataBytes_ = 0;
  uint32_t readErr_ = 0;
  bool recording_ = false;
  // Deliberately NOT folded into `recording_`: stop() early-returns on
  // !recording_, so reusing it would skip the header patch and every
  // paused-then-stopped recording would reach the backend claiming no audio.
  bool paused_ = false;
  uint32_t pausedAt_ = 0;      // millis() at the pause; 0 while running
};

// ---- Blocking WAV playback to the speaker ----
// Blocking is fine here (nothing else has to run), but the user must be able to
// change the volume and to bail out of a 2-minute meeting recording, so
// `ctrlCb` is polled between buffers. The sketch wires it to the button state
// machine: A = louder, B = quieter, B held = stop. Returns the number of PCM
// bytes played; 0 means the file was missing or held no audio.
static uint32_t play(const char *path, PlayAction (*ctrlCb)() = nullptr) {
  File f = SD_MMC.open(path, FILE_READ);
  if (!f) { Serial.printf("[audio] play: cannot open %s\n", path); return 0; }
  size_t size = f.size();
  if (size <= 44) {                    // header only == silence, don't bother
    Serial.printf("[audio] play: %s has no audio (%u bytes)\n", path, (unsigned)size);
    f.close();
    return 0;
  }
  f.seek(44);  // skip the WAV header
  if (!txOpen()) { Serial.println("[audio] tx open failed"); f.close(); return 0; }
  applyVolume();                 // the channel was just built; push the level
#ifdef PA_ENABLE
  digitalWrite(PA_ENABLE, HIGH);
#endif
  // The file is 16 kHz mono; the port runs two slots per frame. Duplicate each
  // sample into both slots, otherwise playback runs at half speed.
  static int16_t mono[512], stereo[1024];
  size_t got, written; uint32_t played = 0;
  while ((got = f.read((uint8_t *)mono, sizeof(mono))) > 0) {
    size_t n = got / sizeof(int16_t);
    for (size_t i = 0; i < n; i++) stereo[i * 2] = stereo[i * 2 + 1] = mono[i];
    if (i2s_channel_write(tx_handle, stereo, n * 2 * sizeof(int16_t), &written, 200) == ESP_OK)
      played += written / 2;
    // The callback handles volume and its own redraw; the buffered DMA keeps
    // the speaker fed across the ~0.3 s e-paper refresh that a redraw costs.
    if (ctrlCb && ctrlCb() == PLAY_STOP) { Serial.println("[audio] play stopped"); break; }
  }
  txClose();
#ifdef PA_ENABLE
  digitalWrite(PA_ENABLE, LOW);
#endif
  f.close();
  return played;
}

}  // namespace audio
