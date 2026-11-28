// HeadsUp sensor pod: which side is a sound loudest on? Sends three levels to the iPhone over BLE.
// ESP32-S3-DevKitC-1 + 3x DFRobot DFR0034 analog sound sensor.
//
// The iPhone's own microphone says WHAT the sound is (Apple's classifier). This pod only says WHERE it comes from,
// by comparing loudness: the sensor closest to the sound hears it loudest. Arrival time is not used: the DFR0034
// output is half-wave clipped at 0 V, and the arrival-time attempt (schallrichtung.ino) gave 4 valid results out of
// 167 events in the 2026-11-28 recording.
//
// Layout (top view, x = right, y = forward, cm from the ESP32 in the middle):
//
//                     ahead (0°)
//
//      LEFT (-25, 0) ---- ESP32 ---- RIGHT (25, 0)
//                           |
//                     BEHIND (0, -25)
//
// Wiring (all three sensors): red -> 3V3, black -> GND, signal: left -> GPIO4, right -> GPIO5, behind -> GPIO6.
//
// Every 100 ms, per sensor:
//   level      = RMS of the samples above the resting value, in dB (20*log10 of ADC units)
//   floor      = background noise: 10th percentile of the last 5 s, drops at once, rises at most 0.4 dB/s
//   prominence = level - floor + calibration offset, never below 0
//   direction  = fitted from the last second of prominences (see direction()), for serial debugging only
//
// Why no band-pass like the iPhone (300-3000 Hz)? The sensor's output is clipped at 0 V, so the ADC only sees the
// positive half-waves. Clipping is non-linear: it folds every frequency into DC and harmonics, so a filter after it
// cannot separate a siren from engine rumble anymore. The useful information is how much energy there is, and that
// survives the clipping. The resting value (where the clipped signal sits when it is quiet) is tracked and
// subtracted, which is the only DC filtering that makes sense here. Also, at ~5.7 kHz per channel the usable band
// ends at ~2.8 kHz anyway.
//
// Output:
//   BLE  : device "HeadsUp-Pod", 20-byte notification at 10 Hz. Protocol: docs/sensor-pod-ble.md
//   USB  : one JSON line per 100 ms, 115200 baud (read it with Hardware/live_richtung.py)
//
// Commands (USB serial, one character; or BLE command characteristic, one byte):
//   'c' / 0x01  calibrate: play a steady sound from the middle for 5 s, offsets are stored in flash (NVS)
//   'r' / 0x02  reset calibration offsets
//   'i'         print the #INFO line again

#include <Arduino.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <Preferences.h>
#include <math.h>
#include <algorithm>

// ================= Settings =================
const int      PINS[3]        = {4, 5, 6};                    // left, right, behind
const char*    NAMES[3]       = {"left", "right", "rear"};
const float    POS_CM[3][2]   = {{-25, 0}, {25, 0}, {0, -25}}; // x right, y forward
const uint32_t TARGET_RATE_HZ = 8000;   // per sensor; lowered automatically to what analogRead can do
const uint32_t WINDOW_MS      = 100;    // one level per window, one BLE packet per window
const float    FLOOR_RISE_DB_S = 0.4f;  // background noise rises at most this fast
const int      FLOOR_WINDOWS  = 50;     // floor candidate = 10th percentile of the last 5 s of levels
const float    MIN_RMS        = 1.0f;   // below 1 ADC unit RMS counts as 0 dB (see finishWindow)
const float    CAL_SECONDS    = 5.0f;
const float    CAL_MIN_DB     = 3.0f;   // calibration needs the sound this far above the noise on every sensor
const float    FULL_DB        = 6.0f;   // strength 1 when opposite sides differ by 2 x this (see direction())
const float    MIN_STRENGTH   = 0.25f;  // below this the direction is "unclear" (same as Fusion.podMinimumStrength)
const int      AVG_WINDOWS    = 10;     // direction from the mean of the last 10 windows (1 s), like the iPhone
const int      ADC_MAX        = 4095;
// ============================================

#define SERVICE_UUID "58FFC4DA-215D-4B18-8375-7776C37C2B84"
#define LEVELS_UUID  "8DDCAF8C-B090-45E0-B673-CDC9926692EF"
#define COMMAND_UUID "EB8BEF33-CD67-4807-BD17-3A10137AFB3E"

const uint8_t PROTOCOL_VERSION = 1;
enum : uint8_t { FLAG_CALIBRATING = 1, FLAG_CLIPPING = 2, FLAG_CALIBRATED = 4, FLAG_CAL_FAILED = 8 };

static uint32_t periodUs = 125;
static float    frameUs = 0;
static uint32_t nextT = 0;

// Per-window accumulators
static double   sumSq[3];
static uint32_t nSamples = 0;
static int      winMin[3];
static bool     clipped = false;
static uint32_t windowStart = 0;

// Tracking
static float rest[3] = {-1, -1, -1};   // resting ADC value
static float floorDb[3] = {NAN, NAN, NAN};
static float levelHistory[3][FLOOR_WINDOWS];
static int   levelCount = 0, levelIndex = 0;
static float offsets[3] = {0, 0, 0};
static float history[AVG_WINDOWS][3];
static int   historyCount = 0, historyIndex = 0;
static uint16_t seqNo = 0;

// Calibration
static bool     calibrating = false, calFailed = false;
static uint32_t calStart = 0;
static double   calSum[3];
static uint32_t calCount = 0;

// BLE
static BLECharacteristic* levelsChar = nullptr;
static volatile bool      bleConnected = false;
static volatile uint8_t   pendingCommand = 0;
static Preferences        prefs;

static bool isCalibrated() { return offsets[0] != 0 || offsets[1] != 0 || offsets[2] != 0; }

// ---------------- Calibration ----------------

static void loadOffsets() {
  prefs.begin("sensorpod", true);
  for (int i = 0; i < 3; i++) offsets[i] = prefs.getFloat(NAMES[i], 0);
  prefs.end();
}

static void saveOffsets() {
  prefs.begin("sensorpod", false);
  for (int i = 0; i < 3; i++) prefs.putFloat(NAMES[i], offsets[i]);
  prefs.end();
}

static void startCalibration() {
  calibrating = true;
  calFailed = false;
  calStart = millis();
  calCount = 0;
  for (int i = 0; i < 3; i++) calSum[i] = 0;
  Serial.println("#CAL start: play a steady sound from the middle for 5 s");
}

static void resetCalibration() {
  calibrating = false;
  calFailed = false;
  for (int i = 0; i < 3; i++) offsets[i] = 0;
  saveOffsets();
  Serial.println("#CAL reset: offsets 0 / 0 / 0");
}

// Same rule as Fusion.calibrationOffsets: every sensor should hear a sound from the middle equally loud,
// so each offset is the difference to the average.
static void finishCalibration() {
  calibrating = false;
  float avg[3], mean = 0, minAvg = 1e9;
  for (int i = 0; i < 3; i++) {
    avg[i] = calCount ? calSum[i] / calCount : 0;
    mean += avg[i] / 3;
    minAvg = fminf(minAvg, avg[i]);
  }
  if (calCount == 0 || minAvg < CAL_MIN_DB) {
    calFailed = true;
    Serial.printf("#CAL failed: too quiet (%.1f / %.1f / %.1f dB above noise, need %.0f on each)\n",
                  avg[0], avg[1], avg[2], CAL_MIN_DB);
    return;
  }
  for (int i = 0; i < 3; i++) offsets[i] = mean - avg[i];
  saveOffsets();
  Serial.printf("#CAL done: offsets %.1f / %.1f / %.1f dB (heard %.1f / %.1f / %.1f)\n",
                offsets[0], offsets[1], offsets[2], avg[0], avg[1], avg[2]);
}

// ---------------- Direction (for serial debugging; the iPhone recomputes it from the levels) ----------------

// Same formula as Fusion.podDirection and live_richtung.py. In dB, p_i = A + B*cos(theta - phi_i) is fitted through
// the levels (phi_i = the sensor's direction from the middle). With three sensors that is exact; for left / right /
// behind it reduces to s = (right - left) / 2, c = (left + right) / 2 - behind, bearing = atan2(s, c).
// B = hypot(s, c) is half the dB difference between opposite sides; strength = B / FULL_DB, capped at 1.
// (A loudness-weighted average of the sensor positions, as Fusion.direction does for phones, under-rates front and
// behind with this layout: the rear sensor sits closer to the centroid than the side ones.)
static float det3(const float m[3][3]) {
  return m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
         m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
}

static bool direction(const float p[3], float& bearing, float& strength) {
  float rows[3][3];
  for (int i = 0; i < 3; i++) {
    float len = sqrtf(POS_CM[i][0] * POS_CM[i][0] + POS_CM[i][1] * POS_CM[i][1]);
    rows[i][0] = 1;
    rows[i][1] = POS_CM[i][0] / len;
    rows[i][2] = POS_CM[i][1] / len;
  }
  float d = det3(rows);
  strength = 0;
  if (fabsf(d) < 1e-6f) return false;
  float sol[3];
  for (int k = 0; k < 3; k++) {
    float mk[3][3];
    for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) mk[i][j] = (j == k) ? p[i] : rows[i][j];
    sol[k] = det3(mk) / d;
  }
  float sx = sol[1], cy = sol[2];
  strength = fminf(1, sqrtf(sx * sx + cy * cy) / FULL_DB);
  if (strength < MIN_STRENGTH) return false;
  bearing = atan2f(sx, cy) * RAD_TO_DEG;
  if (bearing < 0) bearing += 360;
  return true;
}

// ---------------- BLE ----------------

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer*) override { bleConnected = true; }
  void onDisconnect(BLEServer*) override {
    bleConnected = false;
    BLEDevice::startAdvertising();   // let the iPhone reconnect
  }
};

class CommandCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic* c) override {
    String v = c->getValue();
    if (v.length() > 0) pendingCommand = (uint8_t)v[0];   // handled in loop(), not in the BLE task
  }
};

static void setupBLE() {
  BLEDevice::init("HeadsUp-Pod");
  BLEServer* server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());
  BLEService* service = server->createService(SERVICE_UUID);
  levelsChar = service->createCharacteristic(LEVELS_UUID, BLECharacteristic::PROPERTY_NOTIFY | BLECharacteristic::PROPERTY_READ);
  BLECharacteristic* cmd = service->createCharacteristic(COMMAND_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  cmd->setCallbacks(new CommandCallbacks());
  service->start();
  BLEAdvertising* adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);   // the iPhone scans for this
  adv->setScanResponse(true);          // the name doesn't fit next to a 128-bit UUID, it goes in the scan response
  BLEDevice::startAdvertising();
}

static void put16(uint8_t* b, int16_t v) { b[0] = v & 0xFF; b[1] = (v >> 8) & 0xFF; }

static int16_t tenths(float v) { return (int16_t)constrain(lroundf(v * 10), -32768, 32767); }

// 20 bytes, little endian. See docs/sensor-pod-ble.md.
static void notify(uint32_t ms, const float prom[3], const float flr[3], uint8_t flags) {
  uint8_t b[20];
  b[0] = PROTOCOL_VERSION;
  put16(b + 1, (int16_t)seqNo);
  b[3] = ms & 0xFF; b[4] = (ms >> 8) & 0xFF; b[5] = (ms >> 16) & 0xFF; b[6] = (ms >> 24) & 0xFF;
  for (int i = 0; i < 3; i++) put16(b + 7 + 2 * i, tenths(prom[i]));
  for (int i = 0; i < 3; i++) put16(b + 13 + 2 * i, tenths(flr[i]));
  b[19] = flags;
  levelsChar->setValue(b, sizeof(b));
  if (bleConnected) levelsChar->notify();
}

// ---------------- Sampling ----------------

static void printInfo() {
  Serial.printf("#INFO {\"firmware\":\"sensorpod\",\"protocol\":%d,\"rate_hz\":%.0f,\"period_us\":%lu,"
                "\"frame_read_us\":%.1f,\"window_ms\":%lu,\"pins\":[%d,%d,%d],\"names\":[\"%s\",\"%s\",\"%s\"],"
                "\"pos_cm\":[[%.0f,%.0f],[%.0f,%.0f],[%.0f,%.0f]],\"offsets\":[%.2f,%.2f,%.2f]}\n",
                PROTOCOL_VERSION, 1e6f / periodUs, (unsigned long)periodUs, frameUs, (unsigned long)WINDOW_MS,
                PINS[0], PINS[1], PINS[2], NAMES[0], NAMES[1], NAMES[2],
                POS_CM[0][0], POS_CM[0][1], POS_CM[1][0], POS_CM[1][1], POS_CM[2][0], POS_CM[2][1],
                offsets[0], offsets[1], offsets[2]);
}

static void resetWindow() {
  for (int i = 0; i < 3; i++) { sumSq[i] = 0; winMin[i] = ADC_MAX; }
  nSamples = 0;
  clipped = false;
}

static void finishWindow(uint32_t now) {
  float levelDb[3], prom[3], raw[3];
  for (int i = 0; i < 3; i++) {
    // Resting value: the lowest reading follows down at once and rises by at most 1 ADC unit per window,
    // so a loud sound (which never goes below rest anyway) can't drag it up.
    if (rest[i] < 0 || winMin[i] < rest[i]) rest[i] = winMin[i];
    else rest[i] = fminf(rest[i] + 1, (float)winMin[i]);

    // sumSq holds sum((x - restAtStart)^2) for x above rest; good enough because rest moves ≤ 1 unit per window.
    // In quiet moments the clipped output stays inside the ADC's dead zone just above 0 V and every sample reads 0.
    // Those windows are real silence, but log10(0) would be -inf, so anything below 1 ADC unit RMS counts as 0 dB.
    float rms = nSamples ? sqrtf(sumSq[i] / nSamples) : 0;
    levelDb[i] = 20 * log10f(fmaxf(rms, MIN_RMS));
    levelHistory[i][levelIndex] = levelDb[i];
  }
  levelIndex = (levelIndex + 1) % FLOOR_WINDOWS;
  if (levelCount < FLOOR_WINDOWS) levelCount++;

  for (int i = 0; i < 3; i++) {
    // Background noise. The iPhone's meter follows the quietest moment at once; here single silent windows
    // (see above) would drag the floor to 0 dB every few seconds, so the candidate is the 10th percentile of
    // the last 5 s. The floor drops to it at once and rises at most 0.4 dB/s, so a long siren doesn't become "noise".
    float sorted[FLOOR_WINDOWS];
    for (int k = 0; k < levelCount; k++) sorted[k] = levelHistory[i][k];
    int nth = levelCount / 10;
    std::nth_element(sorted, sorted + nth, sorted + levelCount);
    float candidate = sorted[nth];
    float dt = WINDOW_MS / 1000.0f;
    if (isnan(floorDb[i]) || candidate < floorDb[i]) floorDb[i] = candidate;
    else floorDb[i] = fminf(candidate, floorDb[i] + FLOOR_RISE_DB_S * dt);

    raw[i] = fmaxf(0, levelDb[i] - floorDb[i]);
    prom[i] = fmaxf(0, raw[i] + offsets[i]);
  }

  if (calibrating) {
    for (int i = 0; i < 3; i++) calSum[i] += raw[i];
    calCount++;
    if (now - calStart >= CAL_SECONDS * 1000) finishCalibration();
  }

  for (int i = 0; i < 3; i++) history[historyIndex][i] = prom[i];
  historyIndex = (historyIndex + 1) % AVG_WINDOWS;
  if (historyCount < AVG_WINDOWS) historyCount++;
  float avg[3] = {0, 0, 0};
  for (int k = 0; k < historyCount; k++) for (int i = 0; i < 3; i++) avg[i] += history[k][i] / historyCount;
  float bearing = 0, strength = 0;
  bool hasDir = direction(avg, bearing, strength);

  uint8_t flags = (calibrating ? FLAG_CALIBRATING : 0) | (clipped ? FLAG_CLIPPING : 0) |
                  (isCalibrated() ? FLAG_CALIBRATED : 0) | (calFailed ? FLAG_CAL_FAILED : 0);
  notify(now, prom, floorDb, flags);

  char dir[16];
  if (hasDir) snprintf(dir, sizeof(dir), "%.0f", bearing); else strcpy(dir, "null");
  Serial.printf("{\"t\":%lu,\"seq\":%u,\"p\":[%.1f,%.1f,%.1f],\"lvl\":[%.1f,%.1f,%.1f],\"floor\":[%.1f,%.1f,%.1f],"
                "\"avg\":[%.1f,%.1f,%.1f],\"bearing\":%s,\"strength\":%.2f,\"n\":%lu,\"cal\":%d,\"clip\":%d,\"ble\":%d}\n",
                (unsigned long)now, seqNo, prom[0], prom[1], prom[2], levelDb[0], levelDb[1], levelDb[2],
                floorDb[0], floorDb[1], floorDb[2], avg[0], avg[1], avg[2], dir, strength,
                (unsigned long)nSamples, calibrating ? 1 : 0, clipped ? 1 : 0, bleConnected ? 1 : 0);
  seqNo++;
}

static void handleCommand(uint8_t c) {
  if (c == 'c' || c == 'C' || c == 0x01) startCalibration();
  else if (c == 'r' || c == 'R' || c == 0x02) resetCalibration();
  else if (c == 'i' || c == 'I') printInfo();
}

void setup() {
  Serial.setTxBufferSize(4096);
  Serial.begin(115200);
  // Never wait for the USB host. By default a write waits up to 100 ms when the Mac has the port connected but no
  // program reads it; at 10 lines a second that stalled sampling and BLE for many seconds (seen: a 28 s gap, then a
  // window with 1 sample). Unread lines are dropped instead.
  Serial.setTxTimeoutMs(0);
  analogReadResolution(12);
  for (int i = 0; i < 3; i++) analogSetPinAttenuation(PINS[i], ADC_11db);

  // How long do three analogRead take? Sample as close to TARGET_RATE_HZ as that allows, with 25 % headroom
  // for the window maths, serial and BLE.
  uint32_t a = micros();
  for (int i = 0; i < 300; i++) { analogRead(PINS[0]); analogRead(PINS[1]); analogRead(PINS[2]); }
  frameUs = (micros() - a) / 300.0f;
  periodUs = max((uint32_t)(1000000UL / TARGET_RATE_HZ), (uint32_t)ceilf(frameUs * 1.25f));

  loadOffsets();
  setupBLE();
  delay(300);
  printInfo();
  Serial.println("#READY 'c' = calibrate (steady sound from the middle, 5 s), 'r' = reset calibration, 'i' = info");

  resetWindow();
  windowStart = millis();
  nextT = micros() + 1000;
}

void loop() {
  while (Serial.available()) handleCommand(Serial.read());
  if (pendingCommand) { uint8_t c = pendingCommand; pendingCommand = 0; handleCommand(c); }

  // Sample for one window at a steady rate.
  while ((int32_t)(micros() - nextT) < 0) { }
  uint32_t t = micros();
  if ((int32_t)(t - nextT) > (int32_t)(10 * periodUs)) nextT = t;   // after a long pause (BLE, serial) just carry on
  nextT += periodUs;
  for (int i = 0; i < 3; i++) {
    int v = analogRead(PINS[i]);
    if (v >= ADC_MAX) clipped = true;
    if (v < winMin[i]) winMin[i] = v;
    float above = v - (rest[i] < 0 ? 0 : rest[i]);
    if (above > 0) sumSq[i] += (double)above * above;
  }
  nSamples++;

  uint32_t now = millis();
  if (now - windowStart >= WINDOW_MS) {
    finishWindow(now);
    resetWindow();
    windowStart += WINDOW_MS;
    if (now - windowStart >= WINDOW_MS) windowStart = now;   // fell behind: don't try to catch up
  }
}
