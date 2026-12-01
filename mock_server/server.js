'use strict';
// Mock desk bridge HTTP server. Serves the API of docs/README.md section 5
// on top of the simulation in sim.js. No dependencies: `node mock_server/server.js`.
//
//   API:        http://localhost:8080/api/...
//   Device:     http://127.0.0.1:8080 via adb reverse (set up automatically), else http://10.0.2.2:8080
//   Debug UI:   http://localhost:8080/debug
//   Faults:     GET/POST /debug/faults, POST /debug/action (action=overheat|reboot)

const http = require('http');
const fs = require('fs');
const path = require('path');
const { DeskSim } = require('./sim');

const PORT = Number(process.env.PORT) || 8080;
const sim = new DeskSim();
const debugPage = fs.readFileSync(path.join(__dirname, 'debug.html'));

function send(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, {
    'Content-Type': 'application/json',
    'Content-Length': Buffer.byteLength(body),
    'Connection': 'close',
  });
  res.end(body);
}
function sendErr(res, status, msg) { send(res, status, { ok: false, error: msg }); }
function methodNotAllowed(res) {
  // The real device's HTTP library answers 405 in plain text, not JSON.
  res.writeHead(405, { 'Content-Type': 'text/plain', 'Connection': 'close' });
  res.end('Method Not Allowed');
}

function readBody(req) {
  return new Promise((resolve) => {
    let data = '';
    req.on('data', (c) => { data += c; if (data.length > 8192) req.destroy(); });
    req.on('end', () => resolve(data));
  });
}

const routes = {
  '/api/state': { GET: () => [200, sim.state()] },
  '/api/schedule': {
    GET: () => [200, sim.getSchedule()],
    POST: (p) => { sim.setSchedule(p.get('enabled') ?? undefined, p.get('entries') ?? undefined); return [200, { ok: true }]; },
  },
  '/api/goto': { POST: (p) => { sim.goTo(p.get('height') ?? undefined); return [200, { ok: true }]; } },
  '/api/press': {
    POST: (p) => {
      const ms = p.has('ms') ? Number(p.get('ms')) : undefined;
      sim.press(p.get('key') ?? '', ms);
      return [200, { ok: true }];
    },
  },
  '/api/cancel': { POST: () => { sim.cancel(); return [200, { ok: true }]; } },
  '/api/limits': {
    POST: (p) => [200, sim.setLimits(p.get('reset') ?? undefined, p.get('min') ?? undefined, p.get('max') ?? undefined)],
  },
};

let reqCount = 0;
const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  const n = ++reqCount;

  // ---------- debug endpoints (no faults applied) ----------
  if (url.pathname === '/debug' || url.pathname === '/') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Connection': 'close' });
    return res.end(debugPage);
  }
  if (url.pathname === '/debug/faults') {
    if (req.method === 'POST') {
      const p = new URLSearchParams(await readBody(req));
      sim.setFaults(Object.fromEntries(p));
    }
    return send(res, 200, { ...sim.debugInfo(), state: sim.state() });
  }
  if (url.pathname === '/debug/action' && req.method === 'POST') {
    const a = new URLSearchParams(await readBody(req)).get('action');
    if (a === 'overheat') sim.overheatNow();
    else if (a === 'reboot') sim.reboot();
    else return sendErr(res, 400, 'unknown action');
    return send(res, 200, { ok: true });
  }

  // ---------- API ----------
  const route = routes[url.pathname];
  const body = req.method === 'POST' ? await readBody(req) : '';
  const f = sim.faults;

  // Fault injection: offline / dropped request = never answer (client times out).
  if (url.pathname.startsWith('/api/') && (f.offline || Math.random() * 100 < f.dropRate)) {
    console.log(`#${n} ${req.method} ${url.pathname} -> (dropped)`);
    setTimeout(() => req.socket.destroy(), 10000);
    return;
  }
  if (f.latencyMs > 0) await new Promise((r) => setTimeout(r, f.latencyMs));

  let status, payload;
  if (!route) { status = 404; payload = { ok: false, error: 'not found' }; }
  else if (!route[req.method]) { console.log(`#${n} ${req.method} ${url.pathname} -> 405`); return methodNotAllowed(res); }
  else if (req.method === 'POST' && req.headers['x-desk'] !== '1') { status = 403; payload = { ok: false, error: 'missing X-Desk header' }; }
  else {
    // Fields may come in the body or the query string.
    const params = new URLSearchParams(url.search);
    for (const [k, v] of new URLSearchParams(body)) params.set(k, v);
    try { [status, payload] = route[req.method](params); }
    catch (e) {
      if (!e.status) console.error(e);
      status = e.status || 500; payload = { ok: false, error: e.message };
    }
  }
  if (url.pathname !== '/api/state' || status !== 200) {
    console.log(`#${n} ${req.method} ${url.pathname} ${body ? decodeURIComponent(body) + ' ' : ''}-> ${status} ${JSON.stringify(payload)}`);
  }
  send(res, status, payload);
});

server.listen(PORT, '::', () => { // dual-stack: IPv4 + IPv6 (adb reverse uses ::1)
  console.log(`Mock desk listening on http://localhost:${PORT}  (emulator: http://10.0.2.2:${PORT})`);
  console.log(`Debug panel: http://localhost:${PORT}/debug`);
  setupAdbReverse();
});

// The emulator's 10.0.2.2 NAT adds ~500 ms per request, which makes hold-to-move stutter.
// `adb reverse` tunnels device 127.0.0.1:PORT to this server with ~5 ms latency.
function setupAdbReverse() {
  const { execFile } = require('child_process');
  const sdk = process.env.ANDROID_HOME || process.env.ANDROID_SDK_ROOT ||
    (process.env.LOCALAPPDATA && path.join(process.env.LOCALAPPDATA, 'Android', 'Sdk'));
  const candidates = ['adb', sdk && path.join(sdk, 'platform-tools', process.platform === 'win32' ? 'adb.exe' : 'adb')].filter(Boolean);
  const tryNext = (i) => {
    if (i >= candidates.length) return console.log('adb not found: the app will use http://10.0.2.2:' + PORT + ' (slower)');
    execFile(candidates[i], ['reverse', `tcp:${PORT}`, `tcp:${PORT}`], (err) => {
      if (err && err.code === 'ENOENT') return tryNext(i + 1);
      if (err) return console.log('adb reverse failed (no device yet?). Run: adb reverse tcp:' + PORT + ' tcp:' + PORT);
      console.log(`adb reverse set: the device reaches the mock at http://127.0.0.1:${PORT}`);
    });
  };
  tryNext(0);
}
