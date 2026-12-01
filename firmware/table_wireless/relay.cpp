#include "relay.h"
#include <Preferences.h>

static const int PIN_RELAY = 4;

static bool activeLow = true;     // most cheap relay modules are "low level trigger"
static bool energised = false;
static RelayMode mode = RelayMode::AUTO;

static void apply(bool on) {
  energised = on;
  if (activeLow) {
    // Low-trigger module: ON = drive low, OFF = let the pin float (the module's own
    // pull-up turns it off). Floating avoids a 3.3 V "high" half-driving a 5 V module.
    if (on) { digitalWrite(PIN_RELAY, LOW); pinMode(PIN_RELAY, OUTPUT); }
    else pinMode(PIN_RELAY, INPUT);
  } else {
    digitalWrite(PIN_RELAY, on ? HIGH : LOW);
    pinMode(PIN_RELAY, OUTPUT);
  }
}

static void refresh(bool bridgeOn) {
  bool on = mode == RelayMode::FORCE_ON ? true
          : mode == RelayMode::FORCE_OFF ? false
          : bridgeOn;
  apply(on);
}

void relayBegin() {
  Preferences p;
  p.begin("desk", true);
  activeLow = p.getBool("relayLow", true);
  p.end();
  apply(false);
}

void relayUpdate(bool bridgeOn) { refresh(bridgeOn); }
bool relayEnergised() { return energised; }
RelayMode relayMode() { return mode; }
bool relayActiveLow() { return activeLow; }

void relaySetMode(RelayMode m, bool bridgeOn) {
  mode = m;
  refresh(bridgeOn);
}

void relaySetActiveLow(bool low, bool bridgeOn) {
  apply(false);           // release with the old polarity first
  activeLow = low;
  Preferences p;
  p.begin("desk", false);
  p.putBool("relayLow", low);
  p.end();
  refresh(bridgeOn);
}
