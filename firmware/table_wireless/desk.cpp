#include "desk.h"
#include "relay.h"
#include <Preferences.h>

// Wiring (see README):
//   GPIO 26 <- divider <- orange, keypad side      (keypad -> box packets)
//   GPIO 27 <- divider <- orange-white             (box -> keypad display packets)
//   GPIO 17 -> level shifter LV1/HV1 -> orange, box side (only used in bridge mode)
static const int PIN_KEYPAD_RX = 26;
static const int PIN_BOX_RX = 27;
static const int PIN_BOX_TX = 17;

#define KeypadBus Serial2   // RX from keypad, TX to box
#define BoxBus Serial1      // RX from box (display data)

static DeskState st;
static bool bridge = false;
static bool debug = false;

// Written by the web server task, read by loop(): guard with a spinlock.
static portMUX_TYPE injectMux = portMUX_INITIALIZER_UNLOCKED;
static uint8_t injectKey = 0;
static uint32_t injectUntil = 0;
static uint32_t lastSentMs = 0;
static uint32_t lastHeightChangeMs = 0;
static float savedHeight = NAN;   // last height written to flash (survives reboot)

// go-to-height state (owned by loop(); requests from the web task go through goRequest/goAbortReq)
enum class GoState : uint8_t { IDLE, WAKE, MOVE, SETTLE };
static GoState gs = GoState::IDLE;
static float goRequest = NAN;             // guarded by injectMux
static volatile bool goAbortReq = false;
static float goTarget = NAN, lastSeenH = NAN;
static uint8_t goDir = 0;
static uint32_t goStart = 0, lastProgressMs = 0, settleSince = 0;
static int corrections = 0;
static char goStatus[72] = "";
static float limitMin = NAN, limitMax = NAN;   // end stops found by driving into them (saved)
static void goStep();

// Wake-safe preset press (used by the schedule). While the display is dark, the box treats the
// first press as "wake up" only, so a single preset tap from an unattended desk did nothing.
static volatile uint8_t presetStage = 0;   // 0 idle, 1 woke the display, 2 preset pressed
static uint8_t presetKey = 0;
static uint32_t presetT0 = 0;
static void presetStep();

// Learned motion model (saved in flash, refined after every move):
//   run-on after releasing a held key  = runOn[dir] (s) * speed at release (cm/s)
//   a correction tap of t ms moves about t / tapGain cm; taps shorter than tapMin don't move it
static float runOnUp = 0.30f, runOnDown = 0.30f;
static float tapGain = 700.0f;            // ms per cm (after TAP_DEAD)
static float tapMin = 120.0f;             // ms
static bool modelDirty = false;
static float& runOn(uint8_t dir) { return dir == Key::UP ? runOnUp : runOnDown; }

// release bookkeeping
static float stopHeight = NAN, stopSpeed = 0;
static float tapStartH = NAN;
static uint8_t tapDir = 0;
static float tapMs = 0;
static bool tapMicro = false;
static int32_t visited[8];        // heights (in 0.1 cm) seen before each correction of this move
static int visitedN = 0;
static constexpr float TAP_DEAD = 150.0f;   // ms of a tap before the motor actually moves

// recent height changes while holding, for the speed estimate
static float histH[6];
static uint32_t histT[6];
static int histN = 0;

// Save the height once the desk has been still for a few seconds (a few flash writes per day).
static void persistHeight() {
  if (isnan(st.height) || st.moving || st.height == savedHeight) return;
  if (millis() - lastHeightChangeMs < 3000) return;
  Preferences p;
  p.begin("desk", false);
  p.putFloat("height", st.height);
  p.end();
  savedHeight = st.height;
}

// ---------- generic frame parser with resync ----------
struct Parser { uint8_t buf[8]; uint8_t len = 0; };

static bool validKeypad(const uint8_t* f) {
  return ((f[1] + f[2] + f[3]) & 0xFF) == f[4] && (f[2] ^ f[3]) == 0xFF;
}
static bool validBox(const uint8_t* f) {
  return ((f[1] + f[2] + f[3] + f[4]) & 0xFF) == f[5];
}

// Returns true when p.buf holds a complete valid frame.
static bool feed(Parser& p, uint8_t b, uint8_t sync, uint8_t flen, bool (*valid)(const uint8_t*)) {
  if (p.len == 0 && b != sync) return false;
  p.buf[p.len++] = b;
  if (p.len < flen) return false;
  if (valid(p.buf)) { p.len = 0; return true; }
  // bad frame: resync on the next sync byte inside the buffer
  for (uint8_t i = 1; i < flen; i++) {
    if (p.buf[i] == sync) { memmove(p.buf, p.buf + i, flen - i); p.len = flen - i; return false; }
  }
  p.len = 0;
  return false;
}

static Parser kp, bp;

// ---------- 7-segment decoding ----------
static char segChar(uint8_t s) {
  switch (s & 0x7F) {
    case 0x3F: return '0'; case 0x06: return '1'; case 0x5B: return '2'; case 0x4F: return '3';
    case 0x66: return '4'; case 0x6D: return '5'; case 0x7D: return '6'; case 0x07: return '7';
    case 0x7F: return '8'; case 0x6F: return '9'; case 0x00: return ' '; case 0x40: return '-';
    case 0x79: return 'E'; case 0x71: return 'F'; case 0x38: return 'L'; case 0x76: return 'H';
    case 0x73: return 'P'; case 0x50: return 'r'; case 0x5E: return 'd'; case 0x77: return 'A';
    case 0x39: return 'C'; case 0x5C: return 'o'; case 0x54: return 'n'; case 0x3E: return 'U';
    case 0x78: return 't'; case 0x74: return 'h'; case 0x1C: return 'u';
    case 0x27: return '7';   // "7" drawn with the upper-left bar too
    case 0x67: return '9';   // "9" drawn without the bottom bar
    default:   return '?';
  }
}

// ---------- sending to the box ----------
static void sendToBox(uint8_t key) {
  uint8_t f[5] = {0xA5, 0x00, key, (uint8_t)(0xFF - key), 0xFF};  // checksum is always FF
  KeypadBus.write(f, 5);
  lastSentMs = millis();
}

static uint8_t outgoingKey(uint8_t physical) {
  uint8_t k = 0;
  portENTER_CRITICAL(&injectMux);
  if (physical) injectKey = 0;    // the real keypad always wins (and cancels our press)
  else if (injectKey && (int32_t)(millis() - injectUntil) < 0) k = injectKey;
  else injectKey = 0;
  portEXIT_CRITICAL(&injectMux);
  return physical ? physical : k;
}

static void onKeypadFrame(uint8_t key) {
  if (debug && key != st.keypadKey) Serial.printf("[keypad] %s\n", keyName(key));
  st.keypadKey = key;
  st.lastKeypadFrameMs = millis();
  if (key == Key::M) st.lastMPressMs = st.lastKeypadFrameMs;
  if (bridge) sendToBox(outgoingKey(key));
}

static void onBoxFrame(const uint8_t* f) {
  uint32_t now = millis();
  st.lastBoxFrameMs = now;

  char txt[8]; int n = 0;
  bool on = false, numeric = true;
  for (int i = 1; i <= 3; i++) {
    uint8_t s = f[i];
    if (s) on = true;
    char c = segChar(s);
    if (c == ' ' && n == 0) continue;     // skip leading blanks
    if (c < '0' || c > '9') numeric = false;
    txt[n++] = c;
    if (s & 0x80) txt[n++] = '.';
  }
  while (n > 0 && txt[n - 1] == ' ') n--;
  txt[n] = 0;

  if (debug && strcmp(txt, st.display) != 0) Serial.printf("[display] '%s'\n", txt);
  strcpy(st.display, txt);
  st.displayOn = on;

  if (debug && strchr(txt, '?')) Serial.printf("[display] unknown segments: %02X %02X %02X\n", f[1], f[2], f[3]);

  // Letters on the display, e.g. "Hot" (overheat lockout). Only counts as an error once the
  // same text has been shown for 0.5 s (a single odd frame while moving is not an error).
  // Remembered while the display is dark; cleared once a normal height is shown again.
  static char errCandidate[8] = "";
  static uint32_t errSince = 0;
  if (on && n > 0) {
    if (numeric) {
      st.displayError = false;
      errCandidate[0] = 0;
    } else if (strcmp(errCandidate, txt) != 0) {
      strcpy(errCandidate, txt);
      errSince = now;
    } else if (now - errSince >= 500) {
      st.displayError = true;
      strncpy(st.lastError, txt, sizeof(st.lastError) - 1);
      st.lastErrorMs = now;
    }
  }
  if (on && numeric && n > 0) {
    float h = atof(txt);
    if (isnan(st.height) || h != st.height) lastHeightChangeMs = now;
    st.height = h;
  }
  st.moving = lastHeightChangeMs && (now - lastHeightChangeMs < 1000);
}

// ---------- public API ----------
static void beginKeypadBus() {
  KeypadBus.end();
  KeypadBus.begin(9600, SERIAL_8N1, PIN_KEYPAD_RX, bridge ? PIN_BOX_TX : -1);
  KeypadBus.setRxFIFOFull(1);   // low latency: hand over every byte immediately
  if (!bridge) pinMode(PIN_BOX_TX, INPUT);  // keep the TX pin high-impedance
}

void deskBegin() {
  Preferences p;
  p.begin("desk", true);
  bridge = p.getBool("bridge", false);
  savedHeight = p.getFloat("height", NAN);
  runOnUp = p.getFloat("roUp", 0.30f);
  runOnDown = p.getFloat("roDn", 0.30f);
  tapGain = constrain(p.getFloat("tapGain2", 700.0f), 200.0f, 2000.0f);
  limitMin = p.getFloat("limMin", NAN);
  limitMax = p.getFloat("limMax", NAN);
  tapMin = constrain(p.getFloat("tapMin", 60.0f), 40.0f, 150.0f);   // taps of 40-140 ms all move it
  p.end();
  st.height = savedHeight;   // known height right after boot, even with the display off

  BoxBus.begin(9600, SERIAL_8N1, PIN_BOX_RX, -1);
  BoxBus.setRxFIFOFull(1);
  beginKeypadBus();
  relayUpdate(bridge);   // switch the box over to the ESP32 only once the UART is running
}

void deskLoop() {
  while (KeypadBus.available()) {
    uint8_t b = KeypadBus.read();
    if (feed(kp, b, 0xA5, 5, validKeypad)) onKeypadFrame(kp.buf[2]);
  }
  while (BoxBus.available()) {
    uint8_t b = BoxBus.read();
    if (feed(bp, b, 0x5A, 6, validBox)) onBoxFrame(bp.buf);
  }
  // Keypad silent (unplugged / broken)? Keep feeding the box ourselves.
  if (bridge && millis() - lastSentMs > 50) {
    uint8_t held = (millis() - st.lastKeypadFrameMs < 100) ? st.keypadKey : 0;
    sendToBox(outgoingKey(held));
  }
  if (st.moving && millis() - lastHeightChangeMs >= 1000) st.moving = false;
  goStep();
  presetStep();
  persistHeight();
}

static void inject(uint8_t key, uint32_t holdMs) {
  portENTER_CRITICAL(&injectMux);
  injectKey = key;
  injectUntil = millis() + holdMs;
  portEXIT_CRITICAL(&injectMux);
}

bool deskPress(uint8_t key, uint32_t holdMs) {
  if (!bridge) return false;
  goAbortReq = true;               // any manual press takes over from go-to-height
  presetStage = 0;                 // ... and from a pending scheduled preset
  inject(key, holdMs);
  if (key == Key::M) st.lastMPressMs = millis();   // same "save preset" guard as a keypad M press
  return true;
}

void deskCancel() {
  goAbortReq = true;
  presetStage = 0;
  inject(0, 0);
}

bool deskPressPreset(uint8_t key) {
  if (!bridge) return false;
  goAbortReq = true;
  presetKey = key;
  presetT0 = millis();
  if (st.displayOn) {
    inject(key, 300);
    presetStage = 2;
  } else {
    // Wake with a short DOWN tap rather than the preset itself: if the box ever did act on it,
    // a down tap moves at most a few mm, while a preset would start a drive that the real
    // press 0.7 s later might stop again.
    inject(Key::DOWN, 150);
    presetStage = 1;
  }
  if (debug) Serial.printf("[preset] %s, display %s\n", keyName(key), st.displayOn ? "on" : "dark: waking first");
  return true;
}

bool deskPresetWokeDisplay() { return presetStage == 1; }

static void presetStep() {
  if (!presetStage) return;
  uint32_t now = millis();
  if (st.keypadKey) { presetStage = 0; return; }            // someone is using the keypad
  if (presetStage == 1) {
    if (st.displayOn && now - presetT0 > 700) {             // awake: now the real press
      inject(presetKey, 300);
      presetStage = 2;
      presetT0 = now;
      if (debug) Serial.printf("[preset] display awake, pressing %s\n", keyName(presetKey));
    } else if (now - presetT0 > 4000) {
      presetStage = 0;                                      // display never woke: give up
      if (debug) Serial.println("[preset] display did not wake, giving up");
    }
  } else if (now - presetT0 > 500) {
    presetStage = 0;                                        // press done
  }
}

// ---------- go to height ----------
// Exact positioning. Far away: hold up/down (renewing a 250 ms hold every loop, so a hang
// releases the key) and release early by the predicted run-on (learned run-on time x current
// speed). Close by: correction taps sized from the learned tap gain. Repeats until the
// display shows exactly the target (0.1 cm below 100, whole cm from 100 up).
static constexpr float GOTO_MIN = 50.0f, GOTO_MAX = 130.0f;
static constexpr float HOLD_FROM = 2.5f;      // cm: farther than this -> hold, else tap
static constexpr int MAX_CORRECTIONS = 20;

static float roundTarget(float t) { return t >= 99.95f ? roundf(t) : roundf(t * 10) / 10; }
static bool atTarget(float h) {
  return goTarget >= 100 ? lroundf(h) == lroundf(goTarget) : lroundf(h * 10) == lroundf(goTarget * 10);
}

bool deskGoTo(float target, String& error) {
  if (!bridge) { error = "bridge mode is off"; return false; }
  if (isnan(target) || target < GOTO_MIN || target > GOTO_MAX) {
    error = "height must be " + String(GOTO_MIN, 0) + "-" + String(GOTO_MAX, 0); return false;
  }
  if (!deskBoxOk()) { error = "no data from box"; return false; }
  // refuse while the error is showing, or was seen <20 min ago and the display is dark since
  // (the wake tap of a new move re-checks it anyway)
  if (st.displayError && millis() - st.lastErrorMs < 20UL * 60 * 1000) {
    error = String("desk shows '") + st.lastError + "'";
    if (!strcmp(st.lastError, "Hot")) error += " - overheat protection, wait about 20 min";
    return false;
  }
  if (isnan(st.height)) { error = "height unknown - press any button once"; return false; }
  float t = roundTarget(target);
  if (!isnan(limitMax) && t > limitMax) { error = "desk's top limit is " + String(limitMax, 1); return false; }
  if (!isnan(limitMin) && t < limitMin) { error = "desk's bottom limit is " + String(limitMin, 1); return false; }
  portENTER_CRITICAL(&injectMux);
  goRequest = t;
  portEXIT_CRITICAL(&injectMux);
  return true;
}

String deskGoToStatus() { return goStatus; }
void deskSetLimits(float minH, float maxH) {
  // same resolution as the display: whole cm from 100 up, 0.1 cm below
  if (!isnan(minH)) minH = roundTarget(minH);
  if (!isnan(maxH)) maxH = roundTarget(maxH);
  limitMin = minH;
  limitMax = maxH;
  Preferences p;
  p.begin("desk", false);
  if (isnan(minH)) p.remove("limMin"); else p.putFloat("limMin", minH);
  if (isnan(maxH)) p.remove("limMax"); else p.putFloat("limMax", maxH);
  p.end();
}
float deskLimitMin() { return limitMin; }
float deskLimitMax() { return limitMax; }

static void saveModel() {
  if (!modelDirty) return;
  Preferences p;
  p.begin("desk", false);
  p.putFloat("roUp", runOnUp);
  p.putFloat("roDn", runOnDown);
  p.putFloat("tapGain2", tapGain);
  p.putFloat("tapMin", tapMin);
  p.end();
  modelDirty = false;
}

static void goFinish(const char* fmt, float v) {
  inject(0, 0);
  snprintf(goStatus, sizeof(goStatus), fmt, v);
  gs = GoState::IDLE;
  saveModel();
  if (debug) Serial.printf("[goto] %s  (model: runOn up %.2fs down %.2fs, tap %.0f ms/cm, min %.0f ms)\n",
                           goStatus, runOnUp, runOnDown, tapGain, tapMin);
}

static float speedNow() {   // cm/s over the recent height changes
  if (histN < 3) return 0;
  int n = min(histN, 6);
  int a = (histN - n) % 6, b = (histN - 1) % 6;
  uint32_t dt = histT[b] - histT[a];
  return dt ? fabsf(histH[b] - histH[a]) * 1000.0f / dt : 0;
}

static void startHold(uint8_t dir, uint32_t now) {
  goDir = dir;
  histN = 0;
  lastProgressMs = now;
  gs = GoState::MOVE;
}

static void goStep() {
  uint32_t now = millis();
  float req;
  portENTER_CRITICAL(&injectMux);
  req = goRequest;
  goRequest = NAN;
  portEXIT_CRITICAL(&injectMux);

  if (!isnan(req)) {                         // start (or retarget) a move
    goAbortReq = false;
    goTarget = req;
    corrections = 0;
    visitedN = 0;
    tapDir = 0;
    stopHeight = NAN;
    lastSeenH = st.height;
    goStart = lastProgressMs = settleSince = now;
    snprintf(goStatus, sizeof(goStatus), "moving to %.1f", goTarget);
    if (debug) Serial.printf("[goto] %.1f -> %.1f\n", st.height, goTarget);
    if (atTarget(st.height)) { goFinish("reached %.1f", st.height); return; }
    goDir = goTarget > st.height ? Key::UP : Key::DOWN;
    if (!st.displayOn) { gs = GoState::WAKE; inject(goDir, 150); }   // first press only wakes
    else if (fabsf(goTarget - st.height) >= HOLD_FROM) startHold(goDir, now);
    else { gs = GoState::SETTLE; settleSince = now - 800; }          // go straight to taps
  }
  if (gs == GoState::IDLE) return;

  if (goAbortReq) { goAbortReq = false; goFinish("stopped at %.1f", st.height); return; }
  if (st.keypadKey) { goFinish("stopped (keypad) at %.1f", st.height); return; }
  if (!deskBoxOk()) { goFinish("aborted: no data from box (%.1f)", st.height); return; }
  if (now - goStart > 120000) { goFinish("aborted: timeout at %.1f", st.height); return; }
  if (st.displayError && st.displayOn) {     // e.g. "Hot": the box has locked the motor
    inject(0, 0);
    snprintf(goStatus, sizeof(goStatus), "aborted: desk shows '%s'", st.lastError);
    gs = GoState::IDLE;
    tapDir = 0;                              // don't learn anything from this
    stopHeight = NAN;
    if (debug) Serial.printf("[goto] %s  (model: unchanged)\n", goStatus);
    return;
  }

  float h = st.height;
  if (h != lastSeenH) {
    lastSeenH = h;
    lastProgressMs = now;
    if (gs == GoState::MOVE) { histH[histN % 6] = h; histT[histN % 6] = now; histN++; }
  }

  if (gs == GoState::WAKE) {                 // wake tap sent: wait for the display, then go
    if (now - settleSince > 5000) { goFinish("aborted: display did not wake (%.1f)", h); return; }
    if (st.displayOn && now - settleSince > 600) {
      if (fabsf(goTarget - h) >= HOLD_FROM) startHold(goDir, now);
      else { gs = GoState::SETTLE; settleSince = now - 800; }
    }
    return;
  }

  if (gs == GoState::MOVE) {
    float remaining = goDir == Key::UP ? goTarget - h : h - goTarget;
    float v = speedNow();
    float predicted = runOn(goDir) * v;
    if (remaining <= predicted || remaining <= 0.05f) {
      inject(0, 0);                          // release: the desk rolls on to (about) the target
      stopHeight = h;
      stopSpeed = v;
      gs = GoState::SETTLE;
      settleSince = now;
      if (debug) Serial.printf("[goto] release at %.1f, %.2f cm/s, expect +%.2f cm\n", h, v, predicted);
    } else if (now - lastProgressMs > 3000) {
      // Held for 3 s without movement: we are at an end stop. Remember it (only if the desk did
      // move during this hold, so a blocked/locked desk is not mistaken for a limit).
      if (histN > 0) {
        float& lim = goDir == Key::UP ? limitMax : limitMin;
        lim = h;
        Preferences p;
        p.begin("desk", false);
        p.putFloat(goDir == Key::UP ? "limMax" : "limMin", h);
        p.end();
        goFinish(goDir == Key::UP ? "stopped at top limit %.1f" : "stopped at bottom limit %.1f", h);
      } else {
        goFinish("aborted: desk not moving at %.1f", h);
      }
    } else {
      inject(goDir, 250);                    // keep holding
    }
    return;
  }

  // SETTLE: wait until the desk has stopped, learn from what happened, then check / correct
  if (now - settleSince < 800 || now - lastProgressMs < 800) return;

  if (!isnan(stopHeight)) {                  // after a hold: learn the run-on time
    float actual = goDir == Key::UP ? h - stopHeight : stopHeight - h;
    if (stopSpeed > 0.5f && actual >= 0) {
      float& r = runOn(goDir);
      r = constrain(0.5f * r + 0.5f * (actual / stopSpeed), 0.0f, 1.5f);
      modelDirty = true;
    }
    if (debug) Serial.printf("[goto] stopped at %.1f, rolled on %.2f cm\n", h, actual);
    stopHeight = NAN;
  }
  if (tapDir) {                              // after a tap: learn from it
    float moved = tapDir == Key::UP ? h - tapStartH : tapStartH - h;
    if (tapMicro) {
      // shortest tap: should always move (0.2-0.3 cm). Only judge it below 100 cm, where the
      // display shows 0.1 cm; above that a small move is often invisible.
      if (goTarget < 100 && moved < 0.05f) tapMin = min(tapMin + 10.0f, 150.0f);
    } else if (moved >= 0.1f) {
      // medium tap: moved ~= (ms - TAP_DEAD) / tapGain
      tapGain = constrain(0.6f * tapGain + 0.4f * ((tapMs - TAP_DEAD) / moved), 200.0f, 2000.0f);
    }
    modelDirty = true;
    if (debug) Serial.printf("[goto] %s tap %.0f ms %s moved %.2f cm -> %.1f\n", tapMicro ? "micro" : "medium",
                             tapMs, keyName(tapDir), moved, h);
    tapDir = 0;
  }

  if (atTarget(h)) { goFinish("reached %.1f", h); return; }
  if (corrections >= MAX_CORRECTIONS) { goFinish("gave up at %.1f", h); return; }
  corrections++;

  float err = goTarget - h;
  uint8_t dir = err > 0 ? Key::UP : Key::DOWN;
  if (!st.displayOn) { inject(dir, 150); settleSince = now; corrections--; return; }   // wake first
  if (fabsf(err) >= HOLD_FROM) { startHold(dir, now); return; }

  // Last millimetres. The motor cannot move less than ~0.2-0.3 cm, so:
  //   0.2 cm away     -> shortest tap towards the target (usually moves exactly 0.2)
  //   0.3+ cm away    -> medium tap sized for the distance
  //   0.1 cm away     -> shortest tap AWAY (now 0.3-0.4 off), then come back in
  //   from 100 cm the display shows whole cm only: shortest taps towards until it flips
  // If the same height comes up a third time we are in a loop: use a random tap length.
  int seen = 0;
  for (int i = 0; i < visitedN && i < 8; i++) if (visited[i] == lroundf(h * 10)) seen++;
  visited[visitedN++ % 8] = lroundf(h * 10);

  bool micro;
  float dist = fabsf(err);
  if (goTarget < 100) {
    int tenths = lroundf(dist * 10);
    micro = tenths <= 2;
    if (tenths == 1) { dir = dir == Key::UP ? Key::DOWN : Key::UP; dist = 0.3f; }
  } else {
    micro = dist < 1.5f;
  }
  if (seen >= 2) {                           // loop breaker
    micro = false;
    dist = 0.2f + (esp_random() % 31) / 100.0f;   // 0.2-0.5 cm worth
    if (debug) Serial.println("[goto] same height again: random tap length");
  }
  if (micro) {
    tapMs = max(tapMin, 70.0f);
  } else {
    tapMs = TAP_DEAD + dist * tapGain;
    tapMs *= (93 + esp_random() % 15) / 100.0f;   // vary +-7% so retries land on new positions
    tapMs = constrain(tapMs, TAP_DEAD + 50.0f, 1800.0f);
  }
  tapMicro = micro;
  tapDir = dir;
  tapStartH = h;
  inject(dir, (uint32_t)tapMs);
  settleSince = now;
}

bool deskMemoryModeRisk() { return st.lastMPressMs && millis() - st.lastMPressMs < 10000; }

const DeskState& deskState() { return st; }
bool deskBoxOk() { return st.lastBoxFrameMs && millis() - st.lastBoxFrameMs < 500; }
bool deskKeypadOk() { return st.lastKeypadFrameMs && millis() - st.lastKeypadFrameMs < 500; }
bool deskBridgeEnabled() { return bridge; }

void deskSetBridge(bool on) {
  bridge = on;
  Preferences p;
  p.begin("desk", false);
  p.putBool("bridge", on);
  p.end();
  if (!on) relayUpdate(false);   // hand the box back to the keypad first
  beginKeypadBus();
  kp.len = 0;                    // drop any half-received frame from before the restart
  if (on) relayUpdate(true);
}

void deskSetDebug(bool on) { debug = on; }

uint8_t keyFromName(const String& n) {
  if (n == "m") return Key::M;
  if (n == "p1") return Key::P1;
  if (n == "p2") return Key::P2;
  if (n == "p3") return Key::P3;
  if (n == "p4") return Key::P4;
  if (n == "up") return Key::UP;
  if (n == "down") return Key::DOWN;
  return 0xFF;
}

const char* keyName(uint8_t k) {
  switch (k) {
    case Key::NONE: return "none"; case Key::M: return "m";
    case Key::P1: return "p1"; case Key::P2: return "p2"; case Key::P3: return "p3"; case Key::P4: return "p4";
    case Key::UP: return "up"; case Key::DOWN: return "down";
    default: return "?";
  }
}
