// Aufnahme: streamt alle 3 Sound-Sensoren als Rohdaten per USB an den Mac
// ESP32-S3-DevKitC-1 + 3x DFRobot DFR0034
//
// Gegenstueck auf dem Mac: record.py (speichert WAV-Audio, Richtungen, Pegel, Rohdaten)
//
// Verkabelung wie bei schallrichtung.ino:
//   S1 (kurzer Arm, vorne)          -> GPIO4
//   S2 (lange Leiste, links)        -> GPIO5
//   S3 (lange Leiste, rechts)       -> GPIO6
//
// Protokoll: Host sendet 'S' = Start, 'X' = Stopp.
// Nach 'S' kommt eine Textzeile "#INFO {...}", danach binaere Bloecke:
//   magic A5 5A 'S' '3' | seq u32 | tStart u32 | tEnd u32 | nFrames u16 | waits u16 | nFrames*3 x u16
// (little endian, tStart/tEnd = micros() des ersten/letzten Frames im Block)

#include <Arduino.h>
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"

const int      PINS[3]          = {4, 5, 6};
const uint32_t TARGET_RATE_HZ   = 8000;   // Abtastrate pro Sensor (wird automatisch gesenkt, falls zu schnell)
const int      FRAMES_PER_BLOCK = 256;
const int      NUM_BLOCKS       = 32;     // Puffer: 32 Bloecke = ca. 1 Sekunde

struct __attribute__((packed)) Block {
  uint8_t  magic[4];
  uint32_t seq;
  uint32_t tStart;
  uint32_t tEnd;
  uint16_t nFrames;
  uint16_t waits;                         // wie oft der Puffer voll war (Datenstau)
  uint16_t data[FRAMES_PER_BLOCK * 3];
};

static Block          pool[NUM_BLOCKS] __attribute__((aligned(4)));   // 1556 B pro Block -> alle 4-Byte-ausgerichtet
static QueueHandle_t  freeQ, fullQ;
static volatile bool  running   = false;
static uint32_t       periodUs  = 125;
static uint32_t       seqNo     = 0;
static uint32_t       nextT     = 0;
static uint16_t       waitCount = 0;

// Laeuft auf Kern 0: schickt fertige Bloecke per USB raus
void senderTask(void*) {
  Block* b;
  for (;;) {
    if (xQueueReceive(fullQ, &b, portMAX_DELAY) == pdTRUE) {
      Serial.write((const uint8_t*)b, sizeof(Block));
      xQueueSend(freeQ, &b, portMAX_DELAY);
    }
  }
}

void startRecording() {
  running = false;
  // warten, bis alte Bloecke raus sind
  while (uxQueueMessagesWaiting(fullQ) > 0) delay(1);
  delay(20);

  // Messen, wie lange 3 analogRead dauern -> Abtastperiode festlegen
  uint32_t a = micros();
  for (int i = 0; i < 300; i++) {
    analogRead(PINS[0]); analogRead(PINS[1]); analogRead(PINS[2]);
  }
  float frameUs = (micros() - a) / 300.0f;
  uint32_t minPeriod = (uint32_t)ceilf(frameUs * 1.25f);
  periodUs = max((uint32_t)(1000000UL / TARGET_RATE_HZ), minPeriod);

  Serial.printf("\n#INFO {\"target_rate_hz\":%lu,\"period_us\":%lu,\"frame_read_us\":%.2f,"
                "\"channel_skew_us\":%.2f,\"frames_per_block\":%d,\"pins\":[%d,%d,%d]}\n",
                (unsigned long)TARGET_RATE_HZ, (unsigned long)periodUs, frameUs, frameUs / 3.0f,
                FRAMES_PER_BLOCK, PINS[0], PINS[1], PINS[2]);
  Serial.flush();

  seqNo = 0;
  waitCount = 0;
  nextT = micros() + 2000;
  running = true;
}

void setup() {
  Serial.setTxBufferSize(16384);
  Serial.begin(921600);   // bei nativem USB egal, beim UART-Port noetig

  analogReadResolution(12);
  for (int i = 0; i < 3; i++) analogSetPinAttenuation(PINS[i], ADC_11db);

  freeQ = xQueueCreate(NUM_BLOCKS, sizeof(Block*));
  fullQ = xQueueCreate(NUM_BLOCKS, sizeof(Block*));
  const uint8_t MAGIC[4] = {0xA5, 0x5A, 'S', '3'};
  for (int i = 0; i < NUM_BLOCKS; i++) {
    memcpy(pool[i].magic, MAGIC, 4);
    Block* p = &pool[i];
    xQueueSend(freeQ, &p, 0);
  }
  xTaskCreatePinnedToCore(senderTask, "sender", 4096, nullptr, 2, nullptr, 0);

  delay(500);
  Serial.println("#READY - 'S' = Aufnahme starten, 'X' = stoppen (am besten mit record.py)");
}

void loop() {
  while (Serial.available()) {
    char c = Serial.read();
    if (c == 'S') startRecording();
    else if (c == 'X') running = false;
  }
  if (!running) { delay(2); return; }

  Block* b;
  if (xQueueReceive(freeQ, &b, 0) != pdTRUE) {
    waitCount++;                                  // Mac liest zu langsam -> Luecke
    xQueueReceive(freeQ, &b, portMAX_DELAY);
  }

  b->seq = seqNo++;
  b->nFrames = FRAMES_PER_BLOCK;
  b->waits = waitCount;

  uint32_t tFirst = 0, tLast = 0;
  for (int f = 0; f < FRAMES_PER_BLOCK; f++) {
    while ((int32_t)(micros() - nextT) < 0) { }  // exakt takten
    uint32_t now = micros();
    if ((int32_t)(now - nextT) > (int32_t)(10 * periodUs)) nextT = now;  // nach Stau neu synchronisieren
    if (f == 0) tFirst = now;
    tLast = now;
    b->data[f * 3 + 0] = analogRead(PINS[0]);
    b->data[f * 3 + 1] = analogRead(PINS[1]);
    b->data[f * 3 + 2] = analogRead(PINS[2]);
    nextT += periodUs;
  }
  b->tStart = tFirst;
  b->tEnd   = tLast;
  xQueueSend(fullQ, &b, portMAX_DELAY);
}
