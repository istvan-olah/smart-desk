#include "web.h"
#include "web_page.h"
#include "desk.h"
#include "schedule.h"
#include "relay.h"
#include <esp_http_server.h>
#include <WiFi.h>

// JSON API (for the web page, an Android app, Home Assistant REST, curl...):
//   GET  /api/state                      -> height, display text, moving, time, next action
//   POST /api/press    key=p1..p4|up|down|m  [ms=300]
//   POST /api/goto     height=85.5         -> drive to that height (50-130 cm); "goto" in /api/state
//   POST /api/cancel                     -> stop a press or a go-to-height move
//   POST /api/limits   reset=1 | [min=<cm>|-] [max=<cm>|-]  -> set/clear the desk's end stops
//   GET  /api/schedule                   -> {"enabled":..,"entries":[{"en":1,"t":"10:00","days":31,"key":"p2"}]}
//   POST /api/schedule [enabled=0|1] [entries="1,10:00,31,p2;1,10:45,31,p1"]
//        Only the fields that are sent are changed. entries="" clears the list.
//        days is a bitmask: Mon=1 Tue=2 Wed=4 Thu=8 Fri=16 Sat=32 Sun=64 (Mon-Fri = 31)
// Parameters may be sent as a form body or as a query string.
//
// Every POST must carry the header "X-Desk: 1". Browsers cannot add a custom header to a
// cross-site request without a CORS preflight, which this server never approves, so other
// web pages open on the LAN cannot move the desk. Apps / curl / Home Assistant just add it:
//   curl -X POST -H "X-Desk: 1" -d "key=p2" http://desk.local/api/press
//
// Uses the ESP-IDF HTTP server: it runs in its own task, serves several connections at
// once and drops idle ones, so an open browser tab cannot block other clients.

static httpd_handle_t srv = nullptr;

static String jsonEscape(const String& s) {
  String r;
  r.reserve(s.length() + 4);
  for (char c : s) {
    if (c == '"' || c == '\\') { r += '\\'; r += c; }
    else if ((uint8_t)c < 0x20) r += ' ';
    else r += c;
  }
  return r;
}

static esp_err_t sendJson(httpd_req_t* req, const char* status, const String& body) {
  httpd_resp_set_status(req, status);
  httpd_resp_set_type(req, "application/json");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  httpd_resp_set_hdr(req, "Connection", "close");   // no idle keep-alive sockets piling up
  return httpd_resp_send(req, body.c_str(), body.length());
}

static esp_err_t sendError(httpd_req_t* req, const char* status, const String& err) {
  return sendJson(req, status, "{\"ok\":false,\"error\":\"" + jsonEscape(err) + "\"}");
}

static bool authorised(httpd_req_t* req) {
  char v[4];
  return httpd_req_get_hdr_value_str(req, "X-Desk", v, sizeof(v)) == ESP_OK && strcmp(v, "1") == 0;
}

// Reads the form body (or the query string if there is no body) into `out`.
static bool readParams(httpd_req_t* req, String& out) {
  out = "";
  size_t len = req->content_len;
  if (len > 0) {
    if (len > 2048) return false;
    char* buf = (char*)malloc(len + 1);
    if (!buf) return false;
    size_t got = 0;
    int timeouts = 0;
    while (got < len) {
      int r = httpd_req_recv(req, buf + got, len - got);
      if (r == HTTPD_SOCK_ERR_TIMEOUT && ++timeouts <= 2) continue;   // stalled client: give up
      if (r <= 0) { free(buf); return false; }
      got += r;
    }
    buf[len] = 0;
    out = buf;
    free(buf);
  } else {
    size_t qlen = httpd_req_get_url_query_len(req);
    if (qlen) {
      char buf[512];
      if (qlen >= sizeof(buf) || httpd_req_get_url_query_str(req, buf, sizeof(buf)) != ESP_OK) return false;
      out = buf;
    }
  }
  return true;
}

static String urlDecode(const char* s) {
  String r;
  for (; *s; s++) {
    if (*s == '+') r += ' ';
    else if (*s == '%' && isxdigit((unsigned char)s[1]) && isxdigit((unsigned char)s[2])) {
      char h[3] = {s[1], s[2], 0};
      r += (char)strtol(h, nullptr, 16);
      s += 2;
    } else r += *s;
  }
  return r;
}

enum class Param { MISSING, OK, TOO_LONG };

static Param param(const String& params, const char* key, String& out) {
  char val[1024];
  esp_err_t e = httpd_query_key_value(params.c_str(), key, val, sizeof(val));
  if (e == ESP_ERR_NOT_FOUND) return Param::MISSING;
  if (e != ESP_OK) return Param::TOO_LONG;
  out = urlDecode(val);
  return Param::OK;
}

static esp_err_t handleIndex(httpd_req_t* req) {
  httpd_resp_set_type(req, "text/html");
  httpd_resp_set_hdr(req, "Content-Encoding", "gzip");   // ~2.4 KB instead of ~5.5 KB: fewer packets
  httpd_resp_set_hdr(req, "Cache-Control", "no-cache");
  httpd_resp_set_hdr(req, "Connection", "close");
  return httpd_resp_send(req, (const char*)INDEX_HTML_GZ, sizeof(INDEX_HTML_GZ));
}

static esp_err_t handleState(httpd_req_t* req) {
  DeskState s = deskState();   // copy (a rare torn read only skews one poll; harmless)
  String j;
  j.reserve(420);
  j += "{\"height\":";        j += isnan(s.height) ? String("null") : String(s.height, 1);
  j += ",\"display\":\"";     j += jsonEscape(s.display);
  j += "\",\"displayOn\":";   j += s.displayOn ? "true" : "false";
  j += ",\"moving\":";        j += s.moving ? "true" : "false";
  j += ",\"keypadKey\":\"";   j += keyName(s.keypadKey);
  j += "\",\"error\":\"";     j += s.displayError ? jsonEscape(s.lastError) : String("");
  j += "\",\"goto\":\"";      j += jsonEscape(deskGoToStatus());
  j += "\",\"minHeight\":";   j += isnan(deskLimitMin()) ? String("null") : String(deskLimitMin(), 1);
  j += ",\"maxHeight\":";     j += isnan(deskLimitMax()) ? String("null") : String(deskLimitMax(), 1);
  j += ",\"bridge\":";      j += deskBridgeEnabled() ? "true" : "false";
  j += ",\"relay\":";         j += relayEnergised() ? "true" : "false";
  j += ",\"boxOk\":";         j += deskBoxOk() ? "true" : "false";
  j += ",\"keypadOk\":";      j += deskKeypadOk() ? "true" : "false";
  j += ",\"scheduleEnabled\":"; j += scheduleEnabled() ? "true" : "false";
  j += ",\"time\":\"";        j += timeString();
  j += "\",\"next\":\"";      j += scheduleNext();
  j += "\",\"lastSchedule\":\""; j += jsonEscape(scheduleLastRun());
  j += "\",\"uptime\":";      j += millis() / 1000;
  j += ",\"rssi\":";          j += WiFi.RSSI();
  j += ",\"heap\":";          j += ESP.getFreeHeap();
  j += "}";
  return sendJson(req, "200 OK", j);
}

static esp_err_t handlePress(httpd_req_t* req) {
  if (!authorised(req)) return sendError(req, "403 Forbidden", "missing X-Desk header");
  String p, k, msArg;
  if (!readParams(req, p)) return sendError(req, "400 Bad Request", "bad request");
  param(p, "key", k);
  uint8_t key = keyFromName(k);
  if (key == 0xFF) return sendError(req, "400 Bad Request", "unknown key");
  long ms = param(p, "ms", msArg) == Param::OK ? msArg.toInt() : 300;
  ms = constrain(ms, 50, 3000);
  if (!deskPress(key, ms)) return sendError(req, "409 Conflict", "bridge mode is off");
  return sendJson(req, "200 OK", "{\"ok\":true}");
}

static esp_err_t handleGoTo(httpd_req_t* req) {
  if (!authorised(req)) return sendError(req, "403 Forbidden", "missing X-Desk header");
  String p, h, err;
  if (!readParams(req, p)) return sendError(req, "400 Bad Request", "bad request");
  if (param(p, "height", h) != Param::OK) return sendError(req, "400 Bad Request", "height missing");
  h.replace(',', '.');
  if (!deskGoTo(h.toFloat(), err)) return sendError(req, "409 Conflict", err);
  return sendJson(req, "200 OK", "{\"ok\":true}");
}

// POST /api/limits  reset=1  |  [min=<cm>|-] [max=<cm>|-]     ("-" = unknown)
static esp_err_t handleLimits(httpd_req_t* req) {
  if (!authorised(req)) return sendError(req, "403 Forbidden", "missing X-Desk header");
  String p, r, mn, mx;
  if (!readParams(req, p)) return sendError(req, "400 Bad Request", "bad request");
  float newMin = deskLimitMin(), newMax = deskLimitMax();
  bool any = false;
  if (param(p, "reset", r) == Param::OK && (r == "1" || r == "true")) { newMin = newMax = NAN; any = true; }
  auto parse = [&](const String& v, float& out) -> bool {
    if (v == "-" || v == "") { out = NAN; return true; }
    String s = v; s.replace(',', '.');
    float f = s.toFloat();
    if (f < 50 || f > 130) return false;
    out = f;
    return true;
  };
  if (param(p, "min", mn) == Param::OK) { if (!parse(mn, newMin)) return sendError(req, "400 Bad Request", "min must be 50-130 or -"); any = true; }
  if (param(p, "max", mx) == Param::OK) { if (!parse(mx, newMax)) return sendError(req, "400 Bad Request", "max must be 50-130 or -"); any = true; }
  if (!any) return sendError(req, "400 Bad Request", "nothing to change");
  if (!isnan(newMin) && !isnan(newMax) && newMin >= newMax) return sendError(req, "400 Bad Request", "min must be below max");
  deskSetLimits(newMin, newMax);
  String j = "{\"ok\":true,\"minHeight\":";
  j += isnan(deskLimitMin()) ? String("null") : String(deskLimitMin(), 1);
  j += ",\"maxHeight\":";
  j += isnan(deskLimitMax()) ? String("null") : String(deskLimitMax(), 1);
  j += "}";
  return sendJson(req, "200 OK", j);
}

static esp_err_t handleCancel(httpd_req_t* req) {
  if (!authorised(req)) return sendError(req, "403 Forbidden", "missing X-Desk header");
  deskCancel();
  return sendJson(req, "200 OK", "{\"ok\":true}");
}

static esp_err_t handleScheduleGet(httpd_req_t* req) {
  return sendJson(req, "200 OK", scheduleJson());
}

static esp_err_t handleSchedulePost(httpd_req_t* req) {
  if (!authorised(req)) return sendError(req, "403 Forbidden", "missing X-Desk header");
  String p, en, entries, err;
  if (!readParams(req, p)) return sendError(req, "400 Bad Request", "bad request");
  Param pe = param(p, "enabled", en), pl = param(p, "entries", entries);
  if (pe == Param::TOO_LONG || pl == Param::TOO_LONG) return sendError(req, "400 Bad Request", "value too long");
  if (pe == Param::MISSING && pl == Param::MISSING) return sendError(req, "400 Bad Request", "nothing to change");
  bool enabled = pe == Param::OK ? (en == "1" || en == "true") : scheduleEnabled();
  bool ok = pl == Param::OK ? scheduleSet(enabled, entries, err) : scheduleSetEnabled(enabled);
  if (!ok) return sendError(req, "400 Bad Request", err);
  return sendJson(req, "200 OK", "{\"ok\":true}");
}

static esp_err_t handle404(httpd_req_t* req, httpd_err_code_t) {
  return sendError(req, "404 Not Found", "not found");
}

static void reg(const char* uri, httpd_method_t method, esp_err_t (*fn)(httpd_req_t*)) {
  httpd_uri_t u = {};
  u.uri = uri;
  u.method = method;
  u.handler = fn;
  httpd_register_uri_handler(srv, &u);
}

void webBegin() {
  httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
  cfg.server_port = 80;
  cfg.ctrl_port = 32768;
  cfg.max_uri_handlers = 8;
  cfg.max_open_sockets = CONFIG_LWIP_MAX_SOCKETS - 6;   // httpd uses 3 itself; leave room for OTA/mDNS
  cfg.lru_purge_enable = true;                          // drop the oldest idle connection when full
  cfg.recv_wait_timeout = 3;
  cfg.send_wait_timeout = 3;
  cfg.stack_size = 8192;
  if (httpd_start(&srv, &cfg) != ESP_OK) {
    Serial.println("[web] failed to start");
    return;
  }
  reg("/", HTTP_GET, handleIndex);
  reg("/api/state", HTTP_GET, handleState);
  reg("/api/press", HTTP_POST, handlePress);      // POST only: a GET must never move the desk
  reg("/api/goto", HTTP_POST, handleGoTo);
  reg("/api/cancel", HTTP_POST, handleCancel);
  reg("/api/limits", HTTP_POST, handleLimits);
  reg("/api/schedule", HTTP_GET, handleScheduleGet);
  reg("/api/schedule", HTTP_POST, handleSchedulePost);
  httpd_register_err_handler(srv, HTTPD_404_NOT_FOUND, handle404);
}
