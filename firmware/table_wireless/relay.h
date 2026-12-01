#pragma once
#include <Arduino.h>

// Bypass relay on the box-side orange wire:
//   COM = box-side orange, NC = keypad-side orange (bypass), NO = level shifter HV1 (ESP32 TX)
// Released (no power / ESP32 off / bridge off) -> keypad talks to the box directly.
// Energised (bridge on)                        -> box listens to the ESP32.

enum class RelayMode : uint8_t { AUTO, FORCE_ON, FORCE_OFF };   // FORCE_* are for testing, not saved

void relayBegin();
void relayUpdate(bool bridgeOn);       // call when bridge mode changes
bool relayEnergised();
void relaySetMode(RelayMode m, bool bridgeOn);
RelayMode relayMode();
bool relayActiveLow();
void relaySetActiveLow(bool activeLow, bool bridgeOn);   // saved in flash
