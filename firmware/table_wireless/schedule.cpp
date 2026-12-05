#include "schedule.h"
#include "desk.h"
#include <Preferences.h>
#include <time.h>

static SchedEntry entries[MAX_ENTRIES];
static int count = 0;
static bool enabled = false;
static int lastMinuteKey = -1;
static int pendingIdx = -1;          // entry waiting because the keypad is in M (save) mode
static uint32_t pendingSince = 0;

static const char* DAY_NAMES[7] = {"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"};

// The web server runs in its own task: guard entries/enabled with a mutex.
// Never write flash while holding it, so loop() (the keypad bridge) is never held up.
static SemaphoreHandle_t mtx = nullptr;
struct Lock {
  Lock() { xSemaphoreTakeRecursive(mtx, portMAX_DELAY); }
  ~Lock() { xSemaphoreGiveRecursive(mtx); }
};

static void save(bool on, const SchedEntry* list, int n) {
  Preferences p;
  p.begin("sched", false);
  p.putBool("on", on);
  if (n) p.putBytes("e", list, n * sizeof(SchedEntry));
  else p.remove("e");
  p.end();
}

void scheduleBegin() {
  mtx = xSemaphoreCreateRecursiveMutex();
  Preferences p;
  p.begin("sched", true);
  enabled = p.getBool("on", false);
  count = p.isKey("e") ? p.getBytes("e", entries, sizeof(entries)) / sizeof(SchedEntry) : 0;
  p.end();
}

String timeString() {
  struct tm t;
  if (!getLocalTime(&t, 0) || t.tm_year + 1900 < 2025) return "no time yet";
  char buf[32];
  strftime(buf, sizeof(buf), "%Y-%m-%d %H:%M:%S", &t);
  return buf;
}

static char lastRun[64] = "";        // what the last scheduled entry did (for /api/state)

static void noteRun(const SchedEntry& e, const char* what) {
  struct tm t;
  char when[16] = "";
  if (getLocalTime(&t, 0)) strftime(when, sizeof(when), "%a %d %H:%M", &t);
  snprintf(lastRun, sizeof(lastRun), "%s -> %s: %s", when, keyName(e.key), what);
  Serial.printf("[schedule] %02d:%02d -> %s: %s\n", e.hour, e.minute, keyName(e.key), what);
}

static void fire(int i) {
  const SchedEntry& e = entries[i];
  if (deskMemoryModeRisk()) {          // M pressed recently: a preset press would overwrite it
    if (pendingIdx != i) { pendingIdx = i; pendingSince = millis(); noteRun(e, "waiting, M mode active"); }
    return;
  }
  pendingIdx = -1;
  bool wasDark = !deskState().displayOn;
  if (!deskPressPreset(e.key)) noteRun(e, "skipped, bridge off");
  else noteRun(e, wasDark ? "woke display, then pressed" : "pressed");
}

String scheduleLastRun() {
  Lock l;
  return lastRun;
}

void scheduleLoop() {
  static uint32_t lastCheck = 0;       // checking once a second is plenty
  if (millis() - lastCheck < 1000) return;
  lastCheck = millis();

  Lock l;
  // retry a postponed entry for up to 2 minutes
  if (pendingIdx >= 0) {
    if (millis() - pendingSince > 120000) { noteRun(entries[pendingIdx], "gave up, M mode stayed active"); pendingIdx = -1; }
    else if (!deskMemoryModeRisk()) fire(pendingIdx);
  }

  struct tm t;
  if (!getLocalTime(&t, 0) || t.tm_year + 1900 < 2025) return;
  int key = t.tm_yday * 1440 + t.tm_hour * 60 + t.tm_min;
  if (key == lastMinuteKey) return;
  bool first = lastMinuteKey < 0;
  lastMinuteKey = key;
  if (first || !enabled) return;   // never fire for the minute we booted in

  uint8_t dayBit = 1 << ((t.tm_wday + 6) % 7);   // tm_wday: 0 = Sunday
  for (int i = 0; i < count; i++) {
    const SchedEntry& e = entries[i];
    if (e.en && (e.days & dayBit) && e.hour == t.tm_hour && e.minute == t.tm_min) {
      fire(i);
      break;
    }
  }
}

bool scheduleEnabled() { return enabled; }

bool scheduleSetEnabled(bool en) {
  SchedEntry snap[MAX_ENTRIES];
  int n;
  {
    Lock l;
    enabled = en;
    n = count;
    memcpy(snap, entries, sizeof(SchedEntry) * n);
  }
  save(en, snap, n);
  return true;
}

bool scheduleSet(bool en, const String& list, String& error) {
  SchedEntry tmp[MAX_ENTRIES];
  int n = 0;
  int start = 0;
  while (start < (int)list.length()) {
    int end = list.indexOf(';', start);
    if (end < 0) end = list.length();
    String item = list.substring(start, end);
    start = end + 1;
    item.trim();
    if (!item.length()) continue;
    if (n >= MAX_ENTRIES) { error = "too many entries (max 16)"; return false; }
    int e, h, m, d; char k[8];
    if (sscanf(item.c_str(), "%d,%d:%d,%d,%7s", &e, &h, &m, &d, k) != 5 ||
        h < 0 || h > 23 || m < 0 || m > 59 || d < 0 || d > 127) {
      error = "bad entry: " + item; return false;
    }
    uint8_t key = keyFromName(String(k));
    if (key != Key::P1 && key != Key::P2 && key != Key::P3 && key != Key::P4) {
      error = "action must be p1..p4: " + item; return false;
    }
    tmp[n++] = {(uint8_t)(e ? 1 : 0), (uint8_t)h, (uint8_t)m, (uint8_t)d, key};
  }
  {
    Lock l;
    memcpy(entries, tmp, sizeof(SchedEntry) * n);
    count = n;
    pendingIdx = -1;
    enabled = en;
  }
  save(en, tmp, n);
  return true;
}

String scheduleJson() {
  Lock l;
  String s = "{\"enabled\":";
  s += enabled ? "true" : "false";
  s += ",\"entries\":[";
  for (int i = 0; i < count; i++) {
    const SchedEntry& e = entries[i];
    char buf[80];
    snprintf(buf, sizeof(buf), "%s{\"en\":%d,\"t\":\"%02d:%02d\",\"days\":%d,\"key\":\"%s\"}",
             i ? "," : "", e.en, e.hour, e.minute, e.days, keyName(e.key));
    s += buf;
  }
  s += "]}";
  return s;
}

String scheduleNext() {
  struct tm t;
  if (!enabled || !getLocalTime(&t, 0) || t.tm_year + 1900 < 2025) return "";
  Lock l;
  int today = (t.tm_wday + 6) % 7;
  int nowMin = t.tm_hour * 60 + t.tm_min;
  int best = INT32_MAX, bestIdx = -1, bestDay = 0;
  for (int i = 0; i < count; i++) {
    const SchedEntry& e = entries[i];
    if (!e.en) continue;
    for (int off = 0; off <= 7; off++) {
      int day = (today + off) % 7;
      if (!(e.days & (1 << day))) continue;
      int delta = off * 1440 + e.hour * 60 + e.minute - nowMin;
      if (delta <= 0) continue;
      if (delta < best) { best = delta; bestIdx = i; bestDay = day; }
      break;
    }
  }
  if (bestIdx < 0) return "";
  char buf[32];
  snprintf(buf, sizeof(buf), "%s %02d:%02d -> %s", DAY_NAMES[bestDay], entries[bestIdx].hour,
           entries[bestIdx].minute, keyName(entries[bestIdx].key));
  return buf;
}
