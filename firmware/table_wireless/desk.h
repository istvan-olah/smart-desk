#pragma once
#include <Arduino.h>

// Key codes as sent by the keypad: A5 00 KEY (FF-KEY) FF
namespace Key {
constexpr uint8_t NONE = 0x00, M = 0x01, P1 = 0x02, P2 = 0x04, P3 = 0x08, P4 = 0x10,
                  UP = 0x20, DOWN = 0x40;
}

struct DeskState {
  bool displayOn = false;      // display lit (box sends non-blank digits)
  bool displayError = false;   // display showed letters (error / "Hot" overheat lockout) - kept until
                               // a normal height is shown again
  char lastError[8] = "";      // that text
  uint32_t lastErrorMs = 0;    // when it was last seen
  char display[8] = "";        // what the display shows, e.g. "70.0", "100", "E01"
  float height = NAN;          // last numeric height seen (kept while display is off)
  bool moving = false;         // height changed within the last second
  uint8_t keypadKey = 0;       // key currently held on the physical keypad
  uint32_t lastBoxFrameMs = 0;
  uint32_t lastKeypadFrameMs = 0;
  uint32_t lastMPressMs = 0;   // M on the keypad puts the box in "save preset" mode
};

// Move to a height in cm (50-130). Any keypad/manual press or deskCancel() stops it.
bool deskGoTo(float targetCm, String& error);
String deskGoToStatus();
float deskLimitMin();      // learned end stops (NAN until the desk has been driven into them)
float deskLimitMax();
void deskSetLimits(float minH, float maxH);   // NAN = unknown   // "" never used, "moving to 85.0", "reached 85.1", "stopped at ..."

// True if M was pressed on the keypad recently: a preset press now would SAVE, not move.
bool deskMemoryModeRisk();

void deskBegin();
void deskLoop();

// Simulate a key press for holdMs. Returns false if bridge mode is off.
bool deskPress(uint8_t key, uint32_t holdMs = 300);

// Press a preset so that it works on an unattended desk: if the display is dark it first
// wakes it (the box ignores the first press after sleep), then presses the preset.
bool deskPressPreset(uint8_t key);
bool deskPresetWokeDisplay();
void deskCancel();

const DeskState& deskState();
bool deskBoxOk();      // box -> keypad frames seen recently
bool deskKeypadOk();   // keypad -> box frames seen recently

// Bridge mode: ESP32 drives the box's keypad input (GPIO 17 -> level shifter -> box).
// Only enable after the orange wire is split, otherwise ESP32 and keypad fight on one wire.
bool deskBridgeEnabled();
void deskSetBridge(bool on);

void deskSetDebug(bool on);

uint8_t keyFromName(const String& name);   // "m","p1".."p4","up","down" -> code (0xFF = unknown)
const char* keyName(uint8_t key);
