// Desk bus sniffer for QMOBILI MOTION / SHD03-3 control box
//
// Step 1 (activity mode, default): watches 5 candidate wires and prints, every second,
//   how many edges each line had and the shortest pulse seen -> estimated baud rate.
// Step 2 (sniff mode): decode one line as UART and hex-dump the bytes.
//
// Serial Monitor @ 115200, line ending "Newline". Commands:
//   a                 -> activity mode
//   s <bb> <baud>     -> sniff breadboard position <bb> (2,3,4,7,8) at <baud>, e.g. "s 4 9600"
//   s <bb> <baud> i   -> same, but inverted logic
//   f <hex>           -> frame mode: split stream at sync byte <hex> (e.g. "f 5A") and only
//                        print frames that differ from the previous one (with repeat count)
//   f                 -> back to raw dump
//
// WIRING (ESP32 powered by USB only, do NOT connect the desk's 5V):
//   Desk GND (BB pos 5, blue)  -> ESP32 GND
//   Each data wire -> 10k -> GPIO, and GPIO -> 20k -> GND   (5V becomes ~3.3V)

struct Line { const char* name; uint8_t bb; uint8_t gpio; };
Line lines[] = {
  {"BB2 green-white  (RJ45 pin 3)", 2, 25},
  {"BB3 orange       (RJ45 pin 2)", 3, 26},
  {"BB4 orange-white (RJ45 pin 1)", 4, 27},
  {"BB7 brown        (RJ45 pin 8)", 7, 32},
  {"BB8 brown-white  (RJ45 pin 7)", 8, 33},
};
const int N = sizeof(lines) / sizeof(lines[0]);

volatile uint32_t edges[N];
volatile int64_t lastEdge[N];
volatile uint32_t minPulse[N];

enum Mode { ACTIVITY, SNIFF };
Mode mode = ACTIVITY;
int sniffIdx = -1;

// Frame mode state
int syncByte = -1;              // -1 = raw dump
uint8_t frame[64], lastFrame[64];
int frameLen = 0, lastLen = 0;
uint32_t repeats = 0;

void printFrame(const uint8_t* f, int len) {
  Serial.printf("%8lu ms: ", (unsigned long)millis());
  for (int i = 0; i < len; i++) Serial.printf("%02X ", f[i]);
}

void finishFrame() {
  if (frameLen == 0) return;
  if (frameLen == lastLen && memcmp(frame, lastFrame, frameLen) == 0) {
    repeats++;
  } else {
    if (lastLen > 0) Serial.printf("  (x%lu)\n", (unsigned long)(repeats + 1));
    printFrame(frame, frameLen);
    memcpy(lastFrame, frame, frameLen);
    lastLen = frameLen;
    repeats = 0;
  }
  frameLen = 0;
}

void resetFrames() { frameLen = 0; lastLen = 0; repeats = 0; }

void IRAM_ATTR onEdge(void* arg) {
  int i = (int)(intptr_t)arg;
  int64_t now = esp_timer_get_time();
  uint32_t d = (uint32_t)(now - lastEdge[i]);
  lastEdge[i] = now;
  edges[i]++;
  if (d > 2 && d < minPulse[i]) minPulse[i] = d;
}

void resetCounters() {
  for (int i = 0; i < N; i++) { edges[i] = 0; minPulse[i] = UINT32_MAX; }
}

uint32_t nearestBaud(uint32_t pulseUs) {
  const uint32_t bauds[] = {1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200};
  float est = 1e6f / pulseUs;
  uint32_t best = bauds[0];
  for (uint32_t b : bauds) if (fabsf(b - est) < fabsf(best - est)) best = b;
  return best;
}

void startActivity() {
  Serial2.end();
  for (int i = 0; i < N; i++) {
    pinMode(lines[i].gpio, INPUT);
    attachInterruptArg(lines[i].gpio, onEdge, (void*)(intptr_t)i, CHANGE);
  }
  resetCounters();
  mode = ACTIVITY;
  Serial.println("\n== ACTIVITY MODE == (press keypad buttons and watch which lines move)");
}

void startSniff(int bb, uint32_t baud, bool invert) {
  int idx = -1;
  for (int i = 0; i < N; i++) if (lines[i].bb == bb) idx = i;
  if (idx < 0) { Serial.println("Unknown breadboard position. Use 2,3,4,7 or 8."); return; }
  for (int i = 0; i < N; i++) detachInterrupt(lines[i].gpio);
  Serial2.begin(baud, SERIAL_8N1, lines[idx].gpio, -1, invert);
  resetFrames();
  sniffIdx = idx;
  mode = SNIFF;
  Serial.printf("\n== SNIFF %s @ %lu baud%s == (type 'a' to go back)\n",
                lines[idx].name, (unsigned long)baud, invert ? " INVERTED" : "");
}

void handleCommand(String cmd) {
  cmd.trim();
  if (cmd == "a") { startActivity(); return; }
  if (cmd.startsWith("f")) {
    unsigned int v;
    if (sscanf(cmd.c_str(), "f %x", &v) == 1 && v <= 0xFF) {
      syncByte = v;
      Serial.printf("\nFrame mode: sync on %02X, printing changes only\n", syncByte);
    } else {
      syncByte = -1;
      Serial.println("\nRaw dump mode");
    }
    resetFrames();
    return;
  }
  if (cmd.startsWith("s")) {
    int bb = 0; unsigned long baud = 0; char inv = 0;
    int n = sscanf(cmd.c_str(), "s %d %lu %c", &bb, &baud, &inv);
    if (n >= 2) { startSniff(bb, baud, n == 3 && inv == 'i'); return; }
  }
  Serial.println("Commands: a | s <bb> <baud> [i]");
}

void setup() {
  Serial.begin(115200);
  delay(500);
  startActivity();
}

void loop() {
  if (Serial.available()) handleCommand(Serial.readStringUntil('\n'));

  if (mode == ACTIVITY) {
    static uint32_t last = 0;
    if (millis() - last >= 1000) {
      last = millis();
      Serial.println("----------------------------------------------------------------");
      for (int i = 0; i < N; i++) {
        noInterrupts();
        uint32_t e = edges[i], mp = minPulse[i];
        edges[i] = 0; minPulse[i] = UINT32_MAX;
        interrupts();
        Serial.printf("%s  level=%d  edges/s=%6lu", lines[i].name,
                      digitalRead(lines[i].gpio), (unsigned long)e);
        if (e > 1) Serial.printf("  minPulse=%4luus  ~%lu baud", (unsigned long)mp,
                                 (unsigned long)nearestBaud(mp));
        Serial.println();
      }
    }
  } else if (syncByte >= 0) {
    while (Serial2.available()) {
      uint8_t b = Serial2.read();
      if (b == syncByte) finishFrame();
      if (frameLen < (int)sizeof(frame)) frame[frameLen++] = b;
    }
  } else {
    // Print bytes in hex; start a new line when the bus is quiet for >8 ms (= one packet per line)
    static uint32_t lastByte = 0;
    static bool lineOpen = false;
    while (Serial2.available()) {
      uint8_t b = Serial2.read();
      if (!lineOpen) { Serial.printf("%8lu ms: ", (unsigned long)millis()); lineOpen = true; }
      Serial.printf("%02X ", b);
      lastByte = millis();
    }
    if (lineOpen && millis() - lastByte > 8) { Serial.println(); lineOpen = false; }
  }
}
