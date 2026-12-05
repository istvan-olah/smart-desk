#pragma once
#include <Arduino.h>

constexpr int MAX_ENTRIES = 16;

struct SchedEntry {
  uint8_t en;      // 1 = active
  uint8_t hour;    // 0-23
  uint8_t minute;  // 0-59
  uint8_t days;    // bit0 = Monday ... bit6 = Sunday
  uint8_t key;     // Key::P1..P4
};

void scheduleBegin();
void scheduleLoop();

bool scheduleEnabled();
bool scheduleSetEnabled(bool enabled);   // keeps the entries

// entries format: "1,10:00,31,p2;1,10:45,31,p1"  (enabled,HH:MM,daysMask,key); "" clears the list
bool scheduleSet(bool enabled, const String& entries, String& error);

String scheduleJson();
String scheduleNext();          // e.g. "Tue 10:00 -> p2", "" if none
String scheduleLastRun();       // e.g. "Fri 04 10:30 -> p3: woke display, then pressed", "" if none since boot
String timeString();            // "2026-12-01 14:03:22" or "no time yet"
