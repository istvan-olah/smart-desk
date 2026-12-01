// Standing desk bridge for QMOBILI MOTION / SHD03-3 control box
//
// - Passes keypad packets through to the box (keypad keeps working normally)
// - Reads the height from the box's display packets (last height kept in flash)
// - Runs a schedule (presets at set times), stored in flash, time from NTP
// - Web page + JSON API on http://desk.local/   (see web.cpp for the API)
// - Wireless updates (ArduinoOTA, hostname "desk")
// - Bypass relay: keypad is wired straight to the box whenever the ESP32 is not in control
//
// Protocol (9600 8N1):
//   keypad -> box : A5 00 KEY (FF-KEY) FF      KEY: M 01, P1 02, P2 04, P3 08, P4 10, Up 20, Down 40
//   box -> keypad : 5A D1 D2 D3 01 CS          D = 7-segment digits (bit7 = decimal point), CS = sum
//
// USB serial commands (115200): state | press <key> [ms] | goto <cm> | stop | bridge on|off | relay on|off|auto|low|high
//                               | debug on|off | sched | heap | wifi

#include <WiFi.h>
#include <ESPmDNS.h>
#include <ArduinoOTA.h>
#include <time.h>
#include "secrets.h"
#include "desk.h"
#include "schedule.h"
#include "web.h"
#include "relay.h"

static const char* HOSTNAME = "desk";
static const char* TZ_ROMANIA = "EET-2EEST,M3.5.0/3,M10.5.0/4";

static bool netStarted = false;
static uint32_t wifiDownSince = 0;      // 0 = connected (or never connected yet)
static uint32_t wifiReconnects = 0;
static volatile uint8_t lastDisconnectReason = 0;

static void onWiFiEvent(WiFiEvent_t event, WiFiEventInfo_t info) {
  if (event == ARDUINO_EVENT_WIFI_STA_DISCONNECTED) lastDisconnectReason = info.wifi_sta_disconnected.reason;
}

// The built-in auto-reconnect gives up after some disconnect reasons: retry ourselves,
// but only after the first successful connect, and with growing pauses (15 s, 30 s, 60 s...).
static void wifiWatchdog() {
  static uint32_t lastTry = 0, retryGap = 15000;
  if (!netStarted) return;
  if (WiFi.status() == WL_CONNECTED) {
    if (wifiDownSince) {
      Serial.printf("[wifi] reconnected after %lus\n", (millis() - wifiDownSince) / 1000);
      wifiDownSince = 0;
      retryGap = 15000;
    }
    return;
  }
  if (!wifiDownSince) {
    wifiDownSince = lastTry = millis();
    Serial.printf("[wifi] lost connection (reason %u)\n", lastDisconnectReason);
    return;
  }
  // Last resort: the ESP32 Wi-Fi stack can get stuck searching on a stale channel. A reboot
  // always recovers it, and the bypass relay keeps the keypad working meanwhile. Only when idle.
  if (millis() - wifiDownSince > 5UL * 60 * 1000 && !deskState().moving && deskGoToStatus().indexOf("moving") != 0) {
    Serial.println("[wifi] down for 5 min: rebooting to recover");
    delay(100);
    ESP.restart();
  }
  if (millis() - lastTry > retryGap) {
    lastTry = millis();
    retryGap = min<uint32_t>(retryGap * 2, 120000);
    wifiReconnects++;
    Serial.printf("[wifi] still down (reason %u), reconnect attempt %lu\n", lastDisconnectReason, wifiReconnects);
    WiFi.disconnect();
    WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  }
}

static void startNetworkServices() {
  ArduinoOTA.setHostname(HOSTNAME);
  ArduinoOTA.setPassword(OTA_PASSWORD);
  // An OTA upload blocks loop() (no keypad forwarding): hand the box back to the keypad
  // via the bypass relay, and pause the loop watchdog meanwhile.
  ArduinoOTA.onStart([] { relayUpdate(false); disableLoopWDT(); Serial.println("[ota] start"); });
  ArduinoOTA.onEnd([] { Serial.println("[ota] done, rebooting"); });
  ArduinoOTA.onError([](ota_error_t e) {
    Serial.printf("[ota] error %d\n", e);
    enableLoopWDT();
    relayUpdate(deskBridgeEnabled());
  });
  ArduinoOTA.begin();              // also starts mDNS as desk.local
  MDNS.addService("http", "tcp", 80);
  webBegin();
  netStarted = true;
  Serial.printf("[wifi] connected, IP %s  ->  http://%s.local/\n", WiFi.localIP().toString().c_str(), HOSTNAME);
}

static void printState() {
  const DeskState& s = deskState();
  Serial.printf("display='%s' height=%.1f on=%d moving=%d keypad=%s | bridge=%s relay=%s boxOk=%d keypadOk=%d | %s | next: %s\n",
                s.display, s.height, s.displayOn, s.moving, keyName(s.keypadKey),
                deskBridgeEnabled() ? "ON" : "off", relayEnergised() ? "ON" : "off", deskBoxOk(), deskKeypadOk(),
                timeString().c_str(), scheduleNext().c_str());
}

static void runCommand(const String& line) {
  char cmd[16] = "", arg[16] = "";
  int ms = 300;
  sscanf(line.c_str(), "%15s %15s %d", cmd, arg, &ms);
  String c(cmd), a(arg);

  if (c == "state") printState();
  else if (c == "press") {
    uint8_t k = keyFromName(a);
    if (k == 0xFF) Serial.println("keys: p1 p2 p3 p4 up down m");
    else Serial.println(deskPress(k, ms) ? "ok" : "bridge is off");
  } else if (c == "goto") {
    String err;
    Serial.println(deskGoTo(a.toFloat(), err) ? "ok" : err);
  } else if (c == "limits") {
    // limits                -> show;  limits <min|-> <max|->  -> set ("-" = unknown);  limits clear
    char a2[16] = "";
    sscanf(line.c_str(), "%*s %*s %15s", a2);
    if (a == "clear") deskSetLimits(NAN, NAN);
    else if (a.length() && strlen(a2))
      deskSetLimits(a == "-" ? NAN : a.toFloat(), strcmp(a2, "-") == 0 ? NAN : atof(a2));
    Serial.printf("limits: min %.1f  max %.1f\n", deskLimitMin(), deskLimitMax());
  } else if (c == "stop") {
    deskCancel();
    Serial.println("stopped");
  } else if (c == "bridge") {
    if (a == "on" || a == "off") deskSetBridge(a == "on");
    Serial.printf("bridge %s\n", deskBridgeEnabled() ? "ON" : "off");
  } else if (c == "relay") {
    // relay on|off (test override) | relay auto (follow bridge) | relay low|high (trigger level)
    if (a == "on") relaySetMode(RelayMode::FORCE_ON, deskBridgeEnabled());
    else if (a == "off") relaySetMode(RelayMode::FORCE_OFF, deskBridgeEnabled());
    else if (a == "auto") relaySetMode(RelayMode::AUTO, deskBridgeEnabled());
    else if (a == "low" || a == "high") relaySetActiveLow(a == "low", deskBridgeEnabled());
    Serial.printf("relay %s, mode %s, trigger %s\n", relayEnergised() ? "ENERGISED" : "released",
                  relayMode() == RelayMode::AUTO ? "auto" : relayMode() == RelayMode::FORCE_ON ? "forced on" : "forced off",
                  relayActiveLow() ? "low" : "high");
  } else if (c == "debug") {
    deskSetDebug(a == "on");
    Serial.printf("debug %s\n", a == "on" ? "on" : "off");
  } else if (c == "sched") {
    Serial.println(scheduleJson());
  } else if (c == "heap") {
    Serial.printf("heap free=%u min=%u largest=%u\n", ESP.getFreeHeap(), ESP.getMinFreeHeap(), ESP.getMaxAllocHeap());
  } else if (c == "wifi") {
    Serial.printf("status=%d ip=%s rssi=%d channel=%d lastReason=%u reconnects=%lu\n", WiFi.status(),
                  WiFi.localIP().toString().c_str(), WiFi.RSSI(), WiFi.channel(), lastDisconnectReason, wifiReconnects);
  } else if (c.length()) {
    Serial.println("commands: state | press <key> [ms] | goto <cm> | stop | bridge on|off | relay on|off|auto|low|high | debug on|off | sched | heap | wifi");
  }
}

// Non-blocking line reader: never stalls loop() waiting for a newline.
static void handleSerial() {
  static String line;
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == '\n' || ch == '\r') {
      line.trim();
      if (line.length()) runCommand(line);
      line = "";
    } else if (line.length() < 64) {
      line += ch;
    }
  }
}

void setup() {
  Serial.begin(115200);
  relayBegin();          // relay released (bypass) until the bridge is up
  deskBegin();
  scheduleBegin();

  WiFi.onEvent(onWiFiEvent);
  WiFi.persistent(false);                     // don't reuse a stored channel/BSSID
  WiFi.mode(WIFI_STA);
  WiFi.setScanMethod(WIFI_ALL_CHANNEL_SCAN);  // look on every channel when (re)connecting
  WiFi.setSortMethod(WIFI_CONNECT_AP_BY_SIGNAL);
  WiFi.setHostname(HOSTNAME);
  WiFi.setAutoReconnect(true);
  WiFi.setSleep(false);   // no modem power-save: fewer dropped/slow HTTP requests
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  configTzTime(TZ_ROMANIA, "pool.ntp.org", "time.google.com");

  enableLoopWDT();   // reboot if the loop ever hangs
  Serial.printf("\n[desk] started, bridge %s\n", deskBridgeEnabled() ? "ON" : "off");
}

void loop() {
  deskLoop();
  scheduleLoop();
  handleSerial();

  if (!netStarted && WiFi.status() == WL_CONNECTED) startNetworkServices();
  wifiWatchdog();
  if (netStarted) ArduinoOTA.handle();

  delay(1);   // yield instead of spinning at 100%; the UARTs buffer bytes meanwhile
}
