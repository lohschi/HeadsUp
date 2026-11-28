// Schallrichtungs-Erkennung (v3: angepasst an den T-Aufbau 40 / 40 / 57 cm)
// ESP32-S3-DevKitC-1 + 3x DFRobot DFR0034 Analog Sound Sensor
//
// Aufbau (Draufsicht, Blickrichtung = zum kurzen Arm):
//
//                    S1  (Ende des kurzen Arms) = VORNE (0°)
//                  /    \
//           40 cm /      \ 40 cm
//                /        \
//   LINKS (270°) S2 --ESP-- S3  RECHTS (90°)
//              (lange Leiste, 57 cm)
//
// -> rechtwinkliges Dreieck, rechter Winkel bei S1.
//
// Verkabelung (alle 3 Sensoren):
//   Rot   (VCC)    -> 3V3
//   Schwarz (GND)  -> GND
//   Signal: S1 -> GPIO4, S2 -> GPIO5, S3 -> GPIO6
//   Anders verkabelt? Dann einfach die Zeilen in MIC_POS_CM tauschen.
//
// Serial Monitor: 115200 Baud
// Im Serial Monitor "c" + Enter senden = neu kalibrieren (z.B. nach Raumwechsel)

#include <Arduino.h>
#include <math.h>

// ================= Einstellungen =================
const bool     PLOT_MODE       = false;  // true = Rohwerte fuer den Serial Plotter (Sensortest)

// Mikrofon-Positionen in cm. Nullpunkt = Mitte der langen Leiste.
// x zeigt nach rechts (Richtung S3), y nach vorne (Richtung S1).
// Gemessen wird immer von Mikrofon-Kapsel zu Mikrofon-Kapsel.
const float MIC_POS_CM[3][2] = {
  {   0.0f, 28.3f },   // S1 an GPIO4: Ende kurzer Arm          (vorne)
  { -28.3f,  0.0f },   // S2 an GPIO5: linkes Ende lange Leiste  (links)
  {  28.3f,  0.0f },   // S3 an GPIO6: rechtes Ende lange Leiste (rechts)
};

const int      THRESHOLD_MIN   = 60;     // Mindest-Schwelle (ADC-Einheiten). Kleiner = empfindlicher
const float    NOISE_FACTOR    = 8.0f;   // Schwelle = max(THRESHOLD_MIN, NOISE_FACTOR * Grundrauschen)
                                         // lauter Raum -> 10-15, leiser Raum -> 6-8
const uint32_t WINDOW_US       = 2200;   // > groesster Mikrofonabstand / 343 m/s (57 cm -> 1660 us)
const uint32_t DEADTIME_MS     = 350;    // Pause nach einem Ereignis (Echos ignorieren)
const float    PLAUSI_TOL      = 0.5f;   // Plausibilitaetscheck: Laenge des Richtungsvektors muss
                                         // zwischen 1-TOL und 1+TOL liegen, sonst verwerfen
const bool     SHOW_REJECTED   = false;  // true = auch verworfene/unvollstaendige Ereignisse anzeigen
const float    SPEED_OF_SOUND  = 343.0f; // m/s bei ca. 20 °C
// =================================================

const int PINS[3] = {4, 5, 6};
float baseline[3];
float threshold[3];
float posX[3], posY[3];   // in Metern

const char* sectorName(float a) {
  static const char* names[8] = {
    "vorne", "vorne rechts", "rechts", "hinten rechts",
    "hinten", "hinten links", "links", "vorne links"
  };
  int idx = (int)((a + 22.5f) / 45.0f) % 8;
  return names[idx];
}

// Ruhewert und Grundrauschen jedes Sensors messen, Schwelle daraus ableiten
void calibrate() {
  Serial.println("Kalibriere - bitte 1 Sekunde still sein...");
  const int N = 2000;
  double sum[3] = {0, 0, 0}, sumSq[3] = {0, 0, 0};
  for (int n = 0; n < N; n++) {
    for (int i = 0; i < 3; i++) {
      int v = analogRead(PINS[i]);
      sum[i] += v;
      sumSq[i] += (double)v * v;
    }
    delayMicroseconds(400);
  }
  for (int i = 0; i < 3; i++) {
    baseline[i] = sum[i] / N;
    float var = sumSq[i] / N - baseline[i] * baseline[i];
    float noise = sqrtf(var > 0 ? var : 0);
    threshold[i] = fmaxf((float)THRESHOLD_MIN, NOISE_FACTOR * noise);
    Serial.printf("S%d: Ruhewert=%.0f  Rauschen=%.1f  Schwelle=%.0f\n",
                  i + 1, baseline[i], noise, threshold[i]);
  }
  Serial.println("Bereit - klatsch mal!");
}

void setup() {
  Serial.begin(115200);
  delay(1500);

  analogReadResolution(12);
  for (int i = 0; i < 3; i++) analogSetPinAttenuation(PINS[i], ADC_11db);

  for (int i = 0; i < 3; i++) {
    posX[i] = MIC_POS_CM[i][0] / 100.0f;
    posY[i] = MIC_POS_CM[i][1] / 100.0f;
  }

  calibrate();
}

void loop() {
  // "c" im Serial Monitor -> neu kalibrieren
  if (Serial.available()) {
    char ch = Serial.read();
    if (ch == 'c' || ch == 'C') calibrate();
  }

  // ---- Modus 1: Sensortest fuer den Serial Plotter ----
  if (PLOT_MODE) {
    Serial.printf("S1:%d,S2:%d,S3:%d\n",
                  analogRead(PINS[0]), analogRead(PINS[1]), analogRead(PINS[2]));
    delay(2);
    return;
  }

  // ---- Modus 2: Richtung erkennen ----
  uint32_t t[3] = {0, 0, 0};
  bool hit[3] = {false, false, false};
  int first = -1;

  for (int i = 0; i < 3; i++) {
    int v = analogRead(PINS[i]);
    if (fabsf(v - baseline[i]) > threshold[i]) {
      t[i] = micros();
      hit[i] = true;
      first = i;
      break;
    }
  }
  if (first < 0) return;

  // Zeitfenster: auf die anderen beiden Sensoren warten
  uint32_t start = t[first];
  while (micros() - start < WINDOW_US) {
    for (int i = 0; i < 3; i++) {
      if (hit[i]) continue;
      int v = analogRead(PINS[i]);
      if (fabsf(v - baseline[i]) > threshold[i]) {
        t[i] = micros();
        hit[i] = true;
      }
    }
  }

  if (!(hit[0] && hit[1] && hit[2])) {
    if (SHOW_REJECTED) Serial.printf("Zuerst: S%d  |  unvollstaendig (zu leise / Stoergeraeusch)\n", first + 1);
    delay(DEADTIME_MS);
    return;
  }

  int32_t dt2 = (int32_t)(t[1] - t[0]);
  int32_t dt3 = (int32_t)(t[2] - t[0]);

  // Ebene Welle: (p_i - p_1) * u = -c * dt_i  ->  2x2-Gleichungssystem fuer Richtung u
  float dx1 = posX[1] - posX[0], dy1 = posY[1] - posY[0];
  float dx2 = posX[2] - posX[0], dy2 = posY[2] - posY[0];
  float b1 = -SPEED_OF_SOUND * dt2 * 1e-6f;
  float b2 = -SPEED_OF_SOUND * dt3 * 1e-6f;
  float det = dx1 * dy2 - dx2 * dy1;
  float ux = (b1 * dy2 - b2 * dy1) / det;
  float uy = (dx1 * b2 - dx2 * b1) / det;

  // Plausibilitaet: bei einem echten Schall von weiter weg ist |u| ungefaehr 1
  float len = sqrtf(ux * ux + uy * uy);
  if (len < 1.0f - PLAUSI_TOL || len > 1.0f + PLAUSI_TOL) {
    if (SHOW_REJECTED) Serial.printf("Zuerst: S%d  |  verworfen (|u|=%.2f, Echo/Stoerung?)\n", first + 1, len);
    delay(DEADTIME_MS);
    return;
  }

  float angle = atan2f(ux, uy) * RAD_TO_DEG;   // 0° = vorne (S1), 90° = rechts (S3), 270° = links (S2)
  if (angle < 0) angle += 360.0f;

  Serial.printf("Zuerst: S%d  |  dt2=%ld us  dt3=%ld us  |  Richtung: %.0f Grad (%s)\n",
                first + 1, (long)dt2, (long)dt3, angle, sectorName(angle));

  delay(DEADTIME_MS);   // Echos abklingen lassen
}
